#include "game.h"
#include <stdarg.h>
#include <stdio.h>
#include <string.h>

#define SECONDS(s)   ((s) * TICK_HZ)
#define MISSION_TIME SECONDS(240)
#define MEETING_TIME SECONDS(45)
#define END_TIME     SECONDS(12)
#define REPAIR_WORK  SECONDS(3)
#define SAB_WORK     (SECONDS(3) / 2)
#define SAB_COOLDOWN SECONDS(15)
#define SPEED        9
#define DIAG         6
#define BOT_SPEED    6
#define RADIUS       12
#define REACH        52
#define RES_MAX      10000
#define DRAIN        6
#define KILL_COOLDOWN SECONDS(25)
#define KILL_REACH   60
#define VISION       340
#define VISION_DARK  190
#define LOW_POWER    3500
#define SONAR_TIME   SECONDS(5)
#define SONAR_WAIT   SECONDS(30)
#define TASK_WORK    SECONDS(3)
#define TASKS_EACH   4
#define FLOOD_MAX    1000
#define FLOOD_SLOW   500

typedef struct { int x, y, w, h; const char *name; } Room;

static const Room rooms[] = {
    {2, 2, 9, 6, "Torpedo Bay"},   {16, 1, 8, 6, "Sonar"},        {29, 2, 9, 6, "Oxygen Bay"},
    {15, 9, 10, 5, "Control Room"},
    {2, 14, 9, 6, "Engine Room"},  {16, 16, 8, 5, "Crew Quarters"}, {29, 14, 9, 6, "Reactor"}};
static const Room halls[] = {
    {11, 4, 5, 2, ""}, {24, 4, 5, 2, ""}, {5, 8, 2, 6, ""},  {33, 8, 2, 6, ""},
    {11, 16, 5, 2, ""}, {24, 16, 5, 2, ""}, {19, 7, 2, 2, ""}, {19, 14, 2, 2, ""},
    {7, 11, 8, 2, ""}, {25, 11, 8, 2, ""}};
#define ROOMS (int)(sizeof rooms / sizeof rooms[0])
#define HALLS (int)(sizeof halls / sizeof halls[0])

/* tile position and the resource each station protects */
static const int station_def[STATIONS][3] = {
    {3, 3, RES_HULL},    {9, 18, RES_HULL},   {22, 19, RES_HULL},
    {36, 3, RES_OXYGEN}, {30, 6, RES_OXYGEN}, {17, 2, RES_OXYGEN},
    {36, 18, RES_POWER}, {3, 18, RES_POWER},  {22, 2, RES_POWER}};
static const int task_def[TASKS][2] = {
    {8, 3}, {3, 6}, {21, 5}, {34, 3}, {17, 12}, {23, 10}, {4, 15}, {18, 19}, {31, 15}, {34, 19}};
static const char *task_name[TASKS] = {
    "Load torpedo", "Seal tube", "Calibrate sonar", "Swap O2 filter", "Plot course",
    "Radio check", "Oil pistons", "Stow supplies", "Cool core", "Reset breaker"};
#define SONAR_X (19 * TILE + TILE / 2)
#define SONAR_Y (3 * TILE + TILE / 2)
#define BUTTON_X (20 * TILE)
#define BUTTON_Y (11 * TILE + TILE / 2)

static int in_rect(const Room *r, int x, int y)
{
    return x >= r->x && x < r->x + r->w && y >= r->y && y < r->y + r->h;
}

static int tile_open(int tx, int ty)
{
    int i;
    for (i = 0; i < ROOMS; i++)
        if (in_rect(&rooms[i], tx, ty)) return 1;
    for (i = 0; i < HALLS; i++)
        if (in_rect(&halls[i], tx, ty)) return 1;
    return 0;
}

static int can_stand(int x, int y)
{
    if (x < RADIUS || y < RADIUS) return 0;
    return tile_open((x - RADIUS) / TILE, (y - RADIUS) / TILE) &&
           tile_open((x + RADIUS) / TILE, (y - RADIUS) / TILE) &&
           tile_open((x - RADIUS) / TILE, (y + RADIUS) / TILE) &&
           tile_open((x + RADIUS) / TILE, (y + RADIUS) / TILE);
}

