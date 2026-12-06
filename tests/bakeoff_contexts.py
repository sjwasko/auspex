# Builds the four AI bake-off contexts (tests/diagnose_cli) from a COPY of the
# history and a live agent sample of sw-nimo. Usage: bakeoff_contexts.py h.db live.jsonl outdir
import json, sqlite3, sys, time, datetime as dt

db, live_path, out = sys.argv[1:4]
con = sqlite3.connect(db)
L = [json.loads(l) for l in open(live_path)]
hello, sample = L[0], L[-1]
GPU = 1  # sw-nimo
COLS = ["busy", "power", "gfx_power", "temp", "cpu", "mem_gib", "throttled"]

def ts(s):
    return int(dt.datetime.strptime(s, "%Y-%m-%d %H:%M:%S").timestamp())

def rows(a, b):
    q = "select t, %s, top_proc from s1 where gpu=? and t>=? and t<=? order by t" % ", ".join(COLS)
    return con.execute(q, (GPU, a, b)).fetchall()

def window(a, b, step=10):
    series = {c: [] for c in COLS}
    rs = rows(a, b)
    for s in range(a, b + 1, step):
        bucket = [r for r in rs if s <= r[0] < s + step]
        for i, c in enumerate(COLS):
            v = [r[1 + i] for r in bucket if r[1 + i] is not None]
            series[c].append(round(sum(v) / len(v), 2) if v else None)
    return {"from": a, "to": b, "step": step, "series": series}

def summary(a, b, reasons):
    rs = rows(a, b)
    col = lambda c: [r[1 + COLS.index(c)] for r in rs if r[1 + COLS.index(c)] is not None]
    avg = lambda v: round(sum(v) / len(v), 1) if v else None
    top = {}
    for r in rs:
        if r[-1]:
            top[r[-1]] = top.get(r[-1], 0) + 1
    thr = sum(col("throttled"))
    return {"seconds": len(rs), "busy_avg": avg(col("busy")), "busy_max": max(col("busy"), default=None),
            "power_avg": avg(col("power")), "power_max": max(col("power"), default=None),
            "energy_j": round(sum(col("power"))), "temp_max": max(col("temp"), default=None), "throttled_s": thr,
            "top": [{"name": k, "seconds": v} for k, v in sorted(top.items(), key=lambda x: -x[1])[:6]],
            "throttled_by_reason": [{"reason": r, "seconds": round(thr * share)} for r, share in reasons]}

def episode_run(a, b, gap=30):
    """Longest run of throttled seconds in [a, b], merging gaps <= gap s."""
    on = [r[0] for r in rows(a, b) if r[COLS.index("throttled") + 1]]
    runs, bursts = [], 0
    for t in on:
        if runs and t - runs[-1][1] <= gap:
            if t - runs[-1][1] > 1:
                runs[-1][2] += 1
            runs[-1][1] = t
        else:
            runs.append([t, t, 1])
    return max(runs, key=lambda r: r[1] - r[0])

host = {"name": "sw-nimo", "cpu_model": hello["cpu_model"], "threads": hello["threads"], "kernel": hello["kernel"],
        "gpu": {k: hello["gpu"].get(k) for k in ("name", "vendor", "unified", "max_mhz", "mem_peak_gbs")},
        "memory": {k: sample["memory"][k] for k in ("total", "swap_total", "gtt_total", "vram_total")},
        "throttle_kinds": hello["gpu"]["throttle_kinds"]}
g = sample["gpu"]
live = {"cpu": {k: sample["cpu"].get(k) for k in ("util", "temp_c", "load", "running", "tasks")},
        "gpu": {k: g.get(k) for k in ("busy", "mhz", "temp_c", "temp_gfx_c", "temp_soc_c", "socket_w", "apu_w", "gfx_w", "cores_w", "dram_pct")},
        "memory": sample["memory"], "throttling": sample["throttling"]}
