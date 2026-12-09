#ifndef __QNXNTO__
#error "The Tidebreak server builds and runs only on QNX."
#endif

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/iofunc.h>
#include <sys/dispatch.h>
#include <sys/neutrino.h>
#include <sys/slog2.h>
#include <sys/trace.h>
#include <sys/utsname.h>
#include <time.h>
#include <unistd.h>
#include "rt.h"

#define PULSE_TICK      (_PULSE_CODE_MINAVAIL + 0)
#define PULSE_TELEMETRY (_PULSE_CODE_MINAVAIL + 1)

static int tick_chid = -1, tick_coid = -1, tele_chid = -1, tele_coid = -1;
static long long tick_period, tick_due;
static timer_t tick_timer;
static void (*tele_handler)(int);
static size_t (*status_fill)(char *, size_t);
static slog2_buffer_t log_buffer;
static int log_ready;

long long rt_now(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000000000LL + t.tv_nsec;
}

void rt_thread(const char *name, int prio, int policy)
{
    struct sched_param sp;
    int err, mode = SCHED_FIFO;
    pthread_setname_np(pthread_self(), name);
    if (policy == RT_NORMAL || prio <= 0) return;
    memset(&sp, 0, sizeof sp);
    sp.sched_priority = prio;
    if (policy == RT_SPORADIC) {
        /* 10 ms of high priority time in each 50 ms tick, then drop to background */
        mode = SCHED_SPORADIC;
        sp.sched_ss_low_priority = 8;
        sp.sched_ss_max_repl = 4;
        sp.sched_ss_repl_period.tv_nsec = 50000000;
        sp.sched_ss_init_budget.tv_nsec = 10000000;
    }
    err = pthread_setschedparam(pthread_self(), mode, &sp);
    printf("thread %-14s %s priority %d: %s\n", name,
           mode == SCHED_SPORADIC ? "SCHED_SPORADIC" : "SCHED_FIFO", prio,
           err ? strerror(err) : "ok");
}

/* the tick arrives as a pulse from a POSIX timer on the monotonic clock */
int rt_tick_start(long long period_ns)
{
    struct sigevent ev;
    struct itimerspec its;
    long long first;

    if (tick_chid >= 0) {
        /* a fresh channel drops pulses left over from the previous relay session */
        timer_delete(tick_timer);
        ConnectDetach(tick_coid);
        ChannelDestroy(tick_chid);
    }
    tick_chid = ChannelCreate(_NTO_CHF_PRIVATE);
    if (tick_chid < 0) return -1;
    tick_coid = ConnectAttach(0, 0, tick_chid, _NTO_SIDE_CHANNEL, 0);
    if (tick_coid < 0) return -1;
    SIGEV_PULSE_INIT(&ev, tick_coid, SIGEV_PULSE_PRIO_INHERIT, PULSE_TICK, 0);
    if (timer_create(CLOCK_MONOTONIC, &ev, &tick_timer) < 0) return -1;
    tick_period = period_ns;
    first = rt_now() + period_ns;
    its.it_value.tv_sec = first / 1000000000LL;
    its.it_value.tv_nsec = first % 1000000000LL;
    its.it_interval.tv_sec = 0;
    its.it_interval.tv_nsec = period_ns;
    tick_due = first - period_ns;
    return timer_settime(tick_timer, TIMER_ABSTIME, &its, NULL);
}

long long rt_tick_wait(void)
{
    struct _pulse pulse;
    uint64_t limit = 1000000000ULL;

    for (;;) {
        /* kernel timeout: the loop still wakes if the timer ever stops */
        TimerTimeout(CLOCK_MONOTONIC, _NTO_TIMEOUT_RECEIVE, NULL, &limit, NULL);
        if (MsgReceivePulse(tick_chid, &pulse, sizeof pulse, NULL) < 0) return -1;
        if (pulse.code == PULSE_TICK) break;
    }
    tick_due += tick_period;
    {
        /* after a long stall, skip the missed periods so later ticks are not all counted late */
        long long lag = rt_now() - tick_due;
        if (lag > 2 * tick_period) tick_due += (lag / tick_period) * tick_period;
    }
    return tick_due;
}

static void *telemetry_thread(void *arg)
{
    struct _pulse pulse;
    int prio = (int)(intptr_t)arg;
    rt_thread("tide-telemetry", prio, RT_FIFO);
    for (;;) {
        if (MsgReceivePulse(tele_chid, &pulse, sizeof pulse, NULL) < 0) continue;
        if (pulse.code == PULSE_TELEMETRY) tele_handler(pulse.value.sival_int);
    }
    return NULL;
}