static int room_at(int x, int y)
{
    int i;
    for (i = 0; i < ROOMS; i++)
        if (in_rect(&rooms[i], x / TILE, y / TILE)) return i;
    return -1;
}

static int wading(const Game *g, const Player *p)
{
    int r = room_at(p->x, p->y);
    return p->alive && r >= 0 && g->flood[r] >= FLOOD_SLOW;
}

static int vision_range(const Game *g)
{
    return g->res[RES_POWER] < LOW_POWER ? VISION_DARK : VISION;
}

static int within(int ax, int ay, int bx, int by, int range)
{
    int dx = ax - bx, dy = ay - by;
    return dx * dx + dy * dy <= range * range;
}

static int sees(const Game *g, int viewer, int x, int y)
{
    const Player *me = &g->pl[viewer];
    if (g->phase != PH_PLAY || !me->alive) return 1;
    return within(me->x, me->y, x, y, vision_range(g));
}

int game_hears(const Game *g, int speaker, int listener)
{
    const Player *s = &g->pl[speaker], *l = &g->pl[listener];
    if (!s->used || !l->used) return 0;
    if (g->phase == PH_LOBBY || g->phase == PH_END) return 1;
    if (!s->alive) return !l->alive;
    if (g->phase == PH_MEETING || !l->alive || speaker == listener) return 1;
    /* during a dive the radio only reaches nearby divers */
    return within(s->x, s->y, l->x, l->y, vision_range(g));
}

static uint32_t next_random(Game *g)
{
    uint32_t v = g->rng;
    v ^= v << 13;
    v ^= v >> 17;
    v ^= v << 5;
    return g->rng = v;
}

static int near_point(const Player *p, int x, int y)
{
    int dx = p->x - x, dy = p->y - y;
    return dx * dx + dy * dy <= REACH * REACH;
}

static int station_near(const Game *g, const Player *p, int broken)
{
    int i;
    for (i = 0; i < STATIONS; i++)
        if (g->st[i].broken == broken &&
            near_point(p, station_def[i][0] * TILE + TILE / 2, station_def[i][1] * TILE + TILE / 2))
            return i;
    return -1;
}

static void place_at_start(Player *p, int slot)
{
    p->x = (16 + slot % 4 * 2) * TILE + TILE / 2 + (slot % 4 >= 2 ? TILE : 0);
    p->y = (slot < 4 ? 10 : 12) * TILE + TILE / 2;
}

static void reset_player(Player *p)
{
    p->alive = 1;
    p->saboteur = 0;
    p->dx = p->dy = p->act = 0;
    p->cooldown = 0;
    p->calls = 1;
    p->vote = -2;
    p->sab_station = -1;
    p->sab_progress = 0;
    p->bot_target = -1;
    p->tasks = p->task_done = p->work = 0;
    p->work_task = -1;
    p->kill_wait = 0;
    p->body = p->sonar = 0;
}

void game_init(Game *g, uint32_t seed)
{
    memset(g, 0, sizeof *g);
    g->rng = seed ? seed : 1;
    g->phase = PH_LOBBY;
    g->winner = g->ejected = g->caller = g->found = -1;
    g->res[0] = g->res[1] = g->res[2] = RES_MAX;
}

static int add_player(Game *g, const char *name, int bot)
{
    int i;
    for (i = 0; i < MAX_PLAYERS; i++) {
        Player *p = &g->pl[i];
        if (p->used) continue;
        memset(p, 0, sizeof *p);
        p->used = 1;
        p->bot = bot;
        snprintf(p->name, sizeof p->name, "%s", name);
        reset_player(p);
        place_at_start(p, i);
        /* late joiners watch until the next match */
        if (g->phase != PH_LOBBY) p->alive = 0;
        return i;
    }
    return -1;
}

int game_join(Game *g, const char *name) { return add_player(g, name, 0); }

int game_host(const Game *g)
{
    int i;
    for (i = 0; i < MAX_PLAYERS; i++)
        if (g->pl[i].used && !g->pl[i].bot) return i;
    return -1;
}

