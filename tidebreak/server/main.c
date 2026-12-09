#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#include "game.h"
#include "rt.h"

#define TICK_NS      (1000000000LL / TICK_HZ)
#define LATE_NS      5000000LL
#define QUEUE_LEN    1024
#define RELAY_PORT   5000
#define HISTORY      200
#define SLOTS        16
#define CHAT_LEN     101

typedef struct {
    char type;
    int id, a, b, c, d, e, order;
    char name[NAME_LEN];
    char text[CHAT_LEN];
    long long arrived;
} Event;

typedef struct { int relay_id, seq, ping, jitter, fps; } Client;

typedef struct {
    int ticks, late, overrun;
    long long jit_sum, jit_max, exec_sum, exec_max, queue_sum, queue_max;
    int queue_n;
    long rx_msgs, tx_msgs, rx_bytes, tx_bytes;
} Window;

static Event queue[QUEUE_LEN];
static int queue_n, dropped;
static pthread_mutex_t queue_lock, send_lock;
static int sock = -1;
static volatile sig_atomic_t running = 1;
static volatile int link_up;
static long rx_msgs, rx_bytes, tx_msgs, tx_bytes;
static Game game;
static Client clients[MAX_PLAYERS];
static FILE *record, *csv;
static char system_name[96];
static float jitter_history[HISTORY];
static int history_n, history_at;

typedef struct { char csv[256]; char console[1200]; } Report;
static Report reports[SLOTS];
static char status_text[2048] = "waiting for first report\n";
static pthread_mutex_t status_lock;

static long long now_ns(clockid_t id)
{
    struct timespec t;
    clock_gettime(id, &t);
    return t.tv_sec * 1000000000LL + t.tv_nsec;
}

static void on_signal(int sig)
{
    (void)sig;
    running = 0;
}

static int send_all(const char *p, size_t n)
{
    while (n > 0) {
        ssize_t w = send(sock, p, n, 0);
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) return -1;
        p += w;
        n -= (size_t)w;
    }
    return 0;
}

static void send_to(int relay_id, const char *json)
{
    static char line[24576];
    int n;
    pthread_mutex_lock(&send_lock);
    n = snprintf(line, sizeof line, "@%d %s\n", relay_id, json);
    if (link_up && n > 0 && n < (int)sizeof line) {
        if (send_all(line, (size_t)n) < 0) link_up = 0;
        else {
            tx_msgs++;
            tx_bytes += n;
        }
    }
    pthread_mutex_unlock(&send_lock);
}

static void parse_line(const char *line)
{
    Event e;
    char reply[96];
    long long nonce;
    int ok = 0;
    memset(&e, 0, sizeof e);
    e.type = line[0];
    switch (e.type) {
    case 'P':
        /* pings are answered at once so they measure the network, not the tick */
        if (sscanf(line + 1, "%d %lld", &e.id, &nonce) == 2) {
            snprintf(reply, sizeof reply, "{\"t\":\"pong\",\"n\":%lld}", nonce);
            send_to(e.id, reply);
        }
        return;
    case 'J': ok = sscanf(line + 1, "%d %12s", &e.id, e.name) == 2; break;
    case 'L': ok = sscanf(line + 1, "%d", &e.id) == 1; break;
    case 'I': ok = sscanf(line + 1, "%d %d %d %d %d %d", &e.id, &e.a, &e.b, &e.c, &e.d, &e.e) == 6; break;
    case 'C': ok = sscanf(line + 1, "%d %d %d", &e.id, &e.a, &e.b) == 3; break;
    case 'T': {
        int at = 0;
        ok = sscanf(line + 1, "%d %n", &e.id, &at) == 1 && at > 0;
        if (ok) {
            const char *src = line + 1 + at;
            int k = 0;
            for (; *src && k < CHAT_LEN - 1; src++)
                if (*src >= 32 && *src < 127 && *src != '"' && *src != '\\') e.text[k++] = *src;
            e.text[k] = 0;
            ok = k > 0;
        }
        break;
    }
    case 'R': ok = sscanf(line + 1, "%d %d %d %d", &e.id, &e.a, &e.b, &e.c) == 4; break;
    default: break;
    }
    if (!ok) return;
    e.arrived = now_ns(CLOCK_MONOTONIC);
    pthread_mutex_lock(&queue_lock);
    if (queue_n < QUEUE_LEN) {
        e.order = queue_n;
        queue[queue_n++] = e;
    } else dropped++;
    pthread_mutex_unlock(&queue_lock);
}

