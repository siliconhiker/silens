# Adapting a New Chip

English | [中文](zh-CN/adapting-a-chip.md)

Everything SiLens knows about a specific Apple Silicon chip lives in a single JSON file (`Sources/SiLensCore/Resources/chips/<platform>.json`). Adapting a new chip means running a few controlled experiments on that Mac and writing a new JSON profile — no Swift code changes required.

This guide explains why each chip needs its own profile, documents every JSON field, and walks through the experiments step by step. Use the M5 profile ([t8142.json](../Sources/SiLensCore/Resources/chips/t8142.json)) as a reference.

## Why One Profile Cannot Cover Every Chip

The power breakdown relies on SMC power-rail readings, which vary across chips:

- **Key names are undocumented.** `PP0b` powers the P cores on M5, but on another chip it may power something else or not exist at all.
- **Power-tree topology differs.** On M5, the Wi-Fi/Bluetooth chip (N1) draws from the main power rail; on M1 (BCM4378), it sits off the main rail and lands in "Other." The same subtraction captures different components on different chips.
- **Whole-machine key choice requires verification.** On M5, three candidate total-power keys differ by 0.3–0.5 W; checking against the battery coulomb counter identified `PSTR` as the accurate one.
- **Display calibration varies by model.** Even with the same SoC, a 13-inch and 15-inch display draw different power.

Profiles therefore match by SoC platform name (e.g. `t8142`), while display calibrations are keyed per hardware model (e.g. `Mac17,3`) inside the profile.

## Profile Schema

