<p align="center"><img src="assets/brand/silens_logo_vector.svg" width="96" alt="SiLens logo"></p>

<h1 align="center">SiLens</h1>

<p align="center"><b>English</b> | <a href="README.zh-CN.md">简体中文</a></p>

<p align="center">
  <b>A lightweight macOS menu bar app for Apple Silicon that quietly records hardware power rails and per-app energy in the background — surfacing invisible battery drain you don't notice, how much it costs, what to do, and how much battery life you can reclaim.</b>
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-M5%20%C2%B7%20M1-34D399?style=flat-square">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white">
  <img alt="Zero dependencies" src="https://img.shields.io/badge/Zero%20deps-no%20root-A3E635?style=flat-square">
  <a href="https://github.com/siliconhiker/silens/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/siliconhiker/silens?style=flat-square&label=release"></a>
  <a href="./LICENSE"><img alt="License MIT" src="https://img.shields.io/badge/License-MIT-1F6FEB?style=flat-square"></a>
  <a href="https://linux.do"><img alt="LINUX DO" src="https://img.shields.io/badge/LINUX-DO-FFB003.svg?style=flat-square&logo=data:image/svg%2bxml;base64,DQo8c3ZnIHhtbG5zPSJodHRwOi8vd3d3LnczLm9yZy8yMDAwL3N2ZyIgd2lkdGg9IjEwMCIgaGVpZ2h0PSIxMDAiPjxwYXRoIGQ9Ik00Ni44Mi0uMDU1aDYuMjVxMjMuOTY5IDIuMDYyIDM4IDIxLjQyNmM1LjI1OCA3LjY3NiA4LjIxNSAxNi4xNTYgOC44NzUgMjUuNDV2Ni4yNXEtMi4wNjQgMjMuOTY4LTIxLjQzIDM4LTExLjUxMiA3Ljg4NS0yNS40NDUgOC44NzRoLTYuMjVxLTIzLjk3LTIuMDY0LTM4LjAwNC0yMS40M1EuOTcxIDY3LjA1Ni0uMDU0IDUzLjE4di02LjQ3M0MxLjM2MiAzMC43ODEgOC41MDMgMTguMTQ4IDIxLjM3IDguODE3IDI5LjA0NyAzLjU2MiAzNy41MjcuNjA0IDQ2LjgyMS0uMDU2IiBzdHlsZT0ic3Ryb2tlOm5vbmU7ZmlsbC1ydWxlOmV2ZW5vZGQ7ZmlsbDojZWNlY2VjO2ZpbGwtb3BhY2l0eToxIi8+PHBhdGggZD0iTTQ3LjI2NiAyLjk1N3EyMi41My0uNjUgMzcuNzc3IDE1LjczOGE0OS43IDQ5LjcgMCAwIDEgNi44NjcgMTAuMTU3cS00MS45NjQuMjIyLTgzLjkzIDAgOS43NS0xOC42MTYgMzAuMDI0LTI0LjM4N2E2MSA2MSAwIDAgMSA5LjI2Mi0xLjUwOCIgc3R5bGU9InN0cm9rZTpub25lO2ZpbGwtcnVsZTpldmVub2RkO2ZpbGw6IzE5MTkxOTtmaWxsLW9wYWNpdHk6MSIvPjxwYXRoIGQ9Ik03Ljk4IDcwLjkyNmMyNy45NzctLjAzNSA1NS45NTQgMCA4My45My4xMTNRODMuNDI2IDg3LjQ3MyA2Ni4xMyA5NC4wODZxLTE4LjgxIDYuNTQ0LTM2LjgzMi0xLjg5OC0xNC4yMDMtNy4wOS0yMS4zMTctMjEuMjYyIiBzdHlsZT0ic3Ryb2tlOm5vbmU7ZmlsbC1ydWxlOmV2ZW5vZGQ7ZmlsbDojZjlhZjAwO2ZpbGwtb3BhY2l0eToxIi8+PC9zdmc+"></a>
</p>

https://github.com/user-attachments/assets/af8e5a2b-d054-435f-8fc4-0ebd76c73416

<p align="center"><sub>48-second promo (in Chinese): is your MacBook Air M5 draining from the Mac itself or from too many apps? (v0.3.3, original BGM, rendered locally with Remotion).<br>
⬇ <a href="https://github.com/siliconhiker/silens/raw/main/docs/media/silens-promo-v0.3.3.mp4">Download mp4</a></sub></p>

---

## Highlights

- **Find invisible battery drain**: Focuses on battery-only power waste in the background, when locked, or with the lid closed — idle apps holding the GPU, unattended screen-on time, high brightness, USB-C bus-powered devices, and excessive sleep drain.
- **Live diagnostics (v0.3+)**: One-line **Overview** summary (watts, top offender, battery life, thermal risk), **Power & Heat** rail breakdown tree + stacked chart + thermal throttling, and per-**Apps** CPU, GPU, power, memory, and workload verdicts.
- **Zero root, zero dependencies, 100% local**: Reads `AppleSMC` and kernel coalition accounting under normal user privileges, stores data locally only, never phones home, and never kills processes or alters system settings.
- **Bilingual UI**: Switch between English, Chinese, and System default in the bottom-left sidebar.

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