static void *receive_thread(void *arg)
{
    char buf[4096];
    size_t used = 0;
    rt_thread("tide-net-rx", (int)(intptr_t)arg, arg ? RT_FIFO : RT_NORMAL);
    while (running && link_up) {
        ssize_t n = recv(sock, buf + used, sizeof buf - 1 - used, 0);
        char *start, *end;
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        rx_bytes += n;
        used += (size_t)n;
        buf[used] = 0;
        start = buf;
        while ((end = strchr(start, '\n')) != NULL) {
            *end = 0;
            rx_msgs++;
            parse_line(start);
            start = end + 1;
        }
        used = strlen(start);
        memmove(buf, start, used);
        if (used >= sizeof buf - 1) used = 0;
    }
    link_up = 0;
    return NULL;
}

static int slot_of(int relay_id)
{
    int i;
    for (i = 0; i < MAX_PLAYERS; i++)
        if (clients[i].relay_id == relay_id) return i;
    return -1;
}

static void apply_leave(int slot)
{
    if (record) fprintf(record, "L %d\n", slot);
    game_leave(&game, slot);
    memset(&clients[slot], 0, sizeof clients[slot]);
}

static void apply_event(const Event *e)
{
    int slot = slot_of(e->id);
    if (e->type == 'J') {
        static char map[8192];
        if (slot >= 0) return;
        slot = game_join(&game, e->name);
        if (slot < 0) {
            send_to(e->id, "{\"t\":\"full\"}");
            return;
        }
        if (record) fprintf(record, "J %d %s\n", slot, e->name);
        memset(&clients[slot], 0, sizeof clients[slot]);
        clients[slot].relay_id = e->id;
        {
            int n = game_map_json(map, sizeof map);
            snprintf(map + n - 1, sizeof map - (size_t)n + 1, ",\"os\":\"%s\"}", system_name);
        }
        send_to(e->id, map);
        printf("%s joined as player %d\n", e->name, slot + 1);
        return;
    }
    if (slot < 0) return;
    switch (e->type) {
    case 'L':
        printf("player %d left\n", slot + 1);
        apply_leave(slot);
        break;
    case 'I':
        clients[slot].seq = e->a;
        if (record) fprintf(record, "I %d %d %d %d %d\n", slot, e->b, e->c, e->d, e->e);
        game_input(&game, slot, e->b, e->c, e->d, e->e);
        break;
    case 'C':
        if (record) fprintf(record, "C %d %d %d\n", slot, e->a, e->b);
        game_command(&game, slot, e->a, e->b);
        break;
    case 'T': {
        char json[256];
        int i;
        snprintf(json, sizeof json, "{\"t\":\"chat\",\"from\":%d,\"name\":\"%s\",\"m\":\"%s\"}",
                 slot, game.pl[slot].name, e->text);
        for (i = 0; i < MAX_PLAYERS; i++)
            if (clients[i].relay_id) send_to(clients[i].relay_id, json);
        break;
    }
    case 'R':
        clients[slot].ping = e->a;
        clients[slot].jitter = e->b;
        clients[slot].fps = e->c;
        break;
    default:
        break;
    }
}

/* same slot order every tick, whatever order the packets came in */
static int event_order(const void *pa, const void *pb)
{
    const Event *a = pa, *b = pb;
    int sa = slot_of(a->id), sb = slot_of(b->id);
    if (a->type == 'J' || b->type == 'J') return a->order - b->order;
    if (sa != sb) return sa - sb;
    return a->order - b->order;
}

static void process_events(Window *w)
{
    static Event batch[QUEUE_LEN];
    int n, i, joins = 0;
    long long now;
    pthread_mutex_lock(&queue_lock);
    n = queue_n;
    memcpy(batch, queue, (size_t)n * sizeof *batch);
    queue_n = 0;
    pthread_mutex_unlock(&queue_lock);
    for (i = 0; i < n; i++)
        if (batch[i].type == 'J') joins = 1;
    if (!joins) qsort(batch, (size_t)n, sizeof *batch, event_order);
    now = now_ns(CLOCK_MONOTONIC);
    for (i = 0; i < n; i++) {
        long long waited = now - batch[i].arrived;
        w->queue_sum += waited;
        w->queue_n++;
        if (waited > w->queue_max) w->queue_max = waited;
        apply_event(&batch[i]);
    }
}

