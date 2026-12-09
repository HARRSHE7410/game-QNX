#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include "game.h"

#define CELLS          (MAP_W * MAP_H)
#define RADIUS         13
#define PLAYER_HP      100
#define RUN_SPEED      9
#define SNEAK_SPEED    4
#define REVIVE_WORK    60
#define DOOR_HP        240
#define WATER_MAX      1000
#define WATER_SLOW     450
#define WATER_DROWN    850
#define SEAL_WORK      60
#define BREACH_GAP     (35 * TICK_HZ)
#define FIRST_BREACH   (20 * TICK_HZ)
#define COMMAND_WORK   (6 * TICK_HZ)
#define PUMP_WORK      (8 * TICK_HZ)
#define REACTOR_WORK   (25 * TICK_HZ)
#define ESCAPE_WORK    (3 * TICK_HZ)
#define SONAR_TICKS    (5 * TICK_HZ)
#define SONAR_GAP      (30 * TICK_HZ)
#define PUMP_GAP       (60 * TICK_HZ)
#define VIEW_RANGE     760
#define START_SECTOR   3
#define PUMP_SECTOR    5
#define POD_SECTOR     8

typedef struct { int x, y, w, h; const char *name; } Rect;
typedef struct { int x, y, vertical, a, b; } DoorDef;
typedef struct { int hp, speed, damage, sight, hearing; } Kind;

static const Rect sector[SECTORS] = {
    { 2, 2, 18, 10, "RESEARCH LAB"}, {23, 2, 18, 10, "COMMAND DECK"}, {44, 2, 18, 10, "REACTOR"},
    { 2, 15, 18, 10, "DOCKING BAY"}, {23, 15, 18, 10, "GLASS ATRIUM"}, {44, 15, 18, 10, "PUMP STATION"},
    { 2, 28, 18, 10, "LIVING QUARTERS"}, {23, 28, 18, 10, "MAINTENANCE"}, {44, 28, 18, 10, "ESCAPE PODS"},
};

/* two tiles wide; vertical doors stand in left to right corridors */
static const DoorDef doors[DOORS] = {
    {21, 6, 1, 0, 1}, {42, 6, 1, 1, 2}, {21, 19, 1, 3, 4}, {42, 19, 1, 4, 5},
    {21, 32, 1, 6, 7}, {42, 32, 1, 7, 8},
    {10, 13, 0, 0, 3}, {31, 13, 0, 1, 4}, {52, 13, 0, 2, 5},
    {10, 26, 0, 3, 6}, {31, 26, 0, 4, 7}, {52, 26, 0, 5, 8},
};

/* obstacles, as offsets inside a room; a clear ring is left along every wall */
static const int obstacle[SECTORS][8][4] = {
    { {3,2,4,1}, {3,5,4,1}, {11,2,1,4}, {14,2,1,4}, {10,7,6,1} },
    { {4,3,3,1}, {11,3,3,1}, {4,6,1,2}, {13,6,1,2}, {8,5,2,2} },
    { {4,2,2,2}, {12,2,2,2}, {4,6,2,2}, {12,6,2,2}, {8,4,2,2} },
    { {3,2,2,1}, {13,2,2,1}, {3,7,2,1}, {13,7,2,1} },
    { {3,3,1,1}, {6,6,1,1}, {11,3,1,1}, {14,6,1,1}, {8,2,2,1}, {8,7,2,1} },
    { {2,3,5,1}, {11,3,5,1}, {2,6,5,1}, {11,6,5,1} },
    { {5,2,1,3}, {9,2,1,3}, {13,2,1,3}, {5,6,1,2}, {9,6,1,2}, {13,6,1,2} },
    { {2,2,6,1}, {10,2,1,3}, {13,4,3,1}, {3,5,1,3}, {6,7,7,1} },
    { {3,2,2,2}, {8,2,2,2}, {13,2,2,2} },
};

static const Kind kind[Z_TYPES] = {
    {  70, 3,  8, 250, 100 },
    {  35, 6,  5, 210, 100 },
    { 240, 2, 18, 220,  70 },
    {  90, 4, 12,   0, 200 },
    { 900, 4, 22, 2000, 100 },
};

static const Point command_console = {32 * TILE, 5 * TILE};
static const Point pump_console = {53 * TILE, 20 * TILE};
static const Point reactor_console = {53 * TILE, 9 * TILE};
#define AT(tx, ty) { (tx) * TILE + TILE / 2, (ty) * TILE + TILE / 2 }
static const Point cell_spot[CELLS_NEEDED][2] = {
    { AT(3, 3), AT(18, 11) },
    { AT(3, 36), AT(18, 29) },
    { AT(39, 36), AT(27, 34) },
};

static uint8_t wall[CELLS];
static int8_t door_at[CELLS], sector_of[CELLS];

static uint32_t next_random(Game *g)
{
    uint32_t x = g->rng;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    return g->rng = x;
}

static int pick(Game *g, int n)
{
    return (int)(next_random(g) % (uint32_t)n);
}

static void carve(int x, int y, int w, int h)
{
    int i, j;
    for (j = y; j < y + h; j++)
        for (i = x; i < x + w; i++) wall[j * MAP_W + i] = 0;
}

static void build_map(void)
{
    int i, k, s, x, y;
    memset(wall, 1, sizeof wall);
    memset(door_at, -1, sizeof door_at);
    memset(sector_of, -1, sizeof sector_of);
    for (s = 0; s < SECTORS; s++) {
        const Rect *r = &sector[s];
        carve(r->x, r->y, r->w, r->h);
        for (y = r->y; y < r->y + r->h; y++)
            for (x = r->x; x < r->x + r->w; x++) sector_of[y * MAP_W + x] = (int8_t)s;
        for (k = 0; k < 8; k++) {
            const int *o = obstacle[s][k];
            for (y = 0; y < o[3]; y++)
                for (x = 0; x < o[2]; x++) wall[(r->y + o[1] + y) * MAP_W + r->x + o[0] + x] = 1;
        }
    }
    for (i = 0; i < DOORS; i++) {
        const DoorDef *d = &doors[i];
        if (d->vertical) carve(d->x - 1, d->y, 3, 2);
        else carve(d->x, d->y - 1, 2, 3);
        for (k = 0; k < 2; k++)
            door_at[(d->y + (d->vertical ? k : 0)) * MAP_W + d->x + (d->vertical ? 0 : k)] = (int8_t)i;
    }
}

