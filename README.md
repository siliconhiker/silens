# SiLens

English | [中文](README.zh-CN.md)

A lightweight macOS menu bar app for Apple Silicon that quietly records hardware power rails and per-app energy in the background — surfacing **invisible battery drain** you don't notice, how much it costs, what to do, and how much battery life you can reclaim.

- **Find invisible battery drain**: Focuses on battery-only power waste in the background, when locked, or with the lid closed — idle apps holding the GPU, unattended screen-on time, high brightness, USB-C bus-powered devices, and excessive sleep drain.
- **Live diagnostics (v0.3+)**: One-line **Overview** summary (watts, top offender, battery life, thermal risk), **Power & Heat** rail breakdown tree + stacked chart + thermal throttling, and per-**Apps** CPU, GPU, power, memory, and workload verdicts.
- **Zero root, zero dependencies, 100% local**: Reads `AppleSMC` and kernel coalition accounting under normal user privileges, stores data locally only, never phones home, and never kills processes or alters system settings.
- **Bilingual UI**: Switch between English, Chinese, and System default in the bottom-left sidebar.

## Promo Video

<a href="docs/media/silens-promo-v0.3.3.mp4"><img src="docs/media/promo-cover-v0.3.3.png" width="360" alt="SiLens promo video cover, click to play"></a>

A 48-second vertical promo (v0.3.3, Chinese captions, original BGM). Click the cover to play.

![Overview](docs/images/overview.png)

![Power & Heat](docs/images/power-heat.png)

## Supported Chips

| Chip | Status | Notes |
|---|---|---|
| **Apple M5** (`t8142`) | Full support | Verified on MacBook Air (`Mac17,3`), including v0.3 live views, CLPC channels, and temperatures |
| **Apple M1** (`t8103`) | Full support | Power rails verified on MacBook Air (`MacBookAir10,1`); v0.3 live views, CLPC channels, and temperatures not yet verified on M1 |
| **Other Apple Silicon** | Basic mode | Whole-machine power, kernel-estimated app ranking, and sleep drain. Contributions welcome — see [Adapting a New Chip](docs/adapting-a-chip.md) or hand [Agent Prompt](docs/agent-prompt-adapt-chip.md) to your coding agent |

## Download & Install

Requires **macOS 14+** on **Apple Silicon**.

1. Download `SiLens-<version>.dmg` from [Releases](https://github.com/siliconhiker/silens/releases/latest) and drag **SiLens** into **Applications**.
2. On first launch, macOS will block the app because it is ad-hoc signed (not notarized). Use either option:
   - Open **System Settings → Privacy & Security** and click **Open Anyway** next to the SiLens notice.
   - Or remove the quarantine attribute in Terminal and open normally:

```bash
xattr -dr com.apple.quarantine /Applications/SiLens.app
```

Closing the window keeps SiLens recording in the menu bar (showing current whole-machine watts). Click the menu bar item to reopen the window or quit.

> **Upgrading from 0.2**: v0.3 uses a new per-app attribution algorithm and clears old per-app history on first launch while preserving whole-machine history, sleep logs, and ignore lists.

## Documentation

| Document | Contents |
|---|---|
| [UI & Features Guide](docs/guide.md) | Live views, Battery Diagnosis, Energy Ranking, Rail Readings, Breakdown Tree, and Jump Attribution |
| [How It Works & Methodology](docs/methodology.md) | SMC power rails, display difference, per-app attribution & guardrails, 4-state presence, display curve learning, sampling cadence |
| [Accuracy & Known Limitations](docs/accuracy-and-limitations.md) | Verified M5 & M1 accuracy, caveats, AC vs. battery differences, and self-overhead |
| [Adapting a New Chip](docs/adapting-a-chip.md) | Step-by-step guide to creating a chip profile JSON (no Swift changes needed) |
| [Coding Agent Prompt](docs/agent-prompt-adapt-chip.md) | Ready-to-use prompt for adapting a new Apple Silicon chip with Claude Code, Codex, or Gemini |
| [Building from Source & Architecture](docs/development.md) | `swift test`, `scripts/build_dmg.sh`, `siprobe` CLI, code structure, and why App Sandbox is disabled |
| [v0.3 Validation Notes](docs/validation-0.3.md) | Side-by-side M5 parity measurements and overhead benchmarks |

## License

[MIT](LICENSE)