static void broadcast_snapshots(void)
{
    static char json[16384];
    int i, n;
    for (i = 0; i < MAX_PLAYERS; i++) {
        if (!clients[i].relay_id) continue;
        n = game_snapshot_json(&game, i, json, sizeof json - 48);
        snprintf(json + n - 1, sizeof json - (size_t)n + 1, ",\"ack\":%d}", clients[i].seq);
        send_to(clients[i].relay_id, json);
    }
}

static int compare_float(const void *a, const void *b)
{
    float x = *(const float *)a, y = *(const float *)b;
    return x < y ? -1 : x > y;
}

static double jitter_p99(void)
{
    float sorted[HISTORY];
    if (!history_n) return 0.0;
    memcpy(sorted, jitter_history, (size_t)history_n * sizeof *sorted);
    qsort(sorted, (size_t)history_n, sizeof *sorted, compare_float);
    return sorted[(history_n - 1) * 99 / 100];
}

static void write_report(int index)
{
    const Report *r = &reports[index];
    if (csv) {
        fputs(r->csv, csv);
        fflush(csv);
    }
    if (record) fflush(record);
    pthread_mutex_lock(&status_lock);
    snprintf(status_text, sizeof status_text, "%s", r->console);
    pthread_mutex_unlock(&status_lock);
    if (index % 2 == 0) fputs(r->console, stdout);
}

static size_t fill_status(char *out, size_t cap)
{
    int n;
    pthread_mutex_lock(&status_lock);
    n = snprintf(out, cap, "%s", status_text);
    pthread_mutex_unlock(&status_lock);
    return n < 0 ? 0 : (size_t)n < cap ? (size_t)n : cap - 1;
}

static void report(Window *w, double cpu, int prio, int load)
{
    static long last_rx, last_tx, last_rxb, last_txb;
    static int total_late, total_overrun, seconds;
    Report *r;
    char json[768];
    int i, players = 0, n, c;
    double jit = w->jit_sum / 1e6 / w->ticks, exec = w->exec_sum / 1e6 / w->ticks;
    double wait = w->queue_n ? w->queue_sum / 1e6 / w->queue_n : 0.0, p99 = jitter_p99();
    long rx = rx_msgs - last_rx, tx = tx_msgs - last_tx;
    double rx_kb = (rx_bytes - last_rxb) / 1024.0, tx_kb = (tx_bytes - last_txb) / 1024.0;
    last_rx = rx_msgs;
    last_tx = tx_msgs;
    last_rxb = rx_bytes;
    last_txb = tx_bytes;
    total_late += w->late;
    total_overrun += w->overrun;
    seconds++;
    for (i = 0; i < MAX_PLAYERS; i++)
        if (clients[i].relay_id) players++;

    r = &reports[seconds % SLOTS];
    snprintf(r->csv, sizeof r->csv,
             "%d,%d,%d,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%d,%d,%.2f,%ld,%ld,%.1f,%.1f,%d,%d,%d,%d\n",
             seconds, players, w->ticks, jit, p99, w->jit_max / 1e6, exec, w->exec_max / 1e6, wait,
             w->queue_max / 1e6, total_late, total_overrun, cpu, rx, tx, rx_kb, tx_kb, dropped,
             prio, load, game_zombie_count(&game));
    c = snprintf(r->console, sizeof r->console,
                 "\n[%5ds] %s\n"
                 "players %d | tick %d Hz | jitter avg %.3f p99 %.3f max %.3f ms\n"
                 "exec avg %.3f max %.3f ms | late %d | overrun %d | input wait %.1f ms | cpu %.1f%%\n"
                 "in %ld msg/s %.1f KB/s | out %ld msg/s %.1f KB/s | dropped %d\n",
                 seconds, system_name, players, w->ticks, jit, p99, w->jit_max / 1e6, exec,
                 w->exec_max / 1e6, total_late, total_overrun, wait, cpu, rx, rx_kb, tx, tx_kb, dropped);
    for (i = 0; i < MAX_PLAYERS && c > 0 && c < (int)sizeof r->console; i++)
        if (clients[i].relay_id)
            c += snprintf(r->console + c, sizeof r->console - (size_t)c,
                          "  P%d %-12s ping %4d ms  jitter %3d ms  fps %3d\n", i + 1,
                          game.pl[i].name, clients[i].ping, clients[i].jitter, clients[i].fps);
    rt_telemetry_post(seconds % SLOTS);

    n = snprintf(json, sizeof json,
                 "{\"t\":\"srv\",\"hz\":%d,\"jit\":%.3f,\"p99\":%.3f,\"jitmax\":%.3f,\"exec\":%.3f,\"execmax\":%.3f,"
                 "\"wait\":%.1f,\"late\":%d,\"over\":%d,\"cpu\":%.1f,\"rx\":%ld,\"tx\":%ld,\"kbin\":%.1f,\"kbout\":%.1f,\"players\":%d,\"dropped\":%d,\"zombies\":%d,\"execpct\":%.2f}",
                 w->ticks, jit, p99, w->jit_max / 1e6, exec, w->exec_max / 1e6, wait, total_late,
                 total_overrun, cpu, rx, tx, rx_kb, tx_kb, players, dropped, game_zombie_count(&game),
                 w->exec_max / 1e6 * 100.0 / (TICK_NS / 1e6));
    for (i = 0; i < MAX_PLAYERS && n < (int)sizeof json; i++)
        if (clients[i].relay_id) send_to(clients[i].relay_id, json);
}

