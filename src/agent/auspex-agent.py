#!/usr/bin/env python3
"""auspex-agent: samples CPU, GPU, NPU, memory, disk and network once a second
and prints one JSON object per line on stdout.

The auspex viewer pipes this script to `python3 -u -` over SSH, so the machine
being watched needs nothing installed beyond a stock Python 3.8+. It asks a
llama.cpp server on this machine for its token counts, over loopback. On Linux
it otherwise reads only /proc and /sys; on a Mac, the Mach kernel, the I/O Registry and a
few stock tools (ps, ioreg, netstat). It needs no root and uses only the
standard library.

The first line is {"type": "hello", ...} with facts that never change; every
line after it is {"type": "sample", ...}. Anything that cannot be read is
reported as null rather than guessed, so the viewer can say what is missing.
"""

import ctypes as C
import glob
import http.client
import json
import os
import re
import socket
import sys
import threading
import time

def _interval():
    # 0 or nan would spin the watched host's CPU; keep it sensible.
    try:
        value = float(os.environ.get("AUSPEX_INTERVAL", "1.0"))
    except ValueError:
        return 1.0
    return min(60.0, max(0.2, value)) if value == value else 1.0


INTERVAL = _interval()
TICKS = os.sysconf("SC_CLK_TCK")
PAGE = os.sysconf("SC_PAGE_SIZE")
UID = os.getuid()
# Run through sudo when the user gives the window a password for this host:
# then root-only counters (RAPL, other users' GPU use, powermetrics) open up.
ROOT = os.geteuid() == 0


def read(path, default=None):
    try:
        with open(path, "rb") as f:
            data = f.read()
        # A sensor that is powered off can answer EAGAIN, which a buffered
        # read reports as None rather than raising.
        return data.decode("utf-8", "replace").strip() if data is not None else default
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


def gpu_busy(gpu):
    """GPU busy in percent. The BC-250 firmware has no gpu_busy_percent; its
    governor publishes gpu_metrics v2 instead, with average_gfx_activity in
    hundredths of a percent at byte 28."""
    busy = read_int(gpu + "/gpu_busy_percent")
    if busy is not None:
        return busy
    try:
        with open(gpu + "/gpu_metrics", "rb") as f:
            raw = f.read()
    except OSError:
        return None
    if len(raw) < 30 or raw[2] != 2:
        return None
    activity = valid(int.from_bytes(raw[28:30], "little"))
    return min(100.0, round(activity / 100, 1)) if activity is not None else None


def valid(value, limit=0xFFFF):
    """The SMU reports a field it does not support as all ones."""
    return None if value in (limit, 0xFFFFFFFF) else value


# ---------------------------------------------------------------- NVIDIA

class NvUtil(C.Structure):
    _fields_ = [("gpu", C.c_uint), ("memory", C.c_uint)]


class NvMemory(C.Structure):
    _fields_ = [("total", C.c_ulonglong), ("free", C.c_ulonglong), ("used", C.c_ulonglong)]


class NvProcess(C.Structure):
    _fields_ = [("pid", C.c_uint), ("usedGpuMemory", C.c_ulonglong),
                ("gpuInstanceId", C.c_uint), ("computeInstanceId", C.c_uint)]


class NvViolation(C.Structure):
    _fields_ = [("referenceTime", C.c_ulonglong), ("violationTime", C.c_ulonglong)]


class NvProcessUtil(C.Structure):
    _fields_ = [("pid", C.c_uint), ("timeStamp", C.c_ulonglong), ("smUtil", C.c_uint),
                ("memUtil", C.c_uint), ("encUtil", C.c_uint), ("decUtil", C.c_uint)]


class Nvidia:
    """NVIDIA GPUs through NVML (libnvidia-ml.so.1), which ships with the
    proprietary driver. Loaded with ctypes, so nothing else is needed. A call
    a card does not support (the T400 has no power sensor) reads as None."""

    # nvmlClocksEventReasons bits; 0x1 (idle) is the normal state, not a limit.
    REASONS = [(0x4, "Power (software cap)"), (0x80, "Power brake"), (0x20, "Thermal (software)"),
               (0x40, "Thermal (hardware)"), (0x8, "Hardware slowdown"), (0x2, "Application clocks"),
               (0x10, "Sync boost")]
    CLOCKS = [(0, "Graphics"), (1, "SM"), (2, "Memory"), (3, "Video")]
    # nvmlPerfPolicyType_t: the time spent held below the requested clock,
    # for each cause. Counted in ns since the driver loaded.
    VIOLATIONS = [(0, "power"), (1, "thermal"), (3, "board"), (5, "reliability"), (2, "sync_boost")]
    UNSIGNED_MAX = 0xFFFFFFFFFFFFFFFF

    def __init__(self):
        self.lib = C.CDLL("libnvidia-ml.so.1")
        if self.lib.nvmlInit_v2() != 0:
            raise OSError("nvmlInit failed")
        count = C.c_uint()
        self.lib.nvmlDeviceGetCount_v2(C.byref(count))
        self.handles = []
        for i in range(count.value):
            handle = C.c_void_p()
            if self.lib.nvmlDeviceGetHandleByIndex_v2(i, C.byref(handle)) == 0:
                self.handles.append(handle)
        self.last_util_ts = 0
        self.ticks = 0
        self.pcie = {}
        self.cache = {}
        # Maximum clocks never change, and each NVML call costs a few ms.
        self.max_clocks = {id(h): {kind: self._get("nvmlDeviceGetMaxClockInfo", h, kind) for kind, _ in self.CLOCKS}
                           for h in self.handles}

    def _get(self, name, handle, *args, ctype=C.c_uint):
        fn = getattr(self.lib, name, None)
        if fn is None:
            return None
        value = ctype()
        return value.value if fn(handle, *args, C.byref(value)) == 0 else None

    def _text(self, name, *args, size=96):
        fn = getattr(self.lib, name, None)
        buf = C.create_string_buffer(size)
        return buf.value.decode() if fn is not None and fn(*args, buf, size) == 0 else None

    def info(self, h):
        mem = NvMemory()
        has_mem = self.lib.nvmlDeviceGetMemoryInfo(h, C.byref(mem)) == 0
        major, minor = C.c_int(), C.c_int()
        cc = self.lib.nvmlDeviceGetCudaComputeCapability(h, C.byref(major), C.byref(minor)) == 0
        limit = self._get("nvmlDeviceGetEnforcedPowerLimit", h)
        gen = self._get("nvmlDeviceGetMaxPcieLinkGeneration", h)
        width = self._get("nvmlDeviceGetMaxPcieLinkWidth", h)
        cores = self._get("nvmlDeviceGetNumGpuCores", h)
        details = [
            ["Driver", "NVIDIA " + (self._text("nvmlSystemGetDriverVersion", size=80) or "?")],
            ["CUDA capability", "%d.%d" % (major.value, minor.value) if cc else None],
            ["CUDA cores", str(cores) if cores else None],
            ["Memory", "%.0f GiB dedicated" % (mem.total / 2**30) if has_mem else None],
            ["Power limit", "%.0f W" % (limit / 1000) if limit else None],
            ["PCIe link", "Gen %s x%s" % (gen, width) if gen and width else None],
            ["VBIOS", self._text("nvmlDeviceGetVbiosVersion", h, size=32)],
        ]
        return {
            "vendor": "nvidia",
            "name": self._text("nvmlDeviceGetName", h),
            "max_mhz": self._get("nvmlDeviceGetMaxClockInfo", h, 0),
            "unified": False,
            "throttle_kinds": [label for _, label in self.REASONS],
            "details": [d for d in details if d[1]],
        }

    def sample(self, h, dt):
        util = NvUtil()
        has_util = self.lib.nvmlDeviceGetUtilizationRates(h, C.byref(util)) == 0
        mem = NvMemory()
        has_mem = self.lib.nvmlDeviceGetMemoryInfo(h, C.byref(mem)) == 0
        period = C.c_uint()
        enc, dec = C.c_uint(), C.c_uint()
        has_enc = self.lib.nvmlDeviceGetEncoderUtilization(h, C.byref(enc), C.byref(period)) == 0
        has_dec = self.lib.nvmlDeviceGetDecoderUtilization(h, C.byref(dec), C.byref(period)) == 0
        power = self._get("nvmlDeviceGetPowerUsage", h)
        cap = self._get("nvmlDeviceGetEnforcedPowerLimit", h)
        pstate = self._get("nvmlDeviceGetPerformanceState", h, ctype=C.c_int)
        # Each PCIe throughput call samples the bus for 20 ms, so refresh it
        # every fifth tick rather than spend 40 ms of every second on it.
        self.ticks += 1
        if self.ticks % 5 == 1 or id(h) not in self.pcie:
            self.pcie[id(h)] = (self._get("nvmlDeviceGetPcieThroughput", h, 1), self._get("nvmlDeviceGetPcieThroughput", h, 0))
        rx, tx = self.pcie[id(h)]
        # NVML is slow on some calls: throttle reasons take 16-33 ms and each
        # clock ~3.5 ms on a T400. Throttling is read every other second and
        # the SM and video clocks every fifth, the rest every second.
        cache = self.cache.setdefault(id(h), {})
        if self.ticks % 2 == 1 or "reasons" not in cache:
            reasons = self._get("nvmlDeviceGetCurrentClocksEventReasons", h, ctype=C.c_ulonglong)
            if reasons is None:
                reasons = self._get("nvmlDeviceGetCurrentClocksThrottleReasons", h, ctype=C.c_ulonglong)
            cache["reasons"] = reasons
        reasons = cache["reasons"]
        clocks = []
        for kind, label in self.CLOCKS:
            if kind in (0, 2) or self.ticks % 5 == 1 or kind not in cache:
                cache[kind] = self._get("nvmlDeviceGetClockInfo", h, kind)
            clocks.append({"name": label, "mhz": cache[kind], "max": self.max_clocks[id(h)][kind]})
        block = {
            "busy": util.gpu if has_util else None,
            "mem_busy": util.memory if has_util else None,
            "mhz": clocks[0]["mhz"],
            "temp_c": self._get("nvmlDeviceGetTemperature", h, 0),
            "power_w": round(power / 1000, 1) if power is not None else None,
            "cap_w": round(cap / 1000) if cap else None,
            "enc": enc.value if has_enc else None,
            "dec": dec.value if has_dec else None,
            "media": max(enc.value if has_enc else 0, dec.value if has_dec else 0) if (has_enc or has_dec) else None,
            "fan": self._get("nvmlDeviceGetFanSpeed", h),
            "pstate": "P%d" % pstate if pstate is not None and pstate < 32 else None,
            "pcie_rx_bps": rx * 1024 if rx is not None else None,
            "pcie_tx_bps": tx * 1024 if tx is not None else None,
            "clock_table": clocks,
            "vram_used": mem.used if has_mem else None,
            "vram_total": mem.total if has_mem else None,
        }
        # NVENC sessions with their average frame rate and latency (us).
        sessions, fps, latency = C.c_uint(), C.c_uint(), C.c_uint()
        fn = getattr(self.lib, "nvmlDeviceGetEncoderStats", None)
        if fn is not None and fn(h, C.byref(sessions), C.byref(fps), C.byref(latency)) == 0:
            block["enc_sessions"] = sessions.value
            block["enc_fps"] = fps.value if sessions.value else None
            block["enc_latency_us"] = latency.value if sessions.value else None
        # Energy since the driver loaded, so the viewer can total a job.
        energy = self._get("nvmlDeviceGetTotalEnergyConsumption", h, ctype=C.c_ulonglong)
        block["energy_j"] = round(energy / 1000, 1) if energy is not None else None
        # Share of the last interval held back by each cause, which unlike
        # the reason bits counts brief dips between samples too.
        if self.ticks % 2 == 1 or "violation" not in cache:
            held = {}
            fn = getattr(self.lib, "nvmlDeviceGetViolationStatus", None)
            for policy, name in self.VIOLATIONS if fn is not None else []:
                v = NvViolation()
                if fn(h, policy, C.byref(v)) != 0:
                    continue
                key = ("nvviol", id(h), policy)
                old = cache.get(key)
                cache[key] = (v.referenceTime, v.violationTime)
                if old and v.referenceTime > old[0]:
                    held[name] = round(min(100.0, 100.0 * (v.violationTime - old[1]) / ((v.referenceTime - old[0]) * 1000)), 1)
            cache["violation"] = held or None
        block["held_pct"] = cache["violation"]
        block["socket_w"] = block["power_w"]
        throttling = [label for bit, label in self.REASONS if reasons and reasons & bit] if reasons is not None else None
        return block, throttling

    def processes(self, h):
        """GPU memory for every process on the card (NVML sees them all, not
        just our own), and each one's SM use since the last call."""
        out = {}
        for fn in ("nvmlDeviceGetComputeRunningProcesses_v3", "nvmlDeviceGetGraphicsRunningProcesses_v3"):
            if not hasattr(self.lib, fn):
                continue
            count = C.c_uint(256)
            procs = (NvProcess * 256)()
            if getattr(self.lib, fn)(h, C.byref(count), procs) != 0:
                continue
            for i in range(min(count.value, 256)):
                used = procs[i].usedGpuMemory
                entry = out.setdefault(procs[i].pid, {"mem": 0, "util": None})
                if used != self.UNSIGNED_MAX:
                    entry["mem"] = max(entry["mem"], used)
        # Ask how many samples there are, then fetch those newer than last time.
        count = C.c_uint(0)
        self.lib.nvmlDeviceGetProcessUtilization(h, None, C.byref(count), C.c_ulonglong(self.last_util_ts))
        if count.value:
            count = C.c_uint(count.value + 16)
            samples = (NvProcessUtil * count.value)()
            if self.lib.nvmlDeviceGetProcessUtilization(h, samples, C.byref(count), C.c_ulonglong(self.last_util_ts)) == 0:
                for i in range(count.value):
                    s = samples[i]
                    self.last_util_ts = max(self.last_util_ts, s.timeStamp)
                    if s.pid:
                        entry = out.setdefault(s.pid, {"mem": 0, "util": None})
                        entry["util"] = max(entry["util"] or 0, s.smUtil)
                        entry["enc"] = max(entry.get("enc", 0), s.encUtil)
                        entry["dec"] = max(entry.get("dec", 0), s.decUtil)
        for entry in out.values():
            if entry["util"] is None:
                entry["util"] = 0
        return out


