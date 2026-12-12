-- 游戏原生「系统设置 -> 语言」界面（WB_Setting_C）集成与自动降级模块
-- 基于 UE 5.8 实机反射校准：
--   - WB_Setting_C (BCS_SettingMenuWidget / UINavWidget)
--   - PageLanguage -> SizeBox_0 -> LanguageButtonPanel (UniformGridPanel, LanguageColumns=4)
--   - 原生 15 个 WB_Setting_ChoiceButtonLang_C 按钮对应「原语言（Source Language）」
--   - 在 LanguageButtonPanel 下方新增一行同风格 WB_Setting_ChoiceButtonLang_C 控件用于配置「目标语言（Target Language）」：
--       [◀ 目标]  [目标: 日本語]  [目标 ▶]
--   - 完整支持鼠标点击、键盘方向/确认键与游戏手柄焦点导航
--   - 全部操作受结构预校验与 pcall 保护；任何不兼容或异常自动清理回退为 config.ini 模式，不破坏原生设置页

local logger = require("logger")
local constants = require("constants")
local config = require("config")
local language_bridge = require("language_bridge")

local settings_ui = {}

local ACTION_DEDUP_MS = 120
local NATIVE_SYNC_POLL_MS = 150

local state = {
    started = false,
    hooks_registered = false,
    watcher_started = false,
    watcher_in_flight = false,
    watcher_loop_handle = nil,
    stopped = false,
    degraded = false,
    startup_ready = false,
    pending_native_language_index = nil,
    last_observed_lang_index = nil,
    menu_was_open = false,
    menu_open_lang_index = nil,
    cfg = nil,
    config_path = nil,
    injected_widgets = {},   -- key (full name or table) -> { widget, prev_btn, value_btn, next_btn, buttons_set }
    last_action_ms = 0,
    clock_fn = nil,
}

local function is_valid_uobj(obj)
    if obj == nil then
        return false
    end
    if type(obj) == "table" then
        if type(obj.IsValid) == "function" then
            return obj:IsValid() == true
        end
        return true
    end
    local ok, valid = pcall(function()
        return obj:IsValid()
    end)
    return ok and valid == true
end

local function safe_full_name(obj)
    if obj == nil then
        return "<nil>"
    end
    if type(obj) == "table" and type(obj.GetFullName) ~= "function" then
        return tostring(obj)
    end
    local ok, name = pcall(function()
        return obj:GetFullName()
    end)
    return ok and tostring(name) or tostring(obj)
end

local function safe_class_name(obj)
    if not is_valid_uobj(obj) then
        return ""
    end
    local ok, name = pcall(function()
        local cls = obj:GetClass()
        return cls and cls:GetFullName() or ""
    end)
    return ok and tostring(name) or ""
end

local function now_ms()
    if type(state.clock_fn) == "function" then
        return state.clock_fn()
    end
    return os.clock() * 1000
end

local function make_ftext(str)
    local s = tostring(str or "")
    if _G.FText ~= nil then
        local ok, ft = pcall(_G.FText, s)
        if ok and ft ~= nil then
            return ft
        end
    end
    if type(_G.StaticFindObject) == "function" then
        local ok_lib, lib = pcall(_G.StaticFindObject, constants.CLASSES.KISMET_TEXT_CDO)
        if ok_lib and is_valid_uobj(lib) then
            local ok_c, ft = pcall(function()
                return lib:Conv_StringToText(s)
            end)
            if ok_c and ft ~= nil then
                return ft
            end
        end
    end
    return s
end

--- 根据当前显示语言返回本地化的 UI 提示文案
function settings_ui.get_ui_labels(current_culture)
    local c = tostring(current_culture or ""):lower()
    if c:match("^zh%-hans") or c == "zh-cn" or c == "zh" then
        return {
            prev = "◀ 目标语言",
            next = "目标语言 ▶",
            target_prefix = "目标: ",
            desc_fmt = "双语切换 | 原语言: %s | 目标语言: %s（点击或按确认修改目标语言）",
        }
    elseif c:match("^zh%-hant") or c == "zh-tw" or c == "zh-hk" then
        return {
            prev = "◀ 目標語言",
            next = "目標語言 ▶",
            target_prefix = "目標: ",
            desc_fmt = "雙語切換 | 原語言: %s | 目標語言: %s（點擊或按確認修改目標語言）",
        }
    elseif c:match("^ja") then
        return {
            prev = "◀ 切替先",
            next = "切替先 ▶",
            target_prefix = "切替先: ",
            desc_fmt = "言語切替 | 元言語: %s | 切替先: %s（クリック/決定で切替先を変更）",
        }
    end
    return {
        prev = "◀ Target",
        next = "Target ▶",
        target_prefix = "Target: ",
        desc_fmt = "Bilingual Toggle | Source: %s | Target: %s (Click/Confirm to change Target)",
    }
