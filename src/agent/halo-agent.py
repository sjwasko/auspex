#!/usr/bin/env python3
"""halo-agent: samples CPU, GPU, NPU, memory, disk and network once a second
and prints one JSON object per line on stdout.

The halo viewer pipes this script to `python3 -u -` over SSH, so the machine
being watched needs nothing installed beyond a stock Python 3.8+. It reads only
/proc and /sys, needs no root, and uses only the standard library.

The first line is {"type": "hello", ...} with facts that never change; every
line after it is {"type": "sample", ...}. Anything that cannot be read is
reported as null rather than guessed, so the viewer can say what is missing.
"""

import ctypes as C
import glob
import json
import os
import re
import socket
import sys
import time

INTERVAL = float(os.environ.get("HALO_INTERVAL", "1.0"))
TICKS = os.sysconf("SC_CLK_TCK")
PAGE = os.sysconf("SC_PAGE_SIZE")
UID = os.getuid()


def read(path, default=None):
    try:
        with open(path, "rb") as f:
            return f.read().decode("utf-8", "replace").strip()
    except OSError:
        return default


def read_int(path, default=None):
    value = read(path)
    try:
        return int(value.split()[0]) if value else default
    except ValueError:
        return default


def parse_cpu_list(text):
    """Turns "0-7,16-23" into [0..7, 16..23]."""
    cpus = []
    for part in (text or "").split(","):
        if "-" in part:
            a, b = part.split("-")
            cpus.extend(range(int(a), int(b) + 1))
        elif part:
            cpus.append(int(part))
    return cpus


# ---------------------------------------------------------------- AMD metrics

U16, U32, U64 = C.c_uint16, C.c_uint32, C.c_uint64


class GpuMetricsV3(C.Structure):
    """struct gpu_metrics_v3_0 from the kernel's kgd_pp_interface.h, used by
    Strix Point and Strix Halo APUs. It carries what the plain sysfs files
    lack: NPU and media engine activity, per-core power and clocks, memory
    bandwidth, and the throttle residency counters."""

    _fields_ = [
        ("structure_size", U16), ("format_revision", C.c_uint8), ("content_revision", C.c_uint8),
        ("temperature_gfx", U16), ("temperature_soc", U16), ("temperature_core", U16 * 16),
        ("temperature_skin", U16),
        ("average_gfx_activity", U16), ("average_vcn_activity", U16),
        ("average_ipu_activity", U16 * 8), ("average_core_c0_activity", U16 * 16),
        ("average_dram_reads", U16), ("average_dram_writes", U16),
        ("average_ipu_reads", U16), ("average_ipu_writes", U16),
        ("system_clock_counter", U64),
        ("average_socket_power", U32), ("average_ipu_power", U16), ("average_apu_power", U32),
        ("average_gfx_power", U32), ("average_dgpu_power", U32), ("average_all_core_power", U32),
        ("average_core_power", U16 * 16), ("average_sys_power", U16),
        ("stapm_power_limit", U16), ("current_stapm_power_limit", U16),
        ("average_gfxclk_frequency", U16), ("average_socclk_frequency", U16),
        ("average_vpeclk_frequency", U16), ("average_ipuclk_frequency", U16),
        ("average_fclk_frequency", U16), ("average_vclk_frequency", U16),
        ("average_uclk_frequency", U16), ("average_mpipu_frequency", U16),
        ("current_coreclk", U16 * 16), ("current_core_maxfreq", U16), ("current_gfx_maxfreq", U16),
        ("throttle_residency_prochot", U32), ("throttle_residency_spl", U32),
        ("throttle_residency_fppt", U32), ("throttle_residency_sppt", U32),
        ("throttle_residency_thm_core", U32), ("throttle_residency_thm_gfx", U32),
        ("throttle_residency_thm_soc", U32), ("time_filter_alphavalue", U32),
    ]


THROTTLES = [
    ("prochot", "PROCHOT"), ("spl", "Power (sustained)"), ("fppt", "Power (fast)"),
    ("sppt", "Power (slow)"), ("thm_core", "Thermal (CPU)"), ("thm_gfx", "Thermal (GPU)"),
    ("thm_soc", "Thermal (SoC)"),
]


