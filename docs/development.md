# Building from Source & Architecture

English | [中文](zh-CN/development.md)

## Build & Run

Requires Xcode (or Xcode Command Line Tools) and Swift 6 on Apple Silicon (macOS 14+).

```bash
# Run all unit tests
swift test

# Build, sign, and package a DMG in dist/
scripts/build_dmg.sh
```

`scripts/build_dmg.sh` produces `dist/SiLens.app` and `dist/SiLens-<version>.dmg`. Set `SIGN_ID` to sign with your own certificate and `VERSION` to override the version string.

To run directly during development (**always pass `SILENS_DATA_DIR` so you do not touch your live history database**):

```bash
SILENS_DATA_DIR=/tmp/silens-test swift run SiLens
```

To test **Basic mode** (fallback behavior on an unadapted chip):

```bash
SILENS_PLATFORM=t9999 SILENS_DATA_DIR=/tmp/silens-test swift run SiLens
```

## `siprobe` CLI

`siprobe` shares the exact same collection and breakdown core (`SiLensCore`) as the app and is used for chip adaptation, verifying readings, and benchmarking overhead:

```bash
swift run siprobe info
```

Available subcommands: `info`, `keys`, `diff`, `sample`, `live`, `coalitions`, `ioreport`, `temps`, `gpu`, `cpu`, `topology`, `phase`, `bench`, `watch`, `fill-history`, `export`, and `calibrate-screen`. See the header comment in [Sources/siprobe/main.swift](../Sources/siprobe/main.swift) for usage details.

## Code Structure

```
Sources/
  CSMC/                    C: open AppleSMC, enumerate keys, read single key (struct layout must match kernel driver)
  CSys/                    C: resource coalition accounting, IOReport subscription/sampling (CLPC energy, cluster clocks), HID temps; private symbols loaded via dlopen/dlsym
  SiLensCore/              Headless core library shared by SiLens and siprobe
    Machine.swift          Platform name and hardware model detection
    ChipProfile.swift      Chip profile schema, loader, and platform matching  ← adaptation layer
    Resources/chips/       One JSON file per chip                             ← add new chips here only
    SMC.swift              SMC key enumeration and reading
    Sensors.swift          Monotonic clock, built-in display & brightness, battery/AC, sleep assertions, per-core occupancy
    SystemStats.swift      Memory breakdown & pressure, disk I/O, network
    Coalitions.swift       Resource coalition accounting (CPU, GPU, model energy, instructions, wakeups, disk)
    IOReportSampler.swift  CLPC energy channels and cluster frequency distributions
    Thermal.swift          Thermal pressure level, cluster clocks, temperature groups, clamp detection
    Breakdown.swift        SMC readings → power breakdown blocks; raw sample row
    Floors.swift           Idle floor self-learning and defaults
    AppPower.swift         Floor subtraction and coalition power attribution (pure functions)
    Identity.swift         Process → App resolution (bundle ID, responsible process, parent chain)
    GroupKeys.swift        Coalition → table row key
    ProcessSampler.swift   Per-process rusage (CPU, energy, instructions/cycles, scheduling wait, page-ins, memory, disk, wakeups)
    AppTable.swift         Per-process aggregation and child rows for the Apps view (pure functions)
    Classify.swift         Workload verdicts: compute-bound, light load, memory-bound, etc. (pure functions)
    Overview.swift         Overview headline synthesis (pure functions)
    PowerSegments.swift    Baseline / load / external split
    ThermalSeries.swift    Thermal chart bucketing and per-level statistics
    Presence.swift         Foreground / visible / background / unattended + 2D window occlusion (pure functions)
    ScreenCurve.swift      Display brightness curve self-learning
    Sampler.swift          1 s / 5 s / 30 s main loop, forensic cadence, sleep records, incremental aggregation
    Store.swift            SQLite hourly/minute rollups, thermal events, raw shards; 0.2 → 0.3 migration
    Findings.swift         Invisible-drain rules and actionable recommendations (pure functions)
    Attribution.swift      Jump detection and duration-weighted (dt) span comparison
    L10n.swift             English & Chinese copy
  SiLens/                  SwiftUI menu bar and main window views
  siprobe/                 Command-line probe and calibration tool
Tests/                     Breakdown parity, attribution conservation & guardrails, classification, migration, occlusion, screen curve, jumps, invisible-drain thresholds
scripts/build_dmg.sh       Build → .app → sign → DMG
assets/brand/              App & menu bar icon sources
docs/                      Bilingual user/contributor docs, chip adaptation guide, validation notes, and historical 0.2/0.3 design archives
```

Chip-specific knowledge lives in only two places: `Resources/chips/*.json` (data) and `ChipProfile.swift` (schema). No SMC key names are hardcoded anywhere in sampling, breakdown, attribution, or UI code.

## Why No App Sandbox

Sandboxed processes cannot open `AppleSMC` and would receive zero power readings. Because of this, SiLens cannot be distributed on the Mac App Store and is released as a DMG instead.
