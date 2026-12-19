# UI & Features Guide

English | [中文](zh-CN/guide.md)

The sidebar on the left is organized into three sections:

- **Live**: `Overview`, `Power & Heat`, and `Apps` — see what is happening right now.
- **History**: `Battery Diagnosis` and `Energy Ranking` — review the past few hours to 30 days for power drains worth acting on.
- **Advanced**: `Rail Readings` — inspect raw SMC power rails when adapting a chip or verifying readings.

The toolbar displays current whole-machine power on the right, and a shared time window picker (15 min to 7 d) on pages that span a time range (`Overview`, `Power & Heat`, `Apps`, and `Battery Diagnosis`). Closing the window keeps SiLens recording quietly in the menu bar; click the menu bar item to reopen the window or quit.

## Live

### Overview

Starts with a single-sentence summary — for example, *"Using 3.9 W, no app stands out. At this rate the battery lasts about 5 h 0 min."* Thermal throttling risk and estimated remaining battery life are included in this headline when applicable.

Three cards below show:
- Per-core CPU utilization, GPU load, and ANE model power;
- Whole-machine power, temperatures, thermal pressure, and battery/runtime;
- Memory pressure, bandwidth, disk I/O, and network throughput.

At the bottom, whole-machine power is split into three segments: **baseline** (always-on overhead, including the display), **load** (scales with workload), and **external** (USB-C power out and adapter input loss).

![Overview](images/overview.png)

### Power & Heat

Combines the **breakdown tree**, a **stacked power chart**, and **jump attribution** (detailed below), followed by **Heat & throttling**: P- and E-cluster frequency and temperature curves overlaid with thermal pressure levels, time spent at each level, peak clocks under load, and recent level transitions. When the system clamps performance (disabling the P cluster and pinning the E cluster to its minimum frequency), a warning banner appears at the top.

![Power & Heat](images/power-heat.png)

### Apps

Shows one row per app (grouping each app with its helper, WebKit, and XPC processes into a single resource coalition), expandable to inspect child processes.

- **Default 8 columns**: App, Verdict (compute-bound, light load, waiting on memory, etc.), CPU (orange P cores, teal E cores), GPU, Power, Cumulative Energy (over the toolbar time window), Memory, and Idle wakeups.
- **Optional columns** (right-click the table header): Sparkline, ANE, IPC, Disk, and Scheduling wait.
- Selecting a row displays all fields and the reasoning behind its verdict below the table; hovering over an app name shows visibility state, grouped process count, category, bundle ID, and path.
- Sortable by CPU, GPU, Power, Cumulative Energy, Memory, or Idle wakeups.

![Apps](images/apps.png)

## History

### Battery Diagnosis

Leads with battery-only average power over the selected window (15 min to 7 d, default 1 h). When running on battery, it also estimates remaining runtime and full-charge runtime at that draw.

Below that, it highlights up to three actionable power drains, stating what caused it, how much energy it used, what to do, and roughly how many minutes of battery life it costs. For background apps you intentionally keep running (sync clients, music players, etc.), click **Ignore for 7 days** or **Ignore always**. An orange dot next to the menu bar wattage indicates unread findings.

### Energy Ranking

Ranks estimated per-app energy usage over the past 24 hours, 7 days, or 30 days (with app icons, localized names, and short descriptions for common system daemons), showing how much went to the GPU and how much occurred in the background or while locked.

The last two rows — **Unlisted processes & kernel** and **Baseline** — account for power that cannot be attributed to any individual app, so all rows sum to the measured CPU and GPU power rails.

## Advanced

### Rail Readings

Displays live readings for every SMC power key. Identified rails show their role (multi-rail modules are numbered such as *Memory 1/3*) with hover tooltips explaining the underlying experimental evidence; unidentified rails are marked *Unknown*. Readings can be copied as JSON.

![Rail Readings](images/rails.png)

## Breakdown Tree

Each tier partitions the tier above it by power; cell width represents share of whole-machine power averaged over the last 30 seconds.

```
Whole machine (Measured)
├─ Main power rail (Measured)              SoC, memory, SSD, and wireless draw from here
│   ├─ Separately metered parts (Measured) CPU (P cores, E cores, cache), GPU, Memory, Other metered parts
│   └─ Rest of main rail (Difference)      Main rail − sum of metered rails: SSD, wireless, buck conversion loss
└─ Off main rail (Difference)              Whole machine − Main power rail
    ├─ USB-C power out (Measured)          Shown when a bus-powered USB-C device is attached
    ├─ USB-C boost loss (Estimate)         Fixed ~0.55 W when USB-C power out is active
    ├─ Power input loss (Estimate)         On AC: max(whole machine, adapter input), ignored below 6 W, ~0.07 W per additional W
    └─ Other (Difference)                  Remainder: mostly the display (backlight + panel driver), plus keyboard backlight, etc.
```

| Tag | Meaning |
|---|---|
| **Measured** | Read directly from a hardware sensor |
| **Inferred** | The wattage is measured, but which subsystem the rail powers was matched via controlled load experiments (Apple does not publish rail names) |
| **Difference** | Not directly metered; computed by subtracting two measured values, so errors from both sides land here |
| **Estimate** | Not directly metered; calculated from empirically fitted constants |

## Jump Attribution

Below the stacked chart, SiLens lists automatically detected power jumps (for example, `14:42 +3.1 W`). Clicking a jump compares the 4 minutes before and after the boundary; you can also click and drag any span on the chart to compare it with an equal-length span immediately before it. The breakdown shows how each hardware block and each app's CPU/GPU power changed, summarized in one sentence.

## Upgrading from 0.2

Version 0.3 replaced the per-app power attribution algorithm. On first launch, SiLens clears old per-app history (Energy Ranking, per-app Battery Diagnosis data, and 6-hour raw shards) while preserving whole-machine and per-block history, sleep logs, and ignore lists. Energy Ranking and Battery Diagnosis note *"Per-app data starts from …"* when the selected time window extends before the upgrade.
