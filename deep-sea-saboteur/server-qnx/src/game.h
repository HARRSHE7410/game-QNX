#ifndef GAME_H
#define GAME_H
#include <stddef.h>
#include <stdint.h>

#define TICK_HZ 20
#define MAX_PLAYERS 8
#define MAP_W 40
#define MAP_H 22
#define TILE 40
#define STATIONS 9
#define NAME_LEN 13
#define ROOM_COUNT 7
#define TASKS 10

enum { PH_LOBBY, PH_PLAY, PH_MEETING, PH_END };
enum { MODE_TRAINING, MODE_COOP, MODE_SABOTEUR };
enum { ACT_NONE, ACT_REPAIR, ACT_SABOTAGE };
enum { CMD_START = 1, CMD_MEET, CMD_VOTE, CMD_ELIMINATE, CMD_SONAR };
enum { RES_HULL, RES_OXYGEN, RES_POWER };

typedef struct {
    int used, bot, alive, saboteur;
    char name[NAME_LEN];
    int x, y, dx, dy, act;
    int cooldown, calls, vote;
    int sab_station, sab_progress;
    int bot_target;
    int tasks, task_done, work, work_task, kill_wait;
    int body, bx, by, sonar;
} Player;

typedef struct { int broken, progress; } Station;

typedef struct {
    uint32_t tick, rng;
    int phase, mode, timer, spawn_timer, winner, ejected, caller, mission_left;
    int found, sonar_wait, tasks_total, tasks_done;
    int flood[ROOM_COUNT];
    int res[3];
    Player pl[MAX_PLAYERS];
    Station st[STATIONS];
} Game;

void game_init(Game *g, uint32_t seed);
int  game_join(Game *g, const char *name);
void game_leave(Game *g, int slot);
void game_input(Game *g, int slot, int dx, int dy, int act);
void game_command(Game *g, int slot, int cmd, int arg);
void game_step(Game *g);
uint32_t game_hash(const Game *g);
int  game_host(const Game *g);
int  game_hears(const Game *g, int speaker, int listener);
int  game_map_json(char *out, size_t cap);
int  game_snapshot_json(const Game *g, int viewer, char *out, size_t cap);
#endif
