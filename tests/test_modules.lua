-- 离线单元测试：覆盖 constants / language_bridge / input_manager / dialogue_refresher / settings_ui / main
-- 运行方式：通过 Lua 5.4（lupa.lua54 或 lua5.4）执行

local script_path = debug.getinfo(1, "S").source:sub(2):gsub("\\", "/")
local repo_root = script_path:match("^(.*)/tests/[^/]+$") or "."
package.path = repo_root .. "/mods/PukeyLanguageSwitch/Scripts/?.lua;" .. package.path

local logger = require("logger")
local constants = require("constants")
local config = require("config")
local language_bridge = require("language_bridge")
local input_manager = require("input_manager")
local dialogue_refresher = require("dialogue_refresher")
local settings_ui = require("settings_ui")
local main_mod = require("main")

local passed = 0
local failed = 0

local function assert_eq(actual, expected, msg)
    if actual ~= expected then
        error(string.format("%s: expected=%s, actual=%s", msg or "assert_eq", tostring(expected), tostring(actual)), 2)
    end
end

local function assert_true(cond, msg)
    if not cond then
        error(msg or "assert_true failed", 2)
    end
end

local function run_test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("[PASS] " .. name)
    else
        failed = failed + 1
        print("[FAIL] " .. name .. " -> " .. tostring(err))
    end
end

local function make_temp_path(suffix)
    local base = os.getenv("TEMP") or os.getenv("TMP") or "."
    return base:gsub("\\", "/") .. "/pukey_mod_test_" .. suffix .. ".ini"
end

