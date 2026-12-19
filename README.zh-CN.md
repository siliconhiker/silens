# SiLens（硅鉴）

[English](README.md) | 中文

一个常驻菜单栏、很少需要打开的 macOS 功耗诊断工具：在后台安静记录 Apple Silicon 笔记本的电源轨与进程能耗，找出**用电池时察觉不到、却一直在耗电的来源**，告诉你它耗了多少、怎么处理、能多用多久。

- **专注“隐形耗电”**：只在用电池时排查后台、锁屏、合盖后的持续耗电——没在用却占着 GPU 的 App、亮着屏却没人用的时间、偏高亮度、USB-C 外设取电、合盖掉电过快。
- **实时视图（0.3 起）**：**Overview** 一句话说清整机瓦数、谁在耗电、还能用多久和降频风险；**功耗、散热与降频**查看分解树、堆叠图、温度与降频；**各 App** 查看 CPU、GPU、功耗、内存与负载判定。
- **零 root、零依赖、纯本地**：普通用户权限直读 `AppleSMC` 与内核应用组账，数据只存本机不联网，绝不替你结束进程或篡改系统设置。
- **中英文界面**：在窗口左下角随时切换中文、English 或跟随系统。

## 宣传片

<a href="docs/media/silens-promo-v0.3.3.mp4"><img src="docs/media/promo-cover-v0.3.3.png" width="360" alt="SiLens 宣传片封面，点击播放"></a>

48 秒竖屏短片（v0.3.3，配原创 BGM），点封面播放。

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
