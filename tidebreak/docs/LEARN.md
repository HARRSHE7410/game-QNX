# Tidebreak study guide

Read sections 1 to 4 first. If you can explain those without looking, you understand the project.

## 1. The project in four lines

- Tidebreak is a co-op zombie game in a flooding deep-sea station, for 1 to 4 divers.
- A C server on QNX decides everything that happens, 20 times a second.
- The Godot client only sends key presses and draws what the server reports, in 3D and 2D.
- A small Python relay passes messages between the clients and the server.

**Problem statement:** multiplayer games need low-latency synchronization.
**Our answer:** one authoritative server on a real-time OS, a fixed tick, ordered event handling, a replay that proves the logic is deterministic, and live measurements.

## 2. How the parts connect

```
Godot client  <-- WebSocket, port 8080 -->  relay.py  <-- TCP, port 5000 -->  tide_server (QNX)
```

The QNX server connects out to the relay. Players connect to the relay.

| Where things run | Name to use |
|---|---|
| QNX in a VM, relay and Godot on Windows | Hybrid |
| Server, relay and Godot all inside one QNX system | Self-contained |

Only call it self-contained after you have run all three inside QNX.

## 3. Life of one key press

1. You press W. The client builds an input: sequence number, movement x and y, heading, buttons. It sends 20 inputs a second.
2. The relay checks the message and turns it into a short line: `I id seq x y heading buttons`.
3. On QNX, the receive thread reads the line, stamps the arrival time and puts it in a queue.
4. The QNX timer sends a pulse every 50 ms. The tick thread wakes up.
5. It empties the queue in player-slot order and applies each event.
6. `game_step` moves players, zombies and water, and resolves shots.
7. The server hashes the game state and writes the hash to the recording.
8. It sends each player a snapshot. The snapshot includes `ack`, the number of that player's last applied input.
9. The client receives it, smooths positions between updates, and draws 3D and 2D.

The client never moves your diver by itself. This is why there is no cheating by editing positions, and also why you feel the network delay. There is no client-side prediction.

## 4. The files

| File | Job |
|---|---|
| `server/main.c` | Networking, event queue, tick loop, metrics, recording, replay |
| `server/game.c` | All game rules, map, zombies, water, JSON messages |
| `server/game.h` | Data structures and limits |
| `server/rt_qnx.c` | Everything specific to QNX |
| `server/rt.h` | The list of functions `rt_qnx.c` provides |
| `relay/relay.py` | Room code, secret check, limits, message translation |
| `client-godot/main.gd` | Menu, controls, screen layouts, HUD, metrics |
| `client-godot/link.gd` | WebSocket, ping and input delay measurement |
| `client-godot/view3d.gd` | 3D station, lights, water, cameras |
| `client-godot/models.gd` | Divers and zombies built from simple shapes |
| `client-godot/view2d.gd` | 2D tactical map and minimap |
| `client-godot/graph.gd` | The four live graphs |

Functions worth opening in front of an examiner: `game_loop`, `process_events`, `event_order`, `replay` (main.c), `game_step`, `fire`, `sense`, `build_flow`, `game_hash` (game.c), `rt_tick_start`, `rt_tick_wait` (rt_qnx.c).

## 5. QNX features used

| Feature | Where | Why |
|---|---|---|
| Timer that sends a pulse | `rt_tick_start` | A steady 50 ms tick on the monotonic clock. Absolute start time, so delays do not add up |
| `MsgReceivePulse` on a private channel | `rt_tick_wait` | The tick thread sleeps until the pulse arrives |
| `TimerTimeout` | `rt_tick_wait` | The wait cannot hang for more than 1 s if the timer stops |
| `SCHED_FIFO` priorities | `rt_thread` | Receive 21, tick 20, `/dev/tidebreak` 11, telemetry 9 |
| `SCHED_SPORADIC` (option) | `--sched sporadic` | The tick thread gets 10 ms of high priority in each 50 ms, then drops to priority 8 |
| Priority-inheritance mutex | `main` | A low-priority thread holding a lock is raised, which prevents priority inversion |
| `MsgSendPulse` to a telemetry thread | `rt_telemetry_post` | Periodic file and console reports happen outside the tick thread |
| Resource manager | `rt_status_start` | `cat /dev/tidebreak` shows live server state. Needs root |
| `slog2` | `rt_log` | Match phase changes go to the QNX system log (`slog2info`) |
| `TraceEvent` | `rt_trace` | Tick begin, tick end and late ticks appear in the Momentics System Profiler |

Be exact on one point: periodic reports are written by the telemetry thread, but the tick thread still appends to the match recording, prints join and leave messages, and writes to the socket.

**Microkernel:** QNX keeps the kernel small. Drivers, file systems and networking run as separate processes that talk by message passing. A resource manager is how your own program appears as a file in `/dev`.

**Why the game cannot run without QNX:** `rt_qnx.c` refuses to compile elsewhere, all rules are in the server, and the client leaves if the server does not report QNX. The client check reads a text field, so it stops mistakes, not a determined faker.

