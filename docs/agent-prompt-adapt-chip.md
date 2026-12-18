# Coding Agent Prompt: Adapt a New Chip for SiLens

English | [中文](zh-CN/agent-prompt-adapt-chip.md)

> **Usage**: Clone this repository on the target Mac, then paste the **Prompt** section below into your coding agent (Claude Code, Codex, Gemini, etc.).
> The agent will run `siprobe` experiments automatically and pause whenever it needs you to unplug power, adjust brightness, or quit background apps. Expect ~1–2 hours, mostly waiting on measurements.

---

## Prompt

You are creating a new chip profile for **SiLens**, a macOS power diagnostics app, in the repository in the current working directory. First read `docs/adapting-a-chip.md` in full to understand why each chip needs a profile, what every field means, and how each measurement is done. Then read `Sources/SiLensCore/Resources/chips/t8142.json` (Apple M5) as a reference template.

### Safety Boundaries (Mandatory)

- Never use `sudo`, and never modify system settings (display brightness is adjusted and restored automatically by `siprobe calibrate-screen` only).
- Never kill or suspend any of the user's processes. When a quiet baseline is needed, ask the user to quit apps themselves.
- Never upload data over the network. `siprobe export` contains hardware readings only and is safe to include in a pull request.
- Use only built-in tools (`yes`, `taskpolicy`) or small temporary load programs created outside the repository, and delete any temporary programs when done.

### Steps

1. Run `swift build --product siprobe`, and use `.build/debug/siprobe` for all commands below.
2. Run `siprobe info` and `siprobe export 10`, saving the export to `docs/chips/<platform>-export.json`. Verify `gpuClientsReadable` is `true` and that P/E core counts in `cores` match the chip's specs.
3. **Ask the user to prepare**: unplug AC power, unplug USB-C devices, set display brightness to ~50%, turn off auto-brightness, and quit CPU/GPU-heavy apps. Wait for confirmation before continuing.
4. Follow Steps 2–6 of `docs/adapting-a-chip.md`, gathering evidence with `siprobe keys` and `siprobe diff`:
   - **Step 2**: Find the power-rail naming pattern and determine `railPattern` and `railExclude`.
   - **Step 3**: Choose `keys.total`. On battery, hold a steady load for 15–20 minutes, reading `AppleRawCurrentCapacity` and `Voltage` from `ioreg -rn AppleSmartBattery` at start and end to compute actual discharge power, and compare against candidate keys (`PSTR`, `PPBR`, etc.). Repeat at a second distinct load.
   - **Step 4**: Run `siprobe diff 20 4-cores -n 4 -- yes` to identify the main power rail; then ask the user to sweep brightness from minimum to maximum during `siprobe diff` and confirm the candidate main rail stays flat.
   - **Step 5**: Map P cores with `siprobe diff 20 P-cores -- yes` (and `-n 4`); E cores with `siprobe diff 20 E-cores -n 6 -- taskpolicy -b yes`; GPU by running a GPU workload (or a temporary offscreen Metal compute program) during phase 2; Memory by alternating equal-thread register-only compute vs. large-buffer copy (include a pointer barrier like `__asm__ volatile("" : : "r"(dst), "r"(src) : "memory")` so the compiler cannot eliminate the copy). Run at least two trials per subsystem.
   - **Step 6**: Run `siprobe keys 30` at true idle for `floorDefaults`; record peak GPU rail wattage for `gpuPeakWatts`; fit `rest ≈ intercept + ratio × sum(rails)` across multiple loads for `conversionLossRatio`.
5. **Ask the user** (optional, ~4 minutes): on battery with no USB devices attached, run `siprobe calibrate-screen` and paste the result into `screen`. Skipping is fine — the app self-learns the curve on battery.
6. Write `Sources/SiLensCore/Resources/chips/<platform>.json`. Omit uncertain rails from `blocks` (they safely roll into "Other metered parts"), document experimental evidence in every `blocks[].note` (with `noteEn`), and mark load-matched rails `"source": "inferred"`.
7. Verify: run `siprobe sample 6` and confirm `rest` is never negative, `off` stays flat under CPU/GPU load, and brightness changes move only `off`; run `swift test`; run `scripts/build_dmg.sh`, launch the built app, and sanity-check the breakdown tree and ranking.
8. Add a unit test in `Tests/SiLensCoreTests/CoreTests.swift` modeled after `testSplitMatchesDashboard`, using real captured readings and hand-computed expected values.

### Deliverable

Open a pull request titled `Adapt <Chip Name> (<platform>, <model>)` including:

- A summary table for each experimental step (loads, candidate rail readings, conclusions), explicitly noting any weak evidence.
- `docs/chips/<platform>-export.json`.
- Any items you could not confirm that need review by maintainers or other owners of the same hardware.

If you encounter any case listed under "Cases the Schema Cannot Express" in `docs/adapting-a-chip.md` (for example, no single main power rail), stop and describe it in the PR rather than modifying the breakdown code yourself.
