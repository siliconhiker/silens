<p align="center"><img src="assets/brand/silens_logo_vector.svg" width="96" alt="SiLens logo"></p>

<h1 align="center">SiLens（硅鉴）</h1>

<p align="center"><a href="README.md">English</a> | <b>简体中文</b></p>

<p align="center">
  <b>一个常驻菜单栏、很少需要打开的 macOS 功耗诊断工具：在后台安静记录 Apple Silicon 笔记本的电源轨与进程能耗，找出用电池时察觉不到、却一直在耗电的来源，告诉你它耗了多少、怎么处理、能多用多久。</b>
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-M5%20%C2%B7%20M1-34D399?style=flat-square">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white">
  <img alt="Zero dependencies" src="https://img.shields.io/badge/%E9%9B%B6%E4%BE%9D%E8%B5%96-root%20%E4%B8%8D%E9%9C%80%E8%A6%81-A3E635?style=flat-square">
  <a href="https://github.com/siliconhiker/silens/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/siliconhiker/silens?style=flat-square&label=release"></a>
  <a href="./LICENSE"><img alt="License MIT" src="https://img.shields.io/badge/License-MIT-1F6FEB?style=flat-square"></a>
  <a href="https://linux.do"><img alt="LINUX DO" src="https://img.shields.io/badge/LINUX-DO-FFB003.svg?style=flat-square&logo=data:image/svg%2bxml;base64,DQo8c3ZnIHhtbG5zPSJodHRwOi8vd3d3LnczLm9yZy8yMDAwL3N2ZyIgd2lkdGg9IjEwMCIgaGVpZ2h0PSIxMDAiPjxwYXRoIGQ9Ik00Ni44Mi0uMDU1aDYuMjVxMjMuOTY5IDIuMDYyIDM4IDIxLjQyNmM1LjI1OCA3LjY3NiA4LjIxNSAxNi4xNTYgOC44NzUgMjUuNDV2Ni4yNXEtMi4wNjQgMjMuOTY4LTIxLjQzIDM4LTExLjUxMiA3Ljg4NS0yNS40NDUgOC44NzRoLTYuMjVxLTIzLjk3LTIuMDY0LTM4LjAwNC0yMS40M1EuOTcxIDY3LjA1Ni0uMDU0IDUzLjE4di02LjQ3M0MxLjM2MiAzMC43ODEgOC41MDMgMTguMTQ4IDIxLjM3IDguODE3IDI5LjA0NyAzLjU2MiAzNy41MjcuNjA0IDQ2LjgyMS0uMDU2IiBzdHlsZT0ic3Ryb2tlOm5vbmU7ZmlsbC1ydWxlOmV2ZW5vZGQ7ZmlsbDojZWNlY2VjO2ZpbGwtb3BhY2l0eToxIi8+PHBhdGggZD0iTTQ3LjI2NiAyLjk1N3EyMi41My0uNjUgMzcuNzc3IDE1LjczOGE0OS43IDQ5LjcgMCAwIDEgNi44NjcgMTAuMTU3cS00MS45NjQuMjIyLTgzLjkzIDAgOS43NS0xOC42MTYgMzAuMDI0LTI0LjM4N2E2MSA2MSAwIDAgMSA5LjI2Mi0xLjUwOCIgc3R5bGU9InN0cm9rZTpub25lO2ZpbGwtcnVsZTpldmVub2RkO2ZpbGw6IzE5MTkxOTtmaWxsLW9wYWNpdHk6MSIvPjxwYXRoIGQ9Ik03Ljk4IDcwLjkyNmMyNy45NzctLjAzNSA1NS45NTQgMCA4My45My4xMTNRODMuNDI2IDg3LjQ3MyA2Ni4xMyA5NC4wODZxLTE4LjgxIDYuNTQ0LTM2LjgzMi0xLjg5OC0xNC4yMDMtNy4wOS0yMS4zMTctMjEuMjYyIiBzdHlsZT0ic3Ryb2tlOm5vbmU7ZmlsbC1ydWxlOmV2ZW5vZGQ7ZmlsbDojZjlhZjAwO2ZpbGwtb3BhY2l0eToxIi8+PC9zdmc+"></a>
</p>

https://github.com/user-attachments/assets/af8e5a2b-d054-435f-8fc4-0ebd76c73416

