# Case study: latency in a QNX multiplayer server

## Questions
1. How much of the ping is network and how much is the relay to QNX link?
2. How does latency change with distance and network path?
3. Does fixed priority scheduling keep the tick steady under CPU load?
4. Does the load of 1 to 8 players change tick timing?

## Delay budget
| Part | Expected | Measured by |
|---|---|---|
| Input waiting for the next tick | 0-50 ms | Input wait |
| Player to relay and back | Depends on distance and path | To relay |
| Relay to QNX and back | Small on one laptop | Relay-QNX |
| Showing other divers | 100 ms interpolation buffer, by design | Fixed |
| Drawing | About one frame | Frame time |

Ping does not include input wait or interpolation. `relay-QNX` is the latest ping minus the latest relay ping, so use averages over many samples, not one reading.

## Experiment 1: network paths
| Path | Setup | Notes |
|---|---|---|
| Same laptop | `ws://127.0.0.1:8080` | Baseline |
| Same Wi-Fi | `--player-host 0.0.0.0` | Unencrypted, trusted network only |
| Cloudflare tunnel, same city | `--tunnel` | Works without router changes |
| Cloudflare tunnel, mobile hotspot | `--tunnel` | |
| Cloudflare tunnel, far away | `--tunnel` | A friend in another city or country |
| Tailscale (optional) | Relay on `--player-host` set to the Tailscale IP | Free personal plan, up to 6 users; may connect directly, check with `tailscale ping` |

For each path run from the remote computer:
```
py tests\load_test.py --url <address> --room <code> --players 1 --seconds 120 --label hotspot --out path_hotspot.csv
```

| Path | Distance | Ping median | Ping p95 | To relay median | Update jitter | Lost |
|---|---|---|---|---|---|---|
| | | | | | | |

A direct path usually has fewer hops than a tunnel, but measure it. Direct port forwarding is not used here: many connections do not allow it, and it would need its own encryption.

## Experiment 2: player load
Run 1, 2, 4 and 8 players for 120 s each.

| Players | Tick jitter avg | p99 | max | Tick work max | CPU % | Out KB/s | Late | Overruns |
|---|---|---|---|---|---|---|---|---|
| | | | | | | | | |

## Experiment 3: scheduling under CPU load
Use at least 4 load threads and no fewer than twice the VM's CPU count. Repeat each run 3 times.

| Run | Server arguments |
|---|---|
| A | none |
| B | `--load 8` |
| C | `--load 8 --sched normal` |
| D | `--load 8 --sched sporadic` |

Capture a System Profiler trace for B and C and look for the `tick begin` and `tick end` events.

## Experiment 4: determinism
Play a full match, stop the server, run `--replay /tmp/match.rec`. Record the result and tick count. This shows the same recorded events give the same state on this build; it does not show identical timing.

## Reporting
State the VM CPU count and RAM, laptop model, network type, distance and date. Report what you measured, including results that do not favour your design.