static void game_loop(int prio, int load)
{
    Window w;
    long long previous = 0, due;
    long long cpu_last = now_ns(CLOCK_PROCESS_CPUTIME_ID), wall_last = rt_now();
    int last_phase = game.phase;
    char note[64];
    memset(&w, 0, sizeof w);
    if (rt_tick_start(TICK_NS) < 0) {
        perror("tick timer");
        running = 0;
        return;
    }
    while (running && link_up) {
        long long woke, done, jitter;
        due = rt_tick_wait();
        if (due < 0) continue;

        woke = rt_now();
        if (previous) {
            jitter = llabs((woke - previous) - TICK_NS);
            w.jit_sum += jitter;
            if (jitter > w.jit_max) w.jit_max = jitter;
            jitter_history[history_at] = (float)(jitter / 1e6);
            history_at = (history_at + 1) % HISTORY;
            if (history_n < HISTORY) history_n++;
        }
        previous = woke;
        if (woke - due > LATE_NS) {
            w.late++;
            rt_trace("late tick");
        }

        rt_trace("tick begin");
        process_events(&w);
        game_step(&game);
        if (record) fprintf(record, "T %u\n", (unsigned)game_hash(&game));
        broadcast_snapshots();
        rt_trace("tick end");

        if (game.phase != last_phase) {
            snprintf(note, sizeof note, "phase %d -> %d at tick %u", last_phase, game.phase, (unsigned)game.tick);
            rt_log(note);
            last_phase = game.phase;
        }

        done = rt_now();
        w.exec_sum += done - woke;
        if (done - woke > w.exec_max) w.exec_max = done - woke;
        if (done > due + TICK_NS) w.overrun++;
        if (++w.ticks >= TICK_HZ) {
            long long cpu_now = now_ns(CLOCK_PROCESS_CPUTIME_ID);
            double cpu = 100.0 * (double)(cpu_now - cpu_last) / (double)(done - wall_last);
            report(&w, cpu, prio, load);
            cpu_last = cpu_now;
            wall_last = done;
            memset(&w, 0, sizeof w);
        }
    }
}

static int replay(const char *path)
{
    FILE *f = fopen(path, "r");
    char line[128], name[NAME_LEN];
    unsigned seed, expected;
    long ticks = 0;
    int a, b, c, d, x;
    if (!f) { perror(path); return 1; }
    if (!fgets(line, sizeof line, f) || sscanf(line, "S %u", &seed) != 1) {
        fprintf(stderr, "not a match recording\n");
        fclose(f);
        return 1;
    }
    game_init(&game, seed);
    while (fgets(line, sizeof line, f)) {
        if (!strchr(line, '\n')) break;
        if (line[0] == 'J' && sscanf(line + 1, "%d %12s", &a, name) == 2) game_join(&game, name);
        else if (line[0] == 'L' && sscanf(line + 1, "%d", &a) == 1) game_leave(&game, a);
        else if (line[0] == 'I' && sscanf(line + 1, "%d %d %d %d %d", &a, &b, &c, &d, &x) == 5) game_input(&game, a, b, c, d, x);
        else if (line[0] == 'C' && sscanf(line + 1, "%d %d %d", &a, &b, &c) == 3) game_command(&game, a, b, c);
        else if (line[0] == 'T' && sscanf(line + 1, "%u", &expected) == 1) {
            game_step(&game);
            ticks++;
            if (game_hash(&game) != expected) {
                printf("REPLAY MISMATCH at tick %ld\n", ticks);
                fclose(f);
                return 1;
            }
        }
    }
    fclose(f);
    printf("REPLAY OK: %ld ticks reproduced with identical state\n", ticks);
    return 0;
}

