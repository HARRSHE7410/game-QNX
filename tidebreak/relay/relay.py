"""Tidebreak relay: players (WebSocket) <-> QNX game server (TCP)."""
import argparse, asyncio, hmac, json, os, re, secrets, shutil, sys, time
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed

import asyncio.selector_events as _sel
if getattr(_sel, "SC_IOV_MAX", 1) is None or getattr(_sel, "SC_IOV_MAX", 1) <= 0:
    _sel.SC_IOV_MAX = 64  # QNX reports no limit; asyncio needs a positive number

MAX_BYTES, MAX_PLAYERS, MAX_RATE = 1024, 8, 70
players, ids = {}, iter(range(1, 10**9))
qnx, pending = None, 0


def to_qnx(line):
    if qnx and not qnx.is_closing():
        qnx.write((line + "\n").encode())


def num(msg, key, low=-1_000_000_000, high=10**15):
    value = msg.get(key, 0)
    if not isinstance(value, (int, float)):
        raise ValueError(key)
    return max(low, min(high, int(value)))


def clean_chat(text):
    return re.sub(r'[^ -~]|["\\]', "", str(text)).strip()[:100]


def translate(pid, msg):
    kind = msg.get("t")
    if kind == "chat":
        text = clean_chat(msg.get("m", ""))
        return f"T {pid} {text}" if text else None
    if kind == "in":
        return (f"I {pid} {num(msg, 's', 0, 2**30)} {num(msg, 'x', -100, 100)} {num(msg, 'y', -100, 100)} "
                f"{num(msg, 'h', 0, 359)} {num(msg, 'b', 0, 15)}")
    if kind == "cmd":
        return f"C {pid} {num(msg, 'c', 1, 6)} {num(msg, 'v', -1, 7)}"
    if kind == "ping":
        return f"P {pid} {num(msg, 'n', 0)}"
    if kind == "report":
        return f"R {pid} {num(msg, 'ping', 0, 99999)} {num(msg, 'jit', 0, 99999)} {num(msg, 'fps', 0, 9999)}"
    raise ValueError("unknown message")


async def writer_task(ws, outbox):
    try:
        while True:
            await ws.send(await outbox.get())
    except ConnectionClosed:
        pass


async def handle_qnx(reader, writer):
    global qnx
    mine = False
    try:
        hello = json.loads(await asyncio.wait_for(reader.readline(), 5))
        if not hmac.compare_digest(str(hello.get("auth", "")).encode(), SECRET.encode()) or qnx:
            print("QNX connection rejected (wrong secret, or one is already connected)")
            return
        qnx, mine = writer, True
        print("QNX game server connected")
        while line := await reader.readline():
            target, _, body = line.decode().rstrip("\n").partition(" ")
            player = players.get(int(target[1:]))
            if not player:
                continue
            ws, outbox = player
            if outbox.full():
                outbox.get_nowait()  # a slow player loses old data, others are unaffected
            outbox.put_nowait(body)
    except (ValueError, AttributeError, OSError, asyncio.TimeoutError) as e:
        print("QNX link error:", type(e).__name__)
    finally:
        if mine:
            qnx = None
            print("QNX game server disconnected")
            for ws, _ in list(players.values()):
                asyncio.create_task(ws.close(1012, "game server restarted"))
        writer.close()


