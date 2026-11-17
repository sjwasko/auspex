# halo

![halo watching a Ryzen AI Max+ 395](docs/screenshot.png)

A desktop monitor for watching another machine's CPU, GPU, NPU, memory, disk
and network while it renders video or runs AI jobs. It is built for AMD APUs
like the Ryzen AI Max+ 395 (Strix Halo), where the CPU and GPU share one pool
of memory and most tools only show the GPU's small reserved slice of it.

## How it works

halo runs `ssh <host> python3 -u -` and sends its bundled agent
(`src/agent/halo-agent.py`) over stdin. The agent reads `/proc` and `/sys`
once a second and prints one JSON line per sample. Nothing is installed on the
watched machine, no port is opened, and no root is needed; it only needs
Python 3.8+ there and key-based SSH from here.

What it shows that other monitors miss on these chips:

- **Unified memory**: system RAM, GPU memory borrowed through GTT, and the
  VRAM carve-out in one bar, plus how much room is left for the GPU.
- **GPU memory per process**, from DRM fdinfo (your own processes; other
  users' need root to read).
- **Power and throttling** from the SMU's `gpu_metrics` table: whole-chip,
  core and graphics power, and which limit (sustained, fast, slow power;
  CPU, GPU or SoC temperature) is holding the clocks back.
- **CPU by CCD**: every thread's load, grouped by the L3 cache it shares.
- **NPU and media engine** activity.

Three pages, opened from the sidebar, with `O`/`C`/`G`, or by clicking the
CPU and GPU cards:

- **Overview**: the whole machine at a glance.
- **CPU**: a card per physical core, grouped by CCD, with each core's clock,
  power and C0 residency and a graph for each of its two threads; plus the
  user/system/I/O-wait split, context switches, interrupts and temperature.
- **GPU**: busy, shader clock, power and memory-traffic graphs; every clock
  domain with the steps the driver can pick; seconds spent in each throttle
  state; per-column NPU activity; and GPU memory per process, GTT and VRAM
  separately.

## Use

```sh
halo sw-nimo              # watch one host
halo sw-nimo box2         # several; switch with Ctrl+1–9 or J/K
halo localhost            # this machine
halo agent | ssh host python3 -u -    # run the agent by hand
```

With no arguments halo reads `~/.config/halo/hosts` (one host per line, `#`
comments allowed) and falls back to `localhost`. The **+** under the host list
(or `Ctrl+N`) adds a host, and the **×** on a hovered host removes it; both
are saved back to that file. Hosts given on the command line are not saved.

On Omarchy, Hyprland keeps `Super`+number for workspaces, so use `Ctrl`.

| Key     | Action                       |
|---------|------------------------------|
| `O` `C` `G` | Overview, CPU or GPU page |
| `Tab`   | Next page                    |
| `Esc`   | Back to the overview         |
| `Ctrl`+`1`–`9` | Show host 1 to 9 (`Cmd` on macOS; `Super` too where the desktop leaves it free) |
| `Ctrl`+`N` | Add a host                |
| `J`/`K` | Next / previous host         |
| `Space` | Pause or resume the numbers  |
| `S`     | Change the process sort      |
| `R`     | Reconnect now                |
| `?`     | Show or hide shortcuts       |
| `Q`     | Quit                         |

## Build

```sh
bin/build      # build/halo
bin/test       # Qt tests, including one run of the real agent
bin/install    # makepkg -fsi: installs halo and its launcher entry
```

`HALO_SCREENSHOT=out.png [HALO_SCREENSHOT_SIZE=944x504] build/halo host`
renders the whole window, dialogs included, after a few samples and quits; add
`HALO_PAGE=cpu` or `gpu` to render a detail page.

## GPUs

| GPU | How halo reads it | Notes |
|-----|-------------------|-------|
| AMD (APUs like Strix Halo, and Radeon cards) | sysfs, plus the SMU's `gpu_metrics` table on APUs | Unified-memory view, per-core power, NPU, throttle reasons |
| NVIDIA (proprietary driver) | NVML (`libnvidia-ml.so.1`) through ctypes | Busy, clocks with maxima, VRAM, encode/decode, fan, P-state, PCIe, throttle reasons, and GPU memory and SM use for every process |
| NVIDIA Jetson (JetPack, nvgpu) | sysfs: GPU load, devfreq clocks, INA3221 power rails, thermal zones, fan, cooling devices | Unified memory, power mode, rail power, video/JPEG/VIC engine wake time, thermal and overcurrent throttling |
| Intel graphics (i915, xe) | sysfs: RC6 sleep residency, actual and requested clocks, throttle reasons; engine time from your own processes' DRM fdinfo | Busy as time awake, clocks, throttle reasons (12th gen and later), per-process GPU % and memory for your processes; CPU package temperature, since the iGPU has no sensor |

On a machine with an NVIDIA card, halo watches that card. NVML is slow on
some calls (throttle reasons take 16–33 ms), so the agent reads them every
other second and PCIe throughput every fifth; it costs about 4% of one core.
Cards without a power sensor (the T400, for one) show their limit instead.
A Jetson's GPU is read before NVML is tried, since NVML on a Jetson reports
little. Its driver shows per-process GPU use and memory traffic only to root,
so halo leaves those out and says so. On Intel, the system-wide engine counters (the i915 perf PMU) and RAPL power
need root, so halo shows engine time for your own processes and says power
needs root.

## Limits

- Per-process GPU *activity* on AMD needs `drm-engine-*` lines in fdinfo,
  which amdgpu does not report on every kernel; the column shows "—" without
  them. NVIDIA reports it through NVML.
- One GPU per host: on a machine with an NVIDIA card and Intel graphics,
  only the NVIDIA card is shown.
- The NPU reports activity only through `gpu_metrics`; with no table it shows
  just whether the NPU is awake.
- The `gpu_metrics` decoding covers format 3 (Strix Point and Strix Halo).
  Other AMD GPUs still get busy %, clocks, temperature, power and memory.
