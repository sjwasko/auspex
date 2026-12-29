# auspex

**See what your other machines are really doing.** auspex watches the CPU,
GPU, NPU, unified memory, power, disks and network of the machines you render
and run AI jobs on, live and with a year of history, over plain SSH, with
nothing installed on them.

![auspex touring a Ryzen AI Max+ 395 rendering in Blender: overview, GPU, CPU and history](docs/auspex.gif)

It was built for AMD's Halo-class APUs (the Ryzen AI Max+ 395 "Strix Halo"
and its successors), where the CPU and GPU share one big pool of memory and
most tools only see the GPU's small reserved slice of it. It watches NVIDIA
cards, Jetson modules, Intel graphics and Apple silicon Macs too, and runs on
Linux and macOS.

## Why

- **Agentless.** auspex pipes a small, standard-library Python agent over SSH
  to `python3` on the host. No daemon, no open port, no package on the watched
  machine, and no root unless you ask for it.
- **Unified memory, told straight.** System RAM, GPU memory borrowed through
  GTT, and the VRAM carve-out in one bar, with how much room is really left
  for the GPU. On a Mac, the same for Metal.
- **Why the GPU is slow, not just that it's busy.** Which limit holds the
  clocks back (sustained, fast or slow power; CPU, GPU or SoC temperature),
  memory bandwidth as a share of the chip's peak, and every clock domain with
  the steps the driver can choose.
- **Who is using it.** GPU busy and memory per process, every user's ROCm
  jobs, every Metal app's GPU time.
- **A year of history per GPU,** with drag-to-zoom, energy totals, time
  throttled, and what was running at any moment, from one SQLite file.
- **Root when you want it.** Right-click a host to watch it as root for the
  numbers only root may read: Apple's power and clocks, Intel's RAPL power,
  every user's GPU use.
- **Keyboard first,** themed live by Omarchy, translated with it, and
  scriptable from the command line (`history`, `export --json`, `record`).

## Supported

| Runs the window on | Package |
|---|---|
| Omarchy / Arch Linux | `bin/install` (PKGBUILD) |
| Ubuntu 22.04, 24.04, 26.04 | `.deb` from `bin/deb` |
| macOS on Apple silicon | `.dmg` from `bin/macos` |
| Android 8 and later (phones, over Tailscale) | `.apk` from `android/` |

| Watches | Needs on the host |
|---|---|
| Linux on x86-64 or Arm, any distro with Python 3.8+ | key-based SSH and `python3` |
| macOS on Apple silicon | key-based SSH (Remote Login) and `python3` (Xcode command line tools) |

## Install

**Omarchy / Arch:** `bin/install` builds and installs the package, with its
launcher entry, icon and user service.

**Ubuntu:** `bin/deb` builds a package per release in clean containers
(needs Docker), then:

```sh
sudo apt install ./dist/auspex_0.2.4-1~ubuntu24.04_amd64.deb
```

**macOS:** on a Mac with `brew install qt`, `bin/macos` builds `auspex.app`
with Qt inside it and `dist/auspex-<version>-macos.dmg`. Drag auspex to
Applications. The app is signed ad hoc, not notarized, so the first time
right-click it and choose Open (or run `xattr -dr com.apple.quarantine
/Applications/auspex.app`). The bundled app runs on the macOS release its Qt
was built for: Homebrew builds for the Mac it's on.

**Android:** the phone app is a separate, smaller client in `android/`
(Kotlin, Jetpack Compose, and JSch for SSH, since Android has no ssh
command). Build it with `cd android && ./gradlew assembleRelease` (needs
JDK 17+ and the Android SDK), or install `auspex-<version>-android.apk` from
a release. It shows each host's CPU, GPU, memory, processes, network and
disk live; history and root mode stay on the desktop. To set it up:

1. Turn on Tailscale on the phone.
2. In auspex, tap the key at the top and add that line to
   `~/.ssh/authorized_keys` on each machine you want to watch. The key is
   made on the phone and never leaves it.
3. Tap **+** and enter `you@machine`, where machine is its Tailscale name.
   The first time, auspex shows the host's key fingerprint for you to check
   (`ssh-keygen -lf /etc/ssh/ssh_host_ecdsa_key.pub` on the host) before
   trusting it. A key that later changes is refused.

## Use

```sh
auspex sw-nimo                 # watch one host
auspex sw-nimo box2 localhost  # several; switch with Ctrl+1–9 or J/K
auspex                         # the hosts in ~/.config/auspex/hosts
```