procs = sorted(sample["processes"], key=lambda p: -(p.get("rss") or 0))[:12]
processes = [{"pid": p["pid"], "name": p["name"], "cmd": p.get("cmd"), "gpu": p.get("gpu"), "cpu": p.get("cpu"),
              "mem": p.get("rss")} for p in procs]

def context(ep, a, b, reasons, live=live):
    ep["key"] = "%s|%s|%s|%d" % (ep["host"], ep["kind"], ep["reason"], ep["start"] // 1000)
    return {"episode": ep, "host": host, "live": live, "processes": processes,
            "window": window(a - 300, b + 300), "summary": summary(a, b, reasons)}

def peak(a, b, c):
    return max(r[1 + COLS.index(c)] or 0 for r in rows(a, b))

out_files = {}
# (a) Thermal (CPU): the CPU-bound stretch on Dec 5, 10:40 PM. The 0.0.2
# history has no per-reason or CPU-temperature columns; the reason and the
# CPU peak are set for the scenario, the series are real.
s, e, bursts = episode_run(ts("2026-12-05 22:38:00"), ts("2026-12-05 22:52:00"))
out_files["a-thermal-cpu"] = context({"host": "sw-nimo", "kind": "throttle", "category": "thermal", "severity": "critical",
    "reason": "Thermal (CPU)", "start": s * 1000, "end": e * 1000, "active": False, "bursts": bursts,
    "peakCpuTemp": 99.6, "peakGpuTemp": peak(s, e, "temp"), "peakWatts": peak(s, e, "power"), "top": "python"},
    s, e, [("Thermal (CPU)", 0.8), ("Power (sustained)", 0.2)])
# (b) Power (fast) bursts under the LLM server at 4:30-4:50 AM.
s, e, bursts = episode_run(ts("2026-12-06 04:30:00"), ts("2026-12-06 04:50:00"))
out_files["b-power-fast"] = context({"host": "sw-nimo", "kind": "throttle", "category": "power", "severity": "info",
    "reason": "Power (fast)", "start": s * 1000, "end": e * 1000, "active": False, "bursts": bursts,
    "peakGpuTemp": peak(s, e, "temp"), "peakWatts": peak(s, e, "power"), "top": ".gufo-wrapped (llama-server)"},
    s, e, [("Power (fast)", 0.85), ("Power (slow)", 0.15)])
# (c) Swap over 1 GiB with a large GTT: today's live numbers, still active.
b = con.execute("select max(t) from s1 where gpu=?", (GPU,)).fetchone()[0]
s = b - 540
out_files["c-swap-gtt"] = context({"host": "sw-nimo", "kind": "swap", "category": "memory", "severity": "warn",
    "reason": "Swap", "value": sample["memory"]["swap_used"], "start": s * 1000, "end": 0, "active": True, "bursts": 1,
    "top": ".gufo-wrapped (llama-server)"}, s, b, [])
# (d) Link drop: sw-nimo's data stops for 61 s at 9:52 AM (every host's did).
s, e = ts("2026-12-06 09:52:13"), ts("2026-12-06 09:53:13")
out_files["d-link-drop"] = context({"host": "sw-nimo", "kind": "link", "category": "link", "severity": "warn",
    "reason": "Disconnected", "start": s * 1000, "end": e * 1000, "active": False, "bursts": 1}, s, e, [])
for name, ctx in out_files.items():
    json.dump(ctx, open("%s/%s.json" % (out, name), "w"), indent=1)
    ep = ctx["episode"]
    print(name, ep["reason"], time.strftime("%b %d %I:%M:%S %p", time.localtime(ep["start"] / 1000)),
          "len", ((ep["end"] or b * 1000) - ep["start"]) // 1000, "s bursts", ep["bursts"], "sum", {k: ctx["summary"][k] for k in ("power_avg", "power_max", "busy_avg", "temp_max", "throttled_s")})