## 6. Threads

| Thread | Does |
|---|---|
| Receive | Reads lines from the relay. Answers pings at once. Queues everything else |
| Tick | Every 50 ms: apply events, step the game, hash, send snapshots |
| Telemetry | Writes `/tmp/metrics.csv`, flushes the recording, prints the console report |
| Resource manager | Answers reads of `/dev/tidebreak` |
| Load (option) | `--load N` starts busy loops to test whether the tick survives a loaded CPU |

## 7. Determinism and replay

**Deterministic** means: same starting seed and same events in the same ticks give exactly the same game.

How it is done:

- Only whole numbers. Sine and cosine are integer approximations (`isin`, `icos`).
- One random generator (xorshift) whose state is part of the game.
- Events are applied only at tick boundaries, in player-slot order. In a tick where someone joins, arrival order is kept instead. The recording stores the order actually used.
- Game rules never read the clock. Time is counted in ticks.
- Every field in the state is 32 bits wide or a name array, so there are no hidden padding bytes.

How it is proved: each tick, an FNV-1a hash of the whole state goes into `/tmp/match.rec`. `tide_server --replay /tmp/match.rec` runs the match again and compares every hash. It prints `REPLAY OK` or the first tick that differs.

What it does **not** mean: network delay is not deterministic. An input can land one tick earlier or later. What is deterministic is what the server does with it. FNV-1a detects differences; it is not security. Replay has been checked with the same build on the same machine only.

## 8. Game rules

**Map:** 64 x 40 tiles, 9 rooms, 12 doors.

**Missions in order:**

1. Collect 3 power cells (each has 2 possible places, chosen at random).
2. Hold USE at the command console, 6 s.
3. Hold USE at pump control, 8 s.
4. Hold USE at the reactor, 25 s. It makes loud noise every second.
5. Kill the Warden.
6. Everyone standing stays in the escape pod room for 3 s.

You lose when nobody is standing. A downed diver gets up with half health if a teammate stays close for 3 s.

| Zombie | Health | Speed | Damage | Special |
|---|---|---|---|---|
| Walker | 70 | 3 | 8 | Basic |
| Crawler | 35 | 6 | 5 | Fast, not slowed by water |
| Brute | 240 | 2 | 18 | Pistol does half damage, breaks doors 3 times faster |
| Listener | 90 | 4 | 12 | Blind, hears twice as far |
| Warden | 900 + 300 per diver | 4 | 22 | Boss, always hunting |

**Zombie brain, three states:** idle (wanders), search (walks to a noise), hunt (chases a diver).

**Sight:** needs a clear line (the Warden does not). Torch off halves the range. Sneaking cuts it to 60%.

**Noise:** shotgun 760, pistol 420, door 260, wading 190, walking 110, sneaking silent. Noise passes through walls.

**Path finding:** `build_flow` is a breadth-first search from the target that gives every tile its distance. A zombie steps to the neighbour with a smaller number. One map is built per target per tick and shared by all zombies chasing it. Sealed doors count as passable, so zombies walk into them and break them.

**Guns:** pistol has a 12-round clip, 34 damage and unlimited reloads. Shotgun has a 6-round clip, 90 damage to everything in a cone, short range and limited shells. The server checks range, angle and walls. Keyboard aiming gets a wider hit area.

**Flooding:** a breach opens at 20 s, then every 35 s. Water spreads between rooms through open doors only. Deep water slows divers; very deep water drains health. Close a breach by holding USE at the valve. After the pump mission, the pump console drains the station, with a 60 s wait between uses.

**Sonar:** shows all zombies for 5 s, then 30 s cooldown.

**Bots:** follow the first human player, revive, shoot what they can see and open doors. A human who joins a full squad takes a bot's place.

## 9. Messages

Client to relay, one JSON object per WebSocket message:

| `t` | Meaning | To QNX as |
|---|---|---|
| (first message) | room code and name | `J id name` |
| `in` | input | `I id seq x y heading buttons` |
| `cmd` | start, lobby, torch, weapon, reload, sonar | `C id code value` |
| `chat` | chat text | `T id text` |
| `ping` | ping through to QNX | `P id number` |
| `rping` | ping to the relay only | not sent on |
| `report` | client ping, jitter, FPS | `R id ping jitter fps` |
| (disconnect) | | `L id` |

QNX to relay: `@id {json}`. Types: `map`, `s` (snapshot), `srv` (server metrics, once a second), `pong`, `chat`, `full`.

A player gets only the zombies near them, unless sonar is on or the match has ended. Other information, such as teammates and water, goes to everyone.

## 10. Every metric

Press F3 to change the panel. Press F4 to record a CSV on the player's computer.

### Client