The drop-down at the top of the sidebar picks the host on screen, and says when
another one runs hot or drops off. There is no limit on hosts; `Ctrl+1`–`9`
reach the first nine. **+ Add host** under it (`Ctrl+N`) adds one by SSH alias,
hostname or `user@host`; **×** on a hovered host in the list removes it. Both are saved to
`~/.config/auspex/hosts`. Right-click a host to reconnect it or watch it as
root. On macOS the command is `/Applications/auspex.app/Contents/MacOS/auspex`.

**Tokens per second.** When a host runs llama.cpp's `llama-server` (by itself or
behind llama-swap), Overview and GPU show how fast it reads prompts and writes
replies, and History keeps the totals and speeds. The agent asks the server over
loopback on the host and keeps only the counts, never prompts or replies. Start
the server with `--metrics` for exact figures: without it, requests shorter than
a second can be missed and short prompts read low. Servers that need an API key,
listen on another address, or use `--sleep-idle-seconds` (asking would wake them)
are left alone. Other model servers aren't counted yet.

Four pages:

- **Overview**: the whole machine: CPU by cluster, GPU, unified memory, NPU,
  power, disk, network and the top processes.
- **CPU** (`C`): every logical processor's load and kernel time, cores grouped
  by CCD or cluster (efficiency and performance cores on a Mac), clocks,
  per-core power where the chip reports it.
- **GPU** (`G`): busy, clocks, power, memory traffic or Metal memory, every
  clock domain, seconds in each throttle state, NPU activity, and the GPU by
  process.
- **History** (`H`): any recorded GPU over 1 hour to 365 days, with the
  alerts in the span on a lane above the graphs and which limit throttled
  it, and for how long.

### Alerts

