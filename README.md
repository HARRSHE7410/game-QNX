# Real-time multiplayer on QNX: Deep Sea Saboteur and Tidebreak

Two multiplayer games where a **C game server on QNX Neutrino 8.0** decides everything and Godot 4 clients only send key presses and draw what the server reports.

Problem statement: multiplayer games need low-latency synchronization between players. This project answers it with an authoritative server on a real-time OS, a fixed 20 Hz tick, ordered event handling, a state-hash replay that checks determinism, and live latency and timing metrics.

| Game | Setup | What runs on QNX | Players |
|---|---|---|---|
| [Deep Sea Saboteur](deep-sea-saboteur/) | Hybrid | Game server only, in a VMware virtual machine | 1 to 8 |
| [Tidebreak](tidebreak/) | Self-contained | Server, relay and the Godot game, all inside one QNX system in QEMU | 1 to 4 |

## Screenshots

**Deep Sea Saboteur**, running against the QNX server with the metrics panel open (F3):

![One player, ping 17 ms](docs/images/hybrid-single-player.jpg)

![Five players over a Cloudflare tunnel, one in another city](docs/images/hybrid-cloudflare-5-players.jpg)

![Five game windows on one laptop](docs/images/hybrid-five-windows.jpg)

**Tidebreak**, running inside the QNX Developer Desktop in QEMU:

![QNX welcome screen in QEMU](docs/images/qnx-qemu-welcome.jpg)

![QNX Developer Desktop](docs/images/qnx-qemu-desktop.jpg)

![Tidebreak menu](docs/images/tidebreak-menu.jpg)

![Tidebreak first person view on QNX, with the server console on the left](docs/images/tidebreak-first-person-qnx.jpg)

![Tidebreak 2D view on QNX](docs/images/tidebreak-2d-qnx.jpg)

Rendered on Linux for comparison (not QNX): the five zombie types, two players on one keyboard, and the full metrics panel with graphs.

![Zombie types](docs/images/tidebreak-zombie-types.jpg)

![Two players, 3D and 2D side by side](docs/images/tidebreak-two-players-linux-preview.jpg)

![Metrics panel and graphs](docs/images/tidebreak-metrics-linux-preview.jpg)

## What has been tested

| Test | Result |
|---|---|
| Deep Sea Saboteur, 1 player, VMware, no tunnel | Ping 17 ms, QNX tick jitter 0.3 ms, 0 late ticks, 0 overruns |
| Deep Sea Saboteur, 5 players for 24 minutes, one in Karnataka through Cloudflare | 20 Hz held, tick work about 1.7 ms of the 50 ms budget, 17 late ticks, 0 overruns, 0 dropped events, server CPU under 1%, ping 65 to 186 ms |
| Where that ping went (Cloudflare test, one player) | 108 ms to the relay over the internet, 8.8 ms from relay to QNX |
| Tidebreak on QNX 8.0 in QEMU (8 CPUs), solo with 3 bots | Server, relay and Godot ran inside QNX. Idle tick work 0.06 to 0.09 ms. 2D playable at about 6 to 10 FPS, 3D about 1 to 4 FPS (software rendering, no graphics card in the VM) |
| Tidebreak on Linux with a test stand-in for the QNX layer | All 6 mission stages completed, replay printed REPLAY OK |
| Tidebreak over Cloudflare or the same Wi-Fi, with other players | Not tested |
| Tidebreak with the updated `rt_qnx.c` (late and overrun counter fix) | Not tested on QNX yet |

Latency note: the game reads the network once per rendered frame, so ping looks higher at low FPS (about 330 ms at 3 FPS even on `127.0.0.1`). Compare ping only at similar FPS.

## How it fits together

Hybrid (Deep Sea Saboteur):

```mermaid
flowchart LR
    G["Godot client (Windows)"] -->|WebSocket 8080| R["relay.py (Windows)"]
    F["Friends' Godot clients"] -->|wss through Cloudflare| R
    R -->|TCP 5000| Q["dss_server (QNX in VMware)"]
```

Self-contained (Tidebreak), everything inside one QNX system:

