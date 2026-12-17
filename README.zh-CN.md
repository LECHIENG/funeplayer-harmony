# 鸿蒙 NEXT 版 Zune Player

[English](README.md) | **简体中文**

![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-blue)
![Platform: HarmonyOS NEXT](https://img.shields.io/badge/platform-HarmonyOS%20NEXT%20%C2%B7%20API%2026-0A59F7)
![Language: ArkTS](https://img.shields.io/badge/language-ArkTS-3178C6)
![Status: alpha](https://img.shields.io/badge/status-public%20alpha-orange)

把 [**funePLAY**](https://github.com/seilent/funePLAY)（原名 `funeplayer`）——一款面向 Android 数字音频播放器的音乐播放器与 Zune 风格桌面界面——原生移植到 **HarmonyOS NEXT**（纯血鸿蒙）。

本项目用 **ArkTS / ArkUI** 重新实现了 funePLAY 的界面与交互：像素级 Canvas 自绘 UI、自研文字排版引擎、逐帧动画时序、手势层、页面栈转场、屏保/MV 特效引擎，以及曲库、歌单、歌词、设置和均衡器页面，并接入鸿蒙系统能力（`@kit.MediaKit`、`@kit.AudioKit`、`@kit.CoreFileKit`）。

> 暂定名称。"Zune" 是微软公司的商标；本项目是独立的爱好者移植项目，与微软无关，也未获微软认可。

## 截图

以下截图均来自 HarmonyOS NEXT 版应用的实际画面（1140 × 2442）。

| 主屏（左侧露出 Quickplay） | Quickplay 侧栏 | 曲库 |
| :---: | :---: | :---: |
| <img src="docs/screenshots/home.png" width="230" alt="主屏" /> | <img src="docs/screenshots/quickplay.png" width="230" alt="Quickplay 侧栏" /> | <img src="docs/screenshots/library.png" width="230" alt="曲库" /> |

## 主要特性

- **原生重建的像素级界面**：基于 ArkUI Canvas 的自绘渲染（`kit/np`、`kit/screens`、`kit/overlay`、`kit/quickplay`），带页面栈、手势层与 60/120 Hz 空闲刷新节拍。
- **文字排版引擎**：自研双向文本、断行、字素簇与字形排版（`kit/text`、`gen/*`），拼音首字母索引，内置字体覆盖表。
- **主屏与 Quickplay**：大字 Zune 风格主菜单（音乐、播放列表、历史、图片、设置）以及左侧滑入的 Quickplay 面板（正在播放、固定、历史、新增）。
- **曲库**：专辑、艺术家、播放列表、歌曲、流派、文件夹、搜索、收藏、最近历史与播放队列；通过系统文件选择器导入文件夹并递归扫描，支持 `.m3u` / `.m3u8` 播放列表导入以及 ID3 / FLAC 元数据。
- **正在播放**：封面流与分栏布局、封面模糊背景、带偏移编辑的同步歌词、队列面板、音量 HUD 与状态栏。
- **转场与动效**：移植自原版的翻页曲线、正在播放形变、按压回弹、惯性滚动与边缘手势，并内置动效一致性自检。
- **屏保 / MV 特效**：15 个文字与封面场景、字形级排版与碰撞求解、封面像素可视化；同一套 MV 舞台也用于艺术家页。
- **艺术家页**：肖像背景（4 个图片来源，带署名与分源开关）、专辑发光格、字母索引与艺术家环。
- **歌词**：内嵌 ID3v2 USLT / FLAC VORBIS_COMMENT / MP4 ©lyr、同名 `.lrc` 文件，LRCLIB 与网易云歌词查询，支持来源排序、本地缓存与按曲目持久化的歌词偏移。
- **设置与声音**：持久化的声音 / 曲库 / 显示 / 输出 / 电源设置；10 段均衡器引擎与预设（支持 APO 导入导出），EQ 作用于音频流；播放偏好（播完续播、启动恢复）与睡眠定时器。
- **音频**：通过鸿蒙系统播放器（`AVPlayer`）播放，带后台播放服务。
- **在线服务（实验性）**：LRCLIB 与网易云歌词、艺术家图片查询、ListenBrainz 记录；Last.fm 需自备应用凭据，暂未接入。

## 项目状态

这是 **首个公开快照（v1.0.1，2026 年 12 月）**，以 alpha 形式公开，供审阅与共建。项目可在 HarmonyOS SDK 26.0.0 下编译，并在 HarmonyOS NEXT 真机上运行；「已知限制」中列出的模块仍在开发中。

### 已知限制 / 尚未移植

最大的缺口在声音层：原版 funeOS 引擎的能力（USB DAC 直通输出、DSD over DoP、APE / DSF / DFF / CUE 解码、独占采样率以及完整的 funeOS DSP 链）**尚未移植**，目前播放走鸿蒙系统播放器。

- [x] 设置 / 声音 / 曲库 / 显示偏好持久化
- [x] 文件夹扫描与 `.m3u` / `.m3u8` 播放列表
- [x] 本地歌词、LRCLIB + 网易云歌词、歌词偏移与缓存
- [x] 10 段均衡器引擎、预设，EQ 作用于音频流
- [ ] 自定义音频管线的剩余 funeOS DSP 能力（crossfeed、tube、width 后处理仍在完善）
- [ ] USB DAC 输出与独占采样率
- [ ] DSD / DoP、APE / DSF / DFF / CUE 支持
- [ ] 锁屏 / 媒体岛媒体会话（AVSession）
- [ ] Last.fm 记录（需自备私有 API Key；ListenBrainz 接入进行中）
- 原版 funePLAY 的 Android 桌面启动器部分（应用列表、设为桌面）**不在移植范围**——本项目聚焦音乐播放器。

进度规划见 [ROADMAP.md](ROADMAP.md)，已完成内容见 [CHANGELOG.md](CHANGELOG.md) 与 [DEVLOG.md](DEVLOG.md)。

## 仓库结构

```
AppScope/                 应用级配置（包名、图标、名称）
entry/src/main/ets/       ArkTS 源码（约 207 个文件）
  entryability/           UIAbility 入口
  pages/Index.ets         根页面 / 帧循环 / 页面宿主
  kit/np/                 正在播放：模型、布局、绘制、输入、歌词
  kit/screens/            曲库各页（音乐首页、专辑、艺术家、列表、搜索、设置、EQ）
  kit/home/               主屏外壳（音乐 / 播放列表 / 历史 / 设置）
  kit/quickplay/          Quickplay 侧栏
  kit/library/            扫描、元数据、文件夹扫描、m3u、本地歌词、曲库存储
  kit/play/               播放会话、队列、声音设置、播放状态持久化
  kit/motion/             转场、曲线、翻页
  kit/saver/              屏保 / MV 特效驱动（含 mv/）
  kit/text/、gen/         文字排版引擎、字形表、字体覆盖与度量
  kit/api/、online/       平台服务接口；LRCLIB / 网易云 / 图片 / 记录服务
  eq/、lyrics/、settings/ 均衡器引擎、歌词存储、设置持久化
  live/                   后台播放服务
entry/src/main/cpp/       NAPI 原生探针模块（audioprobe）
entry/src/main/resources/ 字体、图标、4 首 ffmpeg 生成的示例音轨
docs/                     架构说明、构建指南、截图
.github/                  Issue 模板、PR 模板
```

## 环境要求与构建

- **DevEco Studio**，HarmonyOS 6 / 7 SDK（compatible 与 target SDK 均为 `26.0.0`，`runtimeOS: HarmonyOS`）。
- 用 DevEco Studio 打开工程根目录，配置签名（Project Structure → Signing Configs；`build-profile.json5` 里的 `signingConfig: 'default'` 引用本地签名，签名材料不入库），然后构建 `entry` 模块 HAP。
- 原生部分：`entry/src/main/cpp/CMakeLists.txt`（arm64-v8a / x86_64）。

命令行构建、签名与 `hdc` 安装步骤见 [docs/BUILDING.md](docs/BUILDING.md)。

应用内置 4 首由 ffmpeg 生成的短音轨（`entry/src/main/resources/rawfile/tracks/`），全新安装、没有本地曲库时也能直接演示播放。

## 参与贡献

欢迎提交 Issue 与 Pull Request——来自 HarmonyOS 真机的 Bug 反馈尤其有价值。请先阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。

- 发现 Bug 或与 funePLAY 有观感差异？用 Bug 报告模板提交 Issue（注明设备型号、HarmonyOS 版本、复现步骤、截图）。
- 想认领路线图里的某一项？先到对应 Issue 下留言说明。

## 致谢与许可

- **GPL-3.0-or-later**，见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。
- 基于 seilent 的 **funePLAY**（原名 funeplayer，<https://github.com/seilent/funePLAY>）与 **funekit** UI 套件（<https://github.com/seilent/funekit>），二者均为 GPL-3.0-or-later。本移植用 ArkTS/ArkUI 复现其视觉设计与行为，并以相同许可发布。
- `entry/src/main/resources/rawfile/fonts` 下的字体来自上游工程（SIL Open Font License 1.1 及上游分发条款），详见 [NOTICE](NOTICE)。
- "Zune" 是微软公司的商标，本项目与微软无关。