static int rock(int tx, int ty)
{
    return tx < 0 || ty < 0 || tx >= MAP_W || ty >= MAP_H || wall[ty * MAP_W + tx];
}

static int blocked(const Game *g, int tx, int ty)
{
    int d;
    if (rock(tx, ty)) return 1;
    d = door_at[ty * MAP_W + tx];
    return d >= 0 && g->door[d].sealed;
}

static int can_stand(const Game *g, int x, int y)
{
    return !blocked(g, (x - RADIUS) / TILE, (y - RADIUS) / TILE) &&
           !blocked(g, (x + RADIUS) / TILE, (y - RADIUS) / TILE) &&
           !blocked(g, (x - RADIUS) / TILE, (y + RADIUS) / TILE) &&
           !blocked(g, (x + RADIUS) / TILE, (y + RADIUS) / TILE);
}

static int move(const Game *g, int32_t *x, int32_t *y, int dx, int dy)
{
    int moved = 0;
    if (dx && can_stand(g, *x + dx, *y)) {
        *x += dx;
        moved = 1;
    }
    if (dy && can_stand(g, *x, *y + dy)) {
        *y += dy;
        moved = 1;
    }
    return moved;
}

static int isqrt(int v)
{
    int r = 0, bit = 1 << 30;
    while (bit > v) bit >>= 2;
    while (bit) {
        if (v >= r + bit) {
            v -= r + bit;
            r = (r >> 1) + bit;
        } else r >>= 1;
        bit >>= 2;
    }
    return r;
}

static int distance(int ax, int ay, int bx, int by)
{
    return isqrt((ax - bx) * (ax - bx) + (ay - by) * (ay - by));
}

/* integer sine scaled by 1000, so every machine computes the same result */
static int isin(int deg)
{
    int sign = 1, p;
    deg %= 360;
    if (deg < 0) deg += 360;
    if (deg >= 180) {
        deg -= 180;
        sign = -1;
    }
    p = deg * (180 - deg);
    return sign * (4000 * p / (40500 - p));
}

static int icos(int deg)
{
    return isin(deg + 90);
}

static int heading_of(int dx, int dy)
{
    int a, best = 0, score = -0x7fffffff;
    for (a = 0; a < 360; a += 3) {
        int s = dx * icos(a) + dy * isin(a);
        if (s > score) {
            score = s;
            best = a;
        }
    }
    return best;
}

static int clear_line(const Game *g, int ax, int ay, int bx, int by)
{
    int steps = distance(ax, ay, bx, by) / 12 + 1, i;
    for (i = 1; i < steps; i++)
        if (blocked(g, (ax + (bx - ax) * i / steps) / TILE, (ay + (by - ay) * i / steps) / TILE)) return 0;
    return 1;
}

static int sector_at(int x, int y)
{
    return sector_of[(y / TILE) * MAP_W + x / TILE];
}

static int water_at(const Game *g, int x, int y)
{
    int s = sector_at(x, y);
    return s < 0 ? 0 : g->water[s];
}

/* breadth first distances to a goal tile; sealed doors stay passable so zombies come and break them */
static void build_flow(int16_t *flow, int goal_x, int goal_y)
{
    static int queue[CELLS];
    static const int step[4][2] = { {1, 0}, {-1, 0}, {0, 1}, {0, -1} };
    int head = 0, tail = 0, i;
    for (i = 0; i < CELLS; i++) flow[i] = -1;
    if (rock(goal_x, goal_y)) return;
    flow[goal_y * MAP_W + goal_x] = 0;
    queue[tail++] = goal_y * MAP_W + goal_x;
    while (head < tail) {
        int at = queue[head++], cx = at % MAP_W, cy = at / MAP_W;
        for (i = 0; i < 4; i++) {
            int nx = cx + step[i][0], ny = cy + step[i][1], n = ny * MAP_W + nx;
            if (rock(nx, ny) || flow[n] >= 0) continue;
            flow[n] = (int16_t)(flow[at] + 1);
            queue[tail++] = n;
        }
    }
}

static int clamp(int v, int low, int high)
{
    return v < low ? low : v > high ? high : v;
}

/* walks one step along a flow field; returns the sealed door in the way, or -1 */
static int follow(const Game *g, const int16_t *flow, int32_t *x, int32_t *y, int gx, int gy, int speed)
{
    static const int step[4][2] = { {1, 0}, {-1, 0}, {0, 1}, {0, -1} };
    int tx = *x / TILE, ty = *y / TILE, best = flow[ty * MAP_W + tx], bx = tx, by = ty, i, d;
    if (best < 0) return -1;
    if (best <= 1) {
        move(g, x, y, clamp(gx - *x, -speed, speed), clamp(gy - *y, -speed, speed));
        return -1;
    }
    for (i = 0; i < 4; i++) {
        int nx = tx + step[i][0], ny = ty + step[i][1], v;
        if (rock(nx, ny)) continue;
        v = flow[ny * MAP_W + nx];
        if (v >= 0 && v < best) {
            best = v;
            bx = nx;
            by = ny;
        }
    }
    d = door_at[by * MAP_W + bx];
    if (d >= 0 && g->door[d].sealed) return d;
    move(g, x, y, clamp(bx * TILE + TILE / 2 - *x, -speed, speed),
         clamp(by * TILE + TILE / 2 - *y, -speed, speed));
    return -1;
}