```mermaid
flowchart LR
    subgraph QE["QNX in QEMU"]
        G["Godot client"] -->|WebSocket 8080| R["relay.py"]
        R -->|TCP 5000| S["tide_server"]
    end
```

The QNX server connects out to the relay, and players connect to the relay. The server never listens for players directly.

One key press, step by step:

1. The client sends an input (sequence number, movement, heading, buttons) 20 times a second.
2. The relay checks it and passes it to QNX as a short text line.
3. The QNX receive thread stamps the arrival time and queues it.
4. A QNX timer sends a pulse every 50 ms and wakes the tick thread.
5. The tick thread applies queued events in player-slot order, steps the game, hashes the whole state and sends each player a snapshot.
6. The client smooths between snapshots and draws.

## Repository layout

| Path | Contents |
|---|---|
| `deep-sea-saboteur/server-qnx/` | QNX C server (`src/`) and `Makefile` |
| `deep-sea-saboteur/relay/relay.py` | Relay, room codes, limits, optional Cloudflare tunnel |
| `deep-sea-saboteur/client-godot/` | Godot 4 client and `PLAY.txt` for friends |
| `deep-sea-saboteur/tests/load_test.py` | Simulated players for load and soak tests |
| `tidebreak/server/` | QNX C server: `main.c`, `game.c`, `game.h`, `rt_qnx.c`, `rt.h` |
| `tidebreak/relay/relay.py` | Relay (includes the fix for Python 3.14 on QNX) |
| `tidebreak/client-godot/` | Godot 4 client: 3D and 2D views, chat, metrics |
| `tidebreak/docs/LEARN.md` | Study guide: how it works and how each metric is measured |
| `docs/images/` | Screenshots used in this file |

## What you need