| Field | Meaning | How to Obtain |
|---|---|---|
| `schema` | Schema version, currently `1` | Copy as-is |
| `id`, `name` | Profile identifier and display name | Choose freely; `id` should match the platform name |
| `platforms` | Platform names matched by this profile | "Platform" from `siprobe info` |
| `verifiedModels` | Hardware models verified experimentally | "Model" from `siprobe info`. Other models still use the profile with an unverified notice |
| `keys.total` | Whole-machine power keys; first readable key is used | Step 3 |
| `keys.main` | Main power rail key | Step 4 |
| `keys.acInput` | Adapter input power key (> 0.5 W indicates AC power), or `null` | Plug/unplug AC and see which key jumps from 0 to whole-machine power |
| `keys.battery` | Battery-side power key, used only for labeling in Rail Readings (shows `—` on AC when not charging; AC detection uses `ExternalConnected`). Has a zero offset on M1 and M5. `null` if unused | Same as above, inverted |
| `railPattern` | Full-key regex matching individual power rails | Step 2 |
| `railExclude` | Keys matching `railPattern` that are not individual rails | Step 2 |
| `blocks` | Identified subsystems: `id`, `name`, `keys` (summed rails), optional `group`, `source` (`measured` or `inferred`), and `note` (hover tooltip evidence) | Step 5 |
| `notes.rest` | What sits in "Rest of main rail" | Steps 5 & 6 |
| `notes.off` | What sits in "Other" | Steps 4 & 6 |
| `notes.total` | Whole-machine reading accuracy | Step 3 |
| `blocks[].role` | Attribution bucket: `cpu_p`, `cpu_e`, `cpu_shared` (shared CPU cache), or `gpu`. Starting in v0.3, floors are subtracted and CPU rails are pooled while GPU is attributed separately by coalition model energy share (see [Methodology](methodology.md#attributing-rail-power-to-apps)). Omit to exclude from app attribution | Step 5 |
| `screen` | Display calibration per model; optionally includes `screenOffWatts` ("Other" power during display sleep while awake) | Step 7. Optional — the app self-learns the curve on battery |
| `idleBaselines` | Legacy v0.2 idle baselines; unused in v0.3+ (replaced by `floorDefaults`). Safe to keep | — |
| `gpuPeakWatts` | Peak GPU rail wattage under full GPU load; caps per-app GPU attribution | Step 5 GPU load |
| `conversionLossRatio` | Extra watts in "Rest of main rail" per +1 W across metered rails (buck conversion loss), used for battery-life savings estimates | Step 6 linear fit: `rest ≈ intercept + ratio × sum(rails)` |
| `glassSavingRatio` | Fractional reduction in WindowServer GPU power when reducing Liquid Glass transparency. Omit to report draw without estimated savings | Optional experiment (Step 6) |
| `batteryNominalVolts` | Nominal battery voltage per model (V), used to convert mAh to Wh | Spec-sheet battery Wh ÷ design capacity (mAh) from `siprobe export` × 1000 |

### Fields Added in v0.3

All fields below are optional; omitted fields are simply hidden in the UI. See [t8142.json](../Sources/SiLensCore/Resources/chips/t8142.json) for a complete example.

| Field | Meaning | How to Obtain |
|---|---|---|
| `floorDefaults` | Default idle floors (W) for `cpu_p`, `cpu_e`, `sram`, `gpu`, `rest`, `dram` — static rail draw that quitting apps cannot save. Used until enough genuinely idle samples accumulate | Step 6: low percentile while display is on, system idle, and GPU clients < 1% |
| `clpc` | Hidden CLPC energy-model channels: `driver` (AppleCLPC driver bundle ID), `osMajor` (verified macOS major version), and `channels` (`cpu`, `gpu`, `ane`, `dram`, `dcs`, `pkg` hex channel IDs). Skipped on mismatch, falling back to coalition accounting | Run `siprobe ioreport` and apply GPU-only / ANE-only loads to identify responding channels |
| `temperature` | Temperature groups: `cpuP`, `cpuE`, `gpu`, `ane`, `skin`, `palm`, `battery` (each takes max). Specify full-key `pattern` or `keys`; `preferSuffix` resolves paired keys (on M1, `*z` adds a fixed margin so prefer `*a`); optional `fallbackKeys` / `hidProduct` | `siprobe temps` across 5 min idle, CPU load, and GPU load |
| `peaks` | `ipcP`, `ipcE` (measured peak IPC), `aneModelW` (CLPC model watts at full ANE load) — used as 100% scale in Overview | Tight high-IPC loop; Core ML workload saturating ANE |
| `batteryRatedWh` | Rated battery energy (Wh); remaining energy = remaining capacity × `batteryRatedWh` ÷ design capacity | Spec sheet |
| `restBaseWatts`, `totalUncertaintyWatts` | Base overhead of "Rest of main rail" and whole-machine uncertainty (W), shown in explanatory notes | Step 6 fit intercept; Step 3 cross-check |
| `ui` | `coreNames` (P/E core marketing names), `ipcWidth` (max issue width), `memBandwidthGBs` (theoretical memory bandwidth) | Public specs |
| `liveNotes` | Live-value explanatory lines below the breakdown tree (syntax in [LiveText.swift](../Sources/SiLensCore/LiveText.swift)) | Optional |
| `keyNotes` | Per-key labels and evidence tooltips shown in Rail Readings | Step 5 notes |

### English Copy in Profiles

Every user-facing string in a chip profile supports an English counterpart named with an `En` suffix: `blocks[].nameEn`, `blocks[].noteEn`, `notes.{restEn,offEn,totalEn,mainSubEn,restSubEn,outsideSubEn,offSubEn}`, `keyNotes[].{labelEn,noteEn}`, and `liveNotes.{titleEn,textEn,elseTextEn}`. Missing English fields fall back to the primary string.

Macs without a matching profile enter **Basic mode**: Overview (whole-machine power, per-core occupancy, memory, battery; temperatures require `temperature`), Apps table (kernel model energy for ordering only), kernel-estimated Energy Ranking, and sleep drain. Whole-machine power reads `PSTR` (falling back to battery `V × I` on battery only).

`blocks` defines the bottom-to-top order in the stacked chart. Unmapped rails are never dropped — they are grouped under **Other metered parts**, so the breakdown always sums to whole-machine power.

The breakdown equations are fixed ([Breakdown.swift](../Sources/SiLensCore/Breakdown.swift)):

```
Other               = Whole machine − Main power rail − USB-C power out
Rest of main rail   = Main power rail − sum(all metered rails)
Other metered parts = sum(metered rails not listed in blocks)
```

## Using a Coding Agent

[agent-prompt-adapt-chip.md](agent-prompt-adapt-chip.md) provides a ready-to-paste prompt for coding agents (Claude Code, Codex, Gemini, etc.). It drives `siprobe` through the experiments below, pauses whenever it needs you to unplug AC or change brightness, and writes and validates the JSON profile. Expect 1–2 hours, mostly waiting on measurements.

## Before You Start

Keep everything constant except the load you are testing:

- Run **on battery** (on AC, whole-machine power includes adapter-side conversion loss).
- Unplug all USB-C devices.
- Lock brightness to a fixed level and disable auto-brightness.
- Quit CPU/GPU-heavy apps, pause audio, and wait for fans/temperatures to settle.

Build `siprobe` first:

```bash
swift build --product siprobe
```

The steps below write `siprobe …` as shorthand for `.build/debug/siprobe …`.

## Step 1: Identify the Machine

```bash
siprobe info
```

Record the **platform** and **model**. The chip profile line should report none.

## Step 2: List SMC Power Keys

```bash
siprobe keys 10
```

This prints all floating-point `P*` SMC keys averaged over 10 seconds. Look for three groups:

- **Aggregate totals**: values near expected whole-machine idle draw (4–8 W on a light laptop). On M5 these are `PSTR`, `PPBR`, `Pb0f`, plus `PMVC` a couple of watts lower.
- **Rail clusters**: dozens of small, regularly named keys (on M5, `PP0b`, `PR8l` — 2nd char `P`/`R`, 4th char `b`/`l` for buck/LDO). Capture this pattern in `railPattern`.
- **Exceptions matching the pattern**: if any aggregate key also matches `railPattern`, add it to `railExclude` so it isn't double-counted as a rail (e.g. `PPBR` on M5).

Sanity check: the sum of all individual rails should stay below the main power rail and rise with SoC load.

## Step 3: Pick the Whole-Machine Key

Candidate total keys often differ by a few tenths of a watt. Cross-check against the battery coulomb counter:

1. On battery, hold a steady workload for 15–20 minutes.
2. Read raw remaining capacity and voltage at the start and end:

```bash
ioreg -rn AppleSmartBattery | grep -E '"AppleRawCurrentCapacity"|"Voltage"'
```

3. Compute actual discharge power = `(ΔmAh × average V) / hours`. Compare against `siprobe keys <seconds>` over the same interval and pick the closest key.
4. Repeat at a clearly different load (e.g. 2 busy cores) so you can distinguish a scaling error from a constant offset.

Do not use `Amperage` from `ioreg` as an instantaneous reference — it updates too slowly. Put the winning key first in `keys.total` and record its accuracy in `notes.total`.

## Step 4: Find the Main Power Rail

The main power rail sits below whole-machine power, rises 1:1 with SoC load, and leaves `Whole machine − Main rail` flat across compute loads while tracking display brightness:

```bash
siprobe diff 20 "4-core load" -n 4 -- yes
```

`diff` measures a 20 s baseline, launches the command after `--` (`-n 4` spawns 4 instances) for 20 s, terminates them, and sorts keys by delta. Identify the key whose rise matches whole-machine power, then test brightness:

```bash
siprobe diff 15 "max brightness"
```

(Without a command, raise brightness from minimum to maximum when prompted.) Whole-machine power should rise while the candidate main rail stays flat.

If no such key exists on this chip, see the final section.

## Step 5: Map Individual Rails

Apply one isolated load at a time and observe which rail responds while others stay flat. Repeat each test at least twice.

| Subsystem | Load | What to Look For |
|---|---|---|
| **P cores** | `siprobe diff 20 P-cores -- yes` | Rail with the largest jump; repeat with `-n 4` to confirm further scaling |
| **E cores** | `siprobe diff 20 E-cores -- taskpolicy -b yes` (background QoS stays on E cores; try `-n 6`) | A different rail rises while the P-core rail stays flat |
| **GPU** | Run a GPU-heavy load during phase 2 (GPU Core ML, Metal benchmark, WebGL stress) | One rail jumps strongly; CPU rails move slightly |
| **Memory** | Alternate equal-thread register-only compute vs. large buffer memory copy | Rails that rise only during memory copies (3 rails on M5) |

Tips:

- **Control your baseline.** Compare memory copies against equal-thread pure compute — not idle — otherwise CPU rails confound the delta.
- **Prevent dead-code elimination.** Compilers will optimize away unused `memcpy` loops; include a pointer barrier such as `__asm__ volatile("" : : "r"(dst), "r"(src) : "memory")`.
- **Verify the actual workload.** Oversized buffers trigger paging, collapsing bandwidth and changing rail behavior.
- **Voltage keys help.** Each `PP??` power key pairs with a `VP??` voltage key. Core rails scale voltage with frequency (e.g. 0.62 → 1.01 V on M5 P cores), while DRAM VDD stays nearly constant.
- **Leave uncertain rails unmapped.** Unmapped rails safely land in "Other metered parts." Document evidence strength in `note` and mark matched rails `"source": "inferred"`.

## Step 6: Characterize the Two Differences

Toggle peripherals to verify what lives in **Rest of main rail** and **Other**, and record findings in `notes`:

- **SSD**: Run sustained uncached I/O and see whether "Rest of main rail" or "Other" rises (or a dedicated NAND rail like `PR6b` on M1).
- **Wi-Fi / Bluetooth**: Toggle each off and on (`networksetup -setairportpower en0 off`). On M5 both sit inside "Rest of main rail" (< 0.2 W idle); on M1 both sit in "Other" (~0.6 W idle combined).
- **Keyboard backlight & USB-C power out**: Both sit off the main rail on M5.
- **Display sleep**: Run `pmset displaysleepnow`; "Other" should drop near 0. If a large residual remains, either another component sits off the main rail or `keys.total` reads high (recheck Step 3).
- **Buck conversion loss**: "Rest of main rail" usually scales with SoC load; document the fitted slope in `notes.rest` and `conversionLossRatio`.

## Step 7: Calibrate the Display

Save your draft JSON (with `"screen": {}`) in the user profile directory so it loads immediately without rebuilding:

```bash
mkdir -p ~/Library/Application\ Support/SiLens/chips
```

Place `<platform>.json` there, then run on battery with no USB devices attached:

```bash
siprobe calibrate-screen
```

It steps through 11 brightness levels in shuffled order and then in reverse (10 s per step, discarding the first 4 s) to average out thermal drift (~4 minutes total) and restores your original brightness on exit or Ctrl-C. Paste the final JSON block into `screen`.

## Step 8: Verify

```bash
siprobe info
siprobe sample 6
```

`sample` prints one breakdown line every 5 seconds. Verify:

- `rest` ("Rest of main rail") is never negative under idle or load (negative values mean `railPattern` included a non-rail key or `keys.main` is wrong).
- `off` ("Other") stays nearly flat under CPU/GPU load and tracks display brightness.
- Each workload moves its corresponding block the most.
- Launch the app (it reads your user profile), inspect the tree and stacked chart, and verify jump attribution with a 5-minute load (expect an up-jump and down-jump pointing to your test process).

## Step 9: Submit to the Repository

1. Place the JSON file in `Sources/SiLensCore/Resources/chips/`.
2. Add a unit test in `Tests/SiLensCoreTests/CoreTests.swift` modeled after `testSplitMatchesDashboard` using real captured SMC readings and hand-checked expected values.
3. Add the chip and verified model to `README.md` / `README.zh-CN.md` and document accuracy and caveats in `docs/accuracy-and-limitations.md` (and `docs/zh-CN/`).
4. Run `swift test` and `scripts/build_dmg.sh`.

## Cases the Schema Cannot Express

The current schema assumes three things. If a new chip breaks an assumption, changes are localized:

| Assumption | If Violated | Where to Update |
|---|---|---|
| A single main power rail exists where `Whole − Main ≈ Display` | One fewer tree tier; display cannot be isolated | `Breakdown.split` (make `main` optional) and `Engine.tree()` in `TreeView.swift` |
| Each block is a sum of rails | e.g. requires `Rail A − Rail B` | Add field to `ChipProfile.Block` and update block summing in `Breakdown.split` |
| GPU driver exposes per-process GPU time under `IOAccelerator` `AppUsage` | Affects `siprobe gpu` / `export` only; v0.3 attribution and Apps table read coalition accounting | `GPUClients.swift` |

If you change the semantics of an existing schema field, bump `ChipProfile.currentSchema` and `"schema"` in all JSON files together. Adding optional fields does not require a bump.