The sidebar lists the host's alerts as they happen: what's going on now on
top, then what happened since the window opened, newest first, each with
when it started, how long it lasted and the peaks behind it. An alert is an
**episode**, not a sample: a limit that comes and goes every second (Strix
Halo's power caps under load) is one episode with a count of bursts, and it
ends 10 seconds after the last one. Intel's peak power limit (PL4) is touched
for a moment all day long, so it's an alert only once it lasts a minute; the
throttle history still counts it. Episodes are kept in the history file for a
year.

**Expand** (or `F`) opens every alert full-window, this host's or the
fleet's, by kind, with search. Pick one and **Diagnose with AI**:

- **What was measured** appears at once, from the episode and its history
  (5 minutes either side): length, bursts, time per throttle reason, peak
  temperatures and power, the process behind it.
- **The AI's reading** follows: a verdict with risk and confidence, the
  evidence, why it happened, what to do (now, soon, later) with the command
  and its trade-off, and how to tell it worked.
- **Save as HTML…** writes the report as one self-contained page with its
  charts; **Copy as Markdown** puts it on the clipboard. Reports are kept with
  the episode, so they're there next time.

Commands in a report are suggestions: they are shown and copied, never run.

### Diagnose with AI

Set the engine in `~/.config/auspex/ai.conf`; without it the button stays
off.

```ini
[ai]
; claude: Claude Code (claude -p), with every tool, MCP server and slash
; command turned off, so it can only answer.
engine=claude
timeout=180

; openai: any OpenAI-compatible server (llama-swap, Ollama's /v1, LM Studio).
;engine=openai
;url=https://sw-nimo.tail9803a5.ts.net:9443/v1
;model=flash-next:fast
;key_file=~/.config/auspex/ai.key   ; bearer key, read when asked, never logged
```

What is sent: the episode, the host's CPU and GPU model, its numbers now and
over the episode, and the top processes by name and script name (never their
command lines). With `engine=claude` that goes to Anthropic; with a server of
your own it stays on your network. Everything the hosts or the model send is
treated as text: it is never run, and it is escaped in the HTML.

### Light and dark

The sun/moon button in the header (or `T`) switches between the system
setting, light and dark; the choice is kept. On Omarchy, "system" follows the
Omarchy theme. Corners follow Hyprland's rounding, or 8 px when it's 0.

![The History page: six hours of a Blender render on Strix Halo](docs/history.png)

### Keys

| Key | Action |
|---|---|
| `O` `C` `G` `H` | Overview, CPU, GPU or History |
| `Ctrl+Tab` / `Esc` | Next page / back to the overview (or close Alerts) |
| `Tab`, then `Space` or `Enter` | Move to the next button or row, and press it |
| `F` | Alerts, full window; `↑` `↓` pick, `Enter` diagnoses |
| `T` | Theme: system, light, dark |
| `Ctrl`+`1`–`9`, `J` / `K` | Choose a host |
| `Ctrl`+`N` | Add a host |
| Right-click a host (or `Menu` / `Shift+F10` on it) | Reconnect, watch as root or stop, or remove it |
| `Space` | Pause the numbers (history keeps recording) |
| `S` | Change the process sort |
| `R` | Reconnect now |
| `[` `]` | History: shorter or longer range |
| Drag, `Backspace`, `←` `→` | History: zoom in, zoom out, move |
| `E` | History: save the span as CSV in Downloads |
| `?` / `Q` | Shortcuts / quit |

On Omarchy, Hyprland keeps `Super`+number for workspaces, so hosts use
`Ctrl`; on macOS, `Cmd`.

## Watching as root

Some numbers only root may read: on a Mac, GPU and CPU clocks, CPU, GPU,
Neural Engine and whole-chip power, and thermal pressure (`powermetrics`); on
Intel, package and graphics power (RAPL); on Linux, every user's GPU use.
Right-click a host and choose **Watch as root…**:

![Watching a host as root](docs/root.png)

How the password is handled:

- It is checked with one `sudo -v`, which gets exactly one line and then the
  end of its input, so a wrong password costs one failed attempt, never the
  three that can lock an account. If sudo refuses, auspex forgets the
  password, says why, and keeps watching as you.
- It travels only on stdin, over the host's ssh connection, to
  `/usr/bin/sudo`. It is never on a command line, in a log, or on disk, and it
  stays in memory only until you choose **Stop watching as root** or quit.
  While it's held, auspex turns off its own core dumps.
- The host's key must already be in `known_hosts`
  (`StrictHostKeyChecking=yes`), whatever your ssh config says.
- The script on the host names `sudo`, `python3` and `cat` by absolute path,
  so your PATH there can't swap them. It does trust your account on that
  host: anyone who already controls it could capture a sudo password however
  you type it.

## History

Every GPU auspex watches is kept for a year in one SQLite file
(`~/.local/share/auspex/history.db` on Linux, `~/Library/Application
Support/auspex` on a Mac): each second for the last day, a per-minute average
with peaks for 30 days, and a 10-minute average for 365 days; older rows roll
off. Each row has busy, clock, temperature, power, graphics power, GPU memory,
memory bandwidth, video engines, CPU, throttling, and the process doing the
most GPU work, and from 0.2 the CPU temperature, which throttle reasons were
active (with seconds per reason in the rollups), alert episodes and saved
diagnoses. A GPU takes about 30 MB once a year has filled in, and the file
is readable only by you. 0.2 adds its columns to an older file in place the
first time it opens it; 0.0.2 can still record into the upgraded file.

History is recorded while auspex runs. To keep recording with the window
closed:

```sh
systemctl --user enable --now auspex-record      # Linux

cp pkgbuild/macos/app.auspex.record.plist ~/Library/LaunchAgents/   # macOS
launchctl load ~/Library/LaunchAgents/app.auspex.record.plist
```

Only one auspex writes at a time; the window reads the service's history and
takes over when it stops.

```sh
auspex history                                # GPUs with history, and since when
auspex export sw-nimo --since 7d > nimo.csv   # one GPU's history as CSV
auspex export sw-nimo --since 24h --json      # busy, energy, throttling, top processes
```

## What each GPU shows

| GPU | As you | Added as root |
|---|---|---|
| **AMD** APUs (Strix Halo, Strix Point, Krackan, Phoenix) and Radeon cards | Busy, every clock domain, temperatures, whole-chip, core and graphics power, throttle reasons, memory bandwidth as a share of peak, NPU activity, unified memory, your processes' GPU use by engine, every user's ROCm/HIP jobs | Every user's GPU use by engine |
| **NVIDIA** (proprietary driver, via NVML) | Busy, clocks, VRAM, power, fan, P-state, PCIe, encode/decode with sessions, FPS and latency, throttle reasons and time held back by each, energy, and every process's GPU use | — |
| **NVIDIA Jetson** | Busy, clocks, power rails, power mode, video engines, temperatures, throttling, unified memory | — |
| **Intel** graphics (i915, xe) | Busy as time awake, actual and requested clocks, throttle reasons, your processes' GPU use | Package, core and graphics power (RAPL), every user's GPU use |
| **Apple silicon** | Busy, renderer and tiler, Metal memory, every app's GPU time, CPU by efficiency and performance cluster, memory as Activity Monitor counts it | GPU and CPU cluster clocks, CPU, GPU, Neural Engine and whole-chip power, thermal pressure |

![auspex on a MacBook Air, watching itself](docs/macos.png)

## How it works

```
 your machine                                   watched host
┌───────────────────────┐   ssh host python3   ┌──────────────────────────┐
│ auspex (Qt 6, QML)    │ ───── agent.py ────▶ │ python3 -I (stdlib only) │
│  • sanitizes input    │                      │  /proc, /sys, NVML,      │
│  • draws, alerts      │ ◀── JSON lines/s ─── │  ioreg, ps, powermetrics │
│  • history.db (SQLite)│                      └──────────────────────────┘
└───────────────────────┘
```

The window is C++ and Qt Quick, built with qmake into one binary. The agent
(`src/agent/auspex-agent.py`) is compiled into it and sent on stdin each time
it connects, so updating auspex updates every host. The agent reads `/proc`
and `/sys` on Linux; on a Mac, the Mach kernel through `ctypes`, the I/O
Registry, `ps` and `netstat`. A sample costs it 10–30 ms on Linux and about
100 ms on a Mac.

## Security

A watched host is not trusted:

- Everything its agent sends is cut down before use: lines to 1 MiB, strings
  to 256 characters with control characters removed, lists to 1,024 items,
  and CPU topology to the host's own thread count.
- Every label shows text as written, so a process named `<img src=...>`
  can't make the window fetch anything.
- CSV exports keep a leading `=`, `+`, `-` or `@` from running as a
  spreadsheet formula.
- Host names that ssh would read as options are refused, wherever they come
  from, and an ssh session never forwards your agent, X11 or ports, whatever
  your ssh config says.
- Python runs the agent with `-I`, so nothing in the current directory or
  your `PYTHON*` variables is imported.
- History is readable only by you (mode 700 and 600).

This code has been through two security reviews against the OWASP Top
10:2025. What they found is fixed, except the items listed under Limits:
signing and notarization, and pinned build inputs.

## Develop

```sh
bin/build      # build/auspex (build/auspex.app on a Mac)
bin/test       # Qt tests, including a run of the real agent
bin/install    # Arch package
bin/deb        # Ubuntu packages (Docker)
bin/macos      # macOS app and dmg (Homebrew Qt)
cd android && ./gradlew assembleRelease   # Android APK
```

`AUSPEX_TEST_SUDO_FILE=<file with the sudo password> build/tests/auspex_tests
elevatedLocalAgentRunsAsRoot` tests watching as root for real (add
`AUSPEX_TEST_SUDO_HOST=<host>` to go over ssh).

`AUSPEX_SCREENSHOT=out.png build/auspex host` renders the window offscreen
after a few samples and quits. Add `AUSPEX_PAGE=cpu|gpu|history`,
`AUSPEX_DIALOG=add|elevate|alerts|alerts-diagnose`, `AUSPEX_THEME=light|dark`,
`AUSPEX_AI_CONF=<file>`, `AUSPEX_RANGE=0–5`, `AUSPEX_SCREENSHOT_SIZE=WxH`,
or `AUSPEX_FRAMES=N` with `%1` in the path for an animation's frames. The
version lives in `pkgbuild/PKGBUILD`.

## Limits

- One GPU per host: with an NVIDIA card and Intel graphics, only the card.
- AMD per-process *activity* comes from your own processes' fdinfo. ROCm jobs
  run on queues the kernel never times; auspex lists every user's jobs with
  their memory and queues, and with one job on the GPU shows the device's busy
  figure as that job's, marked `~`. Kernels with `cu_occupancy` give a true
  figure, which auspex uses.
- Memory bandwidth's peak is known for Strix Halo, Strix Point, Krackan and
  Phoenix/Hawk Point; other AMD GPUs show GB/s without a share.
- `gpu_metrics` decoding covers format 3 (Strix Point and Strix Halo).
- Macs report no temperatures without private APIs; as root, thermal pressure
  stands in.
- Watching as root uses `sudo`; `doas` isn't supported.
- Releases aren't signed: the macOS app is signed ad hoc, without Apple's
  notarization or hardened runtime, the `.deb` and `.dmg` files carry no
  signature, and `bin/deb` builds from Ubuntu images by tag rather than by
  digest.
- Watching as root runs the whole agent as root, not just the readings that
  need it.

## License

MIT
