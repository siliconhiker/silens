# How It Works & Methodology

English | [中文](zh-CN/methodology.md)

## Where Power Readings Come From

Every Mac includes a System Management Controller (SMC) that manages power, fans, and sensors. Each reading is exposed under a four-character key; power keys begin with `P` and report watts. Any non-sandboxed process can read them without root privileges.

On Apple M5, 29 keys correspond to individual power rails (named like `PP0b`, `PR8l`), alongside aggregate totals such as `PSTR` (whole machine) and `PMVC` (the ~3.8 V main power rail). Because Apple does not document these keys, rail-to-subsystem mappings are determined by applying isolated workloads and observing which rail responds — hence the **Inferred** tag.

SMC power keys return instantaneous values that can fluctuate by several watts between samples. SiLens reads them every second and records 5-second averages.

**Why not use `powermetrics` / IOReport Energy Model?** `powermetrics` requires root, and on macOS 27 even root cannot read those counters (they stay frozen without an Apple-private entitlement). Moreover, SMC rails reflect board-level hardware measurements, whereas Energy Model is an on-chip model estimate.

## Why the Display Is a "Difference"

The built-in display has no dedicated SMC power key. Controlled experiments show that `Whole machine − Main power rail` stays flat across CPU, GPU, and SSD loads, tracks display brightness closely, and drops near zero when the display sleeps — indicating that backlight and panel driver draw directly from the battery side rather than the main rail. SiLens labels this remainder **Other** rather than *Display* because components like the keyboard backlight also sit outside the main rail.

On calibrated models, the footnote below the breakdown tree states *"By the calibration the screen should be X W, and 'Other' is Y W."* A large gap signals non-display power draw outside the main rail.

## Attributing Rail Power to Apps

Power rails tell you how many watts the P cores drew in total, not which app caused it. Starting in v0.3, SiLens runs a 30-second attribution cycle:

1. **Group by resource coalition.** The macOS kernel aggregates an app with its helper, WebKit, and XPC child processes into a resource coalition, tracking cumulative CPU time, GPU time, kernel model energy, instructions, wakeups, and disk I/O — including system daemons, without root. Each row in the Apps table is one coalition.
2. **Subtract idle floors first.** The four measured rails — P cores (shared with ANE), E cores, CPU cache, and GPU — each have their **idle floor** subtracted: the static power drawn even when idle, which quitting apps cannot reclaim. Floors are self-learned from genuinely idle intervals (display on, no load), falling back to chip-profile defaults until enough samples accumulate; busy intervals are never used.
3. **Split the remainder by model energy share.** The three CPU rails are pooled together, and the GPU rail is handled separately. Each coalition receives `rail_net × (coalition_model_energy / denominator)`. The denominator is `max(sum of all coalition model energies, chip CLPC total model energy for CPU/GPU)`. Any excess belongs to the kernel, interrupts, and short-lived processes and is recorded under **Unlisted processes & kernel** — **never normalized onto whichever apps happen to be running**. The energy model distinguishes P vs. E cores and frequency states, but is only used for proportions; total watts remain anchored to measured rails. As a result, an app's reported watts approximate what you would save by quitting it, including its ANE usage.
4. **Guardrails.** No attribution occurs when CPU and ANE are virtually idle; the model scaling factor is capped at 1.5×; each app's GPU power is capped at `gpuPeakWatts × GPU time fraction`; when CLPC channels are unavailable, unattributed P- and E-cluster busy time is withheld separately per cluster.

Per-app CPU, IPC, and scheduling-wait columns use per-process `rusage` counters for the current user's processes and coalition accounting for system accounts. Verdicts follow 11 deterministic rules. App watts exclude buck conversion losses.

## What Counts as "Invisible Drain"

Battery Diagnosis evaluates **battery-only** intervals and classifies each app's presence every 30 seconds into four states: **foreground**, **visible** (unoccluded on screen, e.g. split view or external display), **background**, and **unattended** (screen locked, display off, or lid closed).

- **Background / unattended app drain**: flagged when an app uses ≥ 0.5 Wh in background + unattended states over the past 24 hours across ≥ 30 active minutes. Energy-based thresholds catch steady trickle drains (e.g., 0.25 W all day = 6 Wh) while ignoring brief spikes (0.3 W for 30 min). Apps meeting the threshold on all 3 recent days are marked **Persistent** and ranked first.
- **2D window occlusion**: macOS's window list does not filter out covered windows, so SiLens clips windows front-to-back in z-order. An app completely covered by a maximized window counts as **background** — one of the most common invisible-drain scenarios.

Additional rules:
- Screen left on with no user input for 5 minutes and no active display-sleep assertion (such as video playback or a call);
- Average screen brightness above 70%;
- USB-C bus-powered peripherals drawing power;
- Off-main-rail power persistently > 0.5 W above the display brightness curve;
- Sustained high WindowServer GPU usage;
- Lid-closed sleep drain exceeding 1% per hour.

## Display Curve Self-Learning

Estimating how much of **Other** belongs to the display requires knowing display power across brightness levels. When a chip profile includes a calibration table for the model, SiLens uses it; otherwise, SiLens learns the curve from battery history by bucketing brightness in 5% steps. Once a bucket accumulates ≥ 30 minutes across at least two distinct hours, SiLens takes the 25th percentile (filtering out additive loads like keyboard backlight or speakers). Uncalibrated brightness buckets never report fabricated savings.

## Jump Detection & Sampling Cadence

**Jump detection**: Whole-machine power is averaged per minute (weighted by true sample duration `dt`). At each minute boundary, SiLens compares the 4-minute average before and after. A boundary qualifies as a jump if the delta is ≥ 0.8 W and ≥ 15% of the preceding baseline, and is the local maximum change within ±5 minutes (so a single step change is reported once).

**Sampling cadence**: Long-term diagnosis and jump attribution require continuous background history, which is why closing the window does not quit SiLens. Three cadences run concurrently:
- **Every 1 s**: whole machine, main rail, and primary block rails;
- **Every 5 s**: record a point (5 s averages, secondary rails, CLPC energy, temperatures, thermal pressure, disk, network);
- **Every 30 s**: per-coalition power attribution.

If whole-machine power jumps by > 0.8 W above the prior 4-minute average, or GPU draw stays elevated outside the foreground app, attribution temporarily switches to a **5 s forensic cadence** for 2 minutes (at most once every 10 minutes). Power-source changes, screen lock, display sleep, and system sleep immediately flush and close the current interval so no single row mixes AC/battery or attended/unattended states. UI updates pause automatically whenever the window is closed or completely occluded.