async def handle_player(ws):
    global pending
    if pending + len(players) >= 2 * MAX_PLAYERS:
        return await ws.close(1013, "busy")
    pid = sender = None
    try:
        pending += 1
        try:
            join = json.loads(await asyncio.wait_for(ws.recv(), 5))
            ok = hmac.compare_digest(str(join.get("room", "")).encode(), ROOM.encode())
        finally:
            pending -= 1
        if not ok:
            await asyncio.sleep(2)
            return await ws.close(1008, "wrong room code")
        if not qnx:
            return await ws.close(1013, "game server offline")
        if len(players) >= MAX_PLAYERS:
            return await ws.close(1013, "room full")
        name = re.sub(r"[^A-Za-z0-9_]", "", str(join.get("name", "")))[:12] or "Survivor"
        pid = next(ids)
        outbox = asyncio.Queue(maxsize=40)
        players[pid] = (ws, outbox)
        sender = asyncio.create_task(writer_task(ws, outbox))
        to_qnx(f"J {pid} {name}")
        print(f"{name} connected ({len(players)} online)")
        start, count = time.monotonic(), 0
        last_chat = 0.0
        async for raw in ws:
            if time.monotonic() - start >= 1:
                start, count = time.monotonic(), 0
            count += 1
            if count > MAX_RATE:
                return await ws.close(1008, "too many messages")
            msg = json.loads(raw)
            if msg.get("t") == "rping":
                # answered here, so the game can split relay time from QNX time
                if not outbox.full():
                    outbox.put_nowait(json.dumps({"t": "rpong", "n": num(msg, "n", 0)}))
                continue
            if msg.get("t") == "chat":
                if time.monotonic() - last_chat < 0.7:
                    continue
                last_chat = time.monotonic()
            line = translate(pid, msg)
            if line:
                to_qnx(line)
    except (ValueError, AttributeError, OverflowError, OSError, asyncio.TimeoutError, ConnectionClosed):
        pass
    finally:
        if sender:
            sender.cancel()
        if players.pop(pid, None):
            to_qnx(f"L {pid}")
            print(f"player disconnected ({len(players)} online)")


async def run_tunnel(program):
    path = shutil.which(program) or (program if os.path.isfile(program) else None)
    if not path:
        print("cloudflared not found; give its location with --cloudflared")
        return
    process = await asyncio.create_subprocess_exec(
        path, "tunnel", "--url", "http://localhost:8080",
        stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.PIPE)
    try:
        shown = False
        while line := await process.stderr.readline():
            found = re.search(r"https://([a-z0-9-]+)\.trycloudflare\.com", line.decode(errors="ignore"))
            if found and not shown and found.group(1) != "api":
                shown = True
                print("\n  INVITE (send this to players):")
                print(f"  wss://{found.group(1)}.trycloudflare.com#{ROOM}\n", flush=True)
        print("tunnel closed")
    finally:
        if process.returncode is None:
            process.terminate()


async def main(args):
    tcp = await asyncio.start_server(handle_qnx, args.qnx_host, 5000, limit=32768)
    async with tcp, serve(handle_player, args.player_host, 8080, max_size=MAX_BYTES,
                          ping_interval=2.5, ping_timeout=5):
        print(f"Players: port 8080 on {args.player_host} | QNX: port 5000 on {args.qnx_host}")
        print("ROOM CODE:", ROOM, flush=True)
        tunnel = asyncio.create_task(run_tunnel(args.cloudflared)) if args.tunnel else None
        try:
            await asyncio.Future()
        finally:
            if tunnel:
                tunnel.cancel()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--qnx-host", required=True, help="address the game server connects to (127.0.0.1 when both run on QNX)")
    parser.add_argument("--player-host", default="127.0.0.1", help="0.0.0.0 for same-Wi-Fi play")
    parser.add_argument("--room", help="fixed room code (default: random)")
    SECRET = os.environ.get("QNX_SECRET", "")
    if len(SECRET) < 12:
        sys.exit("Set QNX_SECRET to at least 12 characters first.")
    parser.add_argument("--tunnel", action="store_true", help="start cloudflared and print an invite")
    parser.add_argument("--cloudflared", default="cloudflared", help="path to cloudflared")
    arguments = parser.parse_args()
    ROOM = arguments.room or secrets.token_hex(4)
    if len(ROOM) < 8:
        sys.exit("Room code needs at least 8 characters.")
    try:
        asyncio.run(main(arguments))
    except KeyboardInterrupt:
        pass