static void spawn_player(Game *g, int slot)
{
    Player *p = &g->pl[slot];
    char name[NAME_LEN];
    int used = p->used, bot = p->bot;
    memcpy(name, p->name, sizeof name);
    memset(p, 0, sizeof *p);
    memcpy(p->name, name, sizeof name);
    p->used = used;
    p->bot = bot;
    p->x = (sector[START_SECTOR].x + 7 + slot % 2 * 3) * TILE;
    p->y = (sector[START_SECTOR].y + 4 + slot / 2 * 2) * TILE;
    p->hp = PLAYER_HP;
    p->torch = 1;
    p->clip[GUN_PISTOL] = 12;
    p->clip[GUN_SHOTGUN] = 6;
    p->shells = 12;
}

static int free_zombie(const Game *g)
{
    int i;
    for (i = 0; i < MAX_ZOMBIES; i++)
        if (!g->zo[i].used) return i;
    return -1;
}

int game_zombie_count(const Game *g)
{
    int i, n = 0;
    for (i = 0; i < MAX_ZOMBIES; i++) n += g->zo[i].used;
    return n;
}

static int squad_size(const Game *g)
{
    int i, n = 0;
    for (i = 0; i < MAX_PLAYERS; i++) n += g->pl[i].used;
    return n;
}

static Zombie *add_zombie(Game *g, int type, int x, int y)
{
    int i = free_zombie(g);
    Zombie *z;
    if (i < 0) return NULL;
    z = &g->zo[i];
    memset(z, 0, sizeof *z);
    z->used = 1;
    z->type = type;
    z->x = x;
    z->y = y;
    z->hp = kind[type].hp;
    if (type == Z_WARDEN) z->hp += 300 * squad_size(g);
    z->face = pick(g, 360);
    return z;
}

static int random_type(Game *g)
{
    int roll = pick(g, 100);
    int brutes = 6 + g->stage * 2, listeners = 12, crawlers = 20 + g->stage * 2;
    if (roll < brutes) return Z_BRUTE;
    if (roll < brutes + listeners) return Z_LISTENER;
    if (roll < brutes + listeners + crawlers) return Z_CRAWLER;
    return Z_WALKER;
}

static int near_player(const Game *g, int x, int y, int range)
{
    int i;
    for (i = 0; i < MAX_PLAYERS; i++)
        if (g->pl[i].used && distance(x, y, g->pl[i].x, g->pl[i].y) < range) return 1;
    return 0;
}

/* a random open tile of a room, never close to a player */
static int spawn_in_sector(Game *g, int s, int type)
{
    int tries;
    for (tries = 0; tries < 40; tries++) {
        int tx = sector[s].x + pick(g, sector[s].w), ty = sector[s].y + pick(g, sector[s].h);
        int x = tx * TILE + TILE / 2, y = ty * TILE + TILE / 2;
        if (rock(tx, ty) || near_player(g, x, y, 460)) continue;
        return add_zombie(g, type, x, y) != NULL;
    }
    return 0;
}

static void place_pickups(Game *g)
{
    int i = 0, tries = 0;
    while (i < PICKUPS && tries++ < 2000) {
        int s = i % SECTORS;
        int tx = sector[s].x + pick(g, sector[s].w), ty = sector[s].y + pick(g, sector[s].h);
        if (rock(tx, ty)) continue;
        g->pickup[i].x = tx * TILE + TILE / 2;
        g->pickup[i].y = ty * TILE + TILE / 2;
        g->pickup[i].type = i % 2 ? PK_MEDKIT : PK_SHELLS;
        g->pickup[i].wait = 0;
        i++;
    }
}

static void to_lobby(Game *g)
{
    int i;
    g->phase = PH_LOBBY;
    g->stage = g->progress = g->won = g->ticks_played = 0;
    g->spawn_wait = g->sonar_time = g->sonar_wait = g->pump_wait = g->escape_hold = 0;
    g->breach_wait = FIRST_BREACH;
    g->cells = 0;
    memset(g->water, 0, sizeof g->water);
    memset(g->breach, 0, sizeof g->breach);
    memset(g->seal_work, 0, sizeof g->seal_work);
    memset(g->cell_taken, 0, sizeof g->cell_taken);
    memset(g->noise, 0, sizeof g->noise);
    memset(g->door, 0, sizeof g->door);
    memset(g->zo, 0, sizeof g->zo);
    memset(g->shot, 0, sizeof g->shot);
    for (i = 0; i < MAX_PLAYERS; i++) {
        if (g->pl[i].bot) memset(&g->pl[i], 0, sizeof g->pl[i]);
        if (g->pl[i].used) spawn_player(g, i);
    }
    for (i = 0; i < CELLS_NEEDED; i++) g->cell_at[i] = cell_spot[i][pick(g, 2)];
    place_pickups(g);
}

void game_init(Game *g, uint32_t seed)
{
    build_map();
    memset(g, 0, sizeof *g);
    g->rng = seed ? seed : 1;
    to_lobby(g);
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
        spawn_player(g, i);
        return i;
    }
    return -1;
}

int game_join(Game *g, const char *name)
{
    int slot = add_player(g, name, 0), i;
    if (slot < 0)
        for (i = MAX_PLAYERS - 1; i >= 0; i--)
            if (g->pl[i].bot) {
                memset(&g->pl[i], 0, sizeof g->pl[i]);
                slot = add_player(g, name, 0);
                break;
            }
    return slot;
}

int game_host(const Game *g)
{
    int i;
    for (i = 0; i < MAX_PLAYERS; i++)
        if (g->pl[i].used && !g->pl[i].bot) return i;
    return -1;
}

void game_leave(Game *g, int slot)
{
    if (slot < 0 || slot >= MAX_PLAYERS || !g->pl[slot].used) return;
    memset(&g->pl[slot], 0, sizeof g->pl[slot]);
    if (game_host(g) < 0) to_lobby(g);
}

