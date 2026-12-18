# v0.3 Validation Notes

English | [中文](zh-CN/validation-0.3.md)

## Step 5: Side-by-Side Parity Against Reference Dashboard (2026-12-15, MacBook Air M5, macOS 27)

Method: ran `siprobe live` (the same sampler as the app) alongside polling the reference dashboard's `/api/snapshot` every 5 seconds. Both sides computed `dt`-weighted 10-minute averages aligned by resource coalition ID (`cid`). Idle floors were pinned via `SILENS_FLOORS` to match the dashboard's 7-day learned floors so any remaining delta isolated the attribution algorithm.

### Idle (Display On, Everyday Background)

| Metric | SiLens | Dashboard | Delta |
| --- | --- | --- | --- |
| 4 measured rails | 0.630 W | 0.616 W | +0.014 |
| Idle floors | 0.122 | 0.122 | 0 |
| Listed coalitions | 0.359 | 0.349 | +0.011 |
| Unlisted (kernel / unattributed) | 0.149 | 0.146 | +0.003 |
| `k` / `k_gpu` | 0.594 / 0.489 | 0.578 / 0.492 | |

All top 15 coalitions agreed within ±10% or ±20 mW (largest relative diff 13.3%, 2.4 mW vs. 2.7 mW, well within 20 mW). No guardrails triggered.

### Steady Load (One `yes` Pinning One P Core, 10 Minutes)

| Metric | SiLens | Dashboard | Delta |
| --- | --- | --- | --- |
| 4 measured rails | 8.187 W | 8.213 W | −0.026 |
| Listed coalitions | 7.159 | 7.184 | −0.024 |
| Unlisted | 0.906 | 0.908 | −0.002 |
| `k` / `k_gpu` | 0.994 / 0.331 | 0.994 / 0.328 | |

The loaded coalition measured 6.0005 W vs. 5.9988 W (0.03%). All top 15 coalitions agreed within ±10% or ±20 mW. The 0.026 W difference in measured rails reflects slightly offset SMC read timestamps.

### Risk R2: CLPC Disabled (Guardrail 1 Fallback) Comparison

Two samplers ran concurrently for 6 minutes (31 cycles) at idle with identical floors — one with CLPC enabled, one with `SILENS_NO_CLPC=1`:

| Metric | With CLPC | Without CLPC |
| --- | --- | --- |
| Listed coalitions | 0.271 W | 0.361 W |
| Unlisted | 0.094 W | 0.005 W |
| `k` | 0.557 | 0.760 |

Without CLPC, per-cluster withholding only deducts busy time outside any coalition; kernel and interrupt energy is still proportionally distributed onto apps, making idle per-app estimates ~35% higher (e.g. Chrome 84.8 → 109 mW). Under heavy load both denominators converge (`k ≈ 1`). When a future major macOS release changes CLPC channel IDs, behavior matches the right column until the new channel IDs are mapped.

### Storage Migration (0.2 → 0.3)

Tested on a copy of a live 0.2 data directory via `SILENS_DATA_DIR=<copy> siprobe live 3`: `user_version` migrated 0 → 1; `app_hours` cleared 3,771 legacy rows and began writing `mode = 2`; `sys` and `idle` rows removed from `hour_blocks` while all other block histories remained intact; legacy `raw-*.jsonl` files removed and new `raw-` and `pts-` shards written; minute table recorded 4 rows / 179.6 awake seconds; system-account coalitions marked `apps.is_sys = 1`. Unit tests cover migration, fresh DB initialization, incremental merges, and cross-minute splitting.

### Overview & Heat/Throttling UI (Steps 8 & 9)

Rendered debug builds against a copy of real data using `SILENS_SNAPSHOT` in both English and Chinese. Conditions visually inspected at the time: AC power (not charging), Nominal thermal pressure, unclamped clocks, no USB-C devices, and several minutes of data.

Paths covered by unit tests / code review only at v0.3 release:
- Battery runtime and "lasts about …" headline (`OverviewTests.testHeadlineOrder`);
- Non-Nominal thermal pressure shading, bands, and headline (`ThermalSeriesTests`);
- Clamped performance banner and headline (`Thermal.clamp` tests);
- "External" power segment column (USB-C power out, AC charging input loss);
- 7-day window performance on long-term minute tables (conversion path covered by unit tests).

## Apps Table Parity (Step 10)

Captured simultaneously alongside the running dashboard (cycles offset by a few seconds) and compared row by row by coalition:

| Coalition | CPU (Dashboard / SiLens) | IPC | Memory (MB) | Power (W) | Verdict |
|---|---|---|---|---|---|
| Browser | 59.6 / 60.5 | 2.25 / 2.40 | 3943 / 4116 | 1.116 / 1.155 | Light load / Light load |
| WindowServer (system) | 30.1 / 26.4 | 1.00 / 1.03 | 1047 / 1047 | 0.072 / 0.054 | Light load / Light load |
| launchd (system) | 12.7 / 12.7 | 0.92 / 0.96 | 165 / 165 | 0.024 / 0.025 | Light load / Light load |
| Desktop Chat App A | 7.4 / 7.1 | 2.21 / 2.37 | 3545 / 3561 | 0.073 / 0.065 | Light load / Light load |
| Notes App | 4.8 / 4.8 | 1.66 / 1.67 | 2290 / 2290 | 0.022 / 0.021 | Light load / Light load |
| Chat App B | 4.7 / 4.9 | 2.07 / 2.13 | 2931 / 2931 | 0.008 / 0.007 | Light load / Light load |
| coreaudiod (system) | 3.4 / 3.4 | 1.64 / 1.79 | 51 / 51 | 0.005 / 0.004 | Light load / Light load |
| Editor | 2.2 / 2.2 | 1.31 / 1.33 | 1743 / 1743 | 0.008 / 0.008 | Light load / Light load |

All differences fall within sampling-offset variance; rows near 1–3% CPU occasionally toggle between *Idle* and *Light load* at the threshold. Idle wakeups per coalition can swing >10× between adjacent cycles (e.g. a music app 415 → 18 wakes/s) and require aligned windows when comparing.

Self-overhead: full per-process `rusage` sampling increased `siprobe bench` "per-process CPU" from ~1.7 ms to ~5.2 ms per 30 s cycle (< 0.02% of one core).

Whole-app overhead (release build, window open on Overview, measured for 5 minutes starting 1 minute after launch): **1.83 s / 300 s = 0.61% of one CPU core**, resident memory **~120 MB**.