def read_gpu_metrics(path):
    try:
        with open(path, "rb") as f:
            raw = f.read()
    except OSError:
        return None
    if len(raw) < 4 or raw[2] != 3 or len(raw) < C.sizeof(GpuMetricsV3):
        return None
    return GpuMetricsV3.from_buffer_copy(raw[:C.sizeof(GpuMetricsV3)])


def valid(value, limit=0xFFFF):
    """The SMU reports a field it does not support as all ones."""
    return None if value in (limit, 0xFFFFFFFF) else value


# ---------------------------------------------------------------- discovery

def find_hwmon(name):
    for d in glob.glob("/sys/class/hwmon/hwmon*"):
        if read(d + "/name") == name:
            return d
    return None


def find_gpu():
    for card in sorted(glob.glob("/sys/class/drm/card[0-9]*/device")):
        if os.path.exists(card + "/gpu_busy_percent"):
            return os.path.realpath(card)
    return None


def cpu_model():
    for line in (read("/proc/cpuinfo") or "").splitlines():
        if line.startswith("model name"):
            return line.split(":", 1)[1].strip()
    return None


def cpu_groups():
    """CPUs that share an L3 cache: one group per CCD on Zen."""
    groups = []
    for cpu in sorted(glob.glob("/sys/devices/system/cpu/cpu[0-9]*"), key=lambda p: int(p.rsplit("cpu", 1)[1])):
        members = parse_cpu_list(read(cpu + "/cache/index3/shared_cpu_list"))
        if members and members not in groups:
            groups.append(members)
    return groups


def dpm_levels(gpu, name):
    """The clock steps the driver can pick, e.g. [600, 1100, 2900]."""
    return sorted({int(m) for m in re.findall(r"(\d+)\s*[Mm]hz", read(gpu + "/pp_dpm_" + name, ""))})


def max_sclk(gpu):
    clocks = dpm_levels(gpu, "sclk")
    return max(clocks) if clocks else None


def physical_cores(groups):
    """One entry per physical core with its SMT threads and CCD. The SMU's
    per-core arrays in gpu_metrics are indexed by this core id."""
    cores = {}
    for cpu in glob.glob("/sys/devices/system/cpu/cpu[0-9]*"):
        n = int(cpu.rsplit("cpu", 1)[1])
        core = read_int(cpu + "/topology/core_id")
        if core is None:
            continue
        cores.setdefault(core, []).append(n)
    out = []
    for core in sorted(cores):
        threads = sorted(cores[core])
        ccd = next((i for i, g in enumerate(groups) if threads[0] in g), 0)
        out.append({"id": core, "threads": threads, "ccd": ccd})
    return out


def root_disk():
    """The whole disk that holds /, e.g. nvme0n1 for /dev/nvme0n1p2."""
    try:
        st = os.stat("/")
        dev = "%d:%d" % (os.major(st.st_dev), os.minor(st.st_dev))
        for block in glob.glob("/sys/class/block/*"):
            if read(block + "/dev") == dev:
                real = os.path.realpath(block)
                # A partition's sysfs directory sits inside its disk's.
                if os.path.exists(real + "/partition"):
                    real = os.path.dirname(real)
                return os.path.basename(real)
    except OSError:
        pass
    return None


VIRTUAL_NET = re.compile(r"^(lo|docker\d*|br-.*|veth.*|virbr.*|vnet.*|cni.*|flannel.*|podman.*)$")
VIRTUAL_DISK = re.compile(r"^(loop|ram|zram|sr|fd)\d*")


# ---------------------------------------------------------------- sampling

