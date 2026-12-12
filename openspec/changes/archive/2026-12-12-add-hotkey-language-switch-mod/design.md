# Design

## Context

动机与问题定义参见 [proposal.md](proposal.md)，外部可观测行为契约参见 `specs/` 下各能力规格文档。

通过对本地 Steam 安装版游戏（`<SteamLibrary>\steamapps\common\PUKEY_GODDESS_SHOT_TRICK`）的只读探查，已确认以下关键运行环境与游戏内部事实：

- **引擎与构建版本**：`PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe`（v1.0.1.3088），Unreal Engine **5.8**（`++UE5+Release-5.8`），采用 IoStore（`.ucas`/`.utoc` + `.pak`，无 `.sig` 签名文件），尚未安装 UE4SS。
- **游戏 C++ 模块与配置**：核心模块名为 `Bacchus`。用户配置落盘于 `%LOCALAPPDATA%\PUKEY_GODDESS_SHOT_TRICK\Saved\Config\Windows\GameUserSettings.ini`（含 `[/Script/Bacchus.BCS_GameUserSettings]`、`[/Script/Bacchus.BCS_UserSettingsSubsystem]`）及 `UINavigation.ini`。
- **语言与本地化体系（已观测）**：
  - 游戏项目文本不走 `Game.locres`，而是存放在 `DA_LocalizeTextData_*` 数据资产中（含 `BarTalk`、`Battle`、`UI`、`System`、`Drink`、`Item`、`Trick` 等），行结构 `BCS_LocalizedTextDataRow` 已观测到 `LocalizedText_EN`、`LocalizedText_JP`、`LocalizedText_ZH_CN` 三个语言列。
  - 已观测到 `Bacchus` 语言与设置相关反射符号：`GetBacchusUserSettings`、`SupportedLanguages`（`BCS_SettingLanguage`，含 `CultureName`、`SteamLanguage`）、`GetCurrentLanguageIndex`、`SetLanguageByIndex`、`PreviewLanguage`、`SaveCurrentLanguageIfNotSaved`、`OnCultureChanged`、`OnUserSettingsChanged`、`OnGameUserSettingsUINeedsUpdate`、`LocalizeSystem`、`GetLocalizedText`、`LocalizeText`。
- **设置菜单与对话系统（已观测）**：
  - 系统设置菜单：`WB_Setting`、`EBCS_SettingTab::{Basic, Sound, Language}`、`EBCS_SettingItem::Language`、`IsSettingMenuOpen`、`OpenSettingMenu`，配套控件包含 `WB_Setting_OptionList`、`WB_Setting_OptionRow`、`WB_Setting_ChoiceButton`、`WB_Setting_ChoiceButtonLang`、`WB_Setting_Confirm`、`LanguageButtonBox`、`LanguageButtonPanel`、`LanguageButtons`、`HandleLanguageDecided`。
  - 对话系统：`GetDialogueSubsystem`、`GetCurrentDialogueRequest`、`CurrentDialogueRequest`（`BCS_DialogueRequest`）、`IsDialogueVisible`、`ChangeCurrentDialogueText`、`ChangeCurrentDialogueTextForRequest`、`ChangeCurrentDialogueForRequest`、`ShowChoiceDialogueText`、`OnChangedCurrentDialogueText`、`RequestCompleteDialogueTextReveal`。
- **输入约束（已观测）**：
  - `UINavigation.ini` 将键盘 `Q` 绑定为 `IA_MenuPrevious`（用于在系统设置等菜单中切换上一标签页）。
  - `Config/SteamInput/game_actions_4150720.vdf` 中 `GameControls` 与 `SearchControls` 均未占用手柄 `L3`（`Gamepad_LeftThumbstick`）。

## Goals / Non-Goals