| Item | Used for | Where from |
|---|---|---|
| Windows 10 or 11 PC | Everything | |
| QNX Software Center and QNX SDP 8.0 (free non-commercial licence) | QNX compiler, Momentics IDE, QNX images | [qnx.com](https://www.qnx.com/) |
| VMware Workstation (Pro is free for personal use) | Hybrid setup VM | [vmware.com](https://www.vmware.com/) |
| WSL2 with Ubuntu 24.04 and `/dev/kvm` | Self-contained setup (QEMU) | `wsl --install -d Ubuntu-24.04` |
| QNX package "QNX SDP 8.0 Quick Start Target Image for QEMU" (about 20 GB) | Self-contained setup | QNX Software Center |
| Python 3 with `websockets` 13 or newer | Relay | [python.org](https://www.python.org/) |
| Godot 4.4 or newer, standard version | Game client | [godotengine.org](https://godotengine.org/) |
| `cloudflared` for Windows | Letting other networks join (free, no account for a quick tunnel) | [Cloudflare downloads](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/) |

The QNX SDP, QNX images and `cloudflared` are not part of this repository. Do not commit them.

Choose your own secrets. The examples use `<your-long-secret>`; it must be at least 12 characters, and the same value goes to the relay and the server. Use a new one each time and never commit it.

---

## Part A: Hybrid setup (Deep Sea Saboteur)

QNX runs the server in VMware. The relay and Godot run on Windows. Other networks join through a Cloudflare tunnel.

### A1. Create the QNX virtual machine target

1. In QNX Momentics, create a **QNX Virtual Machine Target**: name `qnxvm`, platform VMware, architecture x86_64, extra options blank.
2. Start the VM. In its console run `ifconfig` and note its IP address.
3. In the Momentics target settings, set that IP. It can change after a reboot; if the target stops connecting, check it again.

### A2. Build the server

1. Create a QNX C executable project named `dss_server` for x86_64.
2. Delete the sample source file.
3. Copy the five files from `deep-sea-saboteur/server-qnx/src` (`main.c`, `game.c`, `game.h`, `rt.h`, `rt_qnx.c`) into the project's source folder.
4. In the project's Makefile add:

   ```
   LIBS += -lsocket -lslog2
   ```

5. Build. The server only builds for QNX. If it fails, keep the full error text.

Alternative from a QNX command prompt: use `deep-sea-saboteur/server-qnx/Makefile`, which already links `-lsocket -lslog2`.

### A3. Start the relay on Windows

1. Install the library once:

   ```
   py -m pip install "websockets>=13"
   ```

2. Run `ipconfig` and note the IPv4 address of **VMware Network Adapter VMnet8** (for example `192.168.136.1`).
3. In PowerShell, in the `deep-sea-saboteur` folder:

   ```
   $env:QNX_SECRET = "<your-long-secret>"
   py relay\relay.py --qnx-host <VMnet8-address>
   ```

4. Keep it open. It prints `ROOM CODE:` followed by a code.

### A4. Start the server

In the Momentics run configuration set the program arguments to:

```
<VMnet8-address> <your-long-secret>
```

Run it as root so the `/dev/deepsea` status file can be created. The relay prints `QNX game server connected`. If it does not, add a Windows Firewall inbound rule for TCP 5000 limited to the VM's address.

On the QNX console while it runs:

```
cat /dev/deepsea
slog2info -b deepsea
pidin -p dss_server threads
```

### A5. Play

1. In Godot, import `deep-sea-saboteur/client-godot/project.godot` and press F5.
2. Address `ws://127.0.0.1:8080`, enter the room code, press **Dive in**.
3. For several players on one laptop: Debug > Customize Run Instances, enable multiple instances. Only the focused window reads the keyboard.

The first player in is the captain and presses Enter to start. One player gets training with bots, 2 to 3 play co-op, 4 to 8 get a secret saboteur and voting.

| Key | Action |
|---|---|
| WASD or arrows | Move |
| E (hold) | Repair or maintenance |
| T | Chat |
| G | Sonar ping at the sonar console |
| F | Eliminate (saboteur only) |
| Q (hold) | Sabotage (saboteur only) |
| R | Report a fallen diver, or call a meeting at the alarm |
| F3 | Show or hide the performance panel |

### A6. Players on other networks

1. Put `cloudflared.exe` anywhere on the Windows PC.
2. Start the relay with the tunnel:

   ```
   $env:QNX_SECRET = "<your-long-secret>"
   py relay\relay.py --qnx-host <VMnet8-address> --tunnel --cloudflared C:\path\to\cloudflared.exe
   ```

3. It prints an invite such as `wss://<random-name>.trycloudflare.com#<room code>`. The invite changes every time.
4. Send players the invite and the player folder (`deep-sea-saboteur/client-godot`). They follow `PLAY.txt`: install Godot, import the project, press F5, paste the invite, choose a name, press Dive in.
5. When you are done, close the relay (Ctrl+C) and check in Task Manager that `cloudflared` has stopped.

Same Wi-Fi without a tunnel (trusted networks only): start the relay with `--player-host 0.0.0.0` and players use `ws://<your-laptop-address>:8080`.

### A7. Tests

```
py tests\load_test.py --room <code> --players 8 --seconds 60 --start --out run8.csv
```

- Join with the game too: connect it first and use `--players 7` or fewer.
- More input load: add `--rate 55`.
- Soak test: `--seconds 1800`.
- Server options: `--sched fifo|sporadic|normal`, `--prio N`, `--load N`.
- The server writes `/tmp/metrics.csv` (one row per second) and `/tmp/match.rec`. Copy them out with the Momentics Target File System Navigator before restarting the server, which overwrites both.

Determinism check: stop the server, then run it with the argument `--replay /tmp/match.rec`. `REPLAY OK` means the recorded events produced the same game-state hash on every tick.

---

## Part B: Self-contained setup (Tidebreak)

The QNX Quick Start Target Image runs in QEMU inside WSL2. The Tidebreak server, relay and Godot game all run inside it. No Windows relay is needed for solo play.

### B1. Prepare Windows and WSL2

1. In PowerShell as Administrator:

   ```
   wsl --install -d Ubuntu-24.04
   ```

   Restart if asked, open Ubuntu 24.04 and create a user.
2. In Ubuntu, check that hardware virtualization is available:

   ```
   ls /dev/kvm
   nproc
   free -h
   ```

   `/dev/kvm` must exist. Turning WSL2 on enables the Windows hypervisor, which can slow VMware VMs; if needed it can be turned off again with `bcdedit /set hypervisorlaunchtype off`.
3. Check QEMU:

   ```
   qemu-system-x86_64 --version
   ```

   QNX recommends QEMU 10 (older versions have graphics problems). The commands to build QEMU 10 on Ubuntu 22.04 and 24.04 are in the "Upgrade to QEMU 10" section of the [QNX QEMU image guide](https://www.qnx.com/developers/docs/qnxeverywhere/com.qnx.doc.target_images/topic/qsti_qemu/getting_started.html).

### B2. Install and unpack the QNX image

1. In QNX Software Center, install **QNX SDP 8.0 Quick Start Target Image for QEMU** (`com.qnx.qnx800.quickstart.qemu`, about 20 GB). It is installed under the SDP folder in `images/qemu` (typically `~/qnx800/images/qemu` on Linux).
2. In Ubuntu, in the folder that holds the image files, run the unpack script. It joins the split `qnx_sdp8.0_qemu_quickstart_*.tar.gz.*` files:

   ```
   ./unpack_qemu_image.sh
   ```

3. When it finishes, a `qemu` folder appears next to the script. This guide uses `~/qnx-qemu/qemu`.

**Manual unpack in WSL (used in the test setup).** If the image was installed on Windows, for example under `C:\Users\<you>\qnx800\images\qemu`, join and extract the split files into a folder inside Ubuntu. Extracting inside the Ubuntu file system is much faster than on `/mnt/c`:

```
mkdir -p ~/qnx-qemu && cd ~/qnx-qemu
cat /mnt/c/Users/<you>/qnx800/images/qemu/qnx_sdp8.0_qemu_quickstart_20260902.tar.gz.* | tar -xzSvf -
```

The `-S` keeps sparse disk files small. The file name carries the image date, so use the name of the files you downloaded.

### B3. Start QNX

1. In Ubuntu, load the SDP environment (the SDP folder is typically `~/qnx800`) and go to the image folder:

   ```
   source ~/qnx800/qnxsdp-env.sh
   cd ~/qnx-qemu/qemu
   ```

2. Start the VM:

   ```
   mkqnximage --run
   ```

   Defaults: 8 CPUs, 4 GB RAM, 720p, no Vulkan.
3. A QEMU window opens. Its title says "Press Ctrl-Alt-G to exit grab". The welcome screen shows the VM address and buttons for **Developer Desktop**, **Terminal** and **Readme** (see the screenshots above).
4. Useful commands from another Ubuntu terminal in the same folder:

   ```
   mkqnximage --getip     # the VM's address
   mkqnximage --stop      # stop the VM
   ```

   You can also stop it with Ctrl+A then x in the serial console, or by closing the window.

**Manual launch with port forwarding (used in the test setup).** This starts the same image directly with QEMU and forwards ports to Windows, so `127.0.0.1` on the laptop reaches QNX:

```
cd ~/qnx-qemu/qemu
qemu-system-x86_64 \
  -enable-kvm -cpu host -smp 4 -m 4G \
  -drive file=output/disk-qemu.vmdk,if=ide,id=drv0,cache=writeback \
  -kernel output/ifs.bin \
  -netdev user,id=net0,hostfwd=tcp::8080-:8080,hostfwd=tcp::2222-:22,hostfwd=tcp::8000-:8000,hostfwd=tcp::5901-:5901 \
  -device virtio-net-pci,netdev=net0,mac=52:54:00:cf:bf:ed \
  -object rng-random,filename=/dev/urandom,id=rng0 -device virtio-rng-pci,rng=rng0 \
  -vga none -device virtio-vga -display sdl \
  -serial mon:stdio
```

| Forward | Meaning |
|---|---|
| host 2222 to QNX 22 | ssh and scp into QNX |
| host 8080 to QNX 8080 | the Tidebreak relay's WebSocket port |
| host 8000 and 5901 | spare ports for web and VNC use |

Run this from the same WSL window and leave it open; closing it stops the VM.

### B4. Build the Tidebreak server

The server only builds for QNX. Pick one way.

**In Ubuntu with the QNX SDP loaded:**

```
source ~/qnx800/qnxsdp-env.sh
cd <path-to-repo>/tidebreak
make
```

This produces `tide_server` (the Makefile uses `qcc -Vgcc_ntox86_64` and links `-lsocket -lslog2`).

**In Momentics:** create a QNX C executable project named `tide_server` (x86_64), copy `tidebreak/server/main.c`, `game.c`, `game.h`, `rt_qnx.c`, `rt.h` into it, add `LIBS += -lsocket -lslog2`, build.

### B5. Copy the game into QNX

Copy the `tidebreak` folder (with the built `tide_server`) to `~/tidebreak` inside QNX. QNX provides ssh, scp and sftp. From Ubuntu:

```
mkqnximage --getip
scp -r <path-to-repo>/tidebreak <user>@<VM-address>:~/
```

With the manual launch above, copy from Windows PowerShell through the forwarded port 2222 (use the `qnxuser` password from the **Readme** icon of the welcome screen):

```
scp -P 2222 -r C:\path\to\repo\tidebreak qnxuser@127.0.0.1:~/
```

Then in QNX: `cd ~/tidebreak` and `chmod +x tide_server`.

The login details for the image are on the **Readme** icon of the QNX welcome screen. `/data/home/qnxuser/tidebreak` is the full path of `~/tidebreak` for the `qnxuser` account.

### B6. One-time setup inside QNX

Open **Terminal** on the QNX welcome screen:

```
sudo apk add godot-templates
python3 --version
python3 -c "import websockets; print(websockets.__version__)"
chmod +x ~/tidebreak/tide_server
```

The relay needs `websockets` 13 or newer. QNX's Python 3.14 needs the `relay.py` from this repository, which carries a fix for a crash on QNX (Python 3.14 reports no IO vector limit there).

### B7. Run Tidebreak (three terminals inside QNX)

Terminal 1, relay and server:

```
cd ~/tidebreak
export QNX_SECRET="<your-long-secret>"
python3 relay/relay.py --qnx-host 127.0.0.1 --player-host 0.0.0.0 &
sleep 1
sudo ./tide_server 127.0.0.1 <your-long-secret>
```

The relay prints `ROOM CODE:` and a code. The server prints `Tidebreak server on QNX 8.0.0`, starts its threads at `SCHED_FIFO` priorities 20 and 9, and connects to the relay.

Terminal 2, the game:

```
godot-template-release-wayland --path ~/tidebreak/client-godot --rendering-driver opengl3_es
```

In the menu, enter `ws://127.0.0.1:8080#<room code>`, press **Dive in**, then press 1 to start with 3 bots (2 to start without bots).

To stop everything: Ctrl+C the server, then:

```
slay -f python3
```

### B8. Make it playable in the VM

- 3D is slow in the VM because it has no graphics card. Press **V** until the layout is 2D only, or press **F2** for low graphics.
- Turn with the left and right arrow keys. You do not need to click to capture the mouse.
- Ctrl+Alt+G releases the mouse back to Windows.
- For smooth 3D, run the Godot client on Windows against the same relay (see below).

### B9. Checks

| Check | Expected |
|---|---|
| Server banner | `Tidebreak server on QNX 8.0.0`, threads at `SCHED_FIFO` 20 and 9, `connecting to relay` |
| Server console | `tick 20 Hz`, `overrun 0` |
| Replay | Stop the server, run `./tide_server --replay /tmp/match.rec`, expect `REPLAY OK` |
| QNX tools | `cat /dev/tidebreak` and `slog2info` filtered for tidebreak |
| Server options for load tests | `--sched` (fifo, sporadic or normal), `--prio N`, `--load THREADS` |

### B10. Tidebreak controls

| Single player | Key |
|---|---|
| Move | W A S D |
| Turn | Mouse (click to capture) or left and right arrows |
| Fire | Space or click |
| Use or hold (doors, valves, consoles, revive) | E |
| Sneak | Shift |
| Switch weapon, reload | Q, R |
| Torch, sonar | F, G |
| Camera: first person, third person, top | C |
| Layout: 3D with map, 3D only, 2D only, 3D beside 2D | V |
| Whole 2D map | M |
| Chat | T |
| Help, graphics quality, metrics, record CSV | F1, F2, F3, F4 |
| Start with bots, start without, lobby | 1, 2, L |
| Leave | F10 |

Two players on one keyboard (tick the box in the menu): player 1 uses W/S to move, A/D to turn, Space, E, Q, R, F, Shift. Player 2 uses Up/Down to move, Left/Right to turn, Enter to fire, `/` to use, `.` weapon, `,` reload, `;` torch, `'` sneak.

**Missions, in order:** collect 3 power cells, hold USE at the command console (6 s), hold USE at pump control (8 s), hold USE at the reactor (25 s, loud), kill the Warden, then everyone standing stays in the escape pod room for 3 s. Water floods the station; hold USE at a breach valve to seal it. The study guide in `tidebreak/docs/LEARN.md` explains zombie types, noise, light, doors and every rule.

---

## Letting other players join Tidebreak

Tidebreak takes up to 4 players across different laptops. The two-player checkbox only shares one keyboard.

| Who joins | Address they use | What is needed |
|---|---|---|
| Players on the same QNX system | `ws://127.0.0.1:8080#<code>` | Nothing |
| Players on the same Wi-Fi | `ws://<host-address>:8080#<code>` | Relay started with `--player-host 0.0.0.0`, and port 8080 reachable from the host PC into QEMU |
| Players on other networks | `wss://<random>.trycloudflare.com#<code>` | `cloudflared.exe tunnel --url http://localhost:8080` on Windows, with port 8080 reachable from Windows into QEMU |

Each player needs the Godot game (`tidebreak/client-godot`) and the address with the room code. The game refuses a server that does not report QNX.

Windows port proxy for the same Wi-Fi (PowerShell as Administrator):

```
netsh interface portproxy add v4tov4 listenaddress=0.0.0.0 listenport=8080 connectaddress=127.0.0.1 connectport=8080
New-NetFirewallRule -DisplayName "Tidebreak 8080" -Direction Inbound -Protocol TCP -LocalPort 8080 -Action Allow -Profile Private
```

Remove them when finished:

```
netsh interface portproxy delete v4tov4 listenaddress=0.0.0.0 listenport=8080
Remove-NetFirewallRule -DisplayName "Tidebreak 8080"
```

Do not forward port 8080 on your router: the game uses plain `ws://`, which would put an unencrypted port on the open internet. Never expose port 5000 at all; only the relay talks to it.

## Metrics reference

Game client (F3 cycles compact, full with graphs, and hidden; F4 records a CSV on the player's computer):

| Metric | How it is measured |
|---|---|
| FPS, frame time, 1% low | Godot frame times; 1% low is 1000 divided by the 99th-percentile frame time of the last 300 frames |
| Ping, jitter, p95 | Timestamp sent through relay and QNX and back every 0.5 s; jitter is the smoothed change between pings |
| Relay part, QNX part | Ping answered by the relay alone, and the difference to the full ping |
| Input to update | Time from sending an input until a snapshot that includes it arrives |
| Updates per second, gap, missed | Snapshots received and gaps in the tick number |
| Bandwidth, snapshot size | Counted in the client |

QNX server (printed every 2 seconds, and written to `/tmp/metrics.csv`):

| Metric | How it is measured |
|---|---|
| Tick rate | Ticks completed in the last report |
| Tick jitter, p99, max | How far the time between wake-ups is from 50 ms |
| Tick work, % of budget | Wake-up to finished tick, against 50 ms |
| Input wait | Time an event sat in the queue before its tick |
| Late | Ticks that woke more than 5 ms after their time |
| Overrun | Ticks that finished after the next tick was due |
| Dropped | Events lost because the queue was full |
| CPU | CPU time of the server process |

## QNX features used

| Feature | Purpose |
|---|---|
| Timer that sends a pulse, `MsgReceivePulse` on a private channel | Steady 50 ms tick on the monotonic clock |
| `TimerTimeout` | The wait cannot hang if the timer stops |
| `SCHED_FIFO`, optional `SCHED_SPORADIC` | Thread priorities for receive, tick, status and telemetry |
| Priority-inheritance mutex | Prevents priority inversion |
| `MsgSendPulse` to a telemetry thread | File and console output happen outside the tick thread |
| Resource manager (`/dev/deepsea`, `/dev/tidebreak`) | `cat` shows live server state |
| `slog2` | Match events in the QNX system log |
| `TraceEvent` | Tick begin, end and late ticks in the Momentics System Profiler |

## Determinism and replay

The same seed and the same events in the same ticks give exactly the same game. The server uses only integer math, one seeded random generator, events applied at tick boundaries in player-slot order, and time counted in ticks. Every tick it hashes the whole game state (FNV-1a, a checksum, not a security feature) and records inputs to `/tmp/match.rec`. `--replay /tmp/match.rec` runs the match again and prints `REPLAY OK`, or the first tick where the state differs. Network delay itself is not deterministic; what is deterministic is what the server does with each input.

## Troubleshooting

| Problem | Cause | Fix |
|---|---|---|
| Link error when building a server | Missing libraries | Add `-lsocket -lslog2` |
| Relay does not print `QNX game server connected` | Wrong address or firewall | Use the VMnet8 address (hybrid) or `127.0.0.1` (self-contained); allow TCP 5000 from the VM in Windows Firewall |
| Relay crashes with `Stop argument for islice()` on QNX | Python 3.14 on QNX reports no IO vector limit | Use the `relay.py` in this repository |
| Late and overrun counters climb by 20 every second after one stall | Tick schedule stayed one period behind | Use the `rt_qnx.c` in this repository and check the counters stop climbing |
| `Invalid project path` starting Godot | Wrong folder name | Use `~/tidebreak/client-godot` |
| 3D is 1 to 4 FPS in the VM | No graphics card in the VM | 2D only (V), low graphics (F2), or run the client on Windows |
| Ping shows hundreds of ms on `127.0.0.1` | Network is read once per frame | Compare ping at similar FPS |
| Mouse stuck in the QEMU window | QEMU mouse grab | Ctrl+Alt+G; steer with the arrow keys |
| Old relay still holding the port | Previous run not stopped | `slay -f python3` in QNX, or close the old relay on Windows |
| Game says the server must be running | No QNX server answered | Start the server first; the client leaves servers that do not report QNX |

## Security

- The server needs a secret of at least 12 characters to connect to the relay, and players need the room code (checked in constant time).
- Messages are limited to 1024 bytes and 70 per second; chat is filtered and rate limited.
- The server clamps movement values, and each player receives only the information they should see.
- Port 5000 and plain `ws://` are not encrypted. Use plain `ws://` only on your own machine or a trusted network, and use the Cloudflare `wss://` link for other networks.
- The Godot clients write only the optional metrics CSV (F4).
- No system is completely safe; these steps reduce risk.

## Demo videos

Screen recordings of both setups: [Google Drive folder](https://drive.google.com/drive/folders/1iwBZIj82GnWxS2LbFrhwQdv_Q8F_27b8?usp=drive_link)

- `Hybrid.mp4`: Deep Sea Saboteur with the QNX server in VMware.
- `self-contained.mp4`: Tidebreak running inside QNX.

## Future upgrades

- Rebuild `tide_server` with the updated `server/rt_qnx.c` on QNX and confirm the late and overrun counters stop climbing after a long stall.
- Test Tidebreak with several players over LAN and over a Cloudflare tunnel.
- Run Tidebreak in a VMware QNX VM as well as in QEMU.
- Make Tidebreak start in 2D on QNX by default, since 3D is slow under software rendering.
- Add TLS between the relay and the QNX server.

## Licences

Godot Engine is MIT licensed ([godotengine.org/license](https://godotengine.org/license)). QNX SDP and the QNX images are used under QNX's non-commercial licence and are not included here. Cloudflare's `cloudflared` is a separate download.
