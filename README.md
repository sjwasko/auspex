# auspex

![auspex watching a Ryzen AI Max+ 395](docs/screenshot.png)

A desktop monitor for watching another machine's CPU, GPU, NPU, memory, disk
and network while it renders video or runs AI jobs. It is built for AMD APUs
like the Ryzen AI Max+ 395 (Strix Halo), where the CPU and GPU share one pool
of memory and most tools only show the GPU's small reserved slice of it.

## How it works

auspex runs `ssh <host> python3 -u -` and sends its bundled agent
(`src/agent/auspex-agent.py`) over stdin. The agent reads `/proc` and `/sys`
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
auspex sw-nimo              # watch one host
auspex sw-nimo box2         # several; switch with Ctrl+1–9 or J/K
auspex localhost            # this machine
auspex agent | ssh host python3 -u -    # run the agent by hand
auspex record               # record history with no window (see History)
auspex history              # the GPUs with history, and since when
auspex export sw-nimo --since 7d > nimo.csv   # one GPU's history as CSV
auspex export sw-nimo --since 24h --json      # totals: busy, energy, throttling, top processes
```

With no arguments auspex reads `~/.config/auspex/hosts` (one host per line, `#`
comments allowed) and falls back to `localhost`. The **+** under the host list
(or `Ctrl+N`) adds a host, and the **×** on a hovered host removes it; both
are saved back to that file. Hosts given on the command line are not saved.

On Omarchy, Hyprland keeps `Super`+number for workspaces, so use `Ctrl`.

## History

auspex keeps a year of every GPU it watches in
`~/.local/share/auspex/history.db` (SQLite): each second for the last day, a
per-minute average (with peaks) for 30 days, and a 10-minute average for 365
days; older rows roll off. Each row keeps busy, clock, temperature, power,
graphics power, GPU memory, memory bandwidth, video engines, CPU, throttling,
and the process doing the most GPU work at that moment. Each GPU takes about
30 MB once a year has filled in.

The **History** page (`H`) picks any recorded GPU, on any host, over 1 hour to
365 days. Drag across a graph to zoom in (finer data takes over as the span
narrows), `Backspace` or a double-click to zoom out, `←`/`→` to move. Hovering
shows the time and which process was on the GPU. Above the graphs are the
span's totals: average and peak busy, power, energy, peak temperature, time
throttled, and what was running. `E` saves the span as CSV in your Downloads
folder.

History is recorded while auspex runs. To keep recording with the window
closed, run the bundled user service, which watches the hosts in
`~/.config/auspex/hosts`:

```sh
systemctl --user enable --now auspex-record
```

Only one auspex writes at a time; the window reads the service's history while
the service runs, and takes over when it stops.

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
bin/build      # build/auspex
bin/test       # Qt tests, including one run of the real agent
bin/install    # makepkg -fsi: installs auspex and its launcher entry
bin/deb        # .deb packages for Ubuntu 22.04, 24.04 and 26.04 in dist/ (needs Docker)
```

On Ubuntu, install a package from `dist/` with
`sudo apt install ./auspex_<version>~ubuntu<release>_amd64.deb`; apt pulls in
the Qt 6 libraries and QML modules. To build there by hand instead:
`sudo apt install build-essential qmake6 qt6-base-dev qt6-declarative-dev
libqt6opengl6-dev`, then `bin/build`. The version lives in `pkgbuild/PKGBUILD`.

`AUSPEX_SCREENSHOT=out.png [AUSPEX_SCREENSHOT_SIZE=944x504] build/auspex host`
renders the whole window, dialogs included, after a few samples and quits; add
`AUSPEX_PAGE=cpu` or `gpu` to render a detail page.

## GPUs

| GPU | How auspex reads it | Notes |
|-----|-------------------|-------|
| AMD (APUs like Strix Halo, and Radeon cards) | sysfs, plus the SMU's `gpu_metrics` table on APUs; KFD for ROCm jobs | Unified-memory view, memory bandwidth as a share of peak, memory and fabric clocks, per-core power, NPU, throttle reasons, engine use per process (graphics, compute, video), and every user's ROCm/HIP jobs with their memory and queues |
| NVIDIA (proprietary driver) | NVML (`libnvidia-ml.so.1`) through ctypes | Busy, clocks with maxima, VRAM, encode/decode, encoder sessions with FPS and latency, fan, P-state, PCIe, throttle reasons, time the clock was held back by each cause, energy, and GPU memory, SM and encode/decode use for every process |
| NVIDIA Jetson (JetPack, nvgpu) | sysfs: GPU load, devfreq clocks, INA3221 power rails, thermal zones, fan, cooling devices | Unified memory, power mode, rail power, video/JPEG/VIC engine wake time, thermal and overcurrent throttling |
| Intel graphics (i915, xe) | sysfs: RC6 sleep residency, actual and requested clocks, throttle reasons; engine time from your own processes' DRM fdinfo | Busy as time awake, clocks, throttle reasons (12th gen and later), per-process GPU % and memory for your processes; CPU package temperature, since the iGPU has no sensor |

On a machine with an NVIDIA card, auspex watches that card. NVML is slow on
some calls (throttle reasons take 16–33 ms), so the agent reads them every
other second and PCIe throughput every fifth; it costs about 4% of one core.
Cards without a power sensor (the T400, for one) show their limit instead.
A Jetson's GPU is read before NVML is tried, since NVML on a Jetson reports
little. Its driver shows per-process GPU use and memory traffic only to root,
so auspex leaves those out and says so. On Intel, the system-wide engine counters (the i915 perf PMU) and RAPL power
need root, so auspex shows engine time for your own processes and says power
needs root.

## Security

A watched host is not trusted. Everything its agent sends is cut down before
use (lines to 1 MiB, strings to 256 characters with control characters
removed, lists to 1,024 items), and every label shows text as written, so a
process named `<img src=...>` can't make the window load anything. CSV
exports keep a leading `=`, `+`, `-` or `@` from running as a spreadsheet
formula. Host names that ssh would read as options are refused, wherever
they come from, and ssh keeps its usual host-key checks (`BatchMode` fails on
an unknown key rather than accepting it). Python runs the agent with `-I`, so
nothing in the current directory is imported. History is readable only by
you (`~/.local/share/auspex`, mode 700).

## Limits

- Per-process GPU *activity* on AMD comes from `drm-engine-*` lines in
  fdinfo, which only covers your own processes. ROCm/HIP work runs on
  user-mode queues the kernel never times, so it reads near zero there. auspex
  lists every user's ROCm jobs from `/sys/class/kfd` with their memory and
  queues; with one job on the GPU it shows the device's busy figure as that
  job's, marked `~`. Kernels that report `cu_occupancy` (newer than 7.0) give
  a true per-job figure, which auspex uses when it's there.
- Memory bandwidth's peak is known for Strix Halo, Strix Point, Krackan and
  Phoenix/Hawk Point; other AMD GPUs show GB/s without a share.
- One GPU per host: on a machine with an NVIDIA card and Intel graphics,
  only the NVIDIA card is shown.
- The NPU reports activity only through `gpu_metrics`; with no table it shows
  just whether the NPU is awake.
- The `gpu_metrics` decoding covers format 3 (Strix Point and Strix Halo).
  Other AMD GPUs still get busy %, clocks, temperature, power and memory.