<p align="center"><sub>48 秒宣传片：MacBook Air M5 掉电快，到底是 Mac 本身在耗，还是 App 开太多（v0.3.3，原创 BGM，本机 Remotion 渲染）。<br>
⬇ <a href="https://github.com/siliconhiker/silens/raw/main/docs/media/silens-promo-v0.3.3.mp4">下载 mp4</a></sub></p>

---

## 核心亮点

- **专注“隐形耗电”**：只在用电池时排查后台、锁屏、合盖后的持续耗电——没在用却占着 GPU 的 App、亮着屏却没人用的时间、偏高亮度、USB-C 外设取电、合盖掉电过快。
- **实时视图（0.3 起）**：**Overview** 一句话说清整机瓦数、谁在耗电、还能用多久和降频风险；**功耗、散热与降频**查看分解树、堆叠图、温度与降频；**各 App** 查看 CPU、GPU、功耗、内存与负载判定。
- **零 root、零依赖、纯本地**：普通用户权限直读 `AppleSMC` 与内核应用组账，数据只存本机不联网，绝不替你结束进程或篡改系统设置。
- **中英文界面**：在窗口左下角随时切换中文、English 或跟随系统。

![Overview](docs/images/zh-CN/overview.png)

![功耗、散热与降频](docs/images/zh-CN/power-heat.png)

## 支持的芯片

| 芯片 | 支持状态 | 说明 |
|---|---|---|
| **Apple M5**（`t8142`） | 完整支持 | 在 MacBook Air（`Mac17,3`）上逐项核对，包含 0.3 实时页、CLPC 通道与温度 |
| **Apple M1**（`t8103`） | 完整支持 | 在 MacBook Air（`MacBookAir10,1`）上核对过电源轨；0.3 实时页、CLPC 通道与温度尚未在 M1 上实测 |
| **其他 Apple Silicon** | 基础模式 | 可看整机功耗、按内核估算的排行与睡眠耗电。欢迎帮忙适配：见[适配新芯片](docs/zh-CN/adapting-a-chip.md)，或直接把[给编程 Agent 的提示词](docs/zh-CN/agent-prompt-adapt-chip.md)交给你的 Agent |

## 下载与安装

需要 **macOS 14 以上**、**Apple Silicon**。

1. 到 [Releases](https://github.com/siliconhiker/silens/releases/latest) 下载 `SiLens-<版本>.dmg`，将 **SiLens** 拖进“应用程序”。
2. 首次打开会被系统拦截（因采用临时签名，未经苹果公证），任选以下一种方式放行：
   - 打开 **系统设置 → 隐私与安全性**，在页面下方 SiLens 被阻止的提示处点 **仍要打开**。
   - 或在终端中移除隔离标记后正常打开：

```bash
xattr -dr com.apple.quarantine /Applications/SiLens.app
```

关闭窗口后 App 留在菜单栏继续记录（显示当前整机功率），点菜单栏图标可重新打开窗口或退出。

> **从 0.2 升级**：0.3 更换了逐 App 分摊算法，首次打开会清空旧算法的逐 App 历史，整机和各模块历史、睡眠记录、忽略列表均保留。

## 文档导航

| 文档 | 内容 |
|---|---|
| [界面与功能指南](docs/zh-CN/guide.md) | 实时页、耗电诊断、耗电排行、电源轨读数、分解树与跳变归因 |
| [原理与统计口径](docs/zh-CN/methodology.md) | SMC 电源轨、屏幕差值、逐 App 分摊与护栏、四态与窗口遮挡、屏幕曲线自学、采样节奏 |
| [精度与已知局限](docs/zh-CN/accuracy-and-limitations.md) | M5 与 M1 实测精度、接电源差异与自身开销 |
| [适配新芯片](docs/zh-CN/adapting-a-chip.md) | 通过新增 JSON 配置适配新芯片的完整实验步骤（无需改 Swift 代码） |
| [给编程 Agent 的提示词](docs/zh-CN/agent-prompt-adapt-chip.md) | 可直接交给 Claude Code、Codex、Gemini 自动完成新芯片适配的提示词 |
| [从源码构建与代码结构](docs/zh-CN/development.md) | `swift test`、`scripts/build_dmg.sh`、`siprobe` 命令行工具、源码目录与不开沙盒的原因 |
| [0.3 验证记录](docs/zh-CN/validation-0.3.md) | M5 与看板逐项对数及自身开销实测数据 |

## 许可证

[MIT](LICENSE)