static void *load_thread(void *arg)
{
    volatile unsigned long x = 0;
    (void)arg;
    while (running) x++;
    return NULL;
}

static int connect_relay(const char *ip, const char *secret)
{
    struct sockaddr_in addr;
    char hello[160];
    int one = 1, fd;
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons(RELAY_PORT);
    if (inet_pton(AF_INET, ip, &addr.sin_addr) != 1) {
        fprintf(stderr, "bad relay address\n");
        exit(1);
    }
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    if (connect(fd, (struct sockaddr *)&addr, sizeof addr) < 0) {
        close(fd);
        return -1;
    }
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    sock = fd;
    snprintf(hello, sizeof hello, "{\"auth\":\"%s\"}\n", secret);
    if (send_all(hello, strlen(hello)) < 0) {
        close(fd);
        return -1;
    }
    return 0;
}

int main(int argc, char **argv)
{
    pthread_mutexattr_t attr;
    pthread_t rx, burner;
    int prio = 20, load = 0, policy = RT_FIFO, i;
    unsigned seed;

    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc == 3 && !strcmp(argv[1], "--replay")) return replay(argv[2]);
    if (argc < 3) {
        fprintf(stderr, "usage: %s <relay-ip> <secret> [--sched fifo|sporadic|normal] [--prio N] [--load THREADS]\n"
                        "       %s --replay match.rec\n", argv[0], argv[0]);
        return 1;
    }
    for (i = 3; i + 1 < argc; i += 2) {
        if (!strcmp(argv[i], "--prio")) prio = atoi(argv[i + 1]);
        else if (!strcmp(argv[i], "--load")) load = atoi(argv[i + 1]);
        else if (!strcmp(argv[i], "--sched"))
            policy = !strcmp(argv[i + 1], "sporadic") ? RT_SPORADIC
                   : !strcmp(argv[i + 1], "normal") ? RT_NORMAL : RT_FIFO;
    }
    signal(SIGPIPE, SIG_IGN);
    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);

    pthread_mutexattr_init(&attr);
    pthread_mutexattr_setprotocol(&attr, PTHREAD_PRIO_INHERIT);
    pthread_mutex_init(&queue_lock, &attr);
    pthread_mutex_init(&send_lock, &attr);
    pthread_mutex_init(&status_lock, &attr);
    rt_system(system_name, sizeof system_name);
    printf("Tidebreak server on %s\n", system_name);

    seed = (unsigned)now_ns(CLOCK_REALTIME);
    game_init(&game, seed);
    record = fopen("/tmp/match.rec", "w");
    if (record) fprintf(record, "S %u\n", seed);
    csv = fopen("/tmp/metrics.csv", "w");
    if (csv)
        fprintf(csv, "second,players,tick_hz,jitter_avg_ms,jitter_p99_ms,jitter_max_ms,exec_avg_ms,exec_max_ms,"
                     "input_wait_avg_ms,input_wait_max_ms,late_total,overrun_total,cpu_percent,"
                     "rx_msgs,tx_msgs,rx_kb,tx_kb,dropped,priority,load_threads,zombies\n");

    /* load threads start first so they stay at the default priority */
    for (i = 0; i < load && i < 16; i++)
        if (!pthread_create(&burner, NULL, load_thread, NULL)) pthread_detach(burner);

    if (policy == RT_NORMAL) prio = 0;
    if (rt_telemetry_start(write_report, 9) < 0) {
        perror("telemetry");
        return 1;
    }
    rt_status_start(fill_status, 11);
    rt_thread("tide-tick", prio, policy);

    while (running) {
        printf("connecting to relay %s:%d\n", argv[1], RELAY_PORT);
        if (connect_relay(argv[1], argv[2]) < 0) {
            sleep(2);
            continue;
        }
        printf("connected, tick rate %d Hz\n", TICK_HZ);
        link_up = 1;
        if (pthread_create(&rx, NULL, receive_thread, (void *)(intptr_t)(prio > 0 ? prio + 1 : 0))) break;
        game_loop(prio, load);
        link_up = 0;
        shutdown(sock, SHUT_RDWR);
        pthread_join(rx, NULL);
        close(sock);
        for (i = 0; i < MAX_PLAYERS; i++)
            if (clients[i].relay_id) apply_leave(i);
        queue_n = 0;
        if (running) {
            printf("relay link lost\n");
            sleep(2);
        }
    }
    if (record) fclose(record);
    if (csv) fclose(csv);
    printf("server stopped\n");
    return 0;
}