static void finish(Game *g, int crew_won)
{
    g->phase = PH_END;
    g->timer = END_TIME;
    g->winner = crew_won;
}

static void count_tasks(Game *g)
{
    int i, t;
    g->tasks_total = g->tasks_done = 0;
    for (i = 0; i < MAX_PLAYERS; i++) {
        const Player *p = &g->pl[i];
        if (!p->used) continue;
        for (t = 0; t < TASKS; t++) {
            if (!(p->tasks & (1 << t))) continue;
            g->tasks_total++;
            if (p->task_done & (1 << t)) g->tasks_done++;
        }
    }
}

static void check_crew_count(Game *g)
{
    int i, crew = 0, sab = 0;
    for (i = 0; i < MAX_PLAYERS; i++) {
        const Player *p = &g->pl[i];
        if (!p->used || !p->alive) continue;
        if (p->saboteur) sab++;
        else crew++;
    }
    if (g->mode == MODE_SABOTEUR) {
        if (!sab) finish(g, 1);
        else if (crew <= 1) finish(g, 0);
    }
    count_tasks(g);
    if (g->phase != PH_END && g->tasks_total && g->tasks_done == g->tasks_total) finish(g, 1);
}

static void to_lobby(Game *g)
{
    int i;
    for (i = 0; i < MAX_PLAYERS; i++) {
        Player *p = &g->pl[i];
        if (p->bot) memset(p, 0, sizeof *p);
        else if (p->used) {
            reset_player(p);
            place_at_start(p, i);
        }
    }
    memset(g->st, 0, sizeof g->st);
    g->res[0] = g->res[1] = g->res[2] = RES_MAX;
    g->phase = PH_LOBBY;
    g->timer = 0;
    g->winner = g->ejected = g->caller = g->found = -1;
    memset(g->flood, 0, sizeof g->flood);
    g->tasks_total = g->tasks_done = g->sonar_wait = 0;
}

void game_leave(Game *g, int slot)
{
    if (slot < 0 || slot >= MAX_PLAYERS || !g->pl[slot].used) return;
    memset(&g->pl[slot], 0, sizeof g->pl[slot]);
    if (game_host(g) < 0) {
        to_lobby(g);
        return;
    }
    if (g->phase == PH_PLAY || g->phase == PH_MEETING) check_crew_count(g);
}

static void start_match(Game *g)
{
    int i, humans = 0;
    char name[NAME_LEN];
    for (i = 0; i < MAX_PLAYERS; i++)
        if (g->pl[i].used) humans++;
    g->mode = humans == 1 ? MODE_TRAINING : humans < 4 ? MODE_COOP : MODE_SABOTEUR;
    if (g->mode == MODE_TRAINING)
        for (i = 1; i <= 3; i++) {
            snprintf(name, sizeof name, "Bot%d", i);
            add_player(g, name, 1);
        }
    for (i = 0; i < MAX_PLAYERS; i++)
        if (g->pl[i].used) {
            reset_player(&g->pl[i]);
            place_at_start(&g->pl[i], i);
        }
    if (g->mode == MODE_SABOTEUR) {
        int pick = (int)(next_random(g) % (uint32_t)humans);
        for (i = 0; i < MAX_PLAYERS; i++)
            if (g->pl[i].used && pick-- == 0) {
                g->pl[i].saboteur = 1;
                g->pl[i].cooldown = SAB_COOLDOWN;
                g->pl[i].kill_wait = KILL_COOLDOWN;
            }
    }
    for (i = 0; i < MAX_PLAYERS; i++) {
        Player *p = &g->pl[i];
        int n = 0;
        if (!p->used || p->bot || p->saboteur) continue;
        while (n < TASKS_EACH) {
            int bit = 1 << (next_random(g) % TASKS);
            if (!(p->tasks & bit)) { p->tasks |= bit; n++; }
        }
    }
    memset(g->flood, 0, sizeof g->flood);
    g->sonar_wait = 0;
    count_tasks(g);
    memset(g->st, 0, sizeof g->st);
    g->res[0] = g->res[1] = g->res[2] = RES_MAX;
    g->phase = PH_PLAY;
    g->timer = MISSION_TIME;
    g->spawn_timer = SECONDS(5);
    g->winner = g->ejected = g->caller = g->found = -1;
}