**Goals:**
- 构建结构清晰、零侵入游戏原始资产（不改 `.pak`/`.ucas`）的纯 UE4SS Lua Mod（`PukeyLanguageSwitch`）。
- 优先调用游戏原生 `Bacchus` 语言与对话反射接口，确保双语切换与游戏数据资产本地化机制完全一致。
- 实现键盘 `Q` 与手柄 `L3` 统一防抖、上下文冲突规避的按键切换架构，支持自定义按键与独立禁用。
- 实现 `WB_Setting` 语言标签页的无破坏性注入及 `pcall` 安全降级，任何 UI 注入失败都不影响核心切换能力。
- 保证会话内临时切换语义：重启游戏始终恢复玩家配置的原语言。

**Non-Goals:**
- 不制作或打包额外第三方语言翻译 `.pak` 补丁，仅围绕游戏当前支持的语言集合工作。
- 不将 UE4SS 二进制文件提交进本仓库（仅提供安装指引与本地部署脚本）。
- 不修改游戏原有存档逻辑或 `GameUserSettings.ini` 中与语言无关的设置项。
- 本阶段不引入完整的自定义 ImGui 独立设置窗口（优先集成原生 `WB_Setting` + `config.ini` 兜底）。

## Decisions

### 1. 模块化目录设计与 `config.ini` 持久化格式

采用按职责拆分的 UE4SS Lua 模块结构：

```text
mods/PukeyLanguageSwitch/
├── enabled.txt                  # UE4SS 自动启用标记
├── config.ini                   # 玩家可编辑的持久化配置（首次启动自动生成）
└── Scripts/
    ├── main.lua                 # 生命周期入口、启动恢复原语言与模块编排
    ├── logger.lua               # 统一分级日志（INFO/WARN/ERROR/DEBUG）
    ├── config.lua               # config.ini 读写、默认值与语言合法性校验
    ├── language_bridge.lua      # 封装 Bacchus 用户设置/语言枚举/会话临时切换
    ├── dialogue_refresher.lua   # Hook 对话与本地化调用，即时重刷当前台词与选项
    ├── input_manager.lua        # 键盘 RegisterKeyBind + 手柄轮询边沿检测 + 冲突保护
    └── settings_ui.lua          # WB_Setting 语言页安全注入与双向配置同步
```

- **配置文件选型**：选用简洁的 `config.ini`（键值对格式，如 `source_language=zh-Hans`、`target_language=ja`、`keyboard_key=Q`、`gamepad_key=Gamepad_LeftThumbstick`、`debounce_ms=200`、`ignore_keyboard_in_setting_menu=true`、`enable_settings_ui_integration=true`、`debug_log=false`）。
- **选择理由**：纯 Lua 无需额外第三方库即可零依赖实现健壮的解析与回写；玩家用记事本手动编辑门槛最低，且单行损坏时可按字段容错回退默认值。
- **备选方案**：
  - `config.lua`（`return { ... }`）：玩家手动编辑易引入语法错误导致整文件加载失败，程序自动写回时维护格式复杂。
  - `config.json`：UE4SS 默认 Lua 环境不保证自带 JSON 库，需捆绑纯 Lua JSON 解析器增加复杂度。

### 2. 语言切换与“重启恢复原语言”机制

- **核心策略**：通过 `language_bridge.lua` 动态枚举运行时的 `Default__BCS_DeveloperSettings_UserSettings.SupportedLanguages`（实机已确认共 15 种语言，不依赖硬编码固定索引，避免未来新增语言导致索引偏移），建立标准语言代码（如 `en`、`ja`、`zh-Hans` 等）与游戏内部 0-based 索引的双向映射。
- **临时切换与防污染方案（已实机校准）**：
  1. 实机反射已确认 `PreviewLanguage` 未暴露为反射 UFunction，`BCS_UserSettingsSubsystem:SetLanguageByIndex(Index)` 会立即更新 `GetCurrentLanguageIndex()`、UE 文化环境与 `FText` 解析结果，同时落盘 `SystemData.sav`。
  2. 因此采用 `SetLanguageByIndex(Index)` 执行会话内切换，并在每次游戏启动完成用户设置初始化后，自动检查游戏当前语言是否与 `config.ini` 的 `source_language` 一致，不一致则立即切回 `source_language`（辅以延迟二次确认防止 `BootFlow` 晚于子系统创建加载存档）。
  3. **显式修改原语言与防撞车自动互换**：通过原生设置状态观察器（弥补 C++ 内部直调绕过 `ProcessEvent` 的情况）监听玩家在系统设置页确认的新原语言，同步更新 `config.ini` 的 `source_language`；若新原语言恰好等于当前 `target_language`，自动将 `target_language` 互换为修改前的 `source_language`（若不可用则回退为 `pick_default_target_language`），并同时持久化到 `config.ini`，防止意外落入 `source == target` 导致热键失效。