/* file and console output happen in a low priority thread, never in the tick */
int rt_telemetry_start(void (*handler)(int), int prio)
{
    pthread_t t;
    tele_handler = handler;
    tele_chid = ChannelCreate(_NTO_CHF_PRIVATE);
    if (tele_chid < 0) return -1;
    tele_coid = ConnectAttach(0, 0, tele_chid, _NTO_SIDE_CHANNEL, 0);
    if (tele_coid < 0) return -1;
    return pthread_create(&t, NULL, telemetry_thread, (void *)(intptr_t)prio) ? -1 : 0;
}

void rt_telemetry_post(int index)
{
    MsgSendPulse(tele_coid, 10, PULSE_TELEMETRY, index);
}

static resmgr_connect_funcs_t connect_funcs;
static resmgr_io_funcs_t io_funcs;
static iofunc_attr_t file_attr;
static dispatch_t *dpp;

static int io_read(resmgr_context_t *ctp, io_read_t *msg, RESMGR_OCB_T *ocb)
{
    static char text[2048];
    size_t len, off, n = 0;
    int err = iofunc_read_verify(ctp, msg, ocb, NULL);
    if (err != EOK) return err;
    if ((msg->i.xtype & _IO_XTYPE_MASK) != _IO_XTYPE_NONE) return ENOSYS;
    len = status_fill(text, sizeof text);
    off = (size_t)ocb->offset;
    if (off < len) n = len - off;
    if (n > _IO_READ_GET_NBYTES(msg)) n = _IO_READ_GET_NBYTES(msg);
    _IO_SET_READ_NBYTES(ctp, n);
    MsgReply(ctp->rcvid, n, text + (n ? off : 0), n);
    ocb->offset += n;
    return _RESMGR_NOREPLY;
}

static void *status_thread(void *arg)
{
    dispatch_context_t *ctp = dispatch_context_alloc(dpp);
    rt_thread("tide-devfs", (int)(intptr_t)arg, RT_FIFO);
    while (ctp) {
        ctp = dispatch_block(ctp);
        if (ctp) dispatch_handler(ctp);
    }
    return NULL;
}

/* publishes /dev/tidebreak so any QNX shell can read the live game state */
int rt_status_start(size_t (*fill)(char *, size_t), int prio)
{
    resmgr_attr_t attr;
    pthread_t t;
    status_fill = fill;
    dpp = dispatch_create();
    if (!dpp) return -1;
    memset(&attr, 0, sizeof attr);
    attr.nparts_max = 1;
    attr.msg_max_size = 2048;
    iofunc_func_init(_RESMGR_CONNECT_NFUNCS, &connect_funcs, _RESMGR_IO_NFUNCS, &io_funcs);
    io_funcs.read = io_read;
    iofunc_attr_init(&file_attr, S_IFCHR | 0444, NULL, NULL);
    if (resmgr_attach(dpp, &attr, "/dev/tidebreak", _FTYPE_ANY, 0, &connect_funcs, &io_funcs,
                      &file_attr) < 0) {
        printf("/dev/tidebreak not created (%s); run the server as root to enable it\n", strerror(errno));
        return -1;
    }
    return pthread_create(&t, NULL, status_thread, (void *)(intptr_t)prio) ? -1 : 0;
}

void rt_log(const char *text)
{
    if (!log_ready) {
        slog2_buffer_set_config_t cfg;
        memset(&cfg, 0, sizeof cfg);
        cfg.buffer_set_name = "tidebreak";
        cfg.num_buffers = 1;
        cfg.verbosity_level = SLOG2_INFO;
        cfg.buffer_config[0].buffer_name = "game";
        cfg.buffer_config[0].num_pages = 4;
        if (slog2_register(&cfg, &log_buffer, 0) != 0) return;
        log_ready = 1;
    }
    slog2c(log_buffer, 0, SLOG2_INFO, text);
}

/* user events show up on the System Profiler timeline in Momentics */
void rt_trace(const char *text)
{
    TraceEvent(_NTO_TRACE_INSERTUSRSTREVENT, _NTO_TRACE_USERFIRST, text);
}

void rt_system(char *out, size_t cap)
{
    struct utsname u;
    char *p;
    if (uname(&u) < 0) snprintf(out, cap, "QNX");
    else snprintf(out, cap, "%s %s %s %ld CPU", u.sysname, u.release, u.machine,
                  sysconf(_SC_NPROCESSORS_ONLN));
    for (p = out; *p; p++)
        if (*p == '"' || *p == '\\') *p = ' ';
}