static void close_meeting(Game *g)
{
    int count[MAX_PLAYERS] = {0};
    int i, skips = 0, best = -1, tie = 0;
    for (i = 0; i < MAX_PLAYERS; i++) {
        const Player *p = &g->pl[i];
        if (!p->used || !p->alive) continue;
        if (p->vote >= 0 && g->pl[p->vote].used && g->pl[p->vote].alive) count[p->vote]++;
        else skips++;
    }
    for (i = 0; i < MAX_PLAYERS; i++) {
        if (!count[i]) continue;
        if (best < 0 || count[i] > count[best]) { best = i; tie = 0; }
        else if (count[i] == count[best]) tie = 1;
    }
    g->phase = PH_PLAY;
    g->ejected = g->found = -1;
    for (i = 0; i < MAX_PLAYERS; i++)
        if (g->pl[i].saboteur) g->pl[i].kill_wait = KILL_COOLDOWN;
    if (best >= 0 && !tie && count[best] > skips) {
        g->pl[best].alive = 0;
        g->ejected = best;
    }
}

static void open_meeting(Game *g, int caller, int found)
{
    int i;
    g->mission_left = g->timer;
    g->phase = PH_MEETING;
    g->timer = MEETING_TIME;
    g->caller = caller;
    g->found = found;
    g->ejected = -1;
    for (i = 0; i < MAX_PLAYERS; i++) {
        Player *p = &g->pl[i];
        p->vote = -2;
        p->dx = p->dy = p->act = 0;
        p->body = p->sonar = 0;
        if (p->used) place_at_start(p, i);
    }
}

static void eliminate(Game *g, Player *p)
{
    int i, best = -1, best_d = KILL_REACH * KILL_REACH + 1;
    if (g->phase != PH_PLAY || !p->alive || !p->saboteur || p->kill_wait > 0) return;
    for (i = 0; i < MAX_PLAYERS; i++) {
        const Player *o = &g->pl[i];
        int dx = o->x - p->x, dy = o->y - p->y;
        if (!o->used || !o->alive || o->saboteur) continue;
        if (dx * dx + dy * dy < best_d) {
            best_d = dx * dx + dy * dy;
            best = i;
        }
    }
    if (best < 0) return;
    g->pl[best].alive = 0;
    g->pl[best].body = 1;
    g->pl[best].bx = g->pl[best].x;
    g->pl[best].by = g->pl[best].y;
    p->kill_wait = KILL_COOLDOWN;
    check_crew_count(g);
}

static void call_meeting(Game *g, int slot)
{
    Player *p = &g->pl[slot];
    int i;
    if (g->phase != PH_PLAY || g->mode != MODE_SABOTEUR || !p->alive) return;
    for (i = 0; i < MAX_PLAYERS; i++)
        if (g->pl[i].used && g->pl[i].body && near_point(p, g->pl[i].bx, g->pl[i].by)) {
            open_meeting(g, slot, i);
            return;
        }
    if (p->calls <= 0 || !near_point(p, BUTTON_X, BUTTON_Y)) return;
    p->calls--;
    open_meeting(g, slot, -1);
}

void game_command(Game *g, int slot, int cmd, int arg)
{
    Player *p;
    if (slot < 0 || slot >= MAX_PLAYERS || !g->pl[slot].used) return;
    p = &g->pl[slot];
    if (cmd == CMD_START) {
        if (g->phase == PH_LOBBY && slot == game_host(g)) start_match(g);
    } else if (cmd == CMD_MEET) {
        call_meeting(g, slot);
    } else if (cmd == CMD_ELIMINATE) {
        eliminate(g, p);
    } else if (cmd == CMD_SONAR) {
        if (g->phase != PH_PLAY || !p->alive || g->sonar_wait > 0 || !near_point(p, SONAR_X, SONAR_Y)) return;
        p->sonar = SONAR_TIME;
        g->sonar_wait = SONAR_WAIT;
    } else if (cmd == CMD_VOTE) {
        if (g->phase != PH_MEETING || !p->alive || p->vote != -2) return;
        if (arg < -1 || arg >= MAX_PLAYERS) return;
        if (arg >= 0 && (!g->pl[arg].used || !g->pl[arg].alive)) return;
        p->vote = arg;
    }
}