- **备选方案**：仅调用 `UKismetInternationalizationLibrary::SetCurrentCulture`。淘汰原因：单独改 UE 引擎层 Culture 无法保证 `BCS_UserSettingsSubsystem` 内部语言索引与 `OnCultureChanged` 监听链路同步更新。

### 3. PC 键盘（`Q`）与手柄（`L3`）双端输入检测与冲突规避

- **键盘通道**：使用 UE4SS 原生 `RegisterKeyBind(Key[cfg.keyboard_key], cb)` 监听键盘按键；在回调中统一通过 `ExecuteInGameThread` 投递到游戏线程执行切换，防止跨线程访问 UObject 引发崩溃。
- **手柄通道**：UE4SS 的 `RegisterKeyBind` 基于键盘虚拟键码，不直接支持手柄按键。因此设计专门的手柄边沿检测循环：
  - 优先使用 UE4SS v4 原生游戏线程定时循环 `LoopInGameThreadWithDelay`（每 `33ms` 直接在 `GameThread` 执行，`stop()` 时通过 `CancelDelayedAction` 取消句柄；所有延迟回调优先使用 `ExecuteInGameThreadWithDelay`，仅在旧版 UE4SS 缺失该 API 时回退），从根源避免跨线程 `ExecuteWithDelay -> ExecuteInGameThread` 并发操作同一 `lua_State` 导致的栈破坏闪退。
  - 构造 `{ KeyName = FName(cfg.gamepad_key) }`（注意 UE4SS v4 中 `FName` 为可调用 userdata/table，不可用 `type == "function"` 判断），调用当前有效本地 `PlayerController` 的 `IsInputKeyDown` 并在 `false -> true` 上升沿触发一次切换。
  - **跨关卡与过场聊天输入稳健性**：在 `LoadMap` 切图（`RegisterLoadMapPostHook`）或新建 `PlayerController`（`NotifyOnNewObject("/Script/Engine.PlayerController")`）时主动清理旧关卡缓存并反向遍历选取最新活跃世界的本地 `PlayerController`（含有效 `PlayerInput`）；稳态下已缓存的有效 `PlayerController` 走快路径仅校验 `IsValid()`，大幅降低每帧反射开销。
- **冲突保护与防抖**：
  - 针对 `UINavigation.ini` 中 `Q -> IA_MenuPrevious` 冲突：触发前优先以 `BCS_UserSettingsSubsystem:IsSettingMenuOpen()` 为准；辅检 `WB_Setting` 实例时必须同时校验**位于视口中且处于可见状态**（排除已关闭但仍缓存/隐藏在视口中的 `WB_Setting` 实例误拦截键盘 `Q`）。
  - 统一时间戳防抖（`debounce_ms`，默认 `200ms`）与按下边沿锁存，杜绝长按连发或键盘/手柄误触抖动；当热键因 `same_language` / `setting_menu_open` / `debounced` 被拦截时记录可排查日志。

### 4. 对话中与过场聊天当前台词即时刷新方案

采用 **“Hook 捕获上下文 + 多世界活跃子系统定位 + 全类型对话控件原地覆写”** 设计（`dialogue_refresher.lua`）：