end

local function format_lang_label(code)
    local entry = language_bridge.get_entry_by_code(code)
    if entry and entry.display_name and entry.display_name ~= "" then
        return string.format("%s (%s)", entry.display_name, entry.code)
    end
    return tostring(code or "?")
end

local function get_short_lang_display(code)
    local entry = language_bridge.get_entry_by_code(code)
    if entry and entry.display_name and entry.display_name ~= "" then
        return entry.display_name
    end
    return tostring(code or "?")
end

local function set_choice_button_text(btn, text_str, to_ftext)
    if not is_valid_uobj(btn) then
        return
    end
    local ft = (to_ftext or make_ftext)(text_str)
    pcall(function()
        if btn.SetText then
            btn:SetText(ft)
        end
    end)
    pcall(function()
        if is_valid_uobj(btn.NavText) and btn.NavText.SetText then
            btn.NavText:SetText(ft)
        end
    end)
end

local function get_nav_button(comp)
    if not is_valid_uobj(comp) then
        return nil
    end
    local ok, nb = pcall(function()
        return comp.NavButton
    end)
    if ok and is_valid_uobj(nb) then
        return nb
    end
    return nil
end

local function wire_nav_rule(from_widget, direction, to_widget)
    if not is_valid_uobj(from_widget) or not is_valid_uobj(to_widget) then
        return
    end
    pcall(function()
        if from_widget.SetNavigationRuleExplicit then
            from_widget:SetNavigationRuleExplicit(direction, to_widget)
        end
    end)
end