void game_input(Game *g, int slot, int dx, int dy, int act)
{
    if (slot < 0 || slot >= MAX_PLAYERS || !g->pl[slot].used || g->pl[slot].bot) return;
    g->pl[slot].dx = dx > 0 ? 1 : dx < 0 ? -1 : 0;
    g->pl[slot].dy = dy > 0 ? 1 : dy < 0 ? -1 : 0;
    g->pl[slot].act = act >= ACT_NONE && act <= ACT_SABOTAGE ? act : ACT_NONE;
}

/* breadth first search from the goal, so each bot only needs its next tile */
static void bot_walk(Player *p, int gx, int gy)
{
    static const int dir[4][2] = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}};
    int dist[MAP_H][MAP_W], queue[MAP_W * MAP_H], head = 0, tail = 0, d, x, y;
    int tx = p->x / TILE, ty = p->y / TILE, goal_x, goal_y;
    memset(dist, -1, sizeof dist);
    dist[gy][gx] = 0;
    queue[tail++] = gy * MAP_W + gx;
    while (head < tail) {
        int cell = queue[head++];
        x = cell % MAP_W;
        y = cell / MAP_W;
        for (d = 0; d < 4; d++) {
            int nx = x + dir[d][0], ny = y + dir[d][1];
            if (nx < 0 || ny < 0 || nx >= MAP_W || ny >= MAP_H) continue;
            if (dist[ny][nx] >= 0 || !tile_open(nx, ny)) continue;
            dist[ny][nx] = dist[y][x] + 1;
            queue[tail++] = ny * MAP_W + nx;
        }
    }
    goal_x = gx;
    goal_y = gy;
    if (dist[ty][tx] > 0)
        for (d = 0; d < 4; d++) {
            int nx = tx + dir[d][0], ny = ty + dir[d][1];
            if (nx >= 0 && ny >= 0 && nx < MAP_W && ny < MAP_H && dist[ny][nx] >= 0 &&
                dist[ny][nx] < dist[ty][tx]) {
                goal_x = nx;
                goal_y = ny;
                break;
            }
        }
    goal_x = goal_x * TILE + TILE / 2;
    goal_y = goal_y * TILE + TILE / 2;
    {
        int mx = goal_x - p->x, my = goal_y - p->y;
        if (mx > BOT_SPEED) mx = BOT_SPEED;
        if (mx < -BOT_SPEED) mx = -BOT_SPEED;
        if (my > BOT_SPEED) my = BOT_SPEED;
        if (my < -BOT_SPEED) my = -BOT_SPEED;
        if (can_stand(p->x + mx, p->y)) p->x += mx;
        if (can_stand(p->x, p->y + my)) p->y += my;
    }
}

static void bot_think(Game *g, int slot)
{
    Player *p = &g->pl[slot];
    int i, j, t = p->bot_target;
    if (t < 0 || !g->st[t].broken) {
        t = -1;
        for (i = 0; i < STATIONS && t < 0; i++) {
            int taken = 0;
            if (!g->st[i].broken) continue;
            for (j = 0; j < MAX_PLAYERS; j++)
                if (j != slot && g->pl[j].used && g->pl[j].bot && g->pl[j].bot_target == i) taken = 1;
            if (!taken) t = i;
        }
        p->bot_target = t;
    }
    p->act = ACT_NONE;
    if (t < 0) return;
    if (station_near(g, p, 1) == t) p->act = ACT_REPAIR;
    else bot_walk(p, station_def[t][0], station_def[t][1]);
}

