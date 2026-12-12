# PukeyLanguageSwitch ——《PUKEY GODDESS SHOT TRICK》游戏内一键双语切换 Mod

面向 Windows Steam 版《PUKEY GODDESS SHOT TRICK》（Unreal Engine 5.8，模块 `Bacchus`）的轻量级 **UE4SS（Lua）** Mod，支持在游玩与角色对话演出过程中通过键盘或游戏手柄一键往返切换双语，实时刷新界面与当前正在显示的台词，用于外语学习与双语对照。

---

## 核心功能

- **一键双语互换**：默认按 PC 键盘 **`Q`** 或游戏手柄 **`L3`（左摇杆按下，`Gamepad_LeftThumbstick`）** 在「原语言 ↔ 目标语言」之间即时来回切换。
- **游戏内即时刷新**：切换语言时同步更新引擎文化环境、可见 HUD/菜单文案、当前正在显示的对话台词（展开中或展开完毕均原地刷新，不跳句、不重播语音）以及分支选项。
- **会话临时切换语义**：热键切换仅作用于本次游玩会话，不覆盖你保存的原语言；退出并重启游戏后自动恢复为 `config.ini` 中的原语言。
- **原生「系统设置 → 语言」界面集成**：在游戏原生系统设置语言页中保留原有 15 国语言按钮作为「原语言」，并在下方追加同风格的「目标语言」选择行（支持鼠标、键盘方向键与手柄操作），与 `config.ini` 实时双向同步；若未来游戏更新导致界面结构变更，自动安全降级为纯配置文件模式，不崩溃。
- **防抖与菜单冲突保护**：内置按下边沿检测（长按不连发）、可配置防抖窗口（默认 `200ms`），且打开系统设置菜单时自动抑制键盘 `Q` 切换，保留原生 `Q` 键切上一标签页的功能。
- **零侵入原始游戏文件**：不修改游戏原始 `.pak` / `.ucas` / `.utoc` 资源，随时一键卸载回滚。

---

## 安装步骤

### 第一步：安装兼容 UE 5.8 的 UE4SS

> 本仓库不包含 UE4SS 二进制文件，请从官方 GitHub Release 获取。

