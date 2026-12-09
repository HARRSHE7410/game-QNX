#ifndef GAME_H
#define GAME_H
#include <stddef.h>
#include <stdint.h>

#define TICK_HZ      20
#define MAX_PLAYERS  4
#define MAX_ZOMBIES  80
#define MAP_W        64
#define MAP_H        40
#define TILE         40
#define NAME_LEN     16
#define SECTORS      9
#define DOORS        12
#define PICKUPS      24
#define CELLS_NEEDED 3

enum { PH_LOBBY, PH_PLAY, PH_END };
enum { CMD_START = 1, CMD_LOBBY, CMD_TORCH, CMD_WEAPON, CMD_RELOAD, CMD_SONAR };
enum { BTN_FIRE = 1, BTN_USE = 2, BTN_SNEAK = 4, BTN_ASSIST = 8 };
enum { Z_WALKER, Z_CRAWLER, Z_BRUTE, Z_LISTENER, Z_WARDEN, Z_TYPES };
enum { Z_IDLE, Z_HUNT, Z_SEARCH };
enum { GUN_PISTOL, GUN_SHOTGUN };
enum { PK_NONE, PK_MEDKIT, PK_SHELLS };
enum { ST_CELLS, ST_COMMAND, ST_PUMPS, ST_REACTOR, ST_WARDEN, ST_ESCAPE, STAGES };

/* every field is 32 bits wide so the state has no padding and can be hashed whole */
typedef struct {
    int32_t used, bot, hp, down, revive;
    int32_t x, y, heading, mx, my, buttons, held;
    int32_t torch, gun, clip[2], shells, reload, cooldown, kills;
    char name[NAME_LEN];
} Player;

typedef struct { int32_t used, type, state, hp, x, y, face, target, memory, bite, wander; } Zombie;
typedef struct { int32_t life, x1, y1, x2, y2, gun; } Shot;
typedef struct { int32_t sealed, hp; } Door;
typedef struct { int32_t type, wait, x, y; } Pickup;
typedef struct { int32_t x, y; } Point;

typedef struct {
    uint32_t tick, rng;
    int32_t phase, stage, progress, won, ticks_played;
    int32_t spawn_wait, breach_wait, sonar_time, sonar_wait, pump_wait, escape_hold;
    int32_t water[SECTORS], breach[SECTORS], seal_work[SECTORS];
    int32_t cell_taken[CELLS_NEEDED], cells;
    Point cell_at[CELLS_NEEDED];
    Point noise[MAX_PLAYERS];
    Door door[DOORS];
    Pickup pickup[PICKUPS];
    Player pl[MAX_PLAYERS];
    Zombie zo[MAX_ZOMBIES];
    Shot shot[MAX_PLAYERS];
} Game;

void game_init(Game *g, uint32_t seed);
int  game_join(Game *g, const char *name);
void game_leave(Game *g, int slot);
void game_input(Game *g, int slot, int mx, int my, int heading, int buttons);
void game_command(Game *g, int slot, int cmd, int arg);
void game_step(Game *g);
uint32_t game_hash(const Game *g);
int  game_host(const Game *g);
int  game_zombie_count(const Game *g);
int  game_map_json(char *out, size_t cap);
int  game_snapshot_json(const Game *g, int viewer, char *out, size_t cap);
#endif