static void move_player(const Game *g, Player *p)
{
    int step = p->dx && p->dy ? DIAG : SPEED;
    if (wading(g, p)) step = step * 2 / 3;
    if (p->act != ACT_NONE) return;
    if (p->dx && can_stand(p->x + p->dx * step, p->y)) p->x += p->dx * step;
    if (p->dy && can_stand(p->x, p->y + p->dy * step)) p->y += p->dy * step;
}

static void player_actions(Game *g, Player *p)
{
    int s;
    if (p->cooldown > 0) p->cooldown--;
    if (p->act == ACT_REPAIR) {
        s = station_near(g, p, 1);
        if (s >= 0 && ++g->st[s].progress >= REPAIR_WORK) {
            g->st[s].broken = 0;
            g->st[s].progress = 0;
        }
    }
    s = -1;
    if (p->act == ACT_SABOTAGE && p->saboteur && !p->cooldown) s = station_near(g, p, 0);
    if (s < 0 || s != p->sab_station) p->sab_progress = 0;
    p->sab_station = s;
    if (s >= 0 && ++p->sab_progress >= SAB_WORK) {
        g->st[s].broken = 1;
        g->st[s].progress = 0;
        p->cooldown = SAB_COOLDOWN;
        p->sab_progress = 0;
    }
}

static void do_task(Game *g, Player *p)
{
    int t, at = -1;
    if (p->saboteur || p->bot) return;
    if (p->act == ACT_REPAIR && (!p->alive || station_near(g, p, 1) < 0))
        for (t = 0; t < TASKS; t++)
            if ((p->tasks & ~p->task_done & (1 << t)) &&
                near_point(p, task_def[t][0] * TILE + TILE / 2, task_def[t][1] * TILE + TILE / 2))
                at = t;
    if (at < 0 || at != p->work_task) p->work = 0;
    p->work_task = at;
    if (at >= 0 && ++p->work >= TASK_WORK) {
        p->task_done |= 1 << at;
        p->work = 0;
        check_crew_count(g);
    }
}

static void update_flooding(Game *g)
{
    int r, i;
    for (r = 0; r < ROOMS; r++) {
        int leaks = 0;
        for (i = 0; i < STATIONS; i++)
            if (g->st[i].broken && station_def[i][2] == RES_HULL &&
                in_rect(&rooms[r], station_def[i][0], station_def[i][1]))
                leaks++;
        g->flood[r] += leaks ? 3 * leaks : -5;
        if (g->flood[r] > FLOOD_MAX) g->flood[r] = FLOOD_MAX;
        if (g->flood[r] < 0) g->flood[r] = 0;
    }
}

static void random_fault(Game *g)
{
    int healthy[STATIONS], n = 0, i, humans = 0, wait;
    for (i = 0; i < STATIONS; i++)
        if (!g->st[i].broken) healthy[n++] = i;
    if (n) g->st[healthy[next_random(g) % (uint32_t)n]].broken = 1;
    for (i = 0; i < MAX_PLAYERS; i++)
        if (g->pl[i].used && !g->pl[i].bot) humans++;
    if (g->mode == MODE_TRAINING) wait = SECONDS(10);
    else if (g->mode == MODE_COOP) wait = SECONDS(10 - humans);
    else wait = SECONDS(14);
    g->spawn_timer = wait;
}

void game_step(Game *g)
{
    int i, broken[3] = {0};
    g->tick++;
    if (g->phase == PH_END) {
        if (--g->timer <= 0) to_lobby(g);
        return;
    }
    if (g->phase == PH_MEETING) {
        int waiting = 0;
        for (i = 0; i < MAX_PLAYERS; i++)
            if (g->pl[i].used && g->pl[i].alive && g->pl[i].vote == -2) waiting++;
        if (--g->timer <= 0 || !waiting) {
            close_meeting(g);
            g->timer = g->mission_left;
            check_crew_count(g);
        }
        return;
    }
    for (i = 0; i < MAX_PLAYERS; i++) {
        Player *p = &g->pl[i];
        if (!p->used) continue;
        if (p->bot) bot_think(g, i);
        else move_player(g, p);
        if (p->sonar > 0) p->sonar--;
        if (g->phase != PH_PLAY) continue;
        if (p->kill_wait > 0) p->kill_wait--;
        if (p->alive) player_actions(g, p);
        do_task(g, p);
    }
    if (g->phase != PH_PLAY) return;
    if (g->sonar_wait > 0) g->sonar_wait--;
    update_flooding(g);
    if (--g->spawn_timer <= 0) random_fault(g);
    for (i = 0; i < STATIONS; i++)
        if (g->st[i].broken) broken[station_def[i][2]]++;
    for (i = 0; i < 3; i++) {
        g->res[i] += broken[i] ? -DRAIN * broken[i] : 2;
        if (g->res[i] > RES_MAX) g->res[i] = RES_MAX;
        if (g->res[i] <= 0) {
            g->res[i] = 0;
            finish(g, 0);
            return;
        }
    }
    if (--g->timer <= 0) finish(g, 1);
}