1. **展示上下文捕获**：
   - 启动时 Hook `BCS_LocalizedTextSubsystem:GetLocalizedText` 与 `BCS_DialogueSubsystem` 关键函数（`ChangeCurrentDialogueText*`、`ChangeCurrentDialogueForRequest`、`NotifyDialogueTextRevealed`、`BroadcastFinishDialogueTextAnimation*`）、`BCS_DialogueTextWidget:HandleDialogueRequest` 及分支选项函数（`BCS_ChoiceListWidget:SetChoices`、`WB_Choise_C:ChobiSetChoices`、`ShowChoiceDialogueText`），建立译文反查键缓存并跟踪逐字展开状态。
2. **多世界子系统定位与全类型过场对话原地重刷**：
   - 语言切换后，先广播 `OnGameUserSettingsUINeedsUpdate`；随后遍历 `FindAllOf("BCS_DialogueSubsystem")`（而非单一 `FindFirstOf`，避免切图后误读旧 `Boot` 世界子系统），定位当前活跃世界（`IsDialogueVisible() == true` 且非空台词）的 `BCS_DialogueSubsystem`。
   - 刷新全部活跃运行期 `WB_MainGame_DialogueText_C`（调用 `OnChangedCulture` 切换字体，按单/双行原地更新 `Goal String` 与 `TextBlock_*`，已展开保持等待确认不跳句不重播语音，展开中调用 `CompleteTextReveal()` 完整呈现）。
   - 实机过场对话（含双行剧情台词与 2~4 项分支选项）已验证通过多世界 `BCS_DialogueSubsystem` + 全部运行期 `BCS_DialogueTextWidget` + `BCS_ChoiceListWidget` / `WB_Choise_C` 原地刷新覆盖，且调试日志对长中文/日文台词按 UTF-8 字符边界截断避免 `bad conversion` 告警。
3. **安全降级**：若当前文本无可用本地化键（如特殊硬编码文本）或重刷调用失败，记录 `DEBUG`/`WARN` 日志并保持原文本不被清空，后续新台词自然采用新语言。

### 5. 原生「系统设置 -> 语言」界面注入与降级策略

- **注入时机**：监听 `WB_Setting` 实例创建（`NotifyOnNewObject`）或 Hook `OpenSettingMenu` / 语言标签页初始化函数，仅当 `enable_settings_ui_integration=true` 且确认进入 `EBCS_SettingTab::Language` 时执行一次幂等注入（以实例缓存表标记避免重复创建控件）。
- **UI 组织方式**：
  - 复用原生语言选择行作为 **“原语言”** 控件：监听原生 `HandleLanguageDecided` / `OnLanguageDecided` 事件，同步更新 `config.ini` 的 `source_language` 与会话基线；
  - 在原生容器（如 `OptionRows` / `LanguageButtonPanel` 所在父面板）内，优先基于游戏现有控件类（`WB_Setting_OptionRow` + `WB_Setting_ChoiceButtonLang`）动态构造 **“目标语言”** 选择行，保持视觉风格、字体和鼠标/键盘/手柄焦点导航风格一致；
  - 为目标语言按钮绑定独立回调：点击或手柄确认后直接更新 `config.ini` 的 `target_language` 与选中高亮态，不直接改变原语言。
- **防御性回退**：所有类查找、属性读写、Widget 构造与 `AddChild` 操作均在 `pcall` 保护下执行。若检测到任一预期控件属性/容器缺失（例如游戏更新重构了 `WB_Setting`），立即清理半成品控件、将本次会话的 UI 注入标记为降级状态、输出明确的诊断日志，让原生设置菜单保持完好，且热键与 `config.ini` 继续正常工作。

### 6. 实机反射探查先行（Phase 0 校准工具）