class Tegra:
    """NVIDIA Jetson modules. Their GPU is part of the SoC and is driven by
    nvgpu rather than the desktop driver, so NVML says little; everything
    here comes from sysfs and needs no root. Memory is shared with the CPU,
    and nvgpu shows per-process GPU memory only to root."""

    ENGINES = {"nvdec": "Video decode", "nvenc": "Video encode", "nvjpg": "JPEG", "vic": "Compositor (VIC)",
               "ofa": "Optical flow", "pva": "Vision (PVA)", "nvdla": "DLA"}
    # GPU generation per device-tree name, with CUDA cores per TPC.
    GPUS = {"ga10b": ("Ampere GA10B", 256), "gv11b": ("Volta GV11B", 128), "gp10b": ("Pascal GP10B", 128),
            "gm20b": ("Maxwell GM20B", 128)}
    THROTTLES = ["Thermal (CPU)", "Thermal (GPU)", "Thermal (SoC)", "Thermal (CV)", "Overcurrent"]

    def __init__(self):
        gpu = next(iter(sorted(glob.glob("/sys/class/devfreq/*.gpu")) + sorted(glob.glob("/sys/class/devfreq/*.gv11b"))), None)
        if not gpu:
            raise OSError("no Tegra GPU")
        self.devfreq = gpu
        self.device = os.path.realpath(gpu + "/device")
        if read(self.device + "/load") is None:
            raise OSError("no GPU load")
        self.levels = sorted(int(f) // 1000000 for f in (read(gpu + "/available_frequencies") or "").split())
        self.engines = []
        counts = {}
        for d in sorted(glob.glob("/sys/class/devfreq/*")):
            kind = d.rsplit(".", 1)[-1]
            if d == gpu or kind not in self.ENGINES:
                continue
            counts[kind] = counts.get(kind, 0) + 1
            self.engines.append([kind, d, os.path.realpath(d + "/device")])
        seen = {}
        for engine in self.engines:
            kind = engine[0]
            seen[kind] = seen.get(kind, 0) + 1
            engine.append(self.ENGINES[kind] + (" %d" % (seen[kind] - 1) if counts[kind] > 1 else ""))
        # INA3221 rails: in<N>_label names the rail, curr<N>_input its current.
        self.rails = []
        for mon in glob.glob("/sys/class/hwmon/hwmon*"):
            if read(mon + "/name") != "ina3221":
                continue
            for label in sorted(glob.glob(mon + "/in*_label")):
                n = re.search(r"in(\d+)_label", label).group(1)
                name = read(label)
                if name and os.path.exists("%s/curr%s_input" % (mon, n)) and "sum" not in name:
                    self.rails.append((name, "%s/in%s_input" % (mon, n), "%s/curr%s_input" % (mon, n)))
        # The rail feeding the whole module comes first: VDD_IN on Orin, POM_5V_IN on Xavier.
        self.rails.sort(key=lambda r: 0 if r[0].endswith("_IN") else 1)
        fan = find_hwmon("pwmfan")
        self.fan = fan + "/pwm1" if fan else None
        tach = find_hwmon("pwm_tach")
        self.rpm = tach + "/rpm" if tach else None
        # Some zones (the CV engines on an Orin Nano) refuse reads with
        # EAGAIN when their sensor is off; they are left out.
        self.zones = {}
        for z in glob.glob("/sys/class/thermal/thermal_zone*"):
            kind = (read(z + "/type") or "").replace("-thermal", "").lower()
            if kind and read_int(z + "/temp") is not None:
                self.zones[kind] = z + "/temp"
        self.cooling = []
        for c in glob.glob("/sys/class/thermal/cooling_device*"):
            kind = read(c + "/type") or ""
            label = None
            if kind.endswith("-throttle-alert"):
                part = kind[:-len("-throttle-alert")]
                label = {"cpu": "Thermal (CPU)", "gpu": "Thermal (GPU)"}.get(part) or \
                    ("Thermal (SoC)" if part.startswith("soc") else "Thermal (CV)" if part.startswith("cv") else None)
            elif kind == "hot-surface-alert":
                # The skin-temperature alert raises the fan; it does not cut clocks.
                label = "Hot surface"
            elif kind.startswith("devfreq-") and kind.endswith(".gpu"):
                label = "Thermal (GPU)"
            elif kind.startswith("cpufreq-"):
                label = "Thermal (CPU)"
            if label:
                self.cooling.append((label, c + "/cur_state"))
        oc = find_hwmon("soctherm_oc")
        self.overcurrent = sorted(glob.glob(oc + "/oc*_event_cnt")) if oc else []
        self.prev = {}
        self.model = (read("/proc/device-tree/model") or "").replace("\x00", "").strip()

    @staticmethod
    def power_mode():
        """The nvpmodel mode, from its status file and config, without
        running nvpmodel itself."""
        m = re.search(r"(\d+)", read("/var/lib/nvpmodel/status") or "")
        if not m:
            return None
        for line in (read("/etc/nvpmodel.conf") or "").splitlines():
            found = re.match(r"\s*<\s*POWER_MODEL\s+ID=(\d+)\s+NAME=(\S+)\s*>", line)
            if found and int(found.group(1)) == int(m.group(1)):
                return found.group(2)
        return None

    def module(self):
        name = re.sub(r"^NVIDIA\s+|\s*(Engineering Reference\s*)?Developer Kit", "", self.model)
        return re.sub(r"\s+", " ", name).strip() or "Jetson"

    def info(self):
        compat = (read(self.device + "/of_node/compatible") or "").replace("\x00", " ")
        chip = next((v for k, v in self.GPUS.items() if k in compat), None)
        tpcs = read(self.device + "/tpc_fs_mask")
        cores = None
        if chip and tpcs:
            try:
                cores = bin(int(tpcs, 0)).count("1") * chip[1]
            except ValueError:
                pass
        m = re.search(r"R(\d+).*REVISION:\s*([\d.]+)", read("/etc/nv_tegra_release") or "")
        details = [
            ["Module", self.module()],
            ["Driver", "nvgpu" + (" · L4T R%s.%s" % (m.group(1), m.group(2)) if m else "")],
            ["Power mode", self.power_mode()],
            ["CUDA cores", str(cores) if cores else None],
            ["GPU clock steps", " · ".join(str(l) for l in self.levels) + " MHz" if self.levels else None],
            ["Engines", ", ".join(e[3] for e in self.engines) or None],
            ["GPU memory", "shared with the CPU"],
        ]
        return {
            "vendor": "tegra",
            "name": chip[0] if chip else "Jetson GPU",
            "module": self.module(),
            "max_mhz": self.levels[-1] if self.levels else None,
            "unified": True,
            "throttle_kinds": self.THROTTLES,
            "details": [d for d in details if d[1]],
        }

    def delta(self, key, value):
        old = self.prev.get(key)
        self.prev[key] = value
        return None if old is None or value is None else value - old

    def sample(self, dt):
        load = read_int(self.device + "/load")
        freq = read_int(self.devfreq + "/cur_freq")
        clocks = [{"name": "GPU", "mhz": freq // 1000000 if freq else None, "levels": self.levels}]
        engines = []
        for kind, d, dev, label in self.engines:
            awake = read(dev + "/power/runtime_status") == "active"
            # Time powered up since the last sample: the nearest thing to
            # busy that these engines show without root.
            active = self.delta(("awake", d), read_int(dev + "/power/runtime_active_time"))
            share = round(min(100.0, 100.0 * active / (dt * 1000)), 1) if active is not None and dt else None
            mhz = read_int(d + "/cur_freq")
            top = read_int(d + "/max_freq")
            # A powered-off engine still reports a clock; it means nothing.
            clocks.append({"name": label, "mhz": mhz // 1000000 if mhz and awake else None,
                           "max": top // 1000000 if top else None, "asleep": not awake})
            engines.append({"kind": kind, "name": label, "awake": awake, "active": share})
        rails = []
        for name, volts, amps in self.rails:
            v, a = read_int(volts), read_int(amps)
            rails.append({"name": name, "w": round(v * a / 1e6, 2) if v is not None and a is not None else None})
        temps = {}
        for kind, path in self.zones.items():
            t = read_int(path)
            if t is not None:
                temps[kind] = round(t / 1000, 1)
        soc = [v for k, v in temps.items() if k.startswith("soc")]
        pwm = read_int(self.fan) if self.fan else None
        media = [e["active"] for e in engines if e["kind"] in ("nvdec", "nvenc") and e["active"] is not None]
        mode = self.power_mode()
        cap = re.match(r"^(\d+)W$", mode or "")
        block = {
            "busy": round(load / 10, 1) if load is not None else None,
            "mhz": clocks[0]["mhz"],
            "temp_c": temps.get("gpu"),
            "temp_cpu_c": temps.get("cpu"),
            "temp_soc_c": max(soc) if soc else None,
            "temp_tj_c": temps.get("tj"),
            "power_w": rails[0]["w"] if rails else None,
            "gfx_w": next((r["w"] for r in rails if "GPU" in r["name"]), None),
            "cap_w": int(cap.group(1)) if cap else None,
            "power_mode": mode,
            "rails": rails,
            "fan": round(100 * pwm / 255) if pwm is not None else None,
            "fan_rpm": read_int(self.rpm) if self.rpm else None,
            "media": max(media) if media else None,
            "engines": engines,
            "clock_table": clocks,
            "railgated": read(self.device + "/is_railgated") == "yes",
        }
        block["socket_w"] = block["power_w"]
        active = set()
        for label, path in self.cooling:
            if (read_int(path) or 0) > 0:
                active.add(label)
        for path in self.overcurrent:
            d = self.delta(("oc", path), read_int(path))
            if d and d > 0:
                active.add("Overcurrent")
        block["warnings"] = ["Module surface is hot"] if "Hot surface" in active else []
        return block, [k for k in self.THROTTLES if k in active]


def load_tegra():
    try:
        return Tegra()
    except OSError:
        return None


def pci_name(vendor, device):
    """The device's name from the PCI ID database, if the system has one."""
    for path in ("/usr/share/hwdata/pci.ids", "/usr/share/misc/pci.ids", "/usr/share/pci.ids"):
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                inside = False
                for line in f:
                    # Comments sit inside vendor sections; they end nothing.
                    if line.startswith("#") or not line.strip():
                        continue
                    if not line.startswith("\t"):
                        if inside:
                            return None
                        inside = line[:4].lower() == vendor
                    elif inside and not line.startswith("\t\t") and line[1:5].lower() == device:
                        return line[5:].strip()
        except OSError:
            continue
    return None


class Intel:
    """Intel graphics on the i915 or xe driver. Busy is the share of time the
    GPU was out of its RC6 sleep state, as intel_gpu_top shows it; per-engine
    busy needs the i915 perf PMU, which needs root, so engines are summed
    from our own processes' DRM fdinfo instead. RAPL power is root-only."""

    REASONS = [("pl1", "Power (PL1, sustained)"), ("pl2", "Power (PL2, burst)"), ("pl4", "Power (PL4, peak)"),
               ("prochot", "PROCHOT"), ("thermal", "Thermal"), ("ratl", "Thermal (running average)"),
               ("vr_thermalert", "Voltage regulator thermal"), ("vr_tdc", "Voltage regulator current")]

    def __init__(self, card):
        self.card = card
        self.rapl = Rapl()
        self.device = os.path.realpath(card + "/device")
        self.driver = os.path.basename(os.path.realpath(self.device + "/driver"))
        self.prev = {}
        self.media_gt = None
        if self.driver == "xe":
            gt = self.device + "/tile0/gt0"
            freq = gt + "/freq0"
            self.files = {k: freq + "/" + v for k, v in (("act", "act_freq"), ("cur", "cur_freq"), ("min", "min_freq"),
                                                          ("max", "max_freq"), ("rp0", "rp0_freq"), ("rp1", "rpe_freq"),
                                                          ("rpn", "rpn_freq"))}
            self.idle = gt + "/gtidle/idle_residency_ms"
            self.throttle = (freq + "/throttle", "reason_")
            # Media has its own GT on Meteor Lake and later.
            media = self.device + "/tile0/gt1/gtidle/idle_residency_ms"
            self.media_gt = media if os.path.exists(media) else None
        else:
            gt = card + "/gt/gt0"
            if os.path.isdir(gt):
                self.files = {k: gt + "/rps_" + v for k, v in (("act", "act_freq_mhz"), ("cur", "cur_freq_mhz"),
                                                                ("min", "min_freq_mhz"), ("max", "max_freq_mhz"),
                                                                ("rp0", "RP0_freq_mhz"), ("rp1", "RP1_freq_mhz"),
                                                                ("rpn", "RPn_freq_mhz"))}
                self.idle = gt + "/rc6_residency_ms"
            else:
                self.files = {k: card + "/gt_" + v for k, v in (("act", "act_freq_mhz"), ("cur", "cur_freq_mhz"),
                                                                 ("min", "min_freq_mhz"), ("max", "max_freq_mhz"),
                                                                 ("rp0", "RP0_freq_mhz"), ("rp1", "RP1_freq_mhz"),
                                                                 ("rpn", "RPn_freq_mhz"))}
                self.idle = card + "/power/rc6_residency_ms"
            self.throttle = (gt, "throttle_reason_")
            media = card + "/gt/gt1/rc6_residency_ms"
            self.media_gt = media if os.path.exists(media) else None
        if read_int(self.idle) is None and read_int(self.files["act"]) is None:
            raise OSError("no Intel GPU counters")
        self.reasons = [(key, label) for key, label in self.REASONS
                        if os.path.exists("%s/%s%s" % (self.throttle[0], self.throttle[1], key))]
        self.package = None
        mon = find_hwmon("coretemp")
        if mon:
            for label in glob.glob(mon + "/temp*_label"):
                if (read(label) or "").startswith("Package"):
                    self.package = label.replace("_label", "_input")

    def name(self):
        raw = pci_name((read(self.device + "/vendor") or "")[2:], (read(self.device + "/device") or "")[2:])
        if not raw:
            return "Intel graphics"
        m = re.match(r"^(.*?)\s*\[(.+)\]$", raw)
        return "Intel %s (%s)" % (m.group(2), m.group(1)) if m else "Intel " + raw

    def info(self):
        f = {k: read_int(v) for k, v in self.files.items()}
        details = [
            ["Driver", self.driver],
            ["PCI device", "%s:%s" % ((read(self.device + "/vendor") or "?")[2:], (read(self.device + "/device") or "?")[2:])],
            ["Clock range", "%s–%s MHz" % (f["rpn"], f["rp0"]) if f["rpn"] and f["rp0"] else None],
            ["Efficient clock", "%s MHz" % f["rp1"] if f["rp1"] else None],
            ["Memory", "shared with the CPU"],
            ["Temperature", "CPU package (no GPU sensor)" if self.package else None],
            ["Power", "RAPL: package, with graphics (uncore)" if self.rapl.domains else "RAPL, readable only by root"],
        ]
        return {
            "vendor": "intel",
            "name": self.name(),
            "max_mhz": f["rp0"] or f["max"],
            "unified": True,
            "throttle_kinds": [label for _, label in self.reasons],
            "details": [d for d in details if d[1]],
        }

    def delta(self, key, value):
        old = self.prev.get(key)
        self.prev[key] = value
        return None if old is None or value is None else value - old

    def awake(self, path, dt):
        """Percent of the last interval spent out of RC6 sleep."""
        idle = self.delta(path, read_int(path))
        if idle is None or not dt:
            return None
        return round(max(0.0, min(100.0, 100.0 - 100.0 * idle / (dt * 1000))), 1)

    def sample(self, dt, engines):
        f = {k: read_int(v) for k, v in self.files.items()}
        temp = read_int(self.package) if self.package else None
        power = self.rapl.watts(dt)
        video = engines.get("video")
        block = {
            "busy": self.awake(self.idle, dt),
            "mhz": f["act"],
            "req_mhz": f["cur"],
            "temp_c": round(temp / 1000, 1) if temp else None,
            "power_w": power.get("package"), "socket_w": power.get("package"), "cap_w": None,
            "gfx_w": power.get("uncore"), "cores_w": power.get("core"),
            "media": self.awake(self.media_gt, dt) if self.media_gt else video,
            "engines": [{"name": k, "busy": v} for k, v in sorted(engines.items())],
            "clock_table": [
                {"name": "Actual", "mhz": f["act"], "max": f["rp0"]},
                {"name": "Requested", "mhz": f["cur"]},
                {"name": "Lowest allowed", "mhz": f["min"]},
                {"name": "Highest allowed", "mhz": f["max"]},
                {"name": "Efficient (RP1)", "mhz": f["rp1"]},
            ],
        }
        directory, prefix = self.throttle
        throttling = [label for key, label in self.reasons
                      if read_int("%s/%s%s" % (directory, prefix, key))] if self.reasons else []
        return block, throttling


class Rapl:
    """Energy counters per RAPL domain (package, core, uncore = integrated
    graphics on Intel client chips); readable only by root since 2020."""

    def __init__(self):
        self.domains = {}
        for d in glob.glob("/sys/class/powercap/intel-rapl:[0-9]*"):
            name = read(d + "/name")
            if name and os.access(d + "/energy_uj", os.R_OK):
                key = "package" if name.startswith("package") else name
                self.domains.setdefault(key, d)
        self.prev = {}

    def watts(self, dt):
        out = {}
        for name, d in self.domains.items():
            energy = read_int(d + "/energy_uj")
            old = self.prev.get(name)
            self.prev[name] = energy
            if energy is None or old is None or not dt:
                continue
            step = energy - old
            if step < 0:  # the counter wrapped
                step += read_int(d + "/max_energy_range_uj") or 0
            out[name] = round(step / 1e6 / dt, 1)
        return out


def load_intel():
    for card in sorted(glob.glob("/sys/class/drm/card[0-9]*")):
        if read(card + "/device/vendor") != "0x8086" or "-" in os.path.basename(card):
            continue
        try:
            return Intel(card)
        except OSError:
            continue
    return None


def load_nvidia():
    try:
        nv = Nvidia()
        return nv if nv.handles else None
    except (OSError, AttributeError):
        return None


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


# Arm cores by (implementer, part) from /proc/cpuinfo, whose "model name"
# on Arm is only "ARMv8 Processor".
ARM_CORES = {(0x41, 0xd42): "Cortex-A78AE", (0x41, 0xd41): "Cortex-A78", (0x41, 0xd0c): "Neoverse N1",
             (0x41, 0xd08): "Cortex-A72", (0x41, 0xd07): "Cortex-A57", (0x41, 0xd05): "Cortex-A55",
             (0x41, 0xd0b): "Cortex-A76", (0x41, 0xd4f): "Neoverse V2", (0x4e, 0x004): "Carmel"}


def cpu_model():
    text = read("/proc/cpuinfo") or ""
    for line in text.splitlines():
        if line.startswith("model name") and "ARMv" not in line:
            return line.split(":", 1)[1].strip()
    implementer = re.search(r"^CPU implementer\s*:\s*(\S+)", text, re.M)
    part = re.search(r"^CPU part\s*:\s*(\S+)", text, re.M)
    if implementer and part:
        name = ARM_CORES.get((int(implementer.group(1), 0), int(part.group(1), 0)))
        if name:
            return "Arm " + name if implementer.group(1) != "0x4e" else "NVIDIA " + name
    for line in text.splitlines():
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


# Memory bus width in bits for AMD APUs, by PCI device id. sysfs doesn't say,
# and LPDDR5X moves 8 transfers per memory clock, so the peak is
# max mclk (MHz) x width / 1000 in GB/s: 1000 x 256 / 1000 = 256 GB/s on Strix
# Halo. Unknown parts report no peak rather than a guess.
AMD_BUS_BITS = {0x1586: 256, 0x150E: 128, 0x1114: 128, 0x15BF: 128, 0x15C8: 128}


def amd_peak_gbs(gpu):
    try:
        width = AMD_BUS_BITS.get(int(read(gpu + "/device") or "0", 16)) if gpu else None
    except ValueError:
        width = None
    levels = dpm_levels(gpu, "mclk") if gpu else []
    return round(max(levels) * width / 1000) if width and levels else None


KFD = "/sys/class/kfd/kfd"


def kfd_gpus():
    """KFD's id for each GPU, with its compute-unit count. ROCm jobs are
    listed per GPU id under /sys/class/kfd/kfd/proc, for every user."""
    out = {}
    for node in glob.glob(KFD + "/topology/nodes/*"):
        gid = read(node + "/gpu_id")
        if not gid or gid == "0":
            continue
        props = dict(l.split(None, 1) for l in (read(node + "/properties") or "").splitlines() if " " in l)
        simd, per_cu = int(props.get("simd_count", 0)), int(props.get("simd_per_cu", 1)) or 1
        out[gid] = simd // per_cu
    return out


def max_sclk(gpu):
    clocks = dpm_levels(gpu, "sclk")
    return max(clocks) if clocks else None


def physical_cores(groups):
    """One entry per physical core with its SMT threads and CCD. The SMU's
    per-core arrays in gpu_metrics are indexed by this core id."""
    # Threads are grouped by their sibling list, since core_id repeats across
    # clusters on Arm (an Orin Nano's six cores read 0 1 0 1 2 3).
    cores = {}
    for cpu in glob.glob("/sys/devices/system/cpu/cpu[0-9]*"):
        n = int(cpu.rsplit("cpu", 1)[1])
        core = read_int(cpu + "/topology/core_id")
        if core is None:
            continue
        siblings = read(cpu + "/topology/thread_siblings_list") or str(n)
        cores.setdefault(siblings, [core, []])[1].append(n)
    ids = [core for core, _ in cores.values()]
    unique = len(set(ids)) == len(ids)
    out = []
    for i, (core, threads) in enumerate(sorted(cores.values(), key=lambda c: min(c[1]))):
        threads = sorted(threads)
        ccd = next((g for g, members in enumerate(groups) if threads[0] in members), 0)
        out.append({"id": core if unique else i, "threads": threads, "ccd": ccd})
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
INTERPRETER = re.compile(r"^(python|pypy|node|nodejs|bun|deno|ruby|perl|php|lua|luajit|julia|Rscript|bash|sh|dash|zsh|ksh)[0-9.]*$")
CPU_THROTTLE = ["/sys/devices/system/cpu/cpu0/thermal_throttle/%s_throttle_count" % k for k in ("package", "core")]


def proc_cmd_tag(pid):
    """What an interpreter is running: the script's base name ("train.py"),
    "-m module" or "-c". Only that, never the rest of the command line, which
    can hold paths, tokens or passwords. "" for anything else."""
    try:
        with open("/proc/%d/cmdline" % pid, "rb") as f:
            parts = [x.decode("utf-8", "replace") for x in f.read().split(b"\0") if x]
    except OSError:
        return ""
    if len(parts) < 2 or not INTERPRETER.match(os.path.basename(parts[0])):
        return ""
    for i, a in enumerate(parts[1:], 1):
        if a == "-c":
            return "-c"
        if a == "-m":
            return ("-m " + parts[i + 1])[:64] if i + 1 < len(parts) else ""
        if not a.startswith("-"):
            return os.path.basename(a)[:64]
    return ""


# ---------------------------------------------------------------- sampling

class Agent:
    def __init__(self):
        self.gpu = find_gpu()
        self.gpu_hwmon = None
        if self.gpu:
            mons = glob.glob(self.gpu + "/hwmon/hwmon*")
            self.gpu_hwmon = mons[0] if mons else None
        self.cpu_hwmon = find_hwmon("k10temp") or find_hwmon("coretemp")
        self.cpu_zone = None
        if not self.cpu_hwmon:
            for z in glob.glob("/sys/class/thermal/thermal_zone*"):
                if read(z + "/type") in ("cpu-thermal", "x86_pkg_temp", "CPU-therm"):
                    self.cpu_zone = z + "/temp"
                    break
        self.npu = next(iter(glob.glob("/sys/class/accel/accel*/device")), None)
        # A Jetson's GPU is the SoC's own, and NVML on a Jetson says little,
        # so it is checked first. Then a discrete NVIDIA card, when there is
        # one, otherwise an AMD GPU, otherwise Intel graphics.
        self.tegra = load_tegra()
        self.nvidia = None if self.tegra else load_nvidia()
        self.intel = None if self.tegra or self.nvidia or self.gpu else load_intel()
        self.primary = "tegra" if self.tegra else "nvidia" if self.nvidia else "amd" if self.gpu else "intel" if self.intel else None
        self.engine_busy = {}
        self.mem_peak_gbs = amd_peak_gbs(self.gpu) if self.primary == "amd" else None
        self.kfd = kfd_gpus() if self.primary == "amd" else {}
        self.groups = cpu_groups()
        self.disk = root_disk()
        self.cores = physical_cores(self.groups)
        self.prev = {}
        self.prev_time = None
        # Intel CPUs count each time they slow down for heat.
        self.cpu_throttle = [f for f in CPU_THROTTLE if os.path.exists(f)]

    def hello(self):
        model = cpu_model()
        gpu_name = None
        if model:
            m = re.search(r"w/\s*(Radeon.*)$", model)
            gpu_name = m.group(1).strip() if m else None
        if self.gpu and not gpu_name:
            gpu_name = read(self.gpu + "/product_name") or "AMD GPU"
        gpu_info = None
        if self.primary == "tegra":
            gpu_info = self.tegra.info()
        elif self.primary == "nvidia":
            gpu_info = self.nvidia.info(self.nvidia.handles[0])
        elif self.primary == "intel":
            gpu_info = self.intel.info()
        elif self.primary == "amd":
            metrics = read_gpu_metrics(self.gpu + "/gpu_metrics")
            vram = read_int(self.gpu + "/mem_info_vram_total")
            gtt = read_int(self.gpu + "/mem_info_gtt_total")
            peak = amd_peak_gbs(self.gpu)
            gpu_info = {
                "vendor": "amd",
                "name": gpu_name,
                "max_mhz": max_sclk(self.gpu),
                # gpu_metrics format 3 is the APU table (Strix Point/Halo):
                # the GPU borrows system RAM, so memory is shown as one pool.
                "unified": metrics is not None,
                "mem_peak_gbs": peak,
                "throttle_kinds": [label for _, label in THROTTLES],
                "details": [d for d in [
                    ["Driver", "amdgpu"],
                    ["VRAM carve-out", "%.0f GiB" % (vram / 2**30) if vram else None],
                    ["Shared (GTT)", "%.0f GiB" % (gtt / 2**30) if gtt else None],
                    ["Max shader clock", "%s MHz" % max_sclk(self.gpu) if max_sclk(self.gpu) else None],
                    ["Peak memory bandwidth", "%d GB/s" % peak if peak else None],
                ] if d[1]],
            }
        if gpu_info:
            gpu_name = gpu_info["name"]
        return {
            "type": "hello",
            "version": 1,
            "host": socket.gethostname(),
            "kernel": os.uname().release,
            "cpu_model": model,
            "threads": os.cpu_count(),
            "ccds": self.groups,
            # What a group of CPUs sharing an L3 is called: a CCD on Zen, a
            # cluster on Arm; Intel's single L3 needs no name.
            "cpu_group": "CCD" if model and "AMD" in model else "Cluster" if model and model.startswith(("Arm", "NVIDIA")) else None,
            "cpu_max_mhz": (read_int("/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq") or 0) // 1000 or None,
            "gpu_name": gpu_name,
            "gpu_max_mhz": gpu_info["max_mhz"] if gpu_info else None,
            "gpu": gpu_info,
            "cores": physical_cores(self.groups),
            "cpu_min_mhz": (read_int("/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_min_freq") or 0) // 1000 or None,
            "cpu_driver": read("/sys/devices/system/cpu/cpu0/cpufreq/scaling_driver"),
            "cpu_governor": read("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"),
            "cpu_epp": read("/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference"),
            "l3": read("/sys/devices/system/cpu/cpu0/cache/index3/size"),
            # Arm has no cpuinfo flag for it; the KVM device says it works.
            "virtualization": os.path.exists("/dev/kvm") or "svm" in (read("/proc/cpuinfo") or "") or "vmx" in (read("/proc/cpuinfo") or ""),
            "dpm": {name: dpm_levels(self.gpu, name) for name in ("sclk", "mclk", "fclk", "socclk")} if self.primary == "amd" else {},
            "npu": bool(self.npu),
            "interval": INTERVAL,
            "root": ROOT,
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
        temp = read_int(self.cpu_hwmon + "/temp1_input") if self.cpu_hwmon else read_int(self.cpu_zone) if self.cpu_zone else None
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
        if self.primary != "amd":
            return None
        h = self.gpu_hwmon
        freq = read_int(h + "/freq1_input") if h else None
        temp = read_int(h + "/temp1_input") if h else None
        power = read_int(h + "/power1_average") if h else None
        if power is None and h:
            power = read_int(h + "/power1_input")
        cap = read_int(h + "/power1_cap") if h else None
        out = {
            "busy": gpu_busy(self.gpu),
            "mhz": round(freq / 1e6) if freq else None,
            "temp_c": round(temp / 1000, 1) if temp else None,
            "socket_w": round(power / 1e6, 1) if power else None,
            "cap_w": round(cap / 1e6) if cap else None,
            "gfx_w": None, "cores_w": None, "media": None,
            "dram_read_mbs": None, "dram_write_mbs": None,
        }
        out["power_w"] = out["socket_w"]
        if metrics:
            out["gfx_w"] = round(metrics.average_gfx_power / 1000, 1) if valid(metrics.average_gfx_power, 0xFFFFFFFF) is not None else None
            out["cores_w"] = round(metrics.average_all_core_power / 1000, 1) if valid(metrics.average_all_core_power, 0xFFFFFFFF) is not None else None
            out["media"] = valid(metrics.average_vcn_activity)
            out["dram_read_mbs"] = valid(metrics.average_dram_reads)
            out["dram_write_mbs"] = valid(metrics.average_dram_writes)
            # Text generation in an LLM is bound by memory bandwidth, so this
            # share of the peak is the number to watch.
            if self.mem_peak_gbs and out["dram_read_mbs"] is not None and out["dram_write_mbs"] is not None:
                out["dram_pct"] = round(min(100.0, (out["dram_read_mbs"] + out["dram_write_mbs"]) / 10.0 / self.mem_peak_gbs), 1)
            out["uclk_mhz"] = valid(metrics.average_uclk_frequency)
            out["fclk_mhz"] = valid(metrics.average_fclk_frequency)
            out["apu_w"] = round(metrics.average_apu_power / 1000, 1) if valid(metrics.average_apu_power, 0xFFFFFFFF) is not None else None
            out["temp_gfx_c"] = round(metrics.temperature_gfx / 100, 1) if valid(metrics.temperature_gfx) else None
            out["temp_soc_c"] = round(metrics.temperature_soc / 100, 1) if valid(metrics.temperature_soc) else None
            levels = lambda name: dpm_levels(self.gpu, name)
            out["clock_table"] = [
                {"name": "Shader", "mhz": out["mhz"], "levels": levels("sclk")},
                {"name": "Memory", "mhz": valid(metrics.average_uclk_frequency), "levels": levels("mclk")},
                {"name": "Fabric", "mhz": valid(metrics.average_fclk_frequency), "levels": levels("fclk")},
                {"name": "SoC", "mhz": valid(metrics.average_socclk_frequency), "levels": levels("socclk")},
                {"name": "Video", "mhz": valid(metrics.average_vclk_frequency)},
                {"name": "Video processing", "mhz": valid(metrics.average_vpeclk_frequency)},
                {"name": "NPU", "mhz": valid(metrics.average_ipuclk_frequency)},
            ]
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
        if self.primary == "amd":
            for k in ("gtt_total", "gtt_used", "vram_total", "vram_used"):
                out[k] = read_int(self.gpu + "/mem_info_" + k)
        elif self.primary == "nvidia":
            mem = NvMemory()
            if self.nvidia.lib.nvmlDeviceGetMemoryInfo(self.nvidia.handles[0], C.byref(mem)) == 0:
                out["vram_total"], out["vram_used"] = mem.total, mem.used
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
            # i915 and xe report memory per region instead, with a unit.
            for key, value in fields.items():
                if key.startswith("drm-resident-") and "stolen" not in key:
                    parts = value.split()
                    amount = int(parts[0]) * {"KiB": 1024, "MiB": 1048576, "GiB": 1073741824}.get(parts[1] if len(parts) > 1 else "", 1)
                    mem += amount
                    split["gtt"] += amount
            for key, value in fields.items():
                if key.startswith("drm-engine-") and not key.startswith("drm-engine-capacity"):
                    # Busy time summed over an engine class's instances (two
                    # video engines, say) is divided by their count.
                    capacity = int((fields.get("drm-engine-capacity-" + key[11:]) or "1").split()[0])
                    engines[key[11:]] = engines.get(key[11:], 0) + int(value.split()[0]) // max(1, capacity)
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

        if self.primary == "nvidia":
            nv = self.nvidia.processes(self.nvidia.handles[0])
            for p in procs:
                entry = nv.get(p["pid"])
                if entry:
                    p["gpu_mem"] = entry["mem"] or None
                    p["gpu_vram"] = entry["mem"]
                    p["gpu"] = entry["util"]
                    eb = {k: entry[k] for k in ("enc", "dec") if entry.get(k)}
                    if eb:
                        p["engine_busy"] = eb
                        p["engines"] = sorted(eb)
        # DRM fdinfo carries GPU memory for AMD (and Intel); NVIDIA's driver
        # reports through NVML above instead.
        own = [p for p in procs if self._owned(p["pid"])] if self.primary in ("amd", "intel") else []
        totals = {}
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
                    totals[engine] = totals.get(engine, 0.0) + share
                    if share > 0.5:
                        p["engines"].append(engine)
                        p.setdefault("engine_busy", {})[engine] = round(min(100.0, share), 1)
                    if engine.startswith("gfx") or engine == "render":
                        busiest = max(busiest, share)
            p["gpu"] = round(min(100.0, busiest), 1) if engines else None
        # ROCm/HIP work runs on user-mode queues the kernel never schedules,
        # so fdinfo engine time misses it. KFD lists every user's compute
        # processes with their memory, queues, time evicted and (on newer
        # kernels) how many compute units their waves fill right now.
        by_pid = {p["pid"]: p for p in procs}
        for d in glob.glob(KFD + "/proc/*") if self.kfd else []:
            p = by_pid.get(int(os.path.basename(d)))
            if not p:
                continue
            mem, evicted, occupied, cus = 0, 0, None, 0
            for gid, count in self.kfd.items():
                mem += read_int(d + "/vram_" + gid) or 0
                evicted += read_int(d + "/stats_%s/evicted_ms" % gid) or 0
                occ = read_int(d + "/stats_%s/cu_occupancy" % gid)
                if occ is not None:
                    occupied, cus = (occupied or 0) + occ, cus + count
            ev = self.delta(("kfd", p["pid"], p["_start"]), evicted)
            p["kfd"] = {"queues": len(glob.glob(d + "/queues/*")),
                        "mem": mem,
                        "evicted_pct": round(min(100.0, ev / 10.0 / dt), 1) if ev is not None and dt else None,
                        "cu_pct": round(100.0 * occupied / cus, 1) if occupied is not None and cus else None}
            if "compute" not in p["engines"]:
                p["engines"].append("compute")
            if not p["gpu_mem"]:
                p["gpu_mem"] = mem or None
            if p["kfd"]["cu_pct"] is not None:
                p["gpu"] = max(p["gpu"] or 0, p["kfd"]["cu_pct"])
        for key in [k for k in self.prev if k[0] in ("eng", "kfd") and k[1] not in live]:
            del self.prev[key]
        self.engine_busy = {k: round(min(100.0, v), 1) for k, v in totals.items()}

        top = sorted(procs, key=lambda p: -p["cpu"])[:15]
        gpu_busy = [p for p in procs if p["gpu"]]
        gpu_users = [p for p in procs if p["gpu_mem"]]
        # The biggest by memory too, so the viewer can name the largest one.
        heavy = sorted(procs, key=lambda p: -p["rss"])[:3]
        chosen = {p["pid"]: p for p in top + gpu_users + gpu_busy + heavy}
        result = sorted(chosen.values(), key=lambda p: (-(p["gpu"] or 0), -p["cpu"]))[:25]
        for p in result:
            p.pop("_start", None)
            tag = proc_cmd_tag(p["pid"])
            if tag:
                p["cmd"] = tag
        return result, len(procs)

    @staticmethod
    def _owned(pid):
        if ROOT:
            return True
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
        if self.primary == "tegra":
            gpu, throttling = self.tegra.sample(dt)
        elif self.primary == "nvidia":
            gpu, throttling = self.nvidia.sample(self.nvidia.handles[0], dt)
        procs, count = self.processes(dt, uptime)
        if self.primary == "intel":
            # Engine busy comes from our own processes, so they go first.
            gpu, throttling = self.intel.sample(dt, self.engine_busy)
        elif self.primary not in ("tegra", "nvidia"):
            gpu, throttling = self.gpu_block(metrics), self.throttling(metrics)
            if gpu is not None:
                # Engine time from our own processes' fdinfo: graphics,
                # compute, video and so on. Other users' work needs root.
                gpu["engines"] = [{"name": k, "busy": v} for k, v in sorted(self.engine_busy.items())]
                # With one ROCm job on the GPU, the device's busy figure is
                # that job's, give or take the desktop; say it's an estimate.
                compute = [p for p in procs if p.get("kfd") and p["kfd"]["cu_pct"] is None]
                if len(compute) == 1 and gpu.get("busy") is not None:
                    compute[0]["gpu"] = max(compute[0]["gpu"] or 0, gpu["busy"])
                    compute[0]["gpu_estimated"] = True
        if self.cpu_throttle:
            rose = self.delta(("cpu_throttle",), sum(read_int(f) or 0 for f in self.cpu_throttle))
            if rose and rose > 0:
                throttling = [t for t in throttling or [] if t != "Thermal (CPU)"] + ["Thermal (CPU)"]
        return {
            "type": "sample",
            "time": time.time(),
            "uptime": uptime,
            "cpu": self.cpu(dt, metrics),
            "gpu": gpu,
            "npu": self.npu_block(metrics),
            "throttling": throttling,
            "memory": self.memory(),
            "disks": disks,
            "root_fs": usage,
            "net": self.network(dt),
            "processes": procs,
            "process_count": count,
        }


# -- macOS on Apple silicon
#
# A Mac has no /proc or /sys. CPU time and memory come from the Mach kernel
# through libSystem; the GPU's busy share, its memory and each app's GPU time
# from the I/O Registry (ioreg), which any user can read; processes from ps;
# disks from the storage drivers' counters; network from netstat. None of it
# needs root. Clocks, temperatures and power do (powermetrics), so they are
# reported as null, like any other reading we can't take.

class VmStatistics64(C.Structure):
    _fields_ = [("free_count", C.c_uint), ("active_count", C.c_uint), ("inactive_count", C.c_uint),
                ("wire_count", C.c_uint), ("zero_fill_count", C.c_uint64), ("reactivations", C.c_uint64),
                ("pageins", C.c_uint64), ("pageouts", C.c_uint64), ("faults", C.c_uint64),
                ("cow_faults", C.c_uint64), ("lookups", C.c_uint64), ("hits", C.c_uint64),
                ("purges", C.c_uint64), ("purgeable_count", C.c_uint), ("speculative_count", C.c_uint),
                ("decompressions", C.c_uint64), ("compressions", C.c_uint64), ("swapins", C.c_uint64),
                ("swapouts", C.c_uint64), ("compressor_page_count", C.c_uint), ("throttled_count", C.c_uint),
                ("external_page_count", C.c_uint), ("internal_page_count", C.c_uint),
                ("total_uncompressed_pages_in_compressor", C.c_uint64)]


class SwapUsage(C.Structure):
    _fields_ = [("total", C.c_uint64), ("avail", C.c_uint64), ("used", C.c_uint64),
                ("pagesize", C.c_uint32), ("encrypted", C.c_bool)]


def run(*argv):
    """Output of a fixed system tool (never a shell), or "" if it fails."""
    import subprocess
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=5,
                              env={"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LC_ALL": "C"}).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def clock_seconds(text):
    """ps times: "1:02.50", "3:04:05", "2-03:04:05" into seconds."""
    days, _, rest = text.strip().rpartition("-")
    total = 0.0
    try:
        for part in rest.split(":"):
            total = total * 60 + float(part)
        return total + (int(days) * 86400 if days else 0)
    except ValueError:
        return None


class PowerMetrics:
    """macOS's powermetrics, which only root may run: GPU and CPU cluster
    clocks, CPU, GPU, Neural Engine and whole-chip power, and thermal
    pressure. It streams one plist per interval; a thread keeps the latest."""

    def __init__(self, interval):
        import subprocess
        import threading
        self.latest = {}
        self.when = 0.0
        self.interval = interval
        try:
            self.proc = subprocess.Popen(
                ["/usr/bin/powermetrics", "-i", str(max(200, int(interval * 1000))),
                 "--samplers", "cpu_power,gpu_power,thermal", "-f", "plist"],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
        except OSError:
            self.proc = None
            return
        threading.Thread(target=self._read, daemon=True).start()

    def current(self):
        """The latest reading, or nothing once it's three intervals old (say,
        powermetrics exited), so stale numbers are never shown as live."""
        return self.latest if time.monotonic() - self.when < 3 * max(1.0, self.interval) else {}

    def _read(self):
        import plistlib
        buf = b""
        while True:
            chunk = self.proc.stdout.read1(65536) if hasattr(self.proc.stdout, "read1") else self.proc.stdout.read(4096)
            if not chunk:
                return
            buf += chunk
            while b"</plist>" in buf:
                end = buf.index(b"</plist>") + len(b"</plist>")
                doc, buf = buf[:end].lstrip(b"\0 \r\n"), buf[end:]
                try:
                    self.latest = plistlib.loads(doc)
                    self.when = time.monotonic()
                except Exception:
                    pass
            if len(buf) > 4 << 20:
                buf = b""


MAC_SKIP_NET = re.compile(r"^(lo|gif|stf|anpi|ap|awdl|llw|bridge)\d*$")
IOREG_NUMBER = r'"%s"=(\d+)'


class MacAgent:
    def __init__(self):
        self.lib = C.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
        self.lib.mach_host_self.restype = C.c_uint
        self.lib.sysctlbyname.argtypes = [C.c_char_p, C.c_void_p, C.POINTER(C.c_size_t), C.c_void_p, C.c_size_t]
        self.lib.host_processor_info.argtypes = [C.c_uint, C.c_int, C.POINTER(C.c_uint),
                                                 C.POINTER(C.POINTER(C.c_int)), C.POINTER(C.c_uint)]
        self.lib.host_statistics64.argtypes = [C.c_uint, C.c_int, C.c_void_p, C.POINTER(C.c_uint)]
        self.lib.vm_deallocate.argtypes = [C.c_uint, C.c_size_t, C.c_size_t]
        self.host = self.lib.mach_host_self()
        self.task = C.c_uint.in_dll(self.lib, "mach_task_self_").value
        self.prev = {}
        self.prev_time = None
        self.ncpu = self.sysctl_int("hw.ncpu") or os.cpu_count() or 1
        self.memsize = self.sysctl_int("hw.memsize")
        self.page = self.sysctl_int("hw.pagesize") or PAGE
        # Apple numbers the efficiency cores first, then the performance
        # cores; each kind is its own cluster with its own L2.
        efficiency = self.sysctl_int("hw.perflevel1.logicalcpu") or 0
        performance = self.sysctl_int("hw.perflevel0.logicalcpu") or self.ncpu
        if efficiency and efficiency + performance == self.ncpu:
            self.groups = [list(range(efficiency)), list(range(efficiency, self.ncpu))]
        else:
            self.groups = [list(range(self.ncpu))]
        self.cores = [{"id": i, "threads": [i], "ccd": next(g for g, m in enumerate(self.groups) if i in m)}
                      for i in range(self.ncpu)]
        self.power = PowerMetrics(INTERVAL) if ROOT else None

    # sysctl by name, as an integer, a string or a structure.
    def sysctl_raw(self, name, value):
        size = C.c_size_t(C.sizeof(value))
        ok = self.lib.sysctlbyname(name.encode(), C.byref(value), C.byref(size), None, 0) == 0
        return value if ok else None

    def sysctl_int(self, name):
        value = self.sysctl_raw(name, C.c_int64(0))
        if value is None:
            return None
        return value.value

    def sysctl_str(self, name):
        buf = self.sysctl_raw(name, C.create_string_buffer(256))
        return buf.value.decode(errors="replace") if buf is not None else None

    def delta(self, key, value):
        old = self.prev.get(key)
        self.prev[key] = value
        return None if old is None else value - old

    # -- GPU: one ioreg read gives the device's counters and every client
    def read_gpu(self, dt):
        text = run("/usr/sbin/ioreg", "-l", "-r", "-w0", "-c", "IOAccelerator")
        stats = {}
        for key in ("Device Utilization %", "Renderer Utilization %", "Tiler Utilization %",
                    "In use system memory", "Alloc system memory"):
            m = re.search(IOREG_NUMBER % re.escape(key), text)
            stats[key] = int(m.group(1)) if m else None
        model = re.search(r'"model" = "([^"]*)"', text)
        cores = re.search(r'"gpu-core-count" = (\d+)', text)
        # Each Metal client is its own entry naming the process that opened
        # it, with the GPU time each of its command queues has used so far.
        per_pid = {}
        for chunk in text.split("+-o ")[1:]:
            creator = re.search(r'"IOUserClientCreator" = "pid (\d+), ', chunk)
            if creator:
                used = sum(int(n) for n in re.findall(r'"accumulatedGPUTime"=(\d+)', chunk))
                pid = int(creator.group(1))
                per_pid[pid] = per_pid.get(pid, 0) + used
        busy = {}
        for pid, ns in per_pid.items():
            d = self.delta(("gpu", pid), ns)
            if d is not None and d > 0 and dt:
                busy[pid] = round(min(100.0, d / 1e7 / dt), 1)
        for key in [k for k in self.prev if k[0] == "gpu" and k[1] not in per_pid]:
            del self.prev[key]
        return {"stats": stats, "model": model.group(1) if model else None,
                "cores": int(cores.group(1)) if cores else None, "busy": busy, "clients": set(per_pid)}

    # -- CPU: per-core ticks from the Mach host
    def cpu(self, dt):
        count, info, size = C.c_uint(), C.POINTER(C.c_int)(), C.c_uint()
        threads, kernel, totals = [], [], [0, 0, 0, 0]
        if self.lib.host_processor_info(self.host, 2, C.byref(count), C.byref(info), C.byref(size)) == 0:
            for cpu in range(count.value):
                user, system, idle, nice = (info[cpu * 4 + i] for i in range(4))
                for i, v in enumerate((user, system, idle, nice)):
                    totals[i] += v
                d_busy = self.delta(("cpu", cpu, "busy"), user + system + nice)
                d_idle = self.delta(("cpu", cpu, "idle"), idle)
                d_sys = self.delta(("cpu", cpu, "sys"), system)
                span = (d_busy or 0) + (d_idle or 0)
                threads.append(round(100.0 * d_busy / span, 1) if d_busy is not None and span > 0 else None)
                kernel.append(round(100.0 * d_sys / span, 1) if d_sys is not None and span > 0 else None)
            self.lib.vm_deallocate(self.task, C.cast(info, C.c_void_p).value, size.value * C.sizeof(C.c_int))
        user, system, idle, nice = totals
        d = {k: self.delta(("cpusplit", k), v) for k, v in
             {"user": user + nice, "system": system, "idle": idle}.items()}
        span = sum(v for v in d.values() if v is not None)
        split = util = None
        if span > 0 and None not in d.values():
            split = {"user": round(100.0 * d["user"] / span, 1), "system": round(100.0 * d["system"] / span, 1),
                     "iowait": 0.0, "irq": 0.0}
            util = round(split["user"] + split["system"], 1)
        load = list(os.getloadavg())
        return {
            "split": split, "threads_kernel": kernel, "thread_mhz": [None] * len(threads),
            "ctxt_s": None, "intr_s": None, "blocked": None,
            "core_mhz": None, "core_w": None, "core_c0": None,
            "util": util, "threads": threads, "ccd_mhz": [None] * len(self.groups),
            "temp_c": None, "load": [round(x, 2) for x in load], "running": None, "tasks": None,
        }

    # -- Memory, counted the way Activity Monitor counts it
    def memory(self, gpu):
        vm = VmStatistics64()
        count = C.c_uint(C.sizeof(vm) // 4)
        out = {"total": self.memsize, "available": None, "cached": None, "swap_total": None, "swap_used": None,
               "gtt_total": None, "gtt_used": None, "vram_total": None, "vram_used": None}
        if self.lib.host_statistics64(self.host, 4, C.byref(vm), C.byref(count)) == 0 and self.memsize:
            app = max(0, vm.internal_page_count - vm.purgeable_count)
            used = (app + vm.wire_count + vm.compressor_page_count) * self.page
            out["available"] = max(0, self.memsize - used)
            out["cached"] = (vm.external_page_count + vm.purgeable_count) * self.page
        swap = self.sysctl_raw("vm.swapusage", SwapUsage())
        if swap is not None:
            out["swap_total"], out["swap_used"] = swap.total, swap.used
        # The GPU's share of the one pool. How much of it Metal may wire is
        # a driver limit (iogpu.wired_limit_mb, 0 = the default) that isn't
        # published, so no total is claimed.
        out["gtt_used"] = gpu["stats"].get("In use system memory")
        return out

    # -- Processes from ps, with each one's GPU time from ioreg
    def processes(self, dt, gpu):
        procs, live = [], set()
        for line in run("/bin/ps", "-axo", "pid=,rss=,etime=,time=,comm=").splitlines():
            f = line.split(None, 4)
            if len(f) < 5 or not f[0].isdigit():
                continue
            # Other users name their own processes; a line that doesn't
            # parse is skipped rather than allowed to stop the agent.
            try:
                pid, rss = int(f[0]), int(f[1])
            except ValueError:
                continue
            runtime, cpu_s = clock_seconds(f[2]), clock_seconds(f[3])
            if cpu_s is None:
                continue
            live.add(pid)
            d = self.delta(("proc", pid), cpu_s)
            # A step backwards means the pid now belongs to a new process.
            cpu = round(100.0 * d / dt / self.ncpu, 1) if d is not None and d >= 0 and dt else 0.0
            busy = gpu["busy"].get(pid)
            procs.append({"pid": pid, "name": os.path.basename(f[4].strip()) or f[4].strip(), "cpu": max(0.0, cpu),
                          "rss": rss * 1024, "runtime": round(runtime or 0), "gpu_mem": None,
                          "gpu": busy, "engines": ["Metal"] if pid in gpu["clients"] else []})
        for key in [k for k in self.prev if k[0] == "proc" and k[1] not in live]:
            del self.prev[key]
        top = sorted(procs, key=lambda p: -p["cpu"])[:15]
        gpu_busy = [p for p in procs if p["gpu"]]
        heavy = sorted(procs, key=lambda p: -p["rss"])[:3]
        chosen = {p["pid"]: p for p in top + gpu_busy + heavy}
        return sorted(chosen.values(), key=lambda p: (-(p["gpu"] or 0), -p["cpu"]))[:25], len(procs)

    # -- Disks: bytes and busy time from each storage driver
    def disks(self, dt):
        out = []
        # ioreg doesn't print a driver's BSD name, but it lists the drivers in
        # the order the kernel numbers the disks: the first is disk0, the
        # internal SSD that holds the system.
        lines = run("/usr/sbin/ioreg", "-r", "-w0", "-c", "IOBlockStorageDriver").splitlines()
        for index, line in enumerate(l for l in lines if '"Statistics" = {' in l):
            stats = {k: int(v) for k, v in re.findall(r'"([^"]+)"=(\d+)', line)}
            name = "disk%d" % index
            rd, wr = stats.get("Bytes (Read)", 0), stats.get("Bytes (Write)", 0)
            busy_ns = stats.get("Total Time (Read)", 0) + stats.get("Total Time (Write)", 0)
            d_rd, d_wr = self.delta(("disk", name, "r"), rd), self.delta(("disk", name, "w"), wr)
            d_busy = self.delta(("disk", name, "busy"), busy_ns)
            out.append({"name": name,
                        "read_bps": round(d_rd / dt) if d_rd is not None and dt else None,
                        "write_bps": round(d_wr / dt) if d_wr is not None and dt else None,
                        "active": min(100, round(d_busy / 1e7 / dt)) if d_busy is not None and dt else None,
                        "root": index == 0})
        out.sort(key=lambda d: (not d["root"], d["name"]))
        # "/" is the sealed system volume; your files live on the data
        # volume, which shares the container's free space.
        usage = None
        for mount in ("/System/Volumes/Data", "/"):
            try:
                st = os.statvfs(mount)
                usage = {"total": st.f_blocks * st.f_frsize, "used": (st.f_blocks - st.f_bavail) * st.f_frsize}
                break
            except OSError:
                continue
        return out, usage

    def network(self, dt):
        out = []
        for line in run("/usr/sbin/netstat", "-ibn").splitlines()[1:]:
            f = line.split()
            if len(f) < 10 or not f[2].startswith("<Link#") or MAC_SKIP_NET.match(f[0]):
                continue
            try:
                rx, tx = int(f[-5]), int(f[-2])
            except ValueError:
                continue
            if rx + tx == 0:
                continue
            d_rx, d_tx = self.delta(("net", f[0], "rx"), rx), self.delta(("net", f[0], "tx"), tx)
            out.append({"name": f[0],
                        "rx_bps": round(d_rx / dt) if d_rx is not None and dt else None,
                        "tx_bps": round(d_tx / dt) if d_tx is not None and dt else None})
        out.sort(key=lambda n: -((n["rx_bps"] or 0) + (n["tx_bps"] or 0)))
        return out

    def hello(self):
        gpu = self.read_gpu(None)
        model = self.sysctl_str("machdep.cpu.brand_string")
        name = "%s GPU" % gpu["model"] if gpu["model"] else "Apple GPU"
        product = self.sysctl_str("kern.osproductversion")
        info = {
            "vendor": "apple", "name": name, "max_mhz": None, "unified": True,
            "throttle_kinds": ["Thermal pressure"] if ROOT else [],
            "details": [d for d in [
                ["GPU cores", str(gpu["cores"]) if gpu["cores"] else None],
                ["Driver", "AGX (Metal)"],
                ["Power and clocks", "powermetrics (root)" if ROOT else "need root (powermetrics)"],
                ["macOS", product],
                ["Unified memory", "%.0f GiB" % (self.memsize / 2**30) if self.memsize else None],
            ] if d[1]],
        }
        kinds = ["Efficiency", "Performance"] if len(self.groups) == 2 else []
        return {
            "type": "hello", "version": 1, "host": socket.gethostname(),
            "kernel": "macOS %s" % product if product else os.uname().release,
            "cpu_model": model, "threads": self.ncpu, "ccds": self.groups,
            "cpu_group": "Cluster", "cpu_group_names": kinds,
            "cpu_max_mhz": None, "cpu_min_mhz": None,
            "gpu_name": name, "gpu_max_mhz": None, "gpu": info, "cores": self.cores,
            "cpu_driver": None, "cpu_governor": None, "cpu_epp": None,
            "l3": None, "virtualization": bool(self.sysctl_int("kern.hv_support")),
            "dpm": {}, "npu": False, "interval": INTERVAL, "root": ROOT,
        }

    def sample(self):
        now = time.monotonic()
        dt = now - self.prev_time if self.prev_time else None
        self.prev_time = now
        gpu = self.read_gpu(dt)
        stats = gpu["stats"]
        renderer, tiler = stats.get("Renderer Utilization %"), stats.get("Tiler Utilization %")
        procs, count = self.processes(dt, gpu)
        disks, usage = self.disks(dt)
        boot = self.sysctl_raw("kern.boottime", (C.c_int64 * 2)())
        cpu = self.cpu(dt)
        pm = self.power.current() if self.power else {}
        proc, gpm = pm.get("processor") or {}, pm.get("gpu") or {}
        mw = lambda v: round(v / 1000.0, 2) if isinstance(v, (int, float)) else None
        mhz = lambda v: round(v / 1e6) if isinstance(v, (int, float)) and v > 0 else None
        if proc.get("clusters"):
            # Cluster order follows the CPUs: efficiency first.
            clusters = sorted(proc["clusters"], key=lambda c: min([x.get("cpu", 0) for x in c.get("cpus") or []] or [0]))
            cpu["ccd_mhz"] = [mhz(c.get("freq_hz")) for c in clusters][:len(self.groups)]
            freqs = {x.get("cpu"): mhz(x.get("freq_hz")) for c in clusters for x in c.get("cpus") or []}
            cpu["thread_mhz"] = [freqs.get(i) for i in range(self.ncpu)]
        pressure = pm.get("thermal_pressure")
        return {
            "type": "sample", "time": time.time(),
            "uptime": round(time.time() - boot[0]) if boot is not None else None,
            "cpu": cpu,
            "gpu": {
                "busy": stats.get("Device Utilization %"),
                "mhz": mhz(gpm.get("freq_hz")), "temp_c": None,
                "socket_w": mw(proc.get("combined_power")), "power_w": mw(proc.get("combined_power")), "cap_w": None,
                "gfx_w": mw(proc.get("gpu_power")), "cores_w": mw(proc.get("cpu_power")),
                "ane_w": mw(proc.get("ane_power")), "thermal_pressure": pressure,
                "media": None, "dram_read_mbs": None, "dram_write_mbs": None,
                "renderer": renderer, "tiler": tiler,
                "engines": [e for e in [{"name": "renderer", "busy": renderer}, {"name": "tiler", "busy": tiler}]
                            if e["busy"] is not None],
            },
            "npu": None,
            "throttling": ["Thermal pressure"] if pressure and pressure != "Nominal" else [],
            "memory": self.memory(gpu),
            "disks": disks, "root_fs": usage, "net": self.network(dt),
            "processes": procs, "process_count": count,
        }


# ---------------------------------------------------------------- tokens per second

def model_servers():
    """The llama.cpp servers running here: {pid: (port, model name)}. Only
    ones that listen on loopback or everywhere, since only 127.0.0.1 is ever
    asked, and never one that sleeps when idle: asking would wake it."""
    found = {}
    if sys.platform == "darwin":
        lines = [l.split(None, 1) for l in run("/bin/ps", "-axo", "pid=,args=").splitlines()]
        commands = [(int(l[0]), l[1].split()) for l in lines if len(l) == 2 and l[0].isdigit() and "llama-server" in l[1]]
    else:
        commands = []
        for path in glob.glob("/proc/[0-9]*/cmdline"):
            text = read(path)
            if text and "llama-server" in text:
                commands.append((int(path.split("/")[2]), text.split("\0")))
    for pid, args in commands:
        if not os.path.basename(args[0]).startswith("llama-server"):
            continue
        options = {}
        for i, a in enumerate(args):
            if a.startswith("-"):
                key, eq, value = a.partition("=")
                options[key] = value if eq else args[i + 1] if i + 1 < len(args) else ""
        if "--sleep-idle-seconds" in options or "LLAMA_ARG_SLEEP_IDLE_SECONDS=" in (read("/proc/%d/environ" % pid) or ""):
            continue
        if options.get("--host", "127.0.0.1") not in ("127.0.0.1", "localhost", "0.0.0.0", "::"):
            continue
        port = options.get("--port", "8080")
        if not port.isdigit() or not 0 < int(port) < 65536:
            continue
        name = (options.get("--alias") or options.get("-a") or "").split(",")[0]
        name = name or os.path.basename(options.get("--model") or options.get("-m") or "")
        found[pid] = (int(port), name[:64])
    return found


def count(value):
    return value if isinstance(value, (int, float)) and not isinstance(value, bool) and 0 <= value < 1e15 else 0


class ModelServer:
    """Counts one llama.cpp server's tokens: read (prompt) and written
    (reply). /slots has each request's counts as it runs. /metrics, when the
    server was started with --metrics, has exact totals and times, which
    settle the count whenever it goes quiet: a request can start and finish
    between two looks. Only numbers are kept, never prompts or replies."""

    LIMIT = 4 << 20

    def __init__(self, port, model):
        self.port, self.model = port, model
        self.lock = threading.Lock()
        self.running = True
        self.answered = None               # when it last did
        self.live = [None, None]           # tokens/s now: read, written
        self.fresh = [0.0] * 4             # since take(): tokens read, written; seconds reading, writing
        self.slots = None
        self.has_metrics = True
        self.base = None                   # /metrics totals when counting began
        self.logged = [0.0] * 4            # counted since then

    def get(self, path):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            connection.request("GET", path)
            answer = connection.getresponse()
            body = answer.read(self.LIMIT + 1)
            return body.decode("utf-8", "replace") if answer.status == 200 and len(body) <= self.LIMIT else None
        finally:
            connection.close()

    def totals(self):
        text = self.get("/metrics") if self.has_metrics else None
        found = dict(re.findall(r"^llamacpp:(\w+) ([0-9.eE+-]+)$", text or "", re.M))
        try:
            return [float(found[k]) for k in ("prompt_tokens_total", "tokens_predicted_total",
                                              "prompt_seconds_total", "tokens_predicted_seconds_total")]
        except (KeyError, ValueError):
            self.has_metrics = False
            return None

    def poll(self):
        text = self.get("/slots")
        try:
            slots = json.loads(text) if text else None
        except ValueError:
            slots = None        # some other program has this port
        if not isinstance(slots, list):
            return False
        now = time.monotonic()
        gap = now - self.answered if self.answered else 0
        tokens, seen, busy = [0, 0], {}, False
        for slot in slots[:256]:
            if not isinstance(slot, dict):
                continue
            following = slot.get("next_token")
            if isinstance(following, list):
                following = following[0] if following else None
            written = following.get("n_decoded") if isinstance(following, dict) else None
            current = (slot.get("id_task"), count(slot.get("n_prompt_tokens_processed")), count(written))
            busy = busy or slot.get("is_processing") is True
            seen[slot.get("id")] = current
            if self.slots is None or current[0] is None:
                continue
            old = self.slots.get(slot.get("id"), (None, 0, 0))
            if old[0] != current[0]:
                old = (None, 0, 0)
            tokens = [t + max(0, current[i + 1] - old[i + 1]) for i, t in enumerate(tokens)]
        out = [float(tokens[0]), float(tokens[1]), gap if tokens[0] else 0.0, gap if tokens[1] else 0.0]
        live = [t / gap if gap else 0.0 for t in tokens]
        totals = self.totals()
        if totals and not busy:
            if self.base is None:
                self.base = totals
            else:
                out = [max(0.0, t - b - l) for t, b, l in zip(totals, self.base, self.logged)]
                self.logged = [l + o for l, o in zip(self.logged, out)]
                # Too quick to catch running: its exact speed.
                live = [v or (out[i] / out[i + 2] if out[i + 2] > 0 else 0.0) for i, v in enumerate(live)]
        elif self.base:
            self.logged = [l + o for l, o in zip(self.logged, out)]
        with self.lock:
            self.slots, self.answered, self.live = seen, now, live
            self.fresh = [f + o for f, o in zip(self.fresh, out)]
        return True

    def watch(self):
        while self.running:
            started = time.monotonic()
            wait = INTERVAL
            try:
                if not self.poll():
                    wait = 30       # no /slots here, or it wants a key
            except (OSError, ValueError, http.client.HTTPException):
                wait = max(2.0, INTERVAL)
            time.sleep(max(0.05, wait - (time.monotonic() - started)))

    def take(self):
        with self.lock:
            fresh, self.fresh = self.fresh, [0.0] * 4
            # A long prompt can hold an answer back; its last speed stands a while.
            stale = self.answered is None or time.monotonic() - self.answered > 10
            return self.answered is not None, [None, None] if stale else self.live, fresh


class TokenMeter:
    """Watches every model server on this machine, off the sampling thread."""

    def __init__(self):
        self.servers = {}
        threading.Thread(target=self.search, daemon=True).start()

    def search(self):
        while True:
            try:
                found = model_servers()
            except (OSError, ValueError):
                found = {}
            servers = {}
            for pid, (port, model) in sorted(found.items())[:16]:
                server = self.servers.get(pid)
                if server is None:
                    server = ModelServer(port, model)
                    threading.Thread(target=server.watch, daemon=True).start()
                servers[pid] = server
            for pid, server in self.servers.items():
                if pid not in servers:
                    server.running = False
            self.servers = servers
            time.sleep(10)

    def sample(self):
        """This second's tokens, or None with no model server to ask."""
        taken = [(s.model,) + s.take() for s in list(self.servers.values())]
        taken = [t for t in taken if t[1]]
        if not taken:
            return None
        add = lambda values: round(sum(values), 3) if values else None
        lead = max(taken, key=lambda t: (t[2][0] or 0) + (t[2][1] or 0))
        return {"model": lead[0], "servers": len(taken),
                "read_tps": add([t[2][0] for t in taken if t[2][0] is not None]),
                "write_tps": add([t[2][1] for t in taken if t[2][1] is not None]),
                "read_tok": add([t[3][0] for t in taken]), "write_tok": add([t[3][1] for t in taken]),
                "read_s": add([t[3][2] for t in taken]), "write_s": add([t[3][3] for t in taken])}


def main():
    agent = MacAgent() if sys.platform == "darwin" else Agent()
    emit = lambda obj: sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n") or sys.stdout.flush()
    emit(agent.hello())
    agent.sample()  # primes the counters so the first real sample has rates
    meter = TokenMeter()
    next_tick = time.monotonic()
    while True:
        next_tick += INTERVAL
        time.sleep(max(0.0, next_tick - time.monotonic()))
        started = time.monotonic()
        sample = agent.sample()
        sample["llm"] = meter.sample()
        sample["cost_ms"] = round((time.monotonic() - started) * 1000, 1)
        emit(sample)


if __name__ == "__main__":
    try:
        main()
    except (BrokenPipeError, KeyboardInterrupt):
        pass
