# Tasks

## 1. 项目脚手架、日志与配置持久化

- [x] 1.1 创建 UE4SS Mod 目录结构（`mods/PukeyLanguageSwitch/enabled.txt`、`mods/PukeyLanguageSwitch/Scripts/`）及统一日志模块 `logger.lua`，验证目录与文件完整且支持 `INFO`/`WARN`/`ERROR`/`DEBUG` 分级前缀输出
- [x] 1.2 实现 `config.lua` 的 `config.ini` 读取、默认配置生成、字段合法性校验与写回功能（涵盖 `source_language`、`target_language`、`keyboard_key=Q`、`gamepad_key=Gamepad_LeftThumbstick`、`debounce_ms=200`、`ignore_keyboard_in_setting_menu=true`、`enable_settings_ui_integration=true`、`debug_log=false`），并通过离线 Lua 单元测试脚本验证“首次生成、正常读取、非法语言码/损坏文件容错回退、重复写回幂等性”全部通过
- [x] 1.3 编写本地部署脚本 `scripts/deploy.ps1`（将 `mods/PukeyLanguageSwitch/` 部署至 `PUKEY_GODDESS_SHOT_TRICK\Binaries\Win64\ue4ss\Mods\PukeyLanguageSwitch\`，自动保留目标端已有 `config.ini` 并检查 `dwmapi.dll` 与 `mods.txt` 状态），通过 PowerShell `-WhatIf` 干跑及参数校验确认脚本无语法错误且路径检测准确

## 2. UE4SS 运行时反射校准

- [x] 2.1 编写只读运行时探查脚本 `tools/inspect_runtime.lua`（输出 `BCS_UserSettingsSubsystem` / `BCS_GameUserSettings` 实际路径、`SupportedLanguages` 元素字段、`PreviewLanguage` 与 `SetLanguageByIndex` 签名、`GetDialogueSubsystem` 与 `BCS_DialogueRequest` 字段，以及 `WB_Setting` 语言页控件树），并在安装好 UE 5.8 兼容版 UE4SS 的本地游戏中运行，在 `UE4SS.log` 中验证采集到完整反射信息
- [x] 2.2 基于实机探查日志确认 `PreviewLanguage` 与 `SetLanguageByIndex` 对 UI 刷新与磁盘持久化的实际差异，以及 `WB_Setting` 语言标签页的父容器与按钮类名，将校准结果固化到模块常量定义中并核对无未解符号

## 3. 语言桥接与会话临时切换

- [x] 3.1 实现 `language_bridge.lua` 动态读取游戏 `SupportedLanguages` 并建立标准语言代码（如 `ja`、`en`、`zh-Hans`）与游戏索引的双向映射，通过离线逻辑测试与游戏启动日志验证动态枚举准确且不依赖硬编码顺序
- [x] 3.2 实现会话内临时语言切换接口（优先使用实机确认的非持久化路径 `PreviewLanguage`，若刷新不完整则使用 `SetLanguageByIndex` 并配合启动恢复保护）与“原语言与目标语言相同则跳过”的保护逻辑，实机验证按键切换不报错且目标语言正确生效
- [x] 3.3 实现启动初始化阶段自动恢复 `config.ini` 中 `source_language` 的钩子逻辑，实机验证“切换为目标语言 → 退出游戏 → 重启游戏”后游戏自动恢复为原语言

## 4. 键盘与手柄双端快捷键输入

- [x] 4.1 实现 `input_manager.lua` 的键盘热键监听（默认 `Q`，支持配置任意合法 UE4SS 键名及设空禁用）与 `ExecuteInGameThread` 安全派发，实机验证在标题与游玩界面按 `Q` 可在原语言与目标语言间单键往返切换
- [x] 4.2 实现手柄按键边沿检测轮询（默认 `L3` / `Gamepad_LeftThumbstick`，支持自定义键名及设空禁用），在实机接入游戏手柄（含 Steam Input 场景核验）验证按 `L3` 可稳定单键切换且长按超过 1 秒仅触发一次
- [x] 4.3 实现防抖窗口（默认 `200ms`）与菜单上下文冲突保护（当 `IsSettingMenuOpen()` 为真或存在活跃 `WB_Setting` 且 `ignore_keyboard_in_setting_menu=true` 时抑制键盘 `Q` 切换），实机验证在系统设置页按 `Q` 正常切换上一标签页而不触发语言切换，且快速连按不产生抖动

## 5. 对话台词与可见界面即时刷新

- [x] 5.1 实现 `dialogue_refresher.lua` 的上下文捕获钩子（监听 `LocalizeSystem` 查表与对话子系统 `HandleDialogueRequest` / `ChangeCurrentDialogueText*` / `ShowChoiceDialogueText` / 文本展开完成事件），通过开启 `debug_log=true` 实机验证在普通对话与分支选项弹出时能准确记录当前台词键与展开状态
- [x] 5.2 实现切换语言时的原地重刷逻辑（驱动 `OnCultureChanged` / `OnGameUserSettingsUINeedsUpdate` 刷新可见 HUD 与菜单，同时按新语言重查当前台词并原地更新对话框文本，对已展开台词保持完整显示且不跳句、不重播语音），实机验证在台词展开中与展开完毕状态下往返按 `Q`/`L3` 均能准确刷新双语对照
- [x] 5.3 实现无本地化键台词或重刷异常时的安全降级逻辑，验证异常场景下不清空当前对话框、不抛出未捕获错误，且下一句正常台词自动采用新语言

## 6. 原生系统设置语言页集成

- [x] 6.1 实现 `settings_ui.lua` 监听 `WB_Setting` 实例与 `EBCS_SettingTab::Language` 激活事件，将原生语言选择与 Mod 的“原语言”同步，并在原生语言容器下克隆/追加同风格的“目标语言”选择行，实机验证鼠标、键盘方向键与手柄均可正常操作两项配置且焦点链完好
- [x] 6.2 实现系统设置界面修改与 `config.ini` 的双向同步（修改原语言立即同步更新游戏当前显示语言与 `source_language`；修改目标语言仅更新 `target_language` 并即时作用于后续热键切换），实机验证修改后关闭重开设置页与重启游戏状态均与 `config.ini` 一致
- [x] 6.3 实现 `pcall` 防御边界与控件结构不兼容时的自动回退逻辑（以及 `enable_settings_ui_integration=false` 配置开关），通过模拟缺失控件名的负向测试验证日志输出清晰告警、原生设置页不受影响且热键与 `config.ini` 继续正常工作

## 7. 主入口编排、文档与综合验收

- [x] 7.1 完成 `main.lua` 模块生命周期编排（配置加载 → 语言桥接初始化与原语言恢复 → 对话捕获、热键输入与设置页集成注册），通过离线语法检查与实机启动日志验证无加载错误或重复注册
- [x] 7.2 编写面向玩家的中文 `README.md`（包含 UE 5.8 对应 UE4SS 安装步骤、禁用冲突默认 Mod 的说明、一键部署与卸载回滚指引、`config.ini` 参数与自定义键位表、Steam Input 排查建议），核对所有路径与配置键名与实现完全一致
- [x] 7.3 执行完整端到端实机验收（覆盖：首次启动生成配置、系统设置页修改原/目标语言、标题/探索/对战界面 `Q` 与 `L3` 切语言、对话展开中与展开后往返切语言、设置页按 `Q` 无冲突、重启恢复原语言、以及卸载回滚），确认 `specs/` 中全部场景均符合预期

## 8. 进游后与过场聊天语言切换失效修复与回归验收

- [x] 8.1 扩展 `tools/inspect_runtime.lua` 增加进游后与过场聊天现场快照能力（采集当前活跃世界的 `PlayerController` 与 `IsInputKeyDown` 状态、`BCS_InputLockSubsystem` 状态、`IsSettingMenuOpen()` 与所有 `WB_Setting` 实例可见性、全部 `BCS_DialogueSubsystem` 实例状态，以及 `WB_SharedDialogue` / `WB_CommonDialogue*` / Chobi 过场漫画等所有可见对话控件与控件树），并在正式游玩与过场聊天场景实机运行采集 `UE4SS.log` 锁定全部根因
- [x] 8.2 在 `settings_ui.lua` 实现原生设置修改原语言与当前目标语言冲突时的自动互换保护（将 `target_language` 自动互换为旧 `source_language` 或默认不同支持语言并持久化至 `config.ini`），补充离线 Lua 单元测试验证
- [x] 8.3 修复 `input_manager.lua` 跨地图与过场聊天期间的输入响应问题（修正 `is_setting_menu_active()` 对隐藏/缓存 `WB_Setting` 实例的误拦截、跨 `LoadMap` 刷新有效活跃世界本地 `PlayerController`，并结合 8.1 实机日志处理过场聊天期间 `Q` / `L3` 的任何输入阻断与拦截诊断日志），补充离线单测验证
- [x] 8.4 升级 `dialogue_refresher.lua` 遍历全部 `BCS_DialogueSubsystem` 实例定位当前活跃世界，并基于 8.1 实机采集结果补全过场聊天与漫画式演出对话框（`WB_CommonDialogue*`、`WB_SharedDialogue`、Chobi 过场控件等）的原地文本与字体刷新逻辑，补充离线单测验证
- [x] 8.5 重新部署 Mod 并完成进游后与过场聊天专项实机回归验收（覆盖：系统设置将原语言改为与原目标语言相同时自动互换、切入主游戏关卡与过场聊天后按 `Q` / `L3` 正常切换并原地刷新过场台词与字体、无误拦截或闪退），确认通过后更新仓库提交与远端推送