由于当前本机游戏尚未安装 UE4SS，静态二进制分析虽已定位关键类名与函数名，但具体运行期细节（包括 `BCS_UserSettingsSubsystem` 的实际 UObject 路径、`PreviewLanguage`/`SetLanguageByIndex` 的精确参数签名、`BCS_DialogueRequest` 的完整字段列表、`WB_Setting` 蓝图子控件名称）必须在装入 UE4SS 后实机读取一次。因此仓库内将包含轻量只读探查脚本（`tools/inspect_runtime.lua` 或调试开关），作为实施阶段首要验证步骤，确保所有 Hook 与 UProperty 访问零猜测。

## Risks / Trade-offs

- **[UE 5.8 与 UE4SS 实验版兼容性风险]** → 在部署文档与安装检查脚本中明确指定经社区验证的 UE4SS v3.0 实验版（`dwmapi.dll`），默认禁用容易导致 UE 5.8 崩溃的 UE4SS 内置示例/调试 Mod，并确保所有 UObject 操作严格在游戏线程执行且先做 `IsValid()` 校验。
- **[Steam Input 接管可能导致手柄 `L3` 在 UE 层无事件]** → 在实施阶段实机测试 Steam Input 开启与关闭两种环境下的 `Gamepad_LeftThumbstick` 检测；若 Steam Input 拦截原生输入，优先提供清晰排查日志与 Steam Input 透传设置指引，并预留可替换的输入检测适配层。
- **[游戏版本更新导致 `WB_Setting` 结构变更致使 UI 注入失效]** → 将 `settings_ui.lua` 与核心切换模块完全解耦，通过结构校验与 `pcall` 实现静默降级至 `config.ini` 模式，并支持在配置中通过 `enable_settings_ui_integration=false` 一键关闭 UI 注入。
- **[对话重刷时重复播放打字机音效或意外推进对话]** → 优先测试直接更新文本并调用 `RequestCompleteDialogueTextReveal`，避免再次触发完整的 `HandleDialogueRequest` 演出链（防止重播语音与推进事件状态）。
- **[默认快捷键 `Q` 在非设置类的其他菜单页（如暂停菜单）可能同样绑定 `IA_MenuPrevious`]** → 将菜单冲突检测抽象为可扩展的上下文守卫函数（初始覆盖 `IsSettingMenuOpen`，实施阶段实机检查暂停/帮助等菜单的活跃 Widget 状态后按需补充，同时允许用户在 `config.ini` 自由改键如 `F8`）。

## Migration Plan

1. **安装前置环境**：下载兼容 UE 5.8 的 UE4SS v3.0 实验版解压至 `PUKEY_GODDESS_SHOT_TRICK\Binaries\Win64\`（确保存在 `dwmapi.dll` 与 `ue4ss/` 目录），关闭非必要默认 Mod。
2. **部署本 Mod**：运行仓库提供的 PowerShell 部署脚本，将 `mods/PukeyLanguageSwitch/` 复制到 `Binaries\Win64\ue4ss\Mods\PukeyLanguageSwitch\`，自动保留已有 `config.ini`（避免升级覆盖用户配置）并在 `mods.txt` 启用。
3. **回滚策略**：将 `ue4ss\Mods\mods.txt` 中的 `PukeyLanguageSwitch` 设为 `0` 或删除 `ue4ss\Mods\PukeyLanguageSwitch\` 目录即可完全回滚，不留任何游戏资产改动；移除 `dwmapi.dll` 与 `ue4ss/` 即可恢复完全纯净的游戏环境。

## Open Questions

- `BCS_UserSettingsSubsystem` 在运行期的具体所属基类路径及 `PreviewLanguage` 相对 `SetLanguageByIndex` 是否触发全量 UI 刷新（将在实施首步通过 UE4SS 运行时探查脚本实机确认，不影响规格定义与模块划分）。
- `WB_Setting` 语言页内 `OptionRows` / `LanguageButtonPanel` 的精确层级与原生焦点链绑定方式（将在实机探查后精确对接，且设计已具备完整的安全降级方案）。