void game_input(Game *g, int slot, int mx, int my, int heading, int buttons)
{
    Player *p;
    int len;
    if (slot < 0 || slot >= MAX_PLAYERS || !g->pl[slot].used || g->pl[slot].bot) return;
    p = &g->pl[slot];
    mx = clamp(mx, -100, 100);
    my = clamp(my, -100, 100);
    len = isqrt(mx * mx + my * my);
    if (len > 100) {
        mx = mx * 100 / len;
        my = my * 100 / len;
    }
    p->mx = mx;
    p->my = my;
    p->heading = clamp(heading, 0, 359);
    p->buttons = buttons & 15;
}

static void start_match(Game *g, int bots)
{
    static const char *names[] = { "Bot_Coral", "Bot_Kelp", "Bot_Reef" };
    int i, s;
    bots = clamp(bots, 0, 3);
    for (i = 0; i < bots; i++) add_player(g, names[i], 1);
    for (i = 0; i < MAX_PLAYERS; i++)
        if (g->pl[i].used) spawn_player(g, i);
    g->phase = PH_PLAY;
    for (s = 0; s < SECTORS; s++) {
        int n = s == START_SECTOR ? 0 : 2 + squad_size(g) / 2;
        for (i = 0; i < n; i++) spawn_in_sector(g, s, random_type(g));
    }
}

void game_command(Game *g, int slot, int cmd, int arg)
{
    Player *p;
    if (slot < 0 || slot >= MAX_PLAYERS || !g->pl[slot].used) return;
    p = &g->pl[slot];
    if (cmd == CMD_START && g->phase == PH_LOBBY && slot == game_host(g)) {
        start_match(g, arg);
    } else if (cmd == CMD_LOBBY && g->phase == PH_END && slot == game_host(g)) {
        to_lobby(g);
    } else if (g->phase == PH_PLAY && !p->down) {
        if (cmd == CMD_TORCH) p->torch = !p->torch;
        else if (cmd == CMD_WEAPON) {
            p->gun = !p->gun;
            p->reload = 0;
        } else if (cmd == CMD_RELOAD && !p->reload) {
            if (p->gun == GUN_PISTOL && p->clip[0] < 12) p->reload = 28;
            if (p->gun == GUN_SHOTGUN && p->clip[1] < 6 && p->shells > 0) p->reload = 36;
        } else if (cmd == CMD_SONAR && !g->sonar_wait) {
            g->sonar_time = SONAR_TICKS;
            g->sonar_wait = SONAR_GAP;
        }
    }
}

/* sound passes through walls; listeners hear twice as far as other zombies */
static void make_noise(Game *g, int source, int x, int y, int loudness)
{
    int i;
    g->noise[source].x = x;
    g->noise[source].y = y;
    for (i = 0; i < MAX_ZOMBIES; i++) {
        Zombie *z = &g->zo[i];
        if (!z->used || z->state == Z_HUNT) continue;
        if (distance(z->x, z->y, x, y) <= loudness * kind[z->type].hearing / 100) {
            z->state = Z_SEARCH;
            z->target = source;
            z->memory = 12 * TICK_HZ;
        }
    }
}

static void hurt_zombie(Game *g, int index, int damage, int shooter)
{
    Zombie *z = &g->zo[index];
    if (z->type == Z_BRUTE && g->pl[shooter].gun == GUN_PISTOL) damage /= 2;
    z->hp -= damage;
    z->state = Z_HUNT;
    z->target = shooter;
    z->memory = 4 * TICK_HZ;
    if (z->hp > 0) return;
    g->pl[shooter].kills++;
    memset(z, 0, sizeof *z);
}

static int ray_length(const Game *g, int x, int y, int heading, int range)
{
    int d = 0;
    while (d < range && !blocked(g, (x + icos(heading) * (d + 10) / 1000) / TILE,
                                 (y + isin(heading) * (d + 10) / 1000) / TILE)) d += 10;
    return d;
}

/* the server alone decides what a shot hits */
static void fire(Game *g, int slot)
{
    Player *p = &g->pl[slot];
    Shot *s = &g->shot[slot];
    int shotgun = p->gun == GUN_SHOTGUN, range = shotgun ? 220 : 420;
    int ax = icos(p->heading), ay = isin(p->heading), i, hit = -1, hit_along = range + 1;
    if (p->cooldown || p->reload) return;
    if (!p->clip[p->gun]) {
        game_command(g, slot, CMD_RELOAD, 0);
        return;
    }
    p->clip[p->gun]--;
    p->cooldown = shotgun ? 16 : p->bot ? 11 : 5;
    for (i = 0; i < MAX_ZOMBIES; i++) {
        Zombie *z = &g->zo[i];
        int rx, ry, along, side, width;
        if (!z->used) continue;
        rx = z->x - p->x;
        ry = z->y - p->y;
        along = (rx * ax + ry * ay) / 1000;
        side = (rx * ay - ry * ax) / 1000;
        if (side < 0) side = -side;
        if (along <= 0 || along > range) continue;
        width = RADIUS + 4;
        if (shotgun) width += along * 36 / 100;
        else if (p->buttons & BTN_ASSIST) width += along * 40 / 100;
        if (side > width || !clear_line(g, p->x, p->y, z->x, z->y)) continue;
        if (shotgun) hurt_zombie(g, i, 90, slot);
        else if (along < hit_along) {
            hit = i;
            hit_along = along;
        }
    }
    s->life = 2;
    s->gun = p->gun;
    s->x1 = p->x;
    s->y1 = p->y;
    if (hit >= 0) {
        s->x2 = g->zo[hit].x;
        s->y2 = g->zo[hit].y;
        hurt_zombie(g, hit, 34, slot);
    } else {
        int len = ray_length(g, p->x, p->y, p->heading, range);
        s->x2 = p->x + ax * len / 1000;
        s->y2 = p->y + ay * len / 1000;
    }
    make_noise(g, slot, p->x, p->y, shotgun ? 760 : 420);
    if (!p->clip[p->gun]) game_command(g, slot, CMD_RELOAD, 0);
}