-- 构造模拟 15 国语言后端（顺序刻意与硬编码假设不同，验证完全动态枚举）
local function create_mock_language_backend(initial_idx)
    local langs = {
        { index = 0, code = "en", display_name = "English", steam_language = "english" },
        { index = 1, code = "ja", display_name = "日本語", steam_language = "japanese" },
        { index = 2, code = "zh-Hans", display_name = "简体中文", steam_language = "schinese" },
        { index = 3, code = "ko", display_name = "한국어", steam_language = "koreana" },
    }
    local cur_idx = initial_idx or 0
    local setting_open = false
    local calls = {}

    return {
        state = function() return cur_idx, calls end,
        set_setting_open = function(v) setting_open = v == true end,
        backend = {
            read_supported_languages = function() return langs end,
            get_current_language_index = function() return cur_idx end,
            get_current_culture = function()
                for _, l in ipairs(langs) do
                    if l.index == cur_idx then return l.code end
                end
                return "en"
            end,
            set_language_by_index = function(idx)
                calls[#calls + 1] = idx
                cur_idx = idx
                return true, nil
            end,
            is_setting_menu_open = function() return setting_open end,
        },
    }
end

-- 1. constants.lua 完整性检查（无未解符号）
run_test("constants: calibrated symbols and enums are defined", function()
    assert_eq(constants.ENUMS.SETTING_TAB.LANGUAGE, 2, "EBCS_SettingTab::Language")
    assert_eq(constants.ENUMS.SETTING_ITEM.LANGUAGE, 9, "EBCS_SettingItem::Language")
    assert_eq(constants.CLASSES.DEV_USER_SETTINGS_CDO, "/Script/Bacchus.Default__BCS_DeveloperSettings_UserSettings", "dev settings CDO")
    assert_eq(constants.HOOKS.SET_LANGUAGE_BY_INDEX, "/Script/Bacchus.BCS_UserSettingsSubsystem:SetLanguageByIndex", "SetLanguageByIndex hook")
    assert_eq(constants.PROPS.DLG_GOAL_TEXT, "Goal Text", "Goal Text property with space")
end)

-- 2. language_bridge 动态枚举、双向映射、会话往返切换与同语言跳过保护
run_test("language_bridge: dynamic discovery, toggle round-trip, and same-language guard", function()
    language_bridge.reset_state()
    local mock = create_mock_language_backend(2) -- 当前 zh-Hans
    language_bridge.set_backend(mock.backend)

    assert_true(language_bridge.refresh_supported_languages(), "refresh succeeds")
    assert_eq(language_bridge.get_index_by_code("en"), 0, "en -> 0")
    assert_eq(language_bridge.get_index_by_code("JA"), 1, "case-insensitive JA -> 1")
    assert_eq(language_bridge.get_code_by_index(2), "zh-Hans", "2 -> zh-Hans")
    assert_eq(language_bridge.get_code_by_index(3), "ko", "3 -> ko")

    local switched_events = {}
    language_bridge.on_language_switched(function(info)
        switched_events[#switched_events + 1] = info
    end)

    local cfg = { source_language = "zh-Hans", target_language = "ja" }

    -- 第一次切换：zh-Hans -> ja
    local ok1, info1 = language_bridge.toggle_language(cfg)
    assert_true(ok1, "first toggle ok")
    assert_eq(info1.to_code, "ja", "toggled to target ja")
    assert_eq(language_bridge.get_current_language_index(), 1, "current index is 1")
    assert_eq(language_bridge.is_using_target(), true, "is_using_target=true")

    -- 第二次切换：ja -> zh-Hans
    local ok2, info2 = language_bridge.toggle_language(cfg)
    assert_true(ok2, "second toggle ok")
    assert_eq(info2.to_code, "zh-Hans", "toggled back to source zh-Hans")
    assert_eq(language_bridge.get_current_language_index(), 2, "current index is 2")
    assert_eq(language_bridge.is_using_target(), false, "is_using_target=false")
    assert_eq(#switched_events, 2, "two switch notifications emitted")

    -- 原语言与目标语言相同 -> 跳过保护
    local ok3, reason3 = language_bridge.toggle_language({ source_language = "ja", target_language = "ja" })
    assert_eq(ok3, false, "same language should not switch")
    assert_eq(reason3, "same_language", "reason=same_language")
    assert_eq(language_bridge.get_current_language_index(), 2, "index unchanged")

    language_bridge.set_backend(nil)
    language_bridge.reset_state()
end)

-- 3. language_bridge 启动自动恢复原语言（模拟上次停留在目标语言退出后重启）
run_test("language_bridge: startup auto-restores source_language after restart", function()
    language_bridge.reset_state()
    local mock = create_mock_language_backend(1) -- 启动时 SystemData.sav 停留在上次临时切换的 ja
    language_bridge.set_backend(mock.backend)

    local cfg = { source_language = "zh-Hans", target_language = "ja" }
    local ok, info = language_bridge.restore_source_language_if_needed(cfg, "startup_restore")
    assert_true(ok, "restore should trigger")
    assert_eq(info.to_code, "zh-Hans", "restored to zh-Hans")
    assert_eq(language_bridge.get_current_language_index(), 2, "current idx restored to 2")

    -- 再次检查已是原语言，不重复切换
    local ok2, reason2 = language_bridge.restore_source_language_if_needed(cfg, "startup_restore_confirm")
    assert_eq(ok2, false, "no redundant switch")
    assert_eq(reason2, "already_source", "already_source")

    language_bridge.set_backend(nil)
    language_bridge.reset_state()
end)

-- 4. input_manager 防抖、手柄长按单次边沿触发、禁用设备及设置菜单 Q 键冲突保护
run_test("input_manager: edge detection, debounce, device disable, and setting menu guard", function()
    input_manager.reset_state()
    local fake_now = 1000
    local setting_open = false
    local triggers = {}

    input_manager.set_clock(function() return fake_now end)
    input_manager.set_setting_menu_checker(function() return setting_open end)

    local cfg = {
        keyboard_key = "Q",
        gamepad_key = "Gamepad_LeftThumbstick",
        debounce_ms = 200,
        ignore_keyboard_in_setting_menu = true,
    }
    input_manager.start(cfg, function(src)
        triggers[#triggers + 1] = src
        return true
    end)

    -- 正常键盘触发
    local ok1 = input_manager.handle_trigger("keyboard")
    assert_true(ok1, "keyboard trigger ok")
    assert_eq(#triggers, 1, "1 trigger")

    -- 50ms 内快速连按 -> 防抖忽略
    fake_now = 1050
    local ok2, r2 = input_manager.handle_trigger("keyboard")
    assert_eq(ok2, false, "debounced")
    assert_eq(r2, "debounced", "reason debounced")
    assert_eq(#triggers, 1, "still 1 trigger")

    -- 超过 200ms 后打开系统设置菜单 -> 抑制键盘 Q，但允许手柄 L3
    fake_now = 1300
    setting_open = true
    local ok3, r3 = input_manager.handle_trigger("keyboard")
    assert_eq(ok3, false, "suppressed in setting menu")
    assert_eq(r3, "setting_menu_open", "reason setting_menu_open")

    -- 手柄按下并长按超过 1 秒（连续 40 帧 down=true）-> 仅触发一次！
    setting_open = false
    for frame = 1, 40 do
        fake_now = fake_now + 33
        input_manager.process_gamepad_state(true)
    end
    assert_eq(#triggers, 2, "holding gamepad button >1s triggers strictly once")
    assert_eq(triggers[2], "gamepad", "second trigger from gamepad")

    -- 松开后再次按下 -> 触发第三次
    fake_now = fake_now + 33
    input_manager.process_gamepad_state(false)
    fake_now = fake_now + 300
    input_manager.process_gamepad_state(true)
    assert_eq(#triggers, 3, "re-press after release triggers again")

    -- 禁用键盘热键后不再响应键盘
    cfg.keyboard_key = ""
    fake_now = fake_now + 500
    local ok4, r4 = input_manager.handle_trigger("keyboard")
    assert_eq(ok4, false, "disabled keyboard rejected")
    assert_eq(r4, "keyboard_disabled", "reason keyboard_disabled")

    input_manager.reset_state()
end)

-- 5. dialogue_refresher 单行/双行原地刷新、展开中与展开完毕行为、以及无键/异常降级
run_test("dialogue_refresher: 1-line/2-line in-place refresh, reveal states, and safe degradation", function()
    dialogue_refresher.reset_state()

    local function make_text_block(initial)
        local tb = { text = initial or "" }
        function tb:GetText() return self.text end
        function tb:SetText(v) self.text = tostring(v) end
        return tb
    end

    local function make_mock_dialogue_widget(goal_text, goal_str, cur_count)
        local w = {
            IsShow = true,
            ["Goal Text"] = goal_text,
            ["Goal String"] = goal_str,
            ["Current String Count"] = cur_count,
            Use2Line = false,
            ["Goal String Line0"] = "",
            ["Goal String Line1"] = "",
            TextBlock_1Line = make_text_block(goal_str),
            TextBlock_1Line_Size = make_text_block(goal_str),
            TextBlock_2Line_0 = make_text_block(""),
            TextBlock_2Line_1 = make_text_block(""),
            TextBlock_2Line_Size_0 = make_text_block(""),
            TextBlock_2Line_Size_1 = make_text_block(""),
            WidgetSwitcher_0 = { active = 0, SetActiveWidgetIndex = function(self, idx) self.active = idx end },
            culture_calls = {},
            complete_calls = 0,
        }
        function w:OnChangedCulture(c) self.culture_calls[#self.culture_calls + 1] = c end
        function w:CompleteTextReveal() self.complete_calls = self.complete_calls + 1 end
        return w
    end

    -- Case A: 已展开完毕的 1 行对话切日文 -> 不调用 CompleteTextReveal，原地更新 1Line 与字体
    local w1 = make_mock_dialogue_widget("気に入ってくれるかな？", "Think you'll like it?", 21)
    local ok_a, reason_a = dialogue_refresher.refresh_dialogue_widget(w1, {
        new_culture = "ja",
        is_waiting_for_next = true,
        make_ftext = function(s) return s end,
    })
    assert_true(ok_a, "completed 1-line refresh ok")
    assert_eq(reason_a, "refreshed_complete", "reason=refreshed_complete")
    assert_eq(w1.TextBlock_1Line.text, "気に入ってくれるかな？", "1-line text updated")
    assert_eq(w1.culture_calls[1], "ja", "OnChangedCulture called with ja")
    assert_eq(w1.complete_calls, 0, "must NOT re-trigger CompleteTextReveal when already complete")

    -- Case B: 正在逐字展开中的对话切 2 行中文 -> 更新 2Line 并调用 CompleteTextReveal 完整显示
    local w2 = make_mock_dialogue_widget("第一行中文\n第二行中文", "Some long English line", 5)
    local ok_b, reason_b = dialogue_refresher.refresh_dialogue_widget(w2, {
        new_culture = "zh-Hans",
        is_waiting_for_next = false,
        make_ftext = function(s) return s end,
    })
    assert_true(ok_b, "mid-reveal 2-line refresh ok")
    assert_eq(reason_b, "refreshed_revealing", "reason=refreshed_revealing")
    assert_eq(w2.Use2Line, true, "Use2Line=true")
    assert_eq(w2.WidgetSwitcher_0.active, 1, "switched to 2-line panel")
    assert_eq(w2.TextBlock_2Line_0.text, "第一行中文", "2-line line0 updated")
    assert_eq(w2.TextBlock_2Line_1.text, "第二行中文", "2-line line1 updated")
    assert_eq(w2.complete_calls, 1, "CompleteTextReveal called once for mid-reveal line")

    -- Case C: 解析为空字符串（无本地化键）-> 不清空现有文本！
    local w3 = make_mock_dialogue_widget("", "Special Hardcoded Text", 22)
    local ok_c, reason_c = dialogue_refresher.refresh_dialogue_widget(w3, {
        new_culture = "ja",
        make_ftext = function(s) return s end,
    })
    assert_eq(ok_c, false, "empty resolved text safely skipped")
    assert_eq(reason_c, "empty_resolved_text", "reason=empty_resolved_text")
    assert_eq(w3.TextBlock_1Line.text, "Special Hardcoded Text", "existing text MUST NOT be cleared")

    -- Case D: 控件抛出异常 -> pcall 捕获降级，不抛未捕获错误且原文本完好
    local w4 = make_mock_dialogue_widget("NewText", "OldText", 7)
    w4.TextBlock_1Line.SetText = function() error("simulated UMG crash") end
    local ok_d, reason_d = dialogue_refresher.refresh_dialogue_widget(w4, {
        new_culture = "ja",
        make_ftext = function(s) return s end,
    })
    assert_eq(ok_d, false, "exception caught and degraded")
    assert_eq(reason_d, "exception_degraded", "reason=exception_degraded")
    assert_eq(w4.TextBlock_1Line.text, "OldText", "old text preserved after exception")
end)

-- 6. settings_ui 正常注入、双向同步 config.ini、焦点导航链及负向不兼容降级测试
run_test("settings_ui: injection, bidirectional sync, disable switch, and missing-widget fallback", function()
    language_bridge.reset_state()
    settings_ui.reset_state()
    local mock = create_mock_language_backend(2) -- zh-Hans
    language_bridge.set_backend(mock.backend)
    language_bridge.refresh_supported_languages()

    local tmp_cfg_path = make_temp_path("settings_ui")
    os.remove(tmp_cfg_path)
    local cfg = config.load({
        path = tmp_cfg_path,
        supported_languages = language_bridge.get_supported_codes(),
        current_language = "zh-Hans",
    })
    assert_eq(cfg.source_language, "zh-Hans", "initial source")
    assert_eq(cfg.target_language, "ja", "initial target")

    local fake_now = 1000
    settings_ui.set_clock(function() return fake_now end)
    settings_ui.start(cfg, tmp_cfg_path)

    local function make_mock_btn(name)
        local nav_rules = {}
        local b = {
            name = name,
            text = "",
            selected = false,
            removed = false,
            NavText = { SetText = function(self, t) b.text = tostring(t) end },
            NavButton = {
                nav_rules = nav_rules,
                SetNavigationRuleExplicit = function(_, dir, target) nav_rules[dir] = target end,
            },
        }
        function b:GetFullName() return "MockBtn:" .. self.name end
        function b:SetText(t) self.text = tostring(t) end
        function b:SetChoiceSelected(v) self.selected = v == true end
        function b:RemoveFromParent() self.removed = true end
        return b
    end

    local added_children = {}
    local native_btns = { make_mock_btn("n0"), make_mock_btn("n1"), make_mock_btn("n2"), make_mock_btn("n3") }
    local desc_text = ""
    local mock_setting_widget = {
        GetFullName = function() return "WB_Setting_C_Mock1" end,
        LanguageButtonPanel = {
            AddChildToUniformGrid = function(_, child, row, col)
                added_children[#added_children + 1] = { child = child, row = row, col = col }
                return {}
            end,
        },
        LanguageButtonClass = { IsValid = function() return true end },
        LanguageColumns = 4,
        LanguageButtons = native_btns,
        DecideButton = make_mock_btn("decide"),
        BackButton = make_mock_btn("back"),
        DescriptionText = { SetText = function(_, t) desc_text = tostring(t) end },
    }

    local created_btns = {}
    local deps = {
        create_button = function(_, _, tag)
            local btn = make_mock_btn(tag)
            created_btns[tag] = btn
            return btn
        end,
        make_ftext = function(s) return s end,
    }

    -- 正常注入
    local ok_inj, rec = settings_ui.try_inject_into_widget(mock_setting_widget, deps)
    assert_true(ok_inj, "injection succeeds")
    assert_eq(#added_children, 3, "3 target buttons added to grid")
    assert_eq(added_children[1].row, 1, "placed on next row below native 4 buttons")
    assert_eq(added_children[2].child.selected, true, "target value button highlighted")
    assert_true(added_children[2].child.text:find("日本語", 1, true) ~= nil, "displays current target ja")

    -- 验证方向焦点链已连接（原生按钮 DOWN -> 目标语言按钮 -> Decide/Back）
    assert_eq(native_btns[1].NavButton.nav_rules[constants.ENUMS.UI_NAVIGATION.DOWN], created_btns.target_prev.NavButton, "native down -> target_prev")
    assert_eq(created_btns.target_value.NavButton.nav_rules[constants.ENUMS.UI_NAVIGATION.LEFT], created_btns.target_prev.NavButton, "value left -> prev")
    assert_eq(created_btns.target_value.NavButton.nav_rules[constants.ENUMS.UI_NAVIGATION.RIGHT], created_btns.target_next.NavButton, "value right -> next")

    -- 激活 target_next 按钮 -> 目标语言 ja -> zh-Hans，并持久化写入 config.ini
    fake_now = 2000
    assert_true(settings_ui.handle_component_activated(created_btns.target_next, deps), "next button handled")
    assert_eq(cfg.target_language, "zh-Hans", "target stepped ja -> zh-Hans")
    fake_now = 2200
    assert_true(settings_ui.handle_component_activated(created_btns.target_next, deps), "next button handled again")
    assert_eq(cfg.target_language, "ko", "target stepped zh-Hans -> ko")

    -- 重新读取磁盘 config.ini 验证已同步持久化
    local reloaded = config.load({
        path = tmp_cfg_path,
        supported_languages = language_bridge.get_supported_codes(),
        current_language = "zh-Hans",
    })
    assert_eq(reloaded.target_language, "ko", "target_language persisted to config.ini")

    -- 原生修改原语言 -> 同步更新 config.ini 的 source_language
    settings_ui.sync_source_language_from_game("en", "WB_Setting_Commit", deps)
    assert_eq(cfg.source_language, "en", "source updated in memory")
    local reloaded2 = config.load({
        path = tmp_cfg_path,
        supported_languages = language_bridge.get_supported_codes(),
        current_language = "en",
    })
    assert_eq(reloaded2.source_language, "en", "source_language persisted to config.ini")

    -- 负向测试 1：缺失 LanguageButtonPanel -> 输出告警并自动降级，不崩溃
    settings_ui.reset_state()
    settings_ui.start(cfg, tmp_cfg_path)
    local warn_logged = false
    logger.set_sink(function(line, lvl)
        if lvl == "WARN" and line:find("missing_LanguageButtonPanel", 1, true) then
            warn_logged = true
        end
    end)
    local broken_widget = {
        GetFullName = function() return "WB_Setting_C_Broken" end,
        LanguageButtonPanel = nil,
        LanguageButtonClass = { IsValid = function() return true end },
        LanguageButtons = native_btns,
    }
    local ok_bad, err_bad = settings_ui.try_inject_into_widget(broken_widget, deps)
    logger.set_sink(nil)
    assert_eq(ok_bad, false, "missing panel fails cleanly")
    assert_eq(err_bad, "missing_LanguageButtonPanel", "diagnostic reason reported")
    assert_true(warn_logged, "clear WARN logged on incompatible UI")
    assert_eq(settings_ui.is_degraded(), true, "session marked degraded")

    -- 负向测试 2：enable_settings_ui_integration=false 时直接跳过注入
    settings_ui.reset_state()
    cfg.enable_settings_ui_integration = false
    settings_ui.start(cfg, tmp_cfg_path)
    local ok_dis, err_dis = settings_ui.try_inject_into_widget(mock_setting_widget, deps)
    assert_eq(ok_dis, false, "disabled by config skips injection")
    assert_eq(err_dis, "disabled_by_config", "reason=disabled_by_config")

    os.remove(tmp_cfg_path)
    language_bridge.set_backend(nil)
    language_bridge.reset_state()
    settings_ui.reset_state()
end)

-- 7. main.lua 完整生命周期编排与防重复注册测试
run_test("main: full bootstrap lifecycle, startup restore, and duplicate guard", function()
    language_bridge.reset_state()
    input_manager.reset_state()
    dialogue_refresher.reset_state()
    settings_ui.reset_state()
    main_mod.booted = false

    local tmp_cfg = make_temp_path("main_boot")
    os.remove(tmp_cfg)
    -- 预先写入已有配置（source=zh-Hans, target=ja），但模拟重启时游戏停留在 ja (idx=1)
    assert_true(config.save(tmp_cfg, {
        source_language = "zh-Hans",
        target_language = "ja",
        keyboard_key = "Q",
        gamepad_key = "Gamepad_LeftThumbstick",
        debounce_ms = 200,
        ignore_keyboard_in_setting_menu = true,
        enable_settings_ui_integration = true,
        debug_log = false,
    }), "pre-save config")

    local mock = create_mock_language_backend(1) -- 游戏上次停留在 ja
    language_bridge.set_backend(mock.backend)

    local cfg = main_mod.bootstrap({ config_path = tmp_cfg, sync = true })
    assert_eq(cfg.source_language, "zh-Hans", "loaded source")
    assert_eq(language_bridge.get_current_language_index(), 2, "startup auto-restored game to zh-Hans (idx=2)")

    -- 再次调用 bootstrap 被幂等守卫拦截，不重复注册
    local cfg2 = main_mod.bootstrap({ config_path = tmp_cfg, sync = true })
    assert_eq(cfg2, cfg, "duplicate bootstrap returns existing cfg")

    os.remove(tmp_cfg)
    language_bridge.set_backend(nil)
    language_bridge.reset_state()
    input_manager.reset_state()
    dialogue_refresher.reset_state()
    settings_ui.reset_state()
end)

-- 8. 回归测试：UE4SS 中 _G.FName 为可调用表/userdata 时，build_gamepad_fkey 必须构造成功
run_test("regression: input_manager builds gamepad FKey when _G.FName is callable table", function()
    local old_fname = _G.FName
    local old_efind = _G.EFindName
    _G.EFindName = { FNAME_Add = 1 }
    _G.FName = setmetatable({}, {
        __call = function(_, name, mode)
            return { raw_name = name, mode = mode }
        end,
    })

    local fkey = input_manager.build_gamepad_fkey("Gamepad_LeftThumbstick")
    _G.FName = old_fname
    _G.EFindName = old_efind

    assert_true(fkey ~= nil, "fkey must be constructed for callable-table FName")
    assert_eq(fkey.KeyName.raw_name, "Gamepad_LeftThumbstick", "KeyName preserved")
    assert_eq(fkey.KeyName.mode, 1, "used EFindName.FNAME_Add")
end)

-- 9. 回归测试：原生系统设置 C++ 直调切原语言（无 ProcessEvent Hook）后自动同步 source_language 与 config.ini
run_test("regression: native setting language change syncs source_language without ProcessEvent", function()
    language_bridge.reset_state()
    settings_ui.reset_state()

    local tmp_cfg = make_temp_path("native_sync")
    os.remove(tmp_cfg)

    local mock = create_mock_language_backend(1) -- 初始处于 ja (idx=1)
    language_bridge.set_backend(mock.backend)
    language_bridge.refresh_supported_languages()
    language_bridge.on_language_switched(function(info)
        settings_ui.on_internal_language_switched(info)
    end)

    local cfg = config.load({
        path = tmp_cfg,
        supported_languages = language_bridge.get_supported_codes(),
        current_language = "ja",
    })
    assert_eq(cfg.source_language, "ja", "initial source=ja")
    assert_eq(cfg.target_language, "zh-Hans", "initial target=zh-Hans")

    settings_ui.start(cfg, tmp_cfg)
    settings_ui.set_startup_ready(true)

    -- 场景 A：玩家打开系统设置，预览改为 ko (3) 后点返回取消（恢复为 ja=1）-> 不应修改 source_language
    mock.set_setting_open(true)
    settings_ui.poll_native_language_sync()
    mock.backend.set_language_by_index(3) -- 预览 ko
    settings_ui.poll_native_language_sync()
    assert_eq(cfg.source_language, "ja", "preview inside open menu must not overwrite source yet")
    mock.backend.set_language_by_index(1) -- 取消恢复 ja
    mock.set_setting_open(false)
    settings_ui.poll_native_language_sync()
    assert_eq(cfg.source_language, "ja", "cancelled setting change keeps source=ja")

    -- 场景 B：玩家打开系统设置，改为 en (0) 并确认关闭（模拟 C++ 直调 SetLanguageByIndex）
    mock.set_setting_open(true)
    settings_ui.poll_native_language_sync()
    mock.backend.set_language_by_index(0) -- 玩家选中英文并确认
    mock.set_setting_open(false)
    settings_ui.poll_native_language_sync()
    assert_eq(cfg.source_language, "en", "confirmed native English must sync source_language=en")

    -- 验证已落盘 config.ini
    local reloaded = config.load({
        path = tmp_cfg,
        supported_languages = language_bridge.get_supported_codes(),
        current_language = "en",
    })
    assert_eq(reloaded.source_language, "en", "config.ini persisted source_language=en")

    -- 场景 C：随后按 Q 切换：en -> zh-Hans -> en（绝不会跳回 ja！），且热键不改写 source_language
    local ok1, i1 = language_bridge.toggle_language(cfg)
    assert_true(ok1, "first Q ok")
    assert_eq(i1.to_code, "zh-Hans", "en -> zh-Hans")
    settings_ui.poll_native_language_sync()
    assert_eq(cfg.source_language, "en", "hotkey toggle must NOT overwrite source_language")

    local ok2, i2 = language_bridge.toggle_language(cfg)
    assert_true(ok2, "second Q ok")
    assert_eq(i2.to_code, "en", "zh-Hans -> en (NOT ja)")
    settings_ui.poll_native_language_sync()
    assert_eq(cfg.source_language, "en", "source_language remains en")

    os.remove(tmp_cfg)
    language_bridge.set_backend(nil)
    language_bridge.reset_state()
    settings_ui.reset_state()
end)

-- 10. Task 8.2：原生设置修改原语言与当前目标语言撞车时自动互换目标语言并持久化
run_test("task8.2: settings_ui auto-swaps target_language when new source collides with target", function()
    language_bridge.reset_state()
    settings_ui.reset_state()

    local tmp_cfg = make_temp_path("auto_swap")
    os.remove(tmp_cfg)

    local mock = create_mock_language_backend(0) -- 初始 en
    language_bridge.set_backend(mock.backend)
    language_bridge.refresh_supported_languages()

    local cfg = config.load({
        path = tmp_cfg,
        supported_languages = language_bridge.get_supported_codes(),
        current_language = "en",
    })
    cfg.source_language = "en"
    cfg.target_language = "zh-Hans"
    config.save(tmp_cfg, cfg)

    settings_ui.start(cfg, tmp_cfg)
    settings_ui.set_startup_ready(true)

    -- 玩家在原生系统设置中将原语言改为 zh-Hans（恰好等于当前 target_language）
    settings_ui.sync_source_language_from_game("zh-Hans", "setting_menu_confirmed")
    assert_eq(cfg.source_language, "zh-Hans", "source updated to zh-Hans")
    assert_eq(cfg.target_language, "en", "target auto-swapped to previous source en")

    -- 验证磁盘持久化一致
    local reloaded = config.load({
        path = tmp_cfg,
        supported_languages = language_bridge.get_supported_codes(),
        current_language = "zh-Hans",
    })
    assert_eq(reloaded.source_language, "zh-Hans", "persisted source=zh-Hans")
    assert_eq(reloaded.target_language, "en", "persisted target=en")

    -- 自愈场景：若原本已处于 source=zh-Hans, target=zh-Hans 撞车状态，再次确认 zh-Hans 时自动挑选不同语言 (ja)
    cfg.source_language = "zh-Hans"
    cfg.target_language = "zh-Hans"
    settings_ui.sync_source_language_from_game("zh-Hans", "setting_menu_confirmed")
    assert_eq(cfg.source_language, "zh-Hans", "source stays zh-Hans")
    assert_eq(cfg.target_language, "ja", "self-healed target to distinct default ja")

    os.remove(tmp_cfg)
    language_bridge.set_backend(nil)
    language_bridge.reset_state()
    settings_ui.reset_state()
end)

-- 11. Task 8.3：隐藏缓存 WB_Setting 不误拦截 Q 键，且跨图后优先选取最新活跃 PlayerController
run_test("task8.3: hidden cached WB_Setting does not suppress Q and cross-map picks newest PC", function()
    language_bridge.reset_state()
    input_manager.reset_state()

    local mock = create_mock_language_backend(0)
    mock.set_setting_open(false)
    language_bridge.set_backend(mock.backend)

    local hidden_setting_widget = {
        IsValid = function() return true end,
        GetFullName = function() return "WB_Setting_C /Engine/Transient.WB_Setting_C_1" end,
        IsInViewport = function() return true end,
        IsVisible = function() return false end,
        GetVisibility = function() return 1 end, -- Collapsed
    }
    input_manager.set_setting_widgets_provider(function()
        return { hidden_setting_widget }
    end)
    assert_eq(input_manager.is_setting_menu_active(), false, "hidden/collapsed cached WB_Setting must NOT block Q")

    local visible_setting_widget = {
        IsValid = function() return true end,
        GetFullName = function() return "WB_Setting_C /Engine/Transient.WB_Setting_C_2" end,
        IsInViewport = function() return true end,
        IsVisible = function() return true end,
        GetVisibility = function() return 4 end, -- SelfHitTestInvisible (visible)
    }
    input_manager.set_setting_widgets_provider(function()
        return { hidden_setting_widget, visible_setting_widget }
    end)
    assert_eq(input_manager.is_setting_menu_active(), true, "actually visible WB_Setting still suppresses Q")

    -- 跨地图 PlayerController 选择测试：优先选数组末尾（新关卡）且具备有效 PlayerInput 的本地 PC
    local old_boot_pc = {
        name = "BootPC",
        IsValid = function() return true end,
        GetFullName = function() return "BP_PlayerController_Boot_C /Game/Maps/Boot.Boot:PC_0" end,
        IsLocalPlayerController = function() return true end,
        PlayerInput = { IsValid = function() return false end },
    }
    local new_game_pc = {
        name = "MainGamePC",
        IsValid = function() return true end,
        GetFullName = function() return "BP_PlayerController_Main_C /Game/Maps/Main.Main:PC_1" end,
        IsLocalPlayerController = function() return true end,
        PlayerInput = { IsValid = function() return true end },
    }
    input_manager.set_player_controllers_provider(function()
        return { old_boot_pc, new_game_pc }
    end)
    local chosen = input_manager.get_local_player_controller()
    assert_eq(chosen.name, "MainGamePC", "must choose active newest-map PC with valid PlayerInput")

    input_manager.reset_state()
    language_bridge.set_backend(nil)
    language_bridge.reset_state()
end)

-- 12. Task 8.4：多 WorldSubsystem 场景准确命中活跃关卡的 BCS_DialogueSubsystem
run_test("task8.4: select_active_dialogue_subsystem prefers visible active world over stale Boot world", function()
    local stale_boot_sub = {
        name = "BootSub",
        IsValid = function() return true end,
        GetFullName = function() return "BCS_DialogueSubsystem /Game/Bacchus/Maps/Boot.Boot:Sub_0" end,
        IsDialogueVisible = function() return false end,
        IsWaitingForNext = function() return false end,
        CurrentDialogueText = "",
    }
    local active_cutscene_sub = {
        name = "CutsceneSub",
        IsValid = function() return true end,
        GetFullName = function() return "BCS_DialogueSubsystem /Game/Bacchus/Maps/MainGame.MainGame:Sub_1" end,
        IsDialogueVisible = function() return true end,
        IsWaitingForNext = function() return true end,
        CurrentDialogueText = "过场聊天台词",
    }

    local chosen, txt, waiting = dialogue_refresher.select_active_dialogue_subsystem({
        stale_boot_sub,
        active_cutscene_sub,
    })
    assert_eq(chosen.name, "CutsceneSub", "must choose active visible dialogue subsystem")
    assert_eq(txt, "过场聊天台词", "extracts active dialogue text")
    assert_eq(waiting, true, "extracts IsWaitingForNext from active subsystem")
end)

-- 13. 回归测试：优先使用 UE4SS v4 游戏线程原生 LoopInGameThreadWithDelay 与句柄取消，且已缓存 PC 走快路径
run_test("regression: GameThread-native LoopInGameThreadWithDelay preferred over ExecuteWithDelay & cached PC fast path", function()
    input_manager.reset_state()
    settings_ui.reset_state()

    local old_loop = _G.LoopInGameThreadWithDelay
    local old_cancel = _G.CancelDelayedAction
    local old_delay = _G.ExecuteWithDelay
    local old_gt = _G.ExecuteInGameThread

    local loop_calls = {}
    local cancelled_handles = {}
    local legacy_delay_calls = 0

    _G.LoopInGameThreadWithDelay = function(ms, fn)
        local handle = 100 + #loop_calls + 1
        loop_calls[#loop_calls + 1] = { ms = ms, fn = fn, handle = handle }
        return handle
    end
    _G.CancelDelayedAction = function(handle)
        cancelled_handles[handle] = true
        return true
    end
    _G.ExecuteWithDelay = function()
        legacy_delay_calls = legacy_delay_calls + 1
    end
    _G.ExecuteInGameThread = function(fn)
        fn()
    end

    local cfg = {
        source_language = "zh-Hans",
        target_language = "en",
        keyboard_key = "Q",
        gamepad_key = "Gamepad_LeftThumbstick",
        debounce_ms = 200,
        ignore_keyboard_in_setting_menu = true,
        enable_settings_ui_integration = false,
        debug_log = false,
    }

    input_manager.start(cfg, function() end)
    settings_ui.start(cfg, make_temp_path("gt_loop"))

    assert_eq(#loop_calls, 2, "both input_manager and settings_ui must use LoopInGameThreadWithDelay")
    assert_eq(legacy_delay_calls, 0, "must NOT call cross-thread ExecuteWithDelay when LoopInGameThreadWithDelay exists")

    -- 验证缓存 PC 快路径：首次查找读取 PlayerInput，后续轮询不再重复访问 PlayerInput 属性
    local pi_reads = 0
    local pc_obj = setmetatable({
        IsValid = function() return true end,
        GetFullName = function() return "BP_PlayerController_MainGame_C /Game/Maps/Main.Main:PC_1" end,
        IsLocalPlayerController = function() return true end,
    }, {
        __index = function(_, k)
            if k == "PlayerInput" then
                pi_reads = pi_reads + 1
                return { IsValid = function() return true end }
            end
        end,
    })
    input_manager.set_player_controllers_provider(function()
        return { pc_obj }
    end)

    local first_pc = input_manager.get_local_player_controller()
    assert_eq(first_pc, pc_obj, "first lookup returns pc_obj")
    assert_true(pi_reads >= 1, "first lookup validates PlayerInput")
    local reads_after_first = pi_reads

    local second_pc = input_manager.get_local_player_controller()
    assert_eq(second_pc, pc_obj, "second lookup returns cached pc_obj")
    assert_eq(pi_reads, reads_after_first, "cached PC fast path must NOT re-read PlayerInput")

    input_manager.stop()
    settings_ui.stop()
    assert_true(cancelled_handles[101] == true, "input_manager.stop cancels gamepad loop handle")
    assert_true(cancelled_handles[102] == true, "settings_ui.stop cancels watcher loop handle")

    _G.LoopInGameThreadWithDelay = old_loop
    _G.CancelDelayedAction = old_cancel
    _G.ExecuteWithDelay = old_delay
    _G.ExecuteInGameThread = old_gt
    input_manager.reset_state()
    settings_ui.reset_state()
end)

-- 14. 回归测试：多字节中文/日文台词日志按 UTF-8 字符安全截断，避免产生非法 UTF-8 序列
run_test("regression: dialogue_refresher.utf8_truncate preserves valid UTF-8 on CJK multi-byte lines", function()
    local zh_2line = "（受罪孽诅咒之人啊。为了取回力量，\\n一口饮尽这灵魂吧。哪怕堕入深渊也不必回头。）"
    local truncated = dialogue_refresher.utf8_truncate(zh_2line, 12)
    assert_eq(truncated, "（受罪孽诅咒之人啊。为了", "truncates cleanly at UTF-8 char boundary")
    assert_true(utf8.len(truncated) == 12, "truncated output must be valid UTF-8")
    assert_eq(dialogue_refresher.utf8_truncate("short", 20), "short", "short ASCII unchanged")
    assert_eq(dialogue_refresher.utf8_truncate("", 10), "", "empty string safe")
end)

print(string.format("\nSummary: %d passed, %d failed", passed, failed))
if failed > 0 then
    os.exit(1)
end