class Agent:
    def __init__(self):
        self.gpu = find_gpu()
        self.gpu_hwmon = None
        if self.gpu:
            mons = glob.glob(self.gpu + "/hwmon/hwmon*")
            self.gpu_hwmon = mons[0] if mons else None
        self.cpu_hwmon = find_hwmon("k10temp") or find_hwmon("coretemp")
        self.npu = next(iter(glob.glob("/sys/class/accel/accel*/device")), None)
        self.groups = cpu_groups()
        self.disk = root_disk()
        self.cores = physical_cores(self.groups)
        self.prev = {}
        self.prev_time = None

    def hello(self):
        model = cpu_model()
        gpu_name = None
        if model:
            m = re.search(r"w/\s*(Radeon.*)$", model)
            gpu_name = m.group(1).strip() if m else None
        if self.gpu and not gpu_name:
            gpu_name = read(self.gpu + "/product_name") or "AMD GPU"
        return {
            "type": "hello",
            "version": 1,
            "host": socket.gethostname(),
            "kernel": os.uname().release,
            "cpu_model": model,
            "threads": os.cpu_count(),
            "ccds": self.groups,
            "cpu_max_mhz": (read_int("/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq") or 0) // 1000 or None,
            "gpu_name": gpu_name,
            "gpu_max_mhz": max_sclk(self.gpu) if self.gpu else None,
            "cores": physical_cores(self.groups),
            "cpu_min_mhz": (read_int("/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_min_freq") or 0) // 1000 or None,
            "cpu_driver": read("/sys/devices/system/cpu/cpu0/cpufreq/scaling_driver"),
            "cpu_governor": read("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"),
            "cpu_epp": read("/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference"),
            "l3": read("/sys/devices/system/cpu/cpu0/cache/index3/size"),
            "virtualization": "svm" in (read("/proc/cpuinfo") or "") or "vmx" in (read("/proc/cpuinfo") or ""),
            "dpm": {name: dpm_levels(self.gpu, name) for name in ("sclk", "mclk", "fclk", "socclk")} if self.gpu else {},
            "npu": bool(self.npu),
            "interval": INTERVAL,
        }

    def delta(self, key, value):
        old = self.prev.get(key)
        self.prev[key] = value
        return None if old is None else value - old

    # -- CPU
    def cpu(self, dt, metrics=None):
        threads, kernel, total, split = [], [], None, None
        for line in (read("/proc/stat") or "").splitlines():
            if not line.startswith("cpu"):
                break
            name, *fields = line.split()
            fields = [int(x) for x in fields[:8]]
            idle = fields[3] + fields[4]
            busy = sum(fields) - idle
            d_busy = self.delta(("cpu", name, "busy"), busy)
            d_idle = self.delta(("cpu", name, "idle"), idle)
            util = None
            if d_busy is not None and d_busy + d_idle > 0:
                util = round(100.0 * d_busy / (d_busy + d_idle), 1)
            # Kernel time (system, irq, softirq): TMOG's red line.
            d_sys = self.delta(("cpu", name, "sys"), fields[2] + fields[5] + fields[6])
            sys_share = None
            if d_sys is not None and d_busy is not None and d_busy + d_idle > 0:
                sys_share = round(100.0 * d_sys / (d_busy + d_idle), 1)
            if name == "cpu":
                total = util
                # user+nice, system, iowait, irq+softirq as shares of all time.
                parts = {"user": fields[0] + fields[1], "system": fields[2], "iowait": fields[4],
                         "irq": fields[5] + fields[6]}
                deltas = {k: self.delta(("cpusplit", k), v) for k, v in parts.items()}
                span = (d_busy or 0) + (d_idle or 0)
                if span > 0 and None not in deltas.values():
                    split = {k: round(100.0 * v / span, 1) for k, v in deltas.items()}
            else:
                threads.append(util)
                kernel.append(sys_share)
        freqs = [read_int("/sys/devices/system/cpu/cpu%d/cpufreq/scaling_cur_freq" % i) for i in range(len(threads))]
        ccd_mhz = []
        for group in self.groups:
            values = [freqs[i] for i in group if i < len(freqs) and freqs[i]]
            ccd_mhz.append(round(sum(values) / len(values) / 1000) if values else None)
        loadavg = (read("/proc/loadavg") or "0 0 0 0/0").split()
        running, tasks = (loadavg[3].split("/") + ["0"])[:2]
        temp = read_int(self.cpu_hwmon + "/temp1_input") if self.cpu_hwmon else None
        rates = {}
        for line in (read("/proc/stat") or "").splitlines():
            key, _, rest = line.partition(" ")
            if key in ("ctxt", "intr"):
                d = self.delta(("rate", key), int(rest.split()[0]))
                rates[key] = round(d / dt) if d is not None and dt else None
            elif key == "procs_blocked":
                rates["blocked"] = int(rest)
        core_mhz = core_power = core_active = None
        if metrics:
            n = len(self.cores) or 16
            core_mhz = [valid(v) for v in list(metrics.current_coreclk)[:n]]
            core_power = [round(v / 1000, 2) if valid(v) is not None else None for v in list(metrics.average_core_power)[:n]]
            core_active = [valid(v) for v in list(metrics.average_core_c0_activity)[:n]]
        return {
            "split": split,
            "threads_kernel": kernel,
            "thread_mhz": [round(f / 1000) if f else None for f in freqs],
            "ctxt_s": rates.get("ctxt"),
            "intr_s": rates.get("intr"),
            "blocked": rates.get("blocked"),
            "core_mhz": core_mhz,
            "core_w": core_power,
            "core_c0": core_active,
            "util": total,
            "threads": threads,
            "ccd_mhz": ccd_mhz,
            "temp_c": round(temp / 1000, 1) if temp else None,
            "load": [float(x) for x in loadavg[:3]],
            "running": int(running),
            "tasks": int(tasks),
        }

    # -- GPU, NPU, power and throttling
    def gpu_block(self, metrics):
        if not self.gpu:
            return None
        h = self.gpu_hwmon
        freq = read_int(h + "/freq1_input") if h else None
        temp = read_int(h + "/temp1_input") if h else None
        power = read_int(h + "/power1_average") if h else None
        if power is None and h:
            power = read_int(h + "/power1_input")
        cap = read_int(h + "/power1_cap") if h else None
        out = {
            "busy": read_int(self.gpu + "/gpu_busy_percent"),
            "mhz": round(freq / 1e6) if freq else None,
            "temp_c": round(temp / 1000, 1) if temp else None,
            "socket_w": round(power / 1e6, 1) if power else None,
            "cap_w": round(cap / 1e6) if cap else None,
            "gfx_w": None, "cores_w": None, "media": None,
            "dram_read_mbs": None, "dram_write_mbs": None,
        }
        if metrics:
            out["gfx_w"] = round(metrics.average_gfx_power / 1000, 1) if valid(metrics.average_gfx_power, 0xFFFFFFFF) is not None else None
            out["cores_w"] = round(metrics.average_all_core_power / 1000, 1) if valid(metrics.average_all_core_power, 0xFFFFFFFF) is not None else None
            out["media"] = valid(metrics.average_vcn_activity)
            out["dram_read_mbs"] = valid(metrics.average_dram_reads)
            out["dram_write_mbs"] = valid(metrics.average_dram_writes)
            out["apu_w"] = round(metrics.average_apu_power / 1000, 1) if valid(metrics.average_apu_power, 0xFFFFFFFF) is not None else None
            out["temp_gfx_c"] = round(metrics.temperature_gfx / 100, 1) if valid(metrics.temperature_gfx) else None
            out["temp_soc_c"] = round(metrics.temperature_soc / 100, 1) if valid(metrics.temperature_soc) else None
            out["clocks"] = {
                "gfx": valid(metrics.average_gfxclk_frequency),
                "uclk": valid(metrics.average_uclk_frequency),
                "fclk": valid(metrics.average_fclk_frequency),
                "soc": valid(metrics.average_socclk_frequency),
                "vclk": valid(metrics.average_vclk_frequency),
                "vpe": valid(metrics.average_vpeclk_frequency),
                "ipu": valid(metrics.average_ipuclk_frequency),
            }
        return out

    def npu_block(self, metrics):
        if not self.npu:
            return None
        state = read(self.npu + "/power_state")
        activity = power = None
        if metrics:
            columns = [valid(v) for v in metrics.average_ipu_activity]
            columns = [v for v in columns if v is not None]
            activity = max(columns) if columns else None
            power = valid(metrics.average_ipu_power)
            power = round(power / 1000, 1) if power is not None else None
        columns = [valid(v) for v in metrics.average_ipu_activity] if metrics else None
        return {"state": state, "awake": state == "D0", "activity": activity, "power_w": power,
                "columns": columns,
                "read_mbs": valid(metrics.average_ipu_reads) if metrics else None,
                "write_mbs": valid(metrics.average_ipu_writes) if metrics else None,
                "mhz": valid(metrics.average_ipuclk_frequency) if metrics else None}

    def throttling(self, metrics):
        if not metrics:
            return None
        active = []
        for field, label in THROTTLES:
            d = self.delta(("throttle", field), getattr(metrics, "throttle_residency_" + field))
            if d and d > 0:
                active.append(label)
        return active

    # -- Memory
    def memory(self):
        info = {}
        for line in (read("/proc/meminfo") or "").splitlines():
            key, _, rest = line.partition(":")
            info[key] = int(rest.split()[0]) * 1024 if rest.split() else 0
        out = {
            "total": info.get("MemTotal"),
            "available": info.get("MemAvailable"),
            "cached": info.get("Cached", 0) + info.get("Buffers", 0) + info.get("SReclaimable", 0),
            "swap_total": info.get("SwapTotal"),
            "swap_used": info.get("SwapTotal", 0) - info.get("SwapFree", 0),
            "gtt_total": None, "gtt_used": None, "vram_total": None, "vram_used": None,
        }
        if self.gpu:
            for k in ("gtt_total", "gtt_used", "vram_total", "vram_used"):
                out[k] = read_int(self.gpu + "/mem_info_" + k)
        return out

    # -- Disks and network
    def disks(self, dt):
        out = []
        stats = read("/proc/diskstats") or ""
        for line in stats.splitlines():
            f = line.split()
            if len(f) < 14:
                continue
            name = f[2]
            if VIRTUAL_DISK.match(name) or not os.path.exists("/sys/block/" + name):
                continue
            rd, wr = int(f[5]) * 512, int(f[9]) * 512
            busy_ms = int(f[12])
            d_rd, d_wr = self.delta(("disk", name, "r"), rd), self.delta(("disk", name, "w"), wr)
            d_busy = self.delta(("disk", name, "busy"), busy_ms)
            out.append({
                "name": name,
                "read_bps": round(d_rd / dt) if d_rd is not None and dt else None,
                "write_bps": round(d_wr / dt) if d_wr is not None and dt else None,
                "active": min(100, round(d_busy / (dt * 10))) if d_busy is not None and dt else None,
                "root": name == self.disk,
            })
        out.sort(key=lambda d: (not d["root"], d["name"]))
        try:
            st = os.statvfs("/")
            usage = {"total": st.f_blocks * st.f_frsize, "used": (st.f_blocks - st.f_bfree) * st.f_frsize}
        except OSError:
            usage = None
        return out, usage

    def network(self, dt):
        out = []
        for line in (read("/proc/net/dev") or "").splitlines()[2:]:
            name, _, rest = line.partition(":")
            name = name.strip()
            if VIRTUAL_NET.match(name):
                continue
            f = rest.split()
            rx, tx = int(f[0]), int(f[8])
            d_rx, d_tx = self.delta(("net", name, "rx"), rx), self.delta(("net", name, "tx"), tx)
            out.append({
                "name": name,
                "rx_bps": round(d_rx / dt) if d_rx is not None and dt else None,
                "tx_bps": round(d_tx / dt) if d_tx is not None and dt else None,
            })
        out.sort(key=lambda n: -((n["rx_bps"] or 0) + (n["tx_bps"] or 0)))
        return out

    # -- Processes, with GPU memory and engine time from DRM fdinfo
    def gpu_clients(self, pid):
        """Sums GPU memory and engine time over the DRM clients a process
        holds. fdinfo is only readable for our own processes without root."""
        seen, mem, engines, split = set(), 0, {}, {"gtt": 0, "vram": 0}
        try:
            fds = os.listdir("/proc/%d/fd" % pid)
        except OSError:
            return None
        for fd in fds:
            try:
                target = os.readlink("/proc/%d/fd/%s" % (pid, fd))
            except OSError:
                continue
            if not target.startswith("/dev/dri/"):
                continue
            text = read("/proc/%d/fdinfo/%s" % (pid, fd)) or ""
            fields = dict(l.split(":", 1) for l in text.splitlines() if ":" in l)
            client = fields.get("drm-client-id", "").strip()
            if not client or client in seen:
                continue
            seen.add(client)
            for key in ("drm-memory-gtt", "drm-memory-vram"):
                if key in fields:
                    amount = int(fields[key].split()[0]) * 1024
                    mem += amount
                    split[key[11:]] += amount
            for key, value in fields.items():
                if key.startswith("drm-engine-") and not key.startswith("drm-engine-capacity"):
                    engines[key[11:]] = engines.get(key[11:], 0) + int(value.split()[0])
        return (mem, engines, split) if seen else None

    def processes(self, dt, uptime):
        procs = []
        live = set()
        for entry in os.listdir("/proc"):
            if not entry.isdigit():
                continue
            pid = int(entry)
            stat = read("/proc/%d/stat" % pid)
            if not stat:
                continue
            try:
                comm = stat[stat.index("(") + 1:stat.rindex(")")]
                f = stat[stat.rindex(")") + 2:].split()
                cpu_ticks = int(f[11]) + int(f[12])
                start = int(f[19])
                rss = int(f[21]) * PAGE
            except (ValueError, IndexError):
                continue
            live.add(pid)
            key = ("proc", pid, start)
            d = self.delta(key, cpu_ticks)
            cpu = round(100.0 * d / TICKS / dt / (os.cpu_count() or 1), 1) if d is not None and dt else 0.0
            procs.append({"pid": pid, "name": comm, "cpu": cpu, "rss": rss,
                          "runtime": round(uptime - start / TICKS), "gpu_mem": None, "gpu": None,
                          "engines": [], "_start": start})
        # Forget processes that exited, so the delta table cannot grow forever.
        for key in [k for k in self.prev if k[0] == "proc" and k[1] not in live]:
            del self.prev[key]

        own = [p for p in procs if self._owned(p["pid"])]
        for p in own:
            info = self.gpu_clients(p["pid"])
            if not info:
                continue
            mem, engines, split = info
            p["gpu_mem"] = mem
            p["gpu_gtt"] = split["gtt"]
            p["gpu_vram"] = split["vram"]
            busiest = 0.0
            for engine, ns in engines.items():
                d = self.delta(("eng", p["pid"], p["_start"], engine), ns)
                if d is not None and dt:
                    share = 100.0 * d / (dt * 1e9)
                    if share > 0.5:
                        p["engines"].append(engine)
                    if engine == "gfx" or engine.startswith("gfx"):
                        busiest = max(busiest, share)
            p["gpu"] = round(min(100.0, busiest), 1) if engines else None
        for key in [k for k in self.prev if k[0] == "eng" and k[1] not in live]:
            del self.prev[key]

        top = sorted(procs, key=lambda p: -p["cpu"])[:15]
        gpu_users = [p for p in procs if p["gpu_mem"]]
        chosen = {p["pid"]: p for p in top + gpu_users}
        result = sorted(chosen.values(), key=lambda p: (-(p["gpu"] or 0), -p["cpu"]))[:25]
        for p in result:
            p.pop("_start", None)
        return result, len(procs)

    @staticmethod
    def _owned(pid):
        try:
            return os.stat("/proc/%d" % pid).st_uid == UID
        except OSError:
            return False

    def sample(self):
        now = time.monotonic()
        dt = now - self.prev_time if self.prev_time else None
        self.prev_time = now
        uptime = float((read("/proc/uptime") or "0").split()[0])
        metrics = read_gpu_metrics(self.gpu + "/gpu_metrics") if self.gpu else None
        disks, usage = self.disks(dt)
        procs, count = self.processes(dt, uptime)
        return {
            "type": "sample",
            "time": time.time(),
            "uptime": uptime,
            "cpu": self.cpu(dt, metrics),
            "gpu": self.gpu_block(metrics),
            "npu": self.npu_block(metrics),
            "throttling": self.throttling(metrics),
            "memory": self.memory(),
            "disks": disks,
            "root_fs": usage,
            "net": self.network(dt),
            "processes": procs,
            "process_count": count,
        }


def main():
    agent = Agent()
    emit = lambda obj: sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n") or sys.stdout.flush()
    emit(agent.hello())
    agent.sample()  # primes the counters so the first real sample has rates
    next_tick = time.monotonic()
    while True:
        next_tick += INTERVAL
        time.sleep(max(0.0, next_tick - time.monotonic()))
        started = time.monotonic()
        sample = agent.sample()
        sample["cost_ms"] = round((time.monotonic() - started) * 1000, 1)
        emit(sample)


if __name__ == "__main__":
    try:
        main()
    except (BrokenPipeError, KeyboardInterrupt):
        pass