static int near_point(const Player *p, int x, int y, int range)
{
    return distance(p->x, p->y, x, y) < range;
}

static Point breach_valve(int s)
{
    Point v;
    v.x = (sector[s].x + 1) * TILE + TILE / 2;
    v.y = (sector[s].y + 1) * TILE + TILE / 2;
    return v;
}

static int door_occupied(const Game *g, int d)
{
    const DoorDef *def = &doors[d];
    int x = def->x * TILE + (def->vertical ? TILE / 2 : TILE);
    int y = def->y * TILE + (def->vertical ? TILE : TILE / 2);
    int i;
    for (i = 0; i < MAX_PLAYERS; i++)
        if (g->pl[i].used && distance(g->pl[i].x, g->pl[i].y, x, y) < 52) return 1;
    for (i = 0; i < MAX_ZOMBIES; i++)
        if (g->zo[i].used && distance(g->zo[i].x, g->zo[i].y, x, y) < 52) return 1;
    return 0;
}

static void next_stage(Game *g)
{
    g->stage++;
    g->progress = 0;
    if (g->stage == ST_WARDEN) {
        add_zombie(g, Z_WARDEN, 32 * TILE, 18 * TILE + TILE / 2);
    }
}

static void objective_work(Game *g, int slot, Point at, int needed)
{
    if (!near_point(&g->pl[slot], at.x, at.y, 70)) return;
    if (++g->progress >= needed) next_stage(g);
}

static void use(Game *g, int slot)
{
    Player *p = &g->pl[slot];
    int pressed = !(p->held & BTN_USE), s, d;
    if (g->stage == ST_COMMAND) objective_work(g, slot, command_console, COMMAND_WORK);
    else if (g->stage == ST_PUMPS) objective_work(g, slot, pump_console, PUMP_WORK);
    else if (g->stage == ST_REACTOR && near_point(p, reactor_console.x, reactor_console.y, 70)) {
        if (g->tick % TICK_HZ == 0) make_noise(g, slot, p->x, p->y, 1100);
        objective_work(g, slot, reactor_console, REACTOR_WORK);
    }
    /* once started, the pump console can drain the station again */
    if (g->stage > ST_PUMPS && !g->pump_wait && pressed &&
        near_point(p, pump_console.x, pump_console.y, 70)) {
        for (s = 0; s < SECTORS; s++) g->water[s] = clamp(g->water[s] - 500, 0, WATER_MAX);
        g->pump_wait = PUMP_GAP;
    }
    s = sector_at(p->x, p->y);
    if (s >= 0 && g->breach[s]) {
        Point v = breach_valve(s);
        if (near_point(p, v.x, v.y, 70) && ++g->seal_work[s] >= SEAL_WORK) {
            g->breach[s] = 0;
            g->seal_work[s] = 0;
        }
    }
    if (!pressed) return;
    for (d = 0; d < DOORS; d++) {
        const DoorDef *def = &doors[d];
        int x = def->x * TILE + (def->vertical ? TILE / 2 : TILE);
        int y = def->y * TILE + (def->vertical ? TILE : TILE / 2);
        if (!near_point(p, x, y, 92)) continue;
        if (g->door[d].sealed) g->door[d].sealed = 0;
        else if (!door_occupied(g, d)) {
            g->door[d].sealed = 1;
            g->door[d].hp = DOOR_HP;
        } else continue;
        make_noise(g, slot, x, y, 260);
        break;
    }
}

static void walk_player(Game *g, int slot)
{
    Player *p = &g->pl[slot];
    int speed = p->buttons & BTN_SNEAK ? SNEAK_SPEED : RUN_SPEED;
    int depth = water_at(g, p->x, p->y);
    if (!p->mx && !p->my) return;
    if (depth > WATER_SLOW) speed = speed * 6 / 10;
    if (!move(g, &p->x, &p->y, speed * p->mx / 100, speed * p->my / 100)) return;
    if (!(p->buttons & BTN_SNEAK) && (g->tick + (uint32_t)slot) % 10 == 0)
        make_noise(g, slot, p->x, p->y, depth > 150 ? 190 : 110);
}

static int visible_zombie(const Game *g, int x, int y, int range)
{
    int i, best = -1, best_d = range + 1;
    for (i = 0; i < MAX_ZOMBIES; i++) {
        int d;
        if (!g->zo[i].used) continue;
        d = distance(x, y, g->zo[i].x, g->zo[i].y);
        if (d < best_d && clear_line(g, x, y, g->zo[i].x, g->zo[i].y)) {
            best = i;
            best_d = d;
        }
    }
    return best;
}

static void bot_think(Game *g, int slot)
{
    static int16_t flow[CELLS];
    Player *p = &g->pl[slot];
    int i, goal = -1, leader = game_host(g), threat, keep = 0;
    p->buttons = BTN_ASSIST;
    p->mx = p->my = 0;
    threat = visible_zombie(g, p->x, p->y, 280);
    if (threat >= 0) {
        p->heading = heading_of(g->zo[threat].x - p->x, g->zo[threat].y - p->y);
        p->buttons |= BTN_FIRE;
    }
    for (i = 0; i < MAX_PLAYERS; i++)
        if (i != slot && g->pl[i].used && g->pl[i].down) {
            goal = i;
            keep = 30;
            break;
        }
    if (goal < 0 && leader >= 0) {
        goal = leader;
        keep = 70 + slot * 18;
    }
    if (goal < 0 || distance(p->x, p->y, g->pl[goal].x, g->pl[goal].y) <= keep) return;
    {
        int ox = p->x, oy = p->y;
        build_flow(flow, g->pl[goal].x / TILE, g->pl[goal].y / TILE);
        i = follow(g, flow, &p->x, &p->y, g->pl[goal].x, g->pl[goal].y, RUN_SPEED - 2);
        if (i >= 0) g->door[i].sealed = 0;
        if (threat < 0 && (p->x != ox || p->y != oy)) p->heading = heading_of(p->x - ox, p->y - oy);
    }
}

