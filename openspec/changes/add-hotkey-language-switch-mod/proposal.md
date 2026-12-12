# Proposal

## Why

《PUKEY GODDESS SHOT TRICK》（内部模块 `Bacchus`，Unreal Engine 5.8）内置了日文、英文与简体中文文本，但原生流程只允许玩家在标题或系统设置菜单中手动切换语言，无法在游玩或对话演出过程中一键对照双语。为满足外语学习与双语对照游玩场景，需要开发一个基于 UE4SS 的轻量级按键切语言 Mod，让玩家能在系统设置中配置“原语言”和“目标语言”，并在游戏中通过键盘或手柄快捷键即时切换并刷新当前界面与台词。

## What Changes

- 新增基于 **UE4SS（Lua）** 的语言切换 Mod（`PukeyLanguageSwitch`），面向《PUKEY GODDESS SHOT TRICK》Windows Steam 版（UE 5.8，`PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe`）。
- 新增双语配置与会话状态管理：支持配置 **原语言（Source Language）**、**目标语言（Target Language）** 与快捷键映射，持久化保存到 Mod 本地配置文件；按键切换仅在当前会话生效，不覆盖用户保存的原语言，下次重启游戏默认恢复原语言。
- 接入游戏原生「系统设置 -> 语言」界面（`WB_Setting` / `EBCS_SettingTab::Language`）：在设置页中呈现并同步修改原语言与目标语言配置；当游戏版本更新导致原生 UMG 控件结构不匹配时，自动安全回退到配置文件模式，不引发崩溃或阻塞切换功能。
- 新增多设备按键切换机制：默认 **PC 键盘 `Q`** 与 **手柄 `L3`（`Gamepad_LeftThumbstick`）** 单键在「原语言 ↔ 目标语言」之间切换，支持自定义键位、防抖以及菜单上下文冲突保护（避免与系统设置内 `Q` 键切换标签页 `IA_MenuPrevious` 冲突）。
- 新增游戏内即时刷新能力：切换语言时同步更新游戏语言子系统、全局可见 UI 与当前正在显示的对话台词（`GetDialogueSubsystem` / `CurrentDialogueRequest`），实现边对话边双语对照。
- 提供 Mod 目录脚手架、配置文件模板、安装/部署辅助脚本与面向 UE 5.8 + UE4SS 的使用说明文档。

## Capabilities

### New Capabilities
- `language-pair-config`: 原语言与目标语言配置项定义、游戏支持语言动态校验、本地配置文件读写与热重载，以及会话临时切换与重启恢复原语言的持久化语义。
- `settings-menu-integration`: 挂接游戏原生「系统设置 -> 语言」界面（`WB_Setting` / `EBCS_SettingTab::Language`）以配置原语言与目标语言、双向同步配置状态，并在控件结构不兼容时提供无崩溃自动回退。
- `hotkey-language-toggle`: 支持 PC 键盘（默认 `Q`）与手柄（默认 `L3`）单键在原语言与目标语言间切换，包含自定义按键映射、连按防抖、以及设置菜单等输入上下文的冲突规避。
- `live-text-refresh`: 切换语言时驱动游戏本地化子系统更新文化环境，即时刷新所有可见界面文本及当前正在演出中的对话台词，并在台词来源无法定位时安全降级为后续台词生效。

### Modified Capabilities
<!-- 无既有主规格需要修改 -->

## Impact

- **新建项目结构**：本仓库将新增 UE4SS Lua Mod 源码目录（如 `mods/PukeyLanguageSwitch/`）、配置模板、开发/部署脚本及中文 `README.md`；不修改游戏原始 `.pak` / `.ucas` / `.utoc` 文件。
- **目标游戏与运行时依赖**：
  - 目标游戏：`PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe`（本地探查版本 `1.0.1.3088`，引擎 `++UE5+Release-5.8`，C++ 模块 `Bacchus`）。
  - 运行框架：需在 `PUKEY_GODDESS_SHOT_TRICK\Binaries\Win64\` 安装兼容 UE 5.8 的 UE4SS（社区已验证 v3.0 实验版 + `dwmapi.dll`，并关闭可能触发崩溃的默认示例/调试 Mod）。
- **交互与兼容性边界**：
  - 不修改游戏原有存档或 `GameUserSettings.ini` 中与语言无关的配置项。
  - 若未来游戏版本调整 `WB_Setting` 布局或 `Bacchus` 对话/设置反射签名，Mod 需具备防御性探测与清晰日志输出，保障最核心的热键切语言与配置文件功能可持续工作。
