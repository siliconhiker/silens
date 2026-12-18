# Accuracy & Known Limitations

English | [中文](zh-CN/accuracy-and-limitations.md)

## Apple M5 (`t8142`, MacBook Air `Mac17,3`)

- **Per-app watts match the reference dashboard.** In side-by-side 10-minute runs (2026-12-15) under both idle and 1-P-core full load, the top 15 coalitions agreed within ±10% or ±20 mW; CPU, IPC, memory, and verdicts in the Apps table were verified row by row. See [validation-0.3.md](validation-0.3.md).
- **Per-app watts remain an attribution estimate.** Only CPU (including ANE) and GPU rails are attributed to apps; memory, display, SSD, and conversion losses are not split. Idle floors and unlisted/kernel power are listed separately and never shifted onto running apps.
- **CLPC channel IDs vary across major macOS versions.** When a future macOS major release changes channel IDs, attribution falls back to coalition accounting alone, causing idle per-app estimates to read ~35% higher (see [validation-0.3.md](validation-0.3.md)).
- **Whole-machine accuracy: ±0.3 W.** Cross-checked twice on battery against the battery coulomb counter (discharged mAh × voltage) at 7 W and 15 W loads; `PSTR` stayed within ±0.31 W.
- **Whole-machine readings remain valid on AC.** When the battery is neither charging nor discharging, `PSTR` agrees with adapter input power within 0.35 W. While charging, `PSTR` excludes battery charging power: in a 2026-12-13 observation, adapter input was 55.7 W, `PSTR` was 22.5 W, and battery charge intake was 33.2 W (11.8 V × 2.81 A) — accounting for the full budget (observed at a single load point).
- **"Other" reads higher on AC.** On AC power, whole-machine power is metered on the adapter input side, so 20 V-to-system-rail conversion loss is included. With no battery charging, "Other" rises by ~0.07 W per additional W of system power, which SiLens separates into **Power input loss**. While charging, the same ratio is applied to total adapter input, though actual loss is higher (~2.2 W above display calibration in the observation above). Check display share while on battery.
- **"CPU cache" has the weakest rail-mapping evidence.** Its voltage tracks `max(P-core, E-core) + 0.06 V`, so it is inferred to supply the shared cache SRAM.
- **Neural Engine shares the P-core rail.** ANE does not have its own SMC power rail; an app's ANE usage is reflected in its attributed power via model energy share.
- **Wi-Fi and Bluetooth sit inside "Rest of main rail."** Each draws under ~0.2 W at idle and cannot be isolated with this method.
- **"Rest of main rail" includes buck conversion loss:** roughly 1.1 W base overhead plus ~0.4 W per additional W of metered rails (fitted from 6 hours of history on 2026-12-13). The true whole-machine impact of a subsystem is therefore slightly higher than its single-rail cell.
- **Self-overhead.** Version 0.3 samples more frequently (1 s power reads, 5 s points, full per-process `rusage`). Measured over 5 minutes on M5 Air (2026-12-15, release build, window open on Overview, normal recording): **0.61% of one CPU core** on average and **~120 MB** memory. (In v0.2, minimized window overhead was 0.49%; when the window is closed, UI rendering pauses so overhead is lower.) Reading SMC keys remains the main cost because each key waits on an SMC round-trip.
- **Display calibration is specific to `Mac17,3`.** Other M5 models still get the full power breakdown, but without the calibrated expected-display footnote until calibrated or self-learned.

Experimental notes behind these findings are documented in the companion `mac-perf-dashboard` repository.

## Apple M1 (`t8103`, MacBook Air `MacBookAir10,1`)

> Note: Features introduced in v0.3 (Live pages, CLPC channels, and temperature groups) have been verified on M5 only and have not yet been run end-to-end on M1.

- **Whole-machine key is `PSTR`.** On M1, `PPBR` and `Pb0f` exhibit a +1.8–2.5 W zero offset (still reading ~2.5 W on AC with 0 mA battery current) and are not used. `PSTR` matches battery `V × I` / `SystemLoad` on battery and `PDTR` on AC.
- **Two rail differences vs. M5:**
  - **Memory rails are `PR4b` + `PP2b` + `PP9b`** (M1 has no `PP4b`; across two alternating rounds of 4-thread copy vs. compute, `PR4b` rose +1.52–1.53 W at 1.05–1.06 V, matching LPDDR4X VDD2).
  - **SSD NAND rail `PR6b` is metered separately** (2.59 V, 0 W idle, ~0.93–1.12 W under uncached sequential I/O); the SSD controller and ~1.8 W conversion loss remain in "Rest of main rail."
- **Wi-Fi / Bluetooth (BCM4378) sit off the main rail**, inside "Other" (~0.60 W idle with both enabled, ~0.88 W during active downloads). Consequently, `MacBookAir10,1`'s display calibration (~1.62 W at 0% → ~4.43 W at 100%) includes baseline wireless idle power. During Display Sleep, "Other" drops to ~0.33 W (Wi-Fi power-save idle), which SiLens automatically subtracts when computing unattended screen-on drain.
- **Buck conversion loss:** 11 non-SSD workloads fit `Rest of main rail ≈ 1.28 + 0.37 × sum of metered rails` (single-rail steps ~0.25–0.30); runtime savings use a `0.35` factor.
- **AC input loss and USB-C boost loss** have not yet been separately calibrated on M1, so "Other" reads higher on AC; check display and wireless share on battery.
- **Display calibration and nominal battery voltage (11.39 V)** are verified only on `MacBookAir10,1`. Other M1 models (e.g. 13-inch MacBook Pro) still get full rail breakdowns and can self-learn their display curve on battery.