static void update_players(Game *g)
{
    int i, j;
    for (i = 0; i < MAX_PLAYERS; i++) {
        Player *p = &g->pl[i];
        if (!p->used) continue;
        if (p->cooldown) p->cooldown--;
        if (p->reload && --p->reload == 0) {
            if (p->gun == GUN_PISTOL) p->clip[0] = 12;
            else {
                int take = clamp(6 - p->clip[1], 0, p->shells);
                p->clip[1] += take;
                p->shells -= take;
            }
        }
        if (p->down) continue;
        if (p->bot) bot_think(g, i);
        else {
            walk_player(g, i);
            if (p->buttons & BTN_USE) use(g, i);
        }
        if (p->buttons & BTN_FIRE) fire(g, i);
        p->held = p->buttons;
        for (j = 0; j < PICKUPS; j++) {
            Pickup *k = &g->pickup[j];
            if (k->wait || !near_point(p, k->x, k->y, 30)) continue;
            if (k->type == PK_MEDKIT) {
                if (p->hp >= PLAYER_HP) continue;
                p->hp = clamp(p->hp + 50, 0, PLAYER_HP);
            } else {
                if (p->shells >= 30) continue;
                p->shells = clamp(p->shells + 8, 0, 30);
            }
            k->wait = 45 * TICK_HZ;
        }
        if (g->stage == ST_CELLS)
            for (j = 0; j < CELLS_NEEDED; j++)
                if (!g->cell_taken[j] && near_point(p, g->cell_at[j].x, g->cell_at[j].y, 34)) {
                    g->cell_taken[j] = 1;
                    g->cells++;
                }
        if (water_at(g, p->x, p->y) > WATER_DROWN && g->tick % 14 == 0) {
            if (--p->hp <= 0) {
                p->hp = 0;
                p->down = 1;
            }
        }
    }
    if (g->stage == ST_CELLS && g->cells >= CELLS_NEEDED) next_stage(g);
    for (i = 0; i < MAX_PLAYERS; i++) {
        Player *p = &g->pl[i];
        int helped = 0;
        if (!p->used || !p->down) continue;
        for (j = 0; j < MAX_PLAYERS; j++)
            if (j != i && g->pl[j].used && !g->pl[j].down &&
                near_point(&g->pl[j], p->x, p->y, 46)) helped = 1;
        if (!helped) p->revive = 0;
        else if (++p->revive >= REVIVE_WORK) {
            p->down = p->revive = 0;
            p->hp = PLAYER_HP / 2;
        }
    }
}

static void sense(Game *g, Zombie *z, int index)
{
    int j;
    /* sight checks are spread over four ticks to keep the work per tick even */
    if ((g->tick + (uint32_t)index) % 4) return;
    for (j = 0; j < MAX_PLAYERS; j++) {
        const Player *p = &g->pl[j];
        int d, range;
        if (!p->used || p->down) continue;
        d = distance(z->x, z->y, p->x, p->y);
        range = kind[z->type].sight;
        if (!p->torch) range /= 2;
        if (p->buttons & BTN_SNEAK) range = range * 6 / 10;
        if (d < 55 && (z->type != Z_LISTENER || ((p->mx || p->my) && !(p->buttons & BTN_SNEAK)))) range = 55;
        if (d > range) continue;
        if (z->type != Z_WARDEN && !clear_line(g, z->x, z->y, p->x, p->y)) continue;
        if (z->state != Z_HUNT || z->target == j ||
            d < distance(z->x, z->y, g->pl[z->target].x, g->pl[z->target].y)) {
            z->state = Z_HUNT;
            z->target = j;
            z->memory = 5 * TICK_HZ;
        }
    }
}

static void update_zombies(Game *g)
{
    static int16_t to_player[MAX_PLAYERS][CELLS], to_noise[MAX_PLAYERS][CELLS];
    int have_player[MAX_PLAYERS] = { 0 }, have_noise[MAX_PLAYERS] = { 0 };
    int i;
    for (i = 0; i < MAX_ZOMBIES; i++) {
        Zombie *z = &g->zo[i];
        int speed, door = -1, ox, oy, t;
        if (!z->used) continue;
        if (z->bite) z->bite--;
        sense(g, z, i);
        if (z->type == Z_WARDEN && z->state != Z_HUNT)
            for (t = 0; t < MAX_PLAYERS; t++)
                if (g->pl[t].used && !g->pl[t].down) {
                    z->state = Z_HUNT;
                    z->target = t;
                    z->memory = 5 * TICK_HZ;
                    break;
                }
        if (z->state != Z_IDLE && --z->memory <= 0) z->state = Z_IDLE;
        t = z->target;
        if (z->state == Z_HUNT && (!g->pl[t].used || g->pl[t].down)) z->state = Z_IDLE;
        speed = kind[z->type].speed;
        if (z->type != Z_CRAWLER && water_at(g, z->x, z->y) > WATER_SLOW) speed = clamp(speed - 1, 1, 9);
        ox = z->x;
        oy = z->y;
        if (z->state == Z_HUNT) {
            Player *p = &g->pl[t];
            if (distance(z->x, z->y, p->x, p->y) <= (z->type == Z_WARDEN ? 44 : 30)) {
                z->face = heading_of(p->x - z->x, p->y - z->y);
                if (!z->bite) {
                    z->bite = 18;
                    p->hp -= kind[z->type].damage;
                    if (p->hp <= 0) {
                        p->hp = 0;
                        p->down = 1;
                        p->mx = p->my = 0;
                    }
                }
                continue;
            }
            if (!have_player[t]) {
                build_flow(to_player[t], p->x / TILE, p->y / TILE);
                have_player[t] = 1;
            }
            door = follow(g, to_player[t], &z->x, &z->y, p->x, p->y, speed);
        } else if (z->state == Z_SEARCH) {
            Point n = g->noise[t];
            if (distance(z->x, z->y, n.x, n.y) < 30) z->state = Z_IDLE;
            else {
                if (!have_noise[t]) {
                    build_flow(to_noise[t], n.x / TILE, n.y / TILE);
                    have_noise[t] = 1;
                }
                door = follow(g, to_noise[t], &z->x, &z->y, n.x, n.y, clamp(speed - 1, 1, 9));
            }
        } else if (z->wander > 0) {
            z->wander--;
            if (!move(g, &z->x, &z->y, icos(z->face) / 700, isin(z->face) / 700)) z->wander = 0;
        } else if (pick(g, 100) < 2) {
            z->face = pick(g, 360);
            z->wander = 15 + pick(g, 40);
        }
        if (door >= 0 && !z->bite) {
            z->bite = 18;
            g->door[door].hp -= kind[z->type].damage * (z->type == Z_BRUTE ? 3 : 1);
            if (g->door[door].hp <= 0) g->door[door].sealed = g->door[door].hp = 0;
        }
        if (z->state != Z_IDLE && (z->x != ox || z->y != oy)) z->face = heading_of(z->x - ox, z->y - oy);
    }
}