static void mix(uint32_t *h, int v)
{
    int i;
    for (i = 0; i < 4; i++) {
        *h ^= ((uint32_t)v >> (i * 8)) & 0xffu;
        *h *= 16777619u;
    }
}

uint32_t game_hash(const Game *g)
{
    uint32_t h = 2166136261u;
    int i;
    mix(&h, (int)g->tick);
    mix(&h, (int)g->rng);
    mix(&h, g->phase);
    mix(&h, g->timer);
    mix(&h, g->mission_left);
    mix(&h, g->spawn_timer);
    mix(&h, g->winner);
    for (i = 0; i < 3; i++) mix(&h, g->res[i]);
    for (i = 0; i < STATIONS; i++) {
        mix(&h, g->st[i].broken);
        mix(&h, g->st[i].progress);
    }
    for (i = 0; i < MAX_PLAYERS; i++) {
        const Player *p = &g->pl[i];
        mix(&h, p->used);
        mix(&h, p->alive);
        mix(&h, p->saboteur);
        mix(&h, p->x);
        mix(&h, p->y);
        mix(&h, p->vote);
        mix(&h, p->cooldown);
        mix(&h, p->task_done);
        mix(&h, p->work);
        mix(&h, p->kill_wait);
        mix(&h, p->body);
        mix(&h, p->sonar);
    }
    mix(&h, g->sonar_wait);
    mix(&h, g->tasks_done);
    for (i = 0; i < ROOMS; i++) mix(&h, g->flood[i]);
    return h;
}

static void put(char *out, size_t cap, int *n, const char *fmt, ...)
{
    va_list ap;
    int w;
    if ((size_t)*n >= cap) return;
    va_start(ap, fmt);
    w = vsnprintf(out + *n, cap - (size_t)*n, fmt, ap);
    va_end(ap);
    if (w > 0) *n += w;
    if ((size_t)*n >= cap) *n = (int)cap - 1;
}

int game_map_json(char *out, size_t cap)
{
    int n = 0, x, y, i;
    put(out, cap, &n, "{\"t\":\"map\",\"tile\":%d,\"speed\":%d,\"diag\":%d,\"radius\":%d,\"reach\":%d,\"button\":[%d,%d],\"grid\":[",
        TILE, SPEED, DIAG, RADIUS, REACH, BUTTON_X, BUTTON_Y);
    for (y = 0; y < MAP_H; y++) {
        put(out, cap, &n, "%s\"", y ? "," : "");
        for (x = 0; x < MAP_W; x++) put(out, cap, &n, "%c", tile_open(x, y) ? '.' : '#');
        put(out, cap, &n, "\"");
    }
    put(out, cap, &n, "],\"rooms\":[");
    for (i = 0; i < ROOMS; i++)
        put(out, cap, &n, "%s[%d,%d,%d,%d,\"%s\"]", i ? "," : "", rooms[i].x, rooms[i].y,
            rooms[i].w, rooms[i].h, rooms[i].name);
    put(out, cap, &n, "],\"stations\":[");
    for (i = 0; i < STATIONS; i++)
        put(out, cap, &n, "%s[%d,%d,%d]", i ? "," : "", station_def[i][0] * TILE + TILE / 2,
            station_def[i][1] * TILE + TILE / 2, station_def[i][2]);
    put(out, cap, &n, "],\"tasks\":[");
    for (i = 0; i < TASKS; i++)
        put(out, cap, &n, "%s[%d,%d,\"%s\"]", i ? "," : "", task_def[i][0] * TILE + TILE / 2,
            task_def[i][1] * TILE + TILE / 2, task_name[i]);
    put(out, cap, &n, "],\"sonar\":[%d,%d]}", SONAR_X, SONAR_Y);
    return n;
}

