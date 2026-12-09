# Deep Sea Saboteur

A real-time multiplayer submarine game for 1 to 8 players. A **QNX server** runs the whole game; Godot clients send input and draw what the server sends.

Status: built and run on QNX 8.0 in VMware with players over a Cloudflare tunnel. Full setup guide: see the README at the top of this repository.

## The game
Keep the submarine alive until it surfaces, or finish all crew maintenance.

| Players | Mode |
|---|---|
| 1 | Training with 3 repair bots |
| 2-3 | Co-op |
| 4-8 | One saboteur among the crew |

| Feature | Rule |
|---|---|
| Resources | Hull, oxygen and power drain while their stations are damaged |
| Flooding | A hull leak floods its room; divers wade slowly until it drains |
| Blackout | Low power shrinks vision and radio range |
| Sonar ping | At the sonar console, shows unnamed contacts for 5 s; shared 30 s recharge |
| Proximity radio | During a dive, chat reaches only nearby divers |
| Maintenance | Each crew member has 4 jobs; fallen divers can still finish theirs |
| Saboteur | Damages stations and eliminates a nearby diver (25 s recharge) |
| Meetings | Report a fallen diver or sound the alarm, chat, vote |
| Ghost chat | Fallen divers talk only to each other |

## Architecture
```
Godot clients --wss--> Cloudflare tunnel --> relay (Windows) <--TCP--> QNX server (VMware)
```
The relay only checks the room code, limits traffic and forwards messages. It holds no game state.

## What is QNX-specific
| QNX feature | Used for | Where |
|---|---|---|
| Timer pulses on a channel (`SIGEV_PULSE_INIT`, `MsgReceivePulse`) | Drives the 20 Hz tick | `rt_qnx.c` |
| Pulse priority inheritance setting | Timer pulses carry priority to the tick thread | `rt_qnx.c` |
| `MsgSendPulse` to a low priority thread | Moves console and CSV output out of the tick | `rt_qnx.c` |
| Kernel timeouts (`TimerTimeout`) | Bounds the wait for each tick | `rt_qnx.c` |
| Resource manager | Live server status as a device: `cat /dev/deepsea` | `rt_qnx.c` |
| `slogger2` | Game phase log: `slog2info -b deepsea` | `rt_qnx.c` |
| Kernel trace user events | Tick start, end and lateness in the System Profiler | `rt_qnx.c` |
| Sporadic scheduling | Optional CPU budget for the tick thread | `--sched sporadic` |

Also used (POSIX): fixed priority scheduling, priority-inheritance mutexes, named threads.

**For an accurate report:** Linux has tools for several of these jobs (timers, FUSE, ftrace, SCHED_DEADLINE, PREEMPT_RT). The QNX difference to present is its microkernel design: message passing and pulses are core kernel primitives, and a device such as `/dev/deepsea` is served by an ordinary user process. Do not claim other systems cannot do these things, or that QNX is faster, without measuring it.

## Problem statement coverage
| Requirement | How it is addressed | Evidence to collect |
|---|---|---|
| Low-latency synchronization | 20 Hz updates, TCP_NODELAY, prediction, interpolation | Ping, relay split, update jitter |
| Deterministic event handling | Events applied at tick boundaries in slot order, integer logic, seeded random numbers | `REPLAY OK` from replay check |
| Networking for real-time play | Authoritative server, encrypted internet path, heartbeats, per-player send queues | Load test, loss count |
| Game on QNX using Unity or Godot | Server on QNX, Godot clients | Demo on QNX |
| Self-contained system | All rules and state on QNX | Stop the server: play stops |
| AR/VR | Optional in the statement; not included | - |

## Metrics
Game panel (F3): FPS, 1% low, frame time, draw calls, ping (current, min, average, p95), ping jitter, latency split (to relay, relay to QNX), update rate, gap and jitter, lost updates, unconfirmed inputs, bandwidth, graph.

Server: tick rate, tick jitter (average, p99, max), tick work time, input wait, late wakeups, overruns, process CPU, messages and bandwidth, per-player ping and FPS. Also logged to `/tmp/metrics.csv`.

## Security
- The server checks every action. Roles, and positions outside your vision, are not sent to your game (sonar contacts are sent unnamed).
- Room code, message size and rate limits, chat filtering, server secret.
- Allow TCP 5000 only from the VM. Stop the tunnel after playing.

## Limits
- One room, 8 players.
- Internet delay depends on distance and route. No setup gives the lowest latency to everyone worldwide.
- Results from a VM do not prove hard real-time behaviour.
- The game refuses servers that do not report QNX, and has no game logic of its own. Someone editing the source could bypass the name check.
- QNX non-commercial license: no selling or ads.

Next phase idea: a 3D submarine shooter (needs a higher tick rate and lag compensation).

Setup: `SETUP.md`. Latency study: `docs/CASE_STUDY.md`.