static void update_water(Game *g)
{
    int s, d;
    if (--g->breach_wait <= 0) {
        for (d = 0; d < 20; d++) {
            s = pick(g, SECTORS);
            if (s != START_SECTOR && s != POD_SECTOR && !g->breach[s]) {
                g->breach[s] = 1;
                break;
            }
        }
        g->breach_wait = BREACH_GAP;
    }
    for (s = 0; s < SECTORS; s++) {
        if (g->breach[s]) g->water[s] = clamp(g->water[s] + 2, 0, WATER_MAX);
        else if (g->water[s] && g->tick % (g->stage > ST_PUMPS ? 3u : 12u) == 0) g->water[s]--;
    }
    if (g->tick % 4) return;
    /* water spreads through open doors only, so sealing a door holds it back */
    for (d = 0; d < DOORS; d++) {
        int a = doors[d].a, b = doors[d].b, flow;
        if (g->door[d].sealed) continue;
        flow = (g->water[a] - g->water[b]) / 40;
        g->water[a] -= flow;
        g->water[b] += flow;
    }
}

static void finish(Game *g, int won)
{
    g->phase = PH_END;
    g->won = won;
    memset(g->shot, 0, sizeof g->shot);
}

static void check_end(Game *g)
{
    int i, standing = 0, outside = 0, warden = 0;
    for (i = 0; i < MAX_PLAYERS; i++) {
        const Player *p = &g->pl[i];
        if (!p->used || p->down) continue;
        standing++;
        if (sector_at(p->x, p->y) != POD_SECTOR) outside++;
    }
    if (!standing) {
        finish(g, 0);
        return;
    }
    if (g->stage == ST_WARDEN) {
        for (i = 0; i < MAX_ZOMBIES; i++) warden += g->zo[i].used && g->zo[i].type == Z_WARDEN;
        if (!warden) next_stage(g);
    }
    if (g->stage == ST_ESCAPE) {
        g->escape_hold = outside ? 0 : g->escape_hold + 1;
        g->progress = g->escape_hold;
        if (g->escape_hold >= ESCAPE_WORK) finish(g, 1);
    }
}

void game_step(Game *g)
{
    int i, cap;
    g->tick++;
    for (i = 0; i < MAX_PLAYERS; i++)
        if (g->shot[i].life) g->shot[i].life--;
    if (g->phase != PH_PLAY) return;
    g->ticks_played++;
    update_players(g);
    update_zombies(g);
    update_water(g);
    for (i = 0; i < PICKUPS; i++)
        if (g->pickup[i].wait) g->pickup[i].wait--;
    if (g->sonar_time) g->sonar_time--;
    if (g->sonar_wait) g->sonar_wait--;
    if (g->pump_wait) g->pump_wait--;
    cap = 18 + g->stage * 4 + squad_size(g) * 4;
    if (cap > MAX_ZOMBIES - 2) cap = MAX_ZOMBIES - 2;
    if (--g->spawn_wait <= 0) {
        if (game_zombie_count(g) < cap) spawn_in_sector(g, pick(g, SECTORS), random_type(g));
        g->spawn_wait = clamp(50 - g->stage * 7, 12, 50);
    }
    check_end(g);
}

uint32_t game_hash(const Game *g)
{
    const unsigned char *b = (const unsigned char *)g;
    uint32_t h = 2166136261u;
    size_t i;
    for (i = 0; i < sizeof *g; i++) {
        h ^= b[i];
        h *= 16777619u;
    }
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
    put(out, cap, &n, "{\"t\":\"map\",\"game\":\"tidebreak\",\"tile\":%d,\"grid\":[", TILE);
    for (y = 0; y < MAP_H; y++) {
        put(out, cap, &n, "%s\"", y ? "," : "");
        for (x = 0; x < MAP_W; x++) put(out, cap, &n, "%c", rock(x, y) ? '#' : '.');
        put(out, cap, &n, "\"");
    }
    put(out, cap, &n, "],\"sectors\":[");
    for (i = 0; i < SECTORS; i++)
        put(out, cap, &n, "%s[%d,%d,%d,%d,\"%s\"]", i ? "," : "", sector[i].x, sector[i].y,
            sector[i].w, sector[i].h, sector[i].name);
    put(out, cap, &n, "],\"doors\":[");
    for (i = 0; i < DOORS; i++)
        put(out, cap, &n, "%s[%d,%d,%d]", i ? "," : "", doors[i].x, doors[i].y, doors[i].vertical);
    put(out, cap, &n, "],\"consoles\":[[%d,%d],[%d,%d],[%d,%d]]}", command_console.x, command_console.y,
        pump_console.x, pump_console.y, reactor_console.x, reactor_console.y);
    return n;
}

