"""Headless players that stress the server and measure what a real client would see."""
import argparse, asyncio, csv, json, random, statistics, time
from websockets.asyncio.client import connect


def pct(values, p):
    ordered = sorted(values)
    return ordered[int(p * (len(ordered) - 1))] if ordered else 0.0


async def bot(index, args, results):
    r = {"name": f"Load{index + 1}", "rtt": [], "relay": [], "gap": [], "snaps": 0, "lost": 0,
         "sent": 0, "srv": None, "error": ""}
    results.append(r)
    try:
        async with connect(args.url, max_size=65536) as ws:
            await ws.send(json.dumps({"room": args.room, "name": r["name"]}))
            state = {}

            async def receive():
                last_tick = last_time = None
                async for raw in ws:
                    m = json.loads(raw)
                    now = time.perf_counter()
                    if m["t"] == "pong":
                        r["rtt"].append(now * 1000 - m["n"] / 1000)
                    elif m["t"] == "rpong":
                        r["relay"].append(now * 1000 - m["n"] / 1000)
                    elif m["t"] == "srv":
                        r["srv"] = m
                    elif m["t"] == "full":
                        raise RuntimeError("room full")
                    elif m["t"] == "s":
                        if last_tick is not None:
                            r["lost"] += max(0, m["k"] - last_tick - 1)
                            r["gap"].append((now - last_time) * 1000)
                        last_tick, last_time = m["k"], now
                        r["snaps"] += 1
                        state.update(m)

            rx = asyncio.create_task(receive())
            end = time.perf_counter() + args.seconds
            nxt, seq, x, y, act = time.perf_counter(), 0, 0, 0, 0
            started = False
            while time.perf_counter() < end and not rx.done():
                if seq % max(1, int(args.rate)) == 0:
                    x, y = random.choice((-1, 0, 1)), random.choice((-1, 0, 1))
                    act = random.choice((0, 0, 1))
                    await ws.send(json.dumps({"t": "chat", "m": "load check"})) if random.random() < .05 else None
                seq += 1
                await ws.send(json.dumps({"t": "in", "s": seq, "x": x, "y": y, "a": act}))
                r["sent"] += 1
                if seq % max(1, int(args.rate / 2)) == 0:
                    await ws.send(json.dumps({"t": "ping", "n": int(time.perf_counter() * 1e6)}))
                    await ws.send(json.dumps({"t": "rping", "n": int(time.perf_counter() * 1e6)}))
                if seq % int(args.rate + .5) == 0 and r["rtt"]:
                    await ws.send(json.dumps({"t": "report", "ping": int(r["rtt"][-1]), "jit": 0, "fps": 0}))
                if args.start and not started and seq > args.rate * 3 and state.get("ph") == 0 \
                        and state["me"]["slot"] == state["host"]:
                    await ws.send(json.dumps({"t": "cmd", "c": 1, "v": -1}))
                    started = True
                nxt += 1 / args.rate
                await asyncio.sleep(max(0, nxt - time.perf_counter()))
            if rx.done():
                rx.result()
            rx.cancel()
    except Exception as e:
        r["error"] = f"{type(e).__name__}: {e}"


async def main(args):
    results, tasks = [], []
    for i in range(args.players):
        tasks.append(asyncio.create_task(bot(i, args, results)))
        await asyncio.sleep(0.2)
    await asyncio.gather(*tasks)
    print(f"\n{'player':8} {'sent':>6} {'snaps':>6} {'lost':>5} {'rtt med':>8} {'rtt p95':>8} "
          f"{'rtt max':>8} {'gap p95':>8} {'jitter':>7} {'to relay':>8}")
    rows = []
    for r in results:
        jitter = statistics.pstdev(r["gap"]) if len(r["gap"]) > 1 else 0.0
        row = [r["name"], r["sent"], r["snaps"], r["lost"],
               round(statistics.median(r["rtt"]), 2) if r["rtt"] else 0,
               round(pct(r["rtt"], .95), 2), round(max(r["rtt"], default=0), 2),
               round(pct(r["gap"], .95), 2), round(jitter, 2),
               round(statistics.median(r["relay"]), 2) if r["relay"] else 0, args.label]
        rows.append(row)
        print("{:8} {:6} {:6} {:5} {:8} {:8} {:8} {:8} {:7} {:8}".format(*row[:10]))
        if r["error"]:
            print("   error:", r["error"])
    server = next((r["srv"] for r in results if r["srv"]), None)
    if server:
        print("\nlast server report:", {k: v for k, v in server.items() if k != "t"})
    with open(args.out, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["player", "sent", "snapshots", "lost", "rtt_median_ms", "rtt_p95_ms",
                    "rtt_max_ms", "gap_p95_ms", "snapshot_jitter_ms", "relay_rtt_median_ms", "path"])
        w.writerows(rows)
    print("saved", args.out)


p = argparse.ArgumentParser()
p.add_argument("--url", default="ws://127.0.0.1:8080")
p.add_argument("--room", required=True)
p.add_argument("--players", type=int, default=8, help="1-8")
p.add_argument("--seconds", type=float, default=60)
p.add_argument("--rate", type=float, default=20, help="inputs per second per player (max 60)")
p.add_argument("--label", default="local", help="network path name for the case study")
p.add_argument("--start", action="store_true", help="host bot starts a match")
p.add_argument("--out", default="load_results.csv")
a = p.parse_args()
a.rate = min(max(a.rate, 1), 60)
asyncio.run(main(a))