local function read_native_language_buttons(widget)
    local list = {}
    local ok, arr = pcall(function()
        return widget[constants.PROPS.SETTING_LANG_BUTTONS]
    end)
    if not ok or arr == nil then
        return nil, "missing_LanguageButtons"
    end

    local ok_iter = pcall(function()
        if type(arr) == "table" and not arr.ForEach then
            for i, btn in ipairs(arr) do
                if is_valid_uobj(btn) then
                    list[#list + 1] = btn
                end
            end
        elseif arr.ForEach then
            arr:ForEach(function(_, elem)
                local btn = elem:get()
                if is_valid_uobj(btn) then
                    list[#list + 1] = btn
                end
            end)
        end
    end)

    if not ok_iter or #list == 0 then
        return nil, "empty_LanguageButtons"
    end
    return list, nil
end

--- 结构完整性预校验（任一预期控件或容器缺失立即返回失败原因，触发安全降级）
function settings_ui.validate_setting_widget(widget)
    if not is_valid_uobj(widget) then
        return false, "invalid_widget"
    end

    local ok_panel, panel = pcall(function()
        return widget[constants.PROPS.SETTING_LANG_PANEL]
    end)
    if not ok_panel or not is_valid_uobj(panel) then
        return false, "missing_LanguageButtonPanel"
    end

    local has_add = false
    pcall(function()
        has_add = (panel.AddChildToUniformGrid ~= nil) or (panel.AddChild ~= nil)
    end)
    if not has_add then
        return false, "LanguageButtonPanel_missing_AddChild"
    end

    local ok_cls, btn_class = pcall(function()
        return widget[constants.PROPS.SETTING_LANG_BUTTON_CLASS]
    end)
    if not ok_cls or not is_valid_uobj(btn_class) then
        return false, "missing_LanguageButtonClass"
    end

    local native_buttons, btn_err = read_native_language_buttons(widget)
    if not native_buttons then
        return false, btn_err or "missing_LanguageButtons"
    end

    local columns = 4
    pcall(function()
        local c = widget[constants.PROPS.SETTING_LANG_COLUMNS]
        if type(c) == "number" and c >= 1 then
            columns = c
        end
    end)

    return true, {
        panel = panel,
        btn_class = btn_class,
        native_buttons = native_buttons,
        columns = columns,
    }
end

local function create_ue_choice_button(setting_widget, btn_class)
    -- 优先使用 UMG WidgetBlueprintLibrary:Create 构造完整的 UserWidget（包含 WidgetTree / NavButton / NavText）
    if type(_G.StaticFindObject) == "function" then
        local ok_lib, lib = pcall(_G.StaticFindObject, constants.CLASSES.WIDGET_BP_LIB_CDO)
        if ok_lib and is_valid_uobj(lib) and lib.Create then
            local pc = nil
            if type(_G.FindFirstOf) == "function" then
                pcall(function()
                    local found = _G.FindFirstOf(constants.CLASSES.PLAYER_CONTROLLER_CLASS)
                    if is_valid_uobj(found) then pc = found end
                end)
            end
            local ok_c, created = pcall(function()
                return lib:Create(setting_widget, btn_class, pc)
            end)
            if ok_c and is_valid_uobj(created) then
                return created
            end
        end
    end

    -- 回退：StaticConstructObject
    if type(_G.StaticConstructObject) == "function" then
        local ok_s, created = pcall(_G.StaticConstructObject, btn_class, setting_widget)
        if ok_s and is_valid_uobj(created) then
            return created
        end
    end

    return nil
end

local function add_to_uniform_grid(panel, child, row, col)
    local ok, slot = pcall(function()
        if panel.AddChildToUniformGrid then
            return panel:AddChildToUniformGrid(child, row, col)
        end
        local s = panel:AddChild(child)
        if is_valid_uobj(s) then
            if s.SetRow then s:SetRow(row) end
            if s.SetColumn then s:SetColumn(col) end
        end
        return s
    end)
    if not ok then
        return false, tostring(slot)
    end
    return true, slot
end

local function cleanup_buttons(created_list)
    for _, btn in ipairs(created_list or {}) do
        if is_valid_uobj(btn) then
            pcall(function()
                if btn.RemoveFromParent then
                    btn:RemoveFromParent()
                end
            end)
        end
    end
end

local function refresh_injected_labels(record, to_ftext)
    if not record or not state.cfg then
        return
    end
    local cur_culture = language_bridge.get_current_language_code() or state.cfg.source_language
    local labels = settings_ui.get_ui_labels(cur_culture)
    local target_short = get_short_lang_display(state.cfg.target_language)

    set_choice_button_text(record.prev_btn, labels.prev, to_ftext)
    set_choice_button_text(record.value_btn, labels.target_prefix .. target_short, to_ftext)
    set_choice_button_text(record.next_btn, labels.next, to_ftext)

    pcall(function()
        if record.value_btn and record.value_btn.SetChoiceSelected then
            record.value_btn:SetChoiceSelected(true)
        end
        if record.prev_btn and record.prev_btn.SetChoiceSelected then
            record.prev_btn:SetChoiceSelected(false)
        end
        if record.next_btn and record.next_btn.SetChoiceSelected then
            record.next_btn:SetChoiceSelected(false)
        end
    end)
end

local function update_description_for_target(widget, to_ftext)
    if not is_valid_uobj(widget) or not state.cfg then
        return
    end
    pcall(function()
        local desc = widget[constants.PROPS.SETTING_DESCRIPTION_TEXT]
        if is_valid_uobj(desc) and desc.SetText then
            local cur_culture = language_bridge.get_current_language_code() or state.cfg.source_language
            local labels = settings_ui.get_ui_labels(cur_culture)
            local text = string.format(
                labels.desc_fmt,
                format_lang_label(state.cfg.source_language),
                format_lang_label(state.cfg.target_language)
            )
            desc:SetText((to_ftext or make_ftext)(text))
        end
    end)
end

--- 步进切换目标语言并立即写回 config.ini（不改变原语言与当前画面语言）
function settings_ui.step_target_language(delta, deps)
    deps = deps or {}
    if not state.cfg then
        return false, "no_config"
    end

    local langs = language_bridge.get_supported_languages()
    if type(langs) ~= "table" or #langs == 0 then
        language_bridge.refresh_supported_languages()
        langs = language_bridge.get_supported_languages()
    end
    if type(langs) ~= "table" or #langs == 0 then
        logger.warn("无法修改目标语言：游戏支持语言列表为空")
        return false, "no_supported_languages"
    end

    local cur_pos = 1
    for i, entry in ipairs(langs) do
        if entry.code == state.cfg.target_language then
            cur_pos = i
            break
        end
    end

    local step = tonumber(delta) or 1
    local next_pos = ((cur_pos - 1 + step) % #langs) + 1
    local new_entry = langs[next_pos]

    local old_target = state.cfg.target_language
    state.cfg.target_language = new_entry.code
    language_bridge.mark_user_interacted()

    local save_fn = deps.save_config or config.save
    local ok_save, err_save = save_fn(state.config_path, state.cfg)
    if not ok_save then
        logger.warn("保存目标语言到 config.ini 失败: %s", tostring(err_save))
    end

    logger.info("系统设置页已更新目标语言: %s -> %s (%s)",
        tostring(old_target),
        new_entry.code,
        new_entry.display_name
    )

    -- 同步刷新所有已注入的设置页实例文案
    for key, rec in pairs(state.injected_widgets) do
        if is_valid_uobj(rec.widget) then
            refresh_injected_labels(rec, deps.make_ftext)
            update_description_for_target(rec.widget, deps.make_ftext)
        else
            state.injected_widgets[key] = nil
        end
    end

    return true, new_entry.code
end

--- 同步原生系统设置修改的「原语言」到 config.ini 与会话基线
--- 若新原语言与当前目标语言相同，自动将目标语言互换为修改前的原语言（或默认不同支持语言）防止快捷键失效
function settings_ui.sync_source_language_from_game(new_code, reason, deps)
    deps = deps or {}
    if not state.cfg or type(new_code) ~= "string" or new_code == "" then
        return false, "invalid_args"
    end

    local old_source = state.cfg.source_language
    local source_changed = (old_source ~= new_code)
    local target_swapped = false

    state.cfg.source_language = new_code
    language_bridge.set_session_on_source()

    -- 防同语言撞车：若新原语言恰好等于当前目标语言，自动将目标语言互换为旧原语言或默认不同支持语言
    if state.cfg.target_language == new_code then
        local new_target = nil
        if type(old_source) == "string" and old_source ~= "" and old_source ~= new_code then
            if language_bridge.get_index_by_code(old_source) ~= nil then
                new_target = old_source
            end
        end
        if not new_target then
            new_target = config.pick_default_target_language(new_code, language_bridge.get_supported_codes())
        end
        if new_target and new_target ~= new_code then
            state.cfg.target_language = new_target
            target_swapped = true
            logger.info(
                "原语言修改为 '%s' 与当前目标语言相同，已自动将目标语言互换为 '%s' 以防止快捷键失效",
                new_code,
                new_target
            )
        end
    end

    if not source_changed and not target_swapped then
        return true, "unchanged"
    end

    language_bridge.mark_user_interacted()

    local save_fn = deps.save_config or config.save
    local ok_save, err_save = save_fn(state.config_path, state.cfg)
    if not ok_save then
        logger.warn("同步原语言到 config.ini 失败: %s", tostring(err_save))
    end

    logger.info("系统设置页已同步更新原语言 (%s): %s -> %s (target=%s)",
        tostring(reason or "native_setting"),
        tostring(old_source),
        new_code,
        tostring(state.cfg.target_language)
    )

    for key, rec in pairs(state.injected_widgets) do
        if is_valid_uobj(rec.widget) then
            refresh_injected_labels(rec, deps.make_ftext)
        else
            state.injected_widgets[key] = nil
        end
    end

    return true, new_code
end

--- 向单个 WB_Setting_C 实例幂等注入「目标语言」选择行（受 pcall 保护，失败自动清理降级）
function settings_ui.try_inject_into_widget(widget, deps)
    deps = deps or {}
    if not state.cfg then
        return false, "no_config"
    end
    if not state.cfg.enable_settings_ui_integration then
        logger.debug("enable_settings_ui_integration=false，跳过 WB_Setting UI 注入")
        return false, "disabled_by_config"
    end
    if state.degraded then
        logger.debug("settings_ui 已处于安全降级模式，跳过 UI 注入")
        return false, "degraded"
    end

    local widget_key = safe_full_name(widget)
    if state.injected_widgets[widget_key] then
        refresh_injected_labels(state.injected_widgets[widget_key], deps.make_ftext)
        return true, "already_injected"
    end

    local valid, info_or_err = settings_ui.validate_setting_widget(widget)
    if not valid then
        state.degraded = true
        logger.warn(
            "系统设置语言页控件结构不兼容 (%s)，已自动降级为纯配置文件模式；原生设置页与热键切换不受影响。",
            tostring(info_or_err)
        )
        return false, tostring(info_or_err)
    end

    local created = {}
    local ok_inject, result_or_err = pcall(function()
        local panel = info_or_err.panel
        local btn_class = info_or_err.btn_class
        local native_buttons = info_or_err.native_buttons
        local columns = info_or_err.columns

        local factory = deps.create_button or create_ue_choice_button
        local prev_btn = factory(widget, btn_class, "target_prev")
        local value_btn = factory(widget, btn_class, "target_value")
        local next_btn = factory(widget, btn_class, "target_next")

        if not is_valid_uobj(prev_btn) or not is_valid_uobj(value_btn) or not is_valid_uobj(next_btn) then
            error("failed_to_create_target_language_buttons")
        end

        created = { prev_btn, value_btn, next_btn }

        -- 挂接 UINavComponent.ParentWidget，确保焦点与 UINavWidget 一致
        for _, b in ipairs(created) do
            pcall(function()
                b.ParentWidget = widget
            end)
        end

        -- 计算目标语言新行号（位于全部原生语言按钮的下一整行，不遮挡或侵入原生按钮索引）
        local native_count = #native_buttons
        local target_row = math.floor((native_count - 1) / columns) + 1

        local ok0, e0 = add_to_uniform_grid(panel, prev_btn, target_row, 0)
        local ok1, e1 = add_to_uniform_grid(panel, value_btn, target_row, 1)
        local ok2, e2 = add_to_uniform_grid(panel, next_btn, target_row, 2)
        if not ok0 or not ok1 or not ok2 then
            error("AddChildToUniformGrid_failed: " .. tostring(e0 or e1 or e2))
        end

        -- 绑定显式方向导航链，保障键盘方向键/WASD 与手柄十字键/摇杆在原生按钮、目标语言行和底部按钮间顺畅切换
        local NAV = constants.ENUMS.UI_NAVIGATION
        local prev_nb = get_nav_button(prev_btn)
        local val_nb = get_nav_button(value_btn)
        local next_nb = get_nav_button(next_btn)

        wire_nav_rule(prev_nb, NAV.RIGHT, val_nb)
        wire_nav_rule(val_nb, NAV.LEFT, prev_nb)
        wire_nav_rule(val_nb, NAV.RIGHT, next_nb)
        wire_nav_rule(next_nb, NAV.LEFT, val_nb)

        -- 将原生最后一排的按钮与目标语言行上下互连
        local last_row_start = (target_row - 1) * columns + 1
        local above_0 = native_buttons[math.min(last_row_start, native_count)]
        local above_1 = native_buttons[math.min(last_row_start + 1, native_count)]
        local above_2 = native_buttons[math.min(last_row_start + 2, native_count)]

        wire_nav_rule(get_nav_button(above_0), NAV.DOWN, prev_nb)
        wire_nav_rule(get_nav_button(above_1), NAV.DOWN, val_nb)
        wire_nav_rule(get_nav_button(above_2), NAV.DOWN, next_nb)
        wire_nav_rule(prev_nb, NAV.UP, get_nav_button(above_0))
        wire_nav_rule(val_nb, NAV.UP, get_nav_button(above_1))
        wire_nav_rule(next_nb, NAV.UP, get_nav_button(above_2))

        -- 向下连接原生底部确认/返回按钮
        local decide_nb = get_nav_button(widget[constants.PROPS.SETTING_DECIDE_BUTTON])
        local back_nb = get_nav_button(widget[constants.PROPS.SETTING_BACK_BUTTON])
        wire_nav_rule(prev_nb, NAV.DOWN, decide_nb)
        wire_nav_rule(val_nb, NAV.DOWN, decide_nb or back_nb)
        wire_nav_rule(next_nb, NAV.DOWN, back_nb or decide_nb)

        local record = {
            widget = widget,
            prev_btn = prev_btn,
            value_btn = value_btn,
            next_btn = next_btn,
            prev_key = safe_full_name(prev_btn),
            value_key = safe_full_name(value_btn),
            next_key = safe_full_name(next_btn),
        }
        state.injected_widgets[widget_key] = record
        refresh_injected_labels(record, deps.make_ftext)

        logger.info("已向 WB_Setting 语言页注入目标语言选择行 (row=%d, native_langs=%d)", target_row, native_count)
        return record
    end)

    if not ok_inject then
        cleanup_buttons(created)
        state.degraded = true
        logger.warn(
            "向 WB_Setting 语言页注入控件时发生异常，已清理并自动降级为纯配置文件模式: %s",
            tostring(result_or_err)
        )
        return false, tostring(result_or_err)
    end

    return true, result_or_err
end

--- 检查被点击或选中的 UINavComponent 是否属于我们注入的目标语言控件，并执行防重复步进
function settings_ui.handle_component_activated(component, deps)
    if not is_valid_uobj(component) then
        return false
    end
    local comp_key = safe_full_name(component)
    for wkey, rec in pairs(state.injected_widgets) do
        if not is_valid_uobj(rec.widget) then
            state.injected_widgets[wkey] = nil
        else
            local delta = nil
            if comp_key == rec.prev_key then
                delta = -1
            elseif comp_key == rec.value_key or comp_key == rec.next_key then
                delta = 1
            end
            if delta ~= nil then
                local t = now_ms()
                if (t - state.last_action_ms) < ACTION_DEDUP_MS then
                    return true
                end
                state.last_action_ms = t
                settings_ui.step_target_language(delta, deps)
                return true
            end
        end
    end
    return false
end

--- 焦点导航到注入按钮时更新顶部描述提示
function settings_ui.handle_component_focused(component, deps)
    if not is_valid_uobj(component) then
        return false
    end
    local comp_key = safe_full_name(component)
    for wkey, rec in pairs(state.injected_widgets) do
        if not is_valid_uobj(rec.widget) then
            state.injected_widgets[wkey] = nil
        elseif comp_key == rec.prev_key or comp_key == rec.value_key or comp_key == rec.next_key then
            update_description_for_target(rec.widget, deps and deps.make_ftext)
            return true
        end
    end
    return false
end

local function run_on_game_thread_after(delay_ms, fn)
    if type(_G.ExecuteInGameThreadWithDelay) == "function" then
        local ok = pcall(_G.ExecuteInGameThreadWithDelay, delay_ms, fn)
        if ok then
            return true
        end
    end
    if type(_G.ExecuteWithDelay) == "function" and type(_G.ExecuteInGameThread) == "function" then
        ExecuteWithDelay(delay_ms, function()
            ExecuteInGameThread(fn)
        end)
        return true
    end
    return false
end

local function safe_register_hook(func_path, callback)
    if type(_G.RegisterHook) ~= "function" then
        return false
    end
    local ok, err = pcall(_G.RegisterHook, func_path, callback)
    if not ok then
        logger.debug("settings_ui Hook 注册跳过 (%s): %s", func_path, tostring(err))
        return false
    end
    return true
end

local function register_runtime_hooks()
    if state.hooks_registered then
        return
    end
    state.hooks_registered = true

    -- 1. 追踪玩家在原生 WB_Setting 中显式选中的语言项（避免修改音量/画质后误将临时目标语言覆盖为原语言）
    safe_register_hook(constants.HOOKS.SETTING_VM_SET_SELECTED_INDEX, function(_, item_param, index_param)
        pcall(function()
            local item = item_param and item_param:get()
            local idx = index_param and index_param:get()
            if item == constants.ENUMS.SETTING_ITEM.LANGUAGE and type(idx) == "number" then
                state.pending_native_language_index = idx
                logger.debug("捕获原生设置页选择原语言项: index=%d", idx)
            end
        end)
    end)

    safe_register_hook("/Script/Bacchus.BCS_ViewModel_Setting:Discard", function()
        state.pending_native_language_index = nil
    end)

    -- 2. 监听原生 SetLanguageByIndex（排除 Mod 自身热键/启动恢复及游戏启动期初始化，仅同步玩家原生设置修改的原语言）
    safe_register_hook(constants.HOOKS.SET_LANGUAGE_BY_INDEX, function(_, index_param)
        pcall(function()
            if language_bridge.is_internal_switch() or not state.startup_ready then
                return
            end
            local idx = index_param and index_param:get()
            if type(idx) ~= "number" then
                return
            end
            -- 仅在设置菜单打开或存在显式语言选择时同步为原语言
            if not language_bridge.is_setting_menu_open() and state.pending_native_language_index ~= idx then
                return
            end
            local code = language_bridge.get_code_by_index(idx)
            if code then
                state.pending_native_language_index = nil
                settings_ui.sync_source_language_from_game(code, "SetLanguageByIndex")
            end
        end)
    end)

    -- 3. 监听 WB_Setting:Decide 与 ViewModel:Commit，仅当玩家确实修改了语言项时同步原语言
    local function sync_after_commit()
        pcall(function()
            local pending_idx = state.pending_native_language_index
            if pending_idx == nil then
                return
            end
            state.pending_native_language_index = nil
            local code = language_bridge.get_code_by_index(pending_idx) or language_bridge.get_current_language_code()
            if code then
                settings_ui.sync_source_language_from_game(code, "WB_Setting_Commit")
            end
        end)
    end

    safe_register_hook(constants.HOOKS.SETTING_MENU_DECIDE, function()
        if not run_on_game_thread_after(50, sync_after_commit) then
            sync_after_commit()
        end
    end)

    safe_register_hook(constants.HOOKS.SETTING_VM_COMMIT, function()
        if not run_on_game_thread_after(50, sync_after_commit) then
            sync_after_commit()
        end
    end)

    if not state.cfg or not state.cfg.enable_settings_ui_integration then
        logger.info("已根据配置关闭系统设置页 UI 注入（enable_settings_ui_integration=false），仅保留原语言保存同步")
        return
    end

    -- 3. 监听 WB_Setting_C 实例创建（延迟等待原生 LanguageButtons 构建完成后注入）
    if type(_G.NotifyOnNewObject) == "function" then
        pcall(function()
            _G.NotifyOnNewObject(constants.CLASSES.USER_WIDGET_PATH, function(widget)
                if state.degraded or not state.cfg or not state.cfg.enable_settings_ui_integration then
                    return
                end
                local cn = safe_class_name(widget)
                if cn:find("WB_Setting.WB_Setting_C", 1, true) then
                    local scheduled = run_on_game_thread_after(200, function()
                        if is_valid_uobj(widget) then
                            settings_ui.try_inject_into_widget(widget)
                        end
                    end)
                    if not scheduled then
                        settings_ui.try_inject_into_widget(widget)
                    end
                end
            end)
        end)
    end

    -- 4. 监听切换到 Language 标签页（EBCS_SettingTab::Language = 2），确保控件已注入且文案最新
    safe_register_hook(constants.HOOKS.UINAV_ON_CHANGED_SECTION, function(self_param, _, to_index_param)
        pcall(function()
            if state.degraded or not state.cfg or not state.cfg.enable_settings_ui_integration then
                return
            end
            local widget = self_param and self_param:get()
            local to_idx = to_index_param and to_index_param:get()
            if to_idx == constants.ENUMS.SETTING_TAB.LANGUAGE and is_valid_uobj(widget) then
                local cn = safe_class_name(widget)
                if cn:find("WB_Setting.WB_Setting_C", 1, true) then
                    settings_ui.try_inject_into_widget(widget)
                end
            end
        end)
    end)

    -- 5. 监听键盘/手柄确认（UINavWidget:OnSelect）与鼠标点击（UINavComponent:OnButtonClicked）
    safe_register_hook(constants.HOOKS.UINAV_ON_SELECT, function(_, comp_param)
        pcall(function()
            local comp = comp_param and comp_param:get()
            if is_valid_uobj(comp) then
                settings_ui.handle_component_activated(comp)
            end
        end)
    end)

    safe_register_hook(constants.HOOKS.UINAV_COMP_ON_CLICKED, function(self_param)
        pcall(function()
            local comp = self_param and self_param:get()
            if is_valid_uobj(comp) then
                settings_ui.handle_component_activated(comp)
            end
        end)
    end)

    -- 6. 监听焦点导航（UINavWidget:OnNavigate），在选中目标语言控件时刷新说明栏
    safe_register_hook(constants.HOOKS.UINAV_ON_NAVIGATE, function(_, _, to_comp_param)
        pcall(function()
            local comp = to_comp_param and to_comp_param:get()
            if is_valid_uobj(comp) then
                settings_ui.handle_component_focused(comp)
            end
        end)
    end)
end

--- 当 Mod 自身执行热键切换或启动恢复时调用，防止观察器误判为游戏原生设置修改
function settings_ui.on_internal_language_switched(info)
    if type(info) == "table" and type(info.to_index) == "number" then
        state.last_observed_lang_index = info.to_index
    end
    for key, rec in pairs(state.injected_widgets) do
        if is_valid_uobj(rec.widget) then
            refresh_injected_labels(rec)
        else
            state.injected_widgets[key] = nil
        end
    end
end

--- 轮询检测游戏原生 C++ 层发起的语言变更（弥补 C++ 内部直调 SetLanguageByIndex 绕过 ProcessEvent 的情况）
function settings_ui.poll_native_language_sync(deps)
    if state.stopped or not state.startup_ready or not state.cfg then
        return false, "not_ready"
    end
    if language_bridge.is_internal_switch() then
        return false, "internal_switch"
    end

    local cur_idx = language_bridge.get_current_language_index()
    if cur_idx == nil then
        return false, "no_index"
    end

    local menu_open = language_bridge.is_setting_menu_open()
    if state.last_observed_lang_index == nil then
        state.last_observed_lang_index = cur_idx
        state.menu_was_open = menu_open
        if menu_open then
            state.menu_open_lang_index = cur_idx
        end
        return false, "initialized"
    end

    if menu_open then
        if not state.menu_was_open then
            state.menu_was_open = true
            state.menu_open_lang_index = cur_idx
        end
        if cur_idx ~= state.last_observed_lang_index then
            -- 设置菜单打开期间语言变化（如实时预览），刷新注入按钮文案，待确认关闭后落盘
            state.last_observed_lang_index = cur_idx
            for key, rec in pairs(state.injected_widgets) do
                if is_valid_uobj(rec.widget) then
                    refresh_injected_labels(rec, deps and deps.make_ftext)
                else
                    state.injected_widgets[key] = nil
                end
            end
        end
        return false, "menu_open"
    end

    -- 菜单刚从打开变为关闭：比较关闭后索引与打开前索引
    if state.menu_was_open then
        state.menu_was_open = false
        local open_idx = state.menu_open_lang_index
        state.menu_open_lang_index = nil
        state.last_observed_lang_index = cur_idx

        if open_idx ~= nil and cur_idx ~= open_idx then
            local code = language_bridge.get_code_by_index(cur_idx)
            if code then
                return settings_ui.sync_source_language_from_game(code, "setting_menu_confirmed", deps)
            end
        end
        return false, "menu_closed_unchanged"
    end

    -- 菜单未打开状态下检测到非本 Mod 触发的语言变化（如确认延迟落盘或首次语言选择界面的 C++ 直调）
    if cur_idx ~= state.last_observed_lang_index then
        state.last_observed_lang_index = cur_idx
        local code = language_bridge.get_code_by_index(cur_idx)
        if code then
            return settings_ui.sync_source_language_from_game(code, "native_language_changed", deps)
        end
    end

    return false, "unchanged"
end

local function schedule_native_language_watcher_legacy()
    if state.stopped then
        return
    end
    if type(_G.ExecuteWithDelay) ~= "function" or type(_G.ExecuteInGameThread) ~= "function" then
        return
    end
    ExecuteWithDelay(NATIVE_SYNC_POLL_MS, function()
        if state.stopped then
            return
        end
        if not state.watcher_in_flight then
            state.watcher_in_flight = true
            ExecuteInGameThread(function()
                pcall(settings_ui.poll_native_language_sync)
                state.watcher_in_flight = false
            end)
        end
        schedule_native_language_watcher_legacy()
    end)
end

local function start_native_language_watcher()
    if state.stopped then
        return
    end
    -- 优先使用 UE4SS v4 游戏线程原生定时循环，避免与手柄轮询发生跨线程 Lua 状态并发冲突
    if type(_G.LoopInGameThreadWithDelay) == "function" then
        local ok, handle = pcall(_G.LoopInGameThreadWithDelay, NATIVE_SYNC_POLL_MS, function()
            if state.stopped then
                if state.watcher_loop_handle ~= nil and type(_G.CancelDelayedAction) == "function" then
                    pcall(_G.CancelDelayedAction, state.watcher_loop_handle)
                    state.watcher_loop_handle = nil
                end
                return
            end
            pcall(settings_ui.poll_native_language_sync)
        end)
        if ok then
            state.watcher_loop_handle = handle
            return
        end
        logger.warn("LoopInGameThreadWithDelay 启动原生语言观察器失败，回退至兼容模式: %s", tostring(handle))
    end
    schedule_native_language_watcher_legacy()
end

function settings_ui.set_startup_ready(ready)
    state.startup_ready = ready == true
    if state.startup_ready then
        local idx = language_bridge.get_current_language_index()
        if idx ~= nil then
            state.last_observed_lang_index = idx
        end
    end
end

function settings_ui.is_degraded()
    return state.degraded
end

function settings_ui.set_clock(fn)
    state.clock_fn = fn
end

function settings_ui.reset_state()
    state.started = false
    state.hooks_registered = false
    state.watcher_started = false
    state.watcher_in_flight = false
    state.watcher_loop_handle = nil
    state.stopped = false
    state.degraded = false
    state.startup_ready = false
    state.pending_native_language_index = nil
    state.last_observed_lang_index = nil
    state.menu_was_open = false
    state.menu_open_lang_index = nil
    state.cfg = nil
    state.config_path = nil
    state.injected_widgets = {}
    state.last_action_ms = 0
    state.clock_fn = nil
end

function settings_ui.start(cfg, config_path)
    state.cfg = cfg
    state.config_path = config_path or config.get_default_path()
    state.stopped = false

    if state.started then
        logger.debug("settings_ui 已启动，仅更新配置引用")
        return true
    end
    state.started = true

    register_runtime_hooks()
    if not state.watcher_started then
        state.watcher_started = true
        start_native_language_watcher()
    end
    logger.info("系统设置集成模块已就绪 (ui_integration=%s)", tostring(cfg.enable_settings_ui_integration == true))
    return true
end

function settings_ui.stop()
    state.stopped = true
    if state.watcher_loop_handle ~= nil and type(_G.CancelDelayedAction) == "function" then
        pcall(_G.CancelDelayedAction, state.watcher_loop_handle)
        state.watcher_loop_handle = nil
    end
end

return settings_ui