int game_snapshot_json(const Game *g, int viewer, char *out, size_t cap)
{
    const Player *me = &g->pl[viewer];
    int n = 0, i, first = 1;
    put(out, cap, &n, "{\"t\":\"s\",\"k\":%u,\"ph\":%d,\"mode\":%d,\"time\":%d,\"host\":%d,\"win\":%d,\"out\":%d,\"caller\":%d,\"found\":%d,",
        (unsigned)g->tick, g->phase, g->mode, g->timer / TICK_HZ, game_host(g), g->winner,
        g->ejected, g->caller, g->found);
    put(out, cap, &n, "\"res\":[%d,%d,%d],\"vis\":%d,\"tk\":[%d,%d],\"fl\":[", g->res[0] / 100,
        g->res[1] / 100, g->res[2] / 100, vision_range(g), g->tasks_done, g->tasks_total);
    for (i = 0; i < ROOMS; i++) put(out, cap, &n, "%s%d", i ? "," : "", g->flood[i] / 10);
    put(out, cap, &n, "],\"st\":[");
    for (i = 0; i < STATIONS; i++)
        put(out, cap, &n, "%s[%d,%d]", i ? "," : "", g->st[i].broken,
            g->st[i].progress * 100 / REPAIR_WORK);
    put(out, cap, &n, "],\"pl\":[");
    for (i = 0; i < MAX_PLAYERS; i++) {
        const Player *p = &g->pl[i];
        int visible, reveal;
        if (!p->used) continue;
        visible = i == viewer || (sees(g, viewer, p->x, p->y) && (p->alive || !me->alive || g->phase != PH_PLAY));
        /* roles stay hidden until the match ends */
        reveal = g->phase == PH_END && p->saboteur;
        put(out, cap, &n, "%s[%d,\"%s\",%d,%d,%d,%d,%d,%d]", first ? "" : ",", i, p->name,
            visible ? p->x : -1, visible ? p->y : -1, p->alive, p->vote != -2, reveal, visible);
        first = 0;
    }
    put(out, cap, &n, "],\"bodies\":[");
    for (i = 0, first = 1; i < MAX_PLAYERS; i++) {
        const Player *p = &g->pl[i];
        if (!p->used || !p->body || !sees(g, viewer, p->bx, p->by)) continue;
        put(out, cap, &n, "%s[%d,%d,%d]", first ? "" : ",", i, p->bx, p->by);
        first = 0;
    }
    put(out, cap, &n, "],\"blips\":[");
    if (me->sonar > 0)
        for (i = 0, first = 1; i < MAX_PLAYERS; i++) {
            if (i == viewer || !g->pl[i].used || !g->pl[i].alive) continue;
            put(out, cap, &n, "%s[%d,%d]", first ? "" : ",", g->pl[i].x, g->pl[i].y);
            first = 0;
        }
    put(out, cap, &n, "],\"me\":{\"slot\":%d,\"sab\":%d,\"cd\":%d,\"calls\":%d,\"vote\":%d,\"sabp\":%d,"
        "\"kill\":%d,\"tasks\":%d,\"done\":%d,\"work\":%d,\"sonar\":%d,\"wade\":%d}}",
        viewer, me->saboteur, (me->cooldown + TICK_HZ - 1) / TICK_HZ, me->calls, me->vote,
        me->sab_progress * 100 / SAB_WORK, me->saboteur ? (me->kill_wait + TICK_HZ - 1) / TICK_HZ : 0,
        me->tasks, me->task_done, me->saboteur ? 0 : me->work * 100 / TASK_WORK,
        (g->sonar_wait + TICK_HZ - 1) / TICK_HZ, wading(g, me));
    return n;
}