| Metric | How it is measured |
|---|---|
| FPS, frame time | Godot frame counter; average of recent frame times |
| 1% low | 1000 divided by the 99th-percentile frame time of the last 300 frames |
| Render CPU/GPU ms | Godot's per-viewport timers, 3D and 2D separately. May read 0 on some drivers |
| Draw calls, video, memory | Godot performance monitors |
| Ping | Timestamp goes client, relay, QNX and back. Sent every 0.5 s |
| Ping average, p95 | Over the last 120 pings. p95 means 95% were this fast or faster |
| Jitter | Smoothed difference between one ping and the next |
| Relay part | Ping answered by the relay itself |
| Server part | Ping minus relay ping. It is mostly the relay to QNX trip, not game calculation. The two pings are separate samples, so it is an estimate |
| Input to update | From sending an input to receiving a snapshot that includes it |
| Updates per second | Snapshots handled for player 1. Expect about 20; uneven frames can make single readings jump |
| Interval jitter | Average distance of the snapshot gap from 50 ms |
| Missed updates | Gaps in the tick number. TCP does not lose data, but the relay drops old messages for a slow player |
| KB/s, messages/s, update size | Counted in the client. Does not include TCP or WebSocket headers |

The client reads the network once per frame. At low FPS, ping and input delay look worse than the network really is. Compare latency only at similar FPS.

### QNX server

| Metric | How it is measured |
|---|---|
| Tick rate | Ticks completed in the last report window |
| Tick jitter | How far the time between two wake-ups is from 50 ms |
| p99, max | p99 over the last 200 ticks (10 s); max within the last second |
| Tick work, % of budget | Time from wake-up to finishing the tick. The percentage uses the worst tick out of 50 ms |
| Input wait | Time an event sat in the queue before its tick. Around 25 ms on average is normal at 20 Hz |
| Late | Total ticks that woke more than 5 ms after their time |
| Overrun | Total ticks that finished after the next tick was due |
| Dropped | Events lost because the queue of 1024 was full |
| CPU | CPU time of the whole server process, including load threads |

**Latency and jitter:** latency is how long something takes. Jitter is how much that time changes.

**Delay you feel** is roughly: wait to send (up to 50 ms) + network there + wait for tick (up to 50 ms) + network back + drawing.

## 11. Security

- The server needs a secret of at least 12 characters to connect to the relay.
- Players need the room code.
- Messages are limited to 1024 bytes and 70 per second. Chat is filtered and rate limited.
- The server clamps movement values, so a modified client cannot move faster.
- Limit: port 5000 and plain `ws://` are not encrypted. Never expose port 5000. Use plain `ws://` only on your own machine or a trusted network.
- The client writes only the metrics CSV, and only when you press F4.
- No system is completely safe. These steps reduce the risk.

## 12. Likely questions

**Why QNX?** Priority-based preemptive scheduling, message passing and timer pulses, so the tick can be given priority over other work. It also provides tools to see timing: System Profiler, slog2.

**Is a VM real-time?** Not guaranteed. The host can pause the VM. We measure jitter and late ticks and report them. Hard real-time claims would need real hardware and testing.

**Why 20 Hz?** Each tick has 50 ms, which is a lot of room, and it keeps network traffic modest. A higher rate reduces waiting but sends more data.

**Why TCP and not UDP?** TCP is simple, ordered and reliable, and works with WebSocket. Its weakness: one lost packet delays everything behind it. A faster action game would often use UDP for snapshots and handle loss itself. We have not compared the two.

**Why a relay?** The server and the players connect to one meeting point. It also keeps untrusted players away from the QNX server's connection and enforces limits.

**Why is the server authoritative?** One source of truth, so players cannot disagree or set their own health.

**What happens if a player disconnects?** The relay tells the server, the player is removed and the match goes on. If no human is left, it returns to the lobby. If the relay link drops, the server reconnects.

**How is this different from the QNX zombie game on GitHub?** Ours has its own map, a mission chain, flooding, sealable doors, noise and light stealth, five zombie types, 2D and 3D together, and state-hash replay. Theirs has a native QNX graphics client and UDP, which ours does not. Say both. Do not claim ours is the only or first.

**What did you measure?** Answer only with numbers from your own QNX run. Fill this in:

| Run | Players | FPS | Ping | Tick jitter avg / p99 / max | Late | Overrun |
|---|---|---|---|---|---|---|
| Idle | | | | | | |
| `--load 4` with FIFO | | | | | | |
| `--load 4` with `--sched normal` | | | | | | |

## 13. Limits to say honestly

- The 3D shapes are simple, built in code. There is no sound.
- No client-side prediction.
- One match at a time, 4 players.
- The tick thread sends on the socket directly, so a stalled relay link could delay a tick.
- The network message counters are shared between threads without a lock. They are only used for display.
- Same-Wi-Fi and internet play need their own setup and testing.
- No AR or VR. The problem statement says "could", which reads as optional. Confirm with your guide if you are unsure.

## 14. Practice before the review

1. Draw the diagram in section 2 from memory.
2. Explain the nine steps in section 3.
3. Open `game_loop` and say what each line group does.
4. Run a match, then run the replay and explain `REPLAY OK`.
5. Run `cat /dev/tidebreak` and `slog2info` while playing.
6. Run with `--load 4`, then also `--sched normal`, and explain what changed using your numbers. If nothing changes, say so. A machine with several CPUs may hide the difference.
