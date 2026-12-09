# Setup

## 1. QNX server (Momentics)
1. Start the `qnxvm` target. Run `ifconfig` on it and set that IP in the target settings (it can change after a reboot).
2. Create a QNX C executable project named `dss_server` (x86_64).
3. Delete the sample source file. Copy all 5 files from `server-qnx/src` (`main.c`, `game.c`, `game.h`, `rt.h`, `rt_qnx.c`) into the project's source folder.
4. Link the socket library: in the project's Makefile add `LIBS += -lsocket -lslog2` (CMake project: `target_link_libraries(dss_server socket slog2)`).
5. Build. The server only builds for QNX. If the build fails, keep the full error text.
6. `/dev/deepsea` needs root. Log in or run the target as root to enable it; without root the game still runs and prints why it was skipped.

On the QNX console while the server runs:
```
cat /dev/deepsea
slog2info -b deepsea
pidin -p dss_server threads
```
For a timeline, capture a kernel trace with the Momentics System Profiler.

`server-qnx/Makefile` is an alternative for building from a QNX command prompt.

## 2. Relay (Windows)
1. Install Python 3, then: `py -m pip install "websockets>=13"`
2. Run `ipconfig` and note the IPv4 address of **VMware Network Adapter VMnet8**.
3. In PowerShell, in the project folder:
   ```
   $env:QNX_SECRET="choose-a-secret-12-chars"
   py relay\relay.py --qnx-host <VMnet8-IP>
   ```
4. Keep it open. It prints the room code.

## 3. Start the server
Momentics run configuration, program arguments:
```
<VMnet8-IP> choose-a-secret-12-chars
```
Run it. The relay should print `QNX game server connected`. If it does not, add a Windows Firewall inbound rule for TCP 5000, limited to the VM's IP.

## 4. Game (Godot 4, standard version, 4.4 or newer)
1. Import `client-godot/project.godot` and press F5.
2. Address `ws://127.0.0.1:8080`, enter the room code, press **Dive in**.
3. Several players on one laptop: **Debug > Customize Run Instances**, enable multiple instances. Only the focused window reads the keyboard.

The first player in is the captain and presses Enter to start. 1 player: training with 3 bots. 2-3: co-op. 4-8: saboteur.

| Key | Action |
|---|---|
| WASD / arrows | Move |
| E (hold) | Repair or maintenance |
| T | Chat |
| G | Sonar ping at the sonar console |
| F | Eliminate (saboteur only) |
| Q (hold) | Sabotage (saboteur only) |
| R | Report a fallen diver, or call a meeting at the alarm |
| F3 | Show or hide performance panel |

## 5. Players on other networks
1. Download `cloudflared` from Cloudflare.
2. Start the relay with the tunnel built in:
   ```
   py relay\relay.py --qnx-host <VMnet8-IP> --tunnel --cloudflared C:\path\to\cloudflared.exe
   ```
3. Send players the printed **INVITE** line and `deep-sea-saboteur-player.zip`. They follow `PLAY.txt`.
4. The invite changes every time. Close the relay after playing and check that `cloudflared` has stopped in Task Manager.

Same Wi-Fi without a tunnel (trusted networks only): add `--player-host 0.0.0.0` and use `ws://<laptop-IP>:8080`.

## 6. Load and performance tests
```
py tests\load_test.py --room <code> --players 8 --seconds 60 --start --out run8.csv
```
- To join with the game too, connect it first and use `--players 7` or fewer.
- Higher input load: add `--rate 55`.
- `--start` works when a load player is the captain.
- Soak test: `--seconds 1800`.

Scheduling and latency experiments: see `docs/CASE_STUDY.md`. Server options: `--sched fifo|sporadic|normal`, `--prio N`, `--load N`.

The server writes `/tmp/metrics.csv` (one row per second) and `/tmp/match.rec`. Copy them out with the Momentics Target File System Navigator **before restarting the server**, which overwrites both.

## 7. Determinism check
Stop the server, then run it with:
```
--replay /tmp/match.rec
```
`REPLAY OK` means re-running the recorded events gave the same game state hash at every tick.

## What the numbers mean
| Value | Meaning |
|---|---|
| Ping | Game to QNX and back, including relay and the game's frame timing |
| Ping jitter | Smoothed change in ping |
| Snapshot jitter | Variation in arrival time of 20 Hz updates |
| Lost | Updates skipped, from gaps in tick numbers |
| Tick jitter | Difference between actual and 50 ms tick spacing |
| To relay | Game to relay and back |
| Relay-QNX | Ping minus the relay ping |
| Tick work | Time to process one tick |
| Input wait | Time an input waits for the next tick |
| Late wakeups | Ticks that woke more than 5 ms late |
| Overruns | Ticks that ran past the next tick time |
