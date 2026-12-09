#ifndef RT_H
#define RT_H
#include <stddef.h>

enum { RT_FIFO, RT_SPORADIC, RT_NORMAL };

long long rt_now(void);
void rt_thread(const char *name, int prio, int policy);
int  rt_tick_start(long long period_ns);
long long rt_tick_wait(void);
int  rt_telemetry_start(void (*handler)(int index), int prio);
void rt_telemetry_post(int index);
int  rt_status_start(size_t (*fill)(char *out, size_t cap), int prio);
void rt_log(const char *text);
void rt_trace(const char *text);
void rt_system(char *out, size_t cap);
#endif