static void put_marker(char *out, size_t cap, int *n, int *first, int x, int y, int what)
{
    put(out, cap, n, "%s[%d,%d,%d]", *first ? "" : ",", x, y, what);
    *first = 0;
}

int game_snapshot_json(const Game *g, int viewer, char *out, size_t cap)
{
    const Player *me = &g->pl[viewer];
    int n = 0, i, first, need = 1;
    if (g->stage == ST_CELLS) need = CELLS_NEEDED;
    else if (g->stage == ST_COMMAND) need = COMMAND_WORK;
    else if (g->stage == ST_PUMPS) need = PUMP_WORK;
    else if (g->stage == ST_REACTOR) need = REACTOR_WORK;
    else if (g->stage == ST_ESCAPE) need = ESCAPE_WORK;
    put(out, cap, &n, "{\"t\":\"s\",\"k\":%u,\"ph\":%d,\"me\":%d,\"host\":%d,\"stage\":%d,\"prog\":%d,"
        "\"cells\":%d,\"win\":%d,\"time\":%d,\"total\":%d,\"sonar\":%d,\"sonarw\":%d,\"pumpw\":%d,\"pl\":[",
        (unsigned)g->tick, g->phase, viewer, game_host(g), g->stage,
        g->stage == ST_CELLS ? g->cells * 100 / need : g->progress * 100 / need, g->cells, g->won,
        g->ticks_played / TICK_HZ, game_zombie_count(g), g->sonar_time > 0, g->sonar_wait / TICK_HZ,
        g->pump_wait / TICK_HZ);
    for (i = 0, first = 1; i < MAX_PLAYERS; i++) {
        const Player *p = &g->pl[i];
        if (!p->used) continue;
        put(out, cap, &n, "%s[%d,\"%s\",%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d]", first ? "" : ",", i,
            p->name, p->x, p->y, p->heading, p->hp, p->down, p->gun, p->clip[p->gun], p->shells,
            p->kills, p->revive * 100 / REVIVE_WORK, p->bot, p->torch,
            (p->buttons & BTN_SNEAK) != 0, p->reload > 0);
        first = 0;
    }
    /* a zombie is sent only if it is close to this player or shown by sonar */
    put(out, cap, &n, "],\"z\":[");
    for (i = 0, first = 1; i < MAX_ZOMBIES; i++) {
        const Zombie *z = &g->zo[i];
        int max, close;
        if (!z->used) continue;
        close = distance(me->x, me->y, z->x, z->y) <= VIEW_RANGE;
        if (!close && !g->sonar_time && g->phase != PH_END) continue;
        max = kind[z->type].hp + (z->type == Z_WARDEN ? 300 * squad_size(g) : 0);
        put(out, cap, &n, "%s[%d,%d,%d,%d,%d,%d,%d]", first ? "" : ",", i, z->type, z->x, z->y, z->face,
            clamp(z->hp * 100 / max, 0, 100), z->state);
        first = 0;
    }
    put(out, cap, &n, "],\"sh\":[");
    for (i = 0, first = 1; i < MAX_PLAYERS; i++) {
        const Shot *s = &g->shot[i];
        if (!s->life) continue;
        put(out, cap, &n, "%s[%d,%d,%d,%d,%d,%d]", first ? "" : ",", s->x1, s->y1, s->x2, s->y2, s->gun, i);
        first = 0;
    }
    put(out, cap, &n, "],\"water\":[");
    for (i = 0; i < SECTORS; i++) put(out, cap, &n, "%s%d", i ? "," : "", g->water[i] / 10);
    put(out, cap, &n, "],\"breach\":[");
    for (i = 0; i < SECTORS; i++)
        put(out, cap, &n, "%s%d", i ? "," : "", g->breach[i] ? 1 + g->seal_work[i] * 99 / SEAL_WORK : 0);
    put(out, cap, &n, "],\"doors\":[");
    for (i = 0; i < DOORS; i++)
        put(out, cap, &n, "%s%d", i ? "," : "", g->door[i].sealed ? 1 + g->door[i].hp * 99 / DOOR_HP : 0);
    put(out, cap, &n, "],\"items\":[");
    for (i = 0, first = 1; i < PICKUPS; i++)
        if (!g->pickup[i].wait)
            put_marker(out, cap, &n, &first, g->pickup[i].x, g->pickup[i].y, g->pickup[i].type);
    put(out, cap, &n, "],\"goals\":[");
    first = 1;
    if (g->stage == ST_CELLS) {
        for (i = 0; i < CELLS_NEEDED; i++)
            if (!g->cell_taken[i]) put_marker(out, cap, &n, &first, g->cell_at[i].x, g->cell_at[i].y, 1);
    } else if (g->stage == ST_COMMAND) put_marker(out, cap, &n, &first, command_console.x, command_console.y, 0);
    else if (g->stage == ST_PUMPS) put_marker(out, cap, &n, &first, pump_console.x, pump_console.y, 0);
    else if (g->stage == ST_REACTOR) put_marker(out, cap, &n, &first, reactor_console.x, reactor_console.y, 0);
    else if (g->stage == ST_ESCAPE)
        put_marker(out, cap, &n, &first, (sector[POD_SECTOR].x + 9) * TILE, (sector[POD_SECTOR].y + 6) * TILE, 0);
    else
        for (i = 0; i < MAX_ZOMBIES; i++)
            if (g->zo[i].used && g->zo[i].type == Z_WARDEN)
                put_marker(out, cap, &n, &first, g->zo[i].x, g->zo[i].y, 2);
    put(out, cap, &n, "]}");
    return n;
}