1. 打开官方发布页：[UE4SS-RE/RE-UE4SS Releases](https://github.com/UE4SS-RE/RE-UE4SS/releases)
2. 下载兼容 UE 5.8 的版本（推荐 **`v4.0.0`** 正式版或最新 **`experimental-latest`** 中的 `UE4SS_v4.0.0-*.zip`，无需下载 `zDEV-*`）。
3. 将压缩包解压到游戏 `Win64` 目录（与 `PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe` 同级）：
   ```text
   <Steam库>\steamapps\common\PUKEY_GODDESS_SHOT_TRICK\PUKEY_GODDESS_SHOT_TRICK\Binaries\Win64\
   ├── dwmapi.dll
   ├── PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe
   └── ue4ss\
       ├── UE4SS.dll
       ├── UE4SS-settings.ini
       └── Mods\
           └── mods.txt
   ```
   > 若曾安装过旧版 UE4SS，请务必删除旧版代理 DLL `xinput1_3.dll`，仅保留新版 `dwmapi.dll`。

### 第二步：禁用容易引起冲突的 UE4SS 默认调试 Mod

编辑 `Binaries\Win64\ue4ss\Mods\mods.txt`，将不需要的默认 Mod 设为 `0`（避免在 UE 5.8 环境下产生额外挂钩冲突或闪退），保留 `Keybinds : 1`：

```ini
CheatManagerEnablerMod : 0
ConsoleCommandsMod : 0
ConsoleEnablerMod : 0
SplitScreenMod : 0
LineTraceMod : 0
BPML_GenericFunctions : 0
BPModLoaderMod : 0

; Built-in keybinds, do not move up!
Keybinds : 1
```

### 第三步：部署本 Mod

#### 方式一：使用一键部署脚本（推荐）

在仓库根目录打开 PowerShell：

```powershell
# 可选：先干跑预览部署路径与环境状态
.\scripts\deploy.ps1 -WhatIf

# 自动定位 Steam 游戏目录并部署（已存在的 config.ini 会自动保留不被覆盖）
.\scripts\deploy.ps1

# 若游戏安装在自定义目录，可显式指定路径
.\scripts\deploy.ps1 -GameRoot "D:\SteamLibrary\steamapps\common\PUKEY_GODDESS_SHOT_TRICK"
```

#### 方式二：手动复制

将本仓库中的 `mods\PukeyLanguageSwitch\` 整个文件夹复制到：

```text
<游戏目录>\PUKEY_GODDESS_SHOT_TRICK\Binaries\Win64\ue4ss\Mods\PukeyLanguageSwitch\
```

目录内包含 `enabled.txt`，UE4SS 启动游戏时会自动加载，无需额外修改 `mods.txt`（若 `mods.txt` 中曾写入 `PukeyLanguageSwitch : 0`，请改为 `1`）。

---

## 配置说明（`config.ini`）

首次启动游戏时，Mod 会在 `ue4ss\Mods\PukeyLanguageSwitch\config.ini` 自动生成配置文件：
- `source_language` 自动初始化为游戏当前生效语言；
- `target_language` 自动初始化为与原语言不同的语言（当前非日文时优先默认 `ja`，当前为日文时默认 `zh-Hans`）。

你也可以参考模板 [config.ini.example](mods/PukeyLanguageSwitch/config.ini.example)，用记事本直接编辑 `config.ini`（修改后重启游戏生效）：

| 配置项 | 默认值 | 说明 |
| --- | --- | --- |
| `source_language` | 游戏当前语言（如 `zh-Hans`） | 原语言；每次重启游戏后默认恢复为此语言 |
| `target_language` | `ja`（原语言为日文时为 `zh-Hans`） | 目标语言；按热键时与原语言来回切换 |
| `keyboard_key` | `Q` | PC 键盘快捷键（UE4SS `Key` 枚举名）；**留空表示禁用键盘热键** |
| `gamepad_key` | `Gamepad_LeftThumbstick` | 手柄快捷键（UE `FKey` 名称，默认左摇杆按下 `L3`）；**留空表示禁用手柄热键** |
| `debounce_ms` | `200` | 防抖时间窗口（毫秒，合法范围 `0`~`5000`） |
| `ignore_keyboard_in_setting_menu` | `true` | 打开系统设置菜单时忽略键盘热键，避免与 `Q` 键切换上一标签页冲突 |
| `enable_settings_ui_integration` | `true` | 是否在原生「系统设置 → 语言」页注入目标语言选择行；设为 `false` 仅使用配置文件模式 |
| `debug_log` | `false` | 是否在 `ue4ss\UE4SS.log` 中输出详细调试日志 |

### 游戏当前支持的语言代码（动态枚举）

Mod 在运行时动态读取游戏 `SupportedLanguages`（不依赖硬编码顺序），当前版本支持以下 15 种标准语言代码：

| 语言代码 | 显示名称 | 语言代码 | 显示名称 | 语言代码 | 显示名称 |
| --- | --- | --- | --- | --- | --- |
| `en` | English | `ru` | Русский | `it` | Italiano |
| `ja` | 日本語 | `fr` | Français | `pt-BR` | Português (Brasil) |
| `zh-Hans` | 简体中文 | `de` | Deutsch | `pl` | Polski |
| `zh-Hant` | 繁體中文 | `es-ES` | Español (España) | `tr` | Türkçe |
| `ko` | 한국어 | `es-419` | Español (Latinoamérica) | `th` | ไทย |

### 常用自定义键位参考

- **PC 键盘（`keyboard_key`）**：`A`~`Z`、`F1`~`F12`、`ZERO`~`NINE`、`TAB`、`SPACE`、`CAPS_LOCK`、`OEM_THREE`（`~` 键）、`XBUTTON_ONE` / `XBUTTON_TWO`（鼠标侧键）；留空或填 `none` 禁用。
- **游戏手柄（`gamepad_key`）**：
  - `Gamepad_LeftThumbstick`（L3 / 左摇杆按下，默认）
  - `Gamepad_RightThumbstick`（R3 / 右摇杆按下）
  - `Gamepad_LeftShoulder`（LB / L1） / `Gamepad_RightShoulder`（RB / R1）
  - `Gamepad_Special_Left`（View / Select） / `Gamepad_Special_Right`（Menu / Start）
  - `Gamepad_DPad_Up` / `Down` / `Left` / `Right`
  - 留空或填 `none` 禁用。

---

## 游戏内操作方式

1. **在游戏内修改原语言与目标语言**：
   - 打开「系统设置 → 语言（Language）」。
   - 上方原有 15 个语言按钮用于选择**原语言**（修改后点确认即同步写入 `config.ini` 并即时更新游戏画面）。
   - 下方新增的「`◀ 目标语言` / `目标: xxx` / `目标语言 ▶`」行用于切换**目标语言**，鼠标点击或键盘/手柄确认均立即写入 `config.ini` 并作用于后续热键切换。
2. **游玩与对话中即时对照双语**：
   - 在标题界面、探索、对战或对话演出过程中（无论台词正在逐字展开还是已完整显示），按 `Q` 或手柄 `L3` 即可原地切换双语对照，不跳句、不重播语音。

---

## Steam Input 与常见问题排查

1. **手柄按 `L3` 没有反应？**
   - 检查 Steam 库中右键游戏 → **属性 → 控制器**：游戏默认可能启用了 Steam Input 动作集；若 Steam Input 未将 `L3` 映射为原生 `Left Stick Click`（`Gamepad_LeftThumbstick`），可尝试：
     - 将该游戏的控制器覆盖设为 **禁用 Steam 输入**（使用原生 XInput 透传），或在 Steam 控制器布局中为左摇杆按下绑定“左摇杆点击”或直接映射为键盘 `Q` 键。
   - 也可将 `config.ini` 中的 `debug_log=true` 开启后查看 `Binaries\Win64\ue4ss\UE4SS.log` 中以 `[PukeyLanguageSwitch]` 开头的日志。
2. **系统设置页没有看到目标语言行？**
   - 检查 `config.ini` 中 `enable_settings_ui_integration` 是否为 `true`。
   - 若游戏大版本更新修改了 `WB_Setting` 控件结构，Mod 会自动安全降级并在 `UE4SS.log` 输出 `[PukeyLanguageSwitch][WARN]` 诊断日志；此时仍可直接编辑 `config.ini` 并正常使用热键切换。

---

## 卸载与回滚

- **仅卸载本 Mod（保留 UE4SS）**：
  ```powershell
  .\scripts\deploy.ps1 -Uninstall
  ```
  或手动删除 `Binaries\Win64\ue4ss\Mods\PukeyLanguageSwitch\` 目录（若在 `mods.txt` 中添加过条目请设为 `0`）。
- **彻底恢复纯净游戏环境**：删除 `Binaries\Win64\dwmapi.dll` 与 `Binaries\Win64\ue4ss\` 整个目录即可，不残留任何原始游戏文件修改。
