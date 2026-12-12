-- 对话台词与可见界面即时刷新模块
-- 机制（基于 UE 5.8 实机反射校准）：
--   1. Hook BCS_LocalizedTextSubsystem:GetLocalizedText 与 BCS_DialogueSubsystem / 选项接口，捕获当前台词上下文与展开状态
--   2. 语言切换后：
--      - UE FText（CurrentDialogueText / Goal Text / Choice FText）已随文化切换自动解析为新语言
--      - 对活跃 WB_MainGame_DialogueText_C 控件调用 OnChangedCulture(new_culture) 切换字体，
--        并按单/双行原地更新 Goal String 与 TextBlock_*，不跳句、不重播语音
--      - 对正在逐字展开中的台词，同步更新后调用 CompleteTextReveal() 立即完整呈现且不卡死推进流程
--      - 对活跃分支选项控件（BCS_ChoiceListWidget / WB_Choise_C）原地刷新选项文案
--   3. 对无本地化键或异常场景严格 pcall 保护，不清空当前文本、不抛出未捕获错误

local logger = require("logger")
local constants = require("constants")

local dialogue_refresher = {}

local MAX_KEY_CACHE = 256

local state = {
    hooks_registered = false,
    current_request_id = -1,
    current_revealed = false,
    last_dialogue_text = "",
    last_matched_key = nil,
    text_to_key = {},
    key_cache_order = {},
    last_choice_texts = nil,
}

local function is_valid_uobj(obj)
    if obj == nil then
        return false
    end
    local ok, valid = pcall(function()
        return obj:IsValid()
    end)
    return ok and valid == true
end

local function is_runtime_widget_instance(widget)
    if not is_valid_uobj(widget) then
        return false
    end
    local ok, full_name = pcall(function()
        return widget:GetFullName()
    end)
    if not ok or type(full_name) ~= "string" then
        return false
    end
    -- 排除资产模板 WidgetTree（路径以 /Game/ 开头），仅操作运行期实例（如 /Engine/Transient...）
    if full_name:match("^[^ ]+ /Game/") then
        return false
    end
    return true
end

local function safe_to_string(v)
    if v == nil then
        return ""
    end
    if type(v) == "string" then
        return v
    end
    if type(v) == "userdata" then
        local ok, s = pcall(function()
            if v.ToString then
                return v:ToString()
            end
            return tostring(v)
        end)
        return ok and tostring(s) or ""
    end
    return tostring(v)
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

--- 计算 UTF-8 字符数（与 UE FString::Len() 对齐）
function dialogue_refresher.utf8_char_count(str)
    if type(str) ~= "string" or str == "" then
        return 0
    end
    if type(utf8) == "table" and type(utf8.len) == "function" then
        local len = utf8.len(str)
        if len then
            return len
        end
    end
    local count = 0
    for _ in str:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        count = count + 1
    end
    return count
end

--- 按 UTF-8 字符边界安全截断字符串（防止 :sub 截断多字节中文导致 UE4SS print 报错 bad conversion）
function dialogue_refresher.utf8_truncate(str, max_chars)
    if type(str) ~= "string" or str == "" then
        return ""
    end
    local limit = tonumber(max_chars) or 60
    if limit <= 0 then
        return ""
    end
    if type(utf8) == "table" and type(utf8.offset) == "function" then
        local ok, byte_pos = pcall(utf8.offset, str, limit + 1)
        if ok and byte_pos then
            return str:sub(1, byte_pos - 1)
        elseif ok then
            return str
        end
    end
    local count = 0
    local out = {}
    for ch in str:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        count = count + 1
        if count > limit then
            break
        end
        out[count] = ch
    end
    return table.concat(out)
end

--- 按 WB_MainGame_DialogueText_C 规则拆分单行 / 双行文本
function dialogue_refresher.split_dialogue_lines(text)
    if type(text) ~= "string" then
        return false, "", ""
    end
    local normalized = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    local nl_pos = normalized:find("\n", 1, true)
    if not nl_pos then
        return false, normalized, ""
    end
    local line0 = normalized:sub(1, nl_pos - 1)
    local line1 = normalized:sub(nl_pos + 1)
    return true, line0, line1
end

local function cache_localized_key(rendered_text, key_name)
    if type(rendered_text) ~= "string" or rendered_text == "" then
        return
    end
    if type(key_name) ~= "string" or key_name == "" or key_name == "None" then
        return
    end
    if state.text_to_key[rendered_text] == nil then
        state.key_cache_order[#state.key_cache_order + 1] = rendered_text
        if #state.key_cache_order > MAX_KEY_CACHE then
            local oldest = table.remove(state.key_cache_order, 1)
            state.text_to_key[oldest] = nil
        end
    end
    state.text_to_key[rendered_text] = key_name
end

local function lookup_by_localized_key(key_name)
    if type(key_name) ~= "string" or key_name == "" or key_name == "None" then
        return nil
    end
    if type(_G.FindFirstOf) ~= "function" or _G.FName == nil then
        return nil
    end
    local ok_sub, loc_sub = pcall(_G.FindFirstOf, constants.CLASSES.LOCALIZED_TEXT_SUBSYSTEM)
    if not ok_sub or not is_valid_uobj(loc_sub) then
        return nil
    end
    local ok_get, ft = pcall(function()
        return loc_sub:GetLocalizedText(_G.FName(key_name))
    end)
    if ok_get and ft ~= nil then
        local s = safe_to_string(ft)
        if s ~= "" then
            return s, ft
        end
    end
    return nil
end

local function safe_register_hook(func_path, callback)
    if type(_G.RegisterHook) ~= "function" then
        return false
    end
    local ok, err = pcall(_G.RegisterHook, func_path, callback)
    if not ok then
        logger.debug("Hook 注册跳过 (%s): %s", func_path, tostring(err))
        return false
    end
    logger.debug("Hook 已注册: %s", func_path)
    return true
end

function dialogue_refresher.reset_state()
    state.hooks_registered = false
    state.current_request_id = -1
    state.current_revealed = false
    state.last_dialogue_text = ""
    state.last_matched_key = nil
    state.text_to_key = {}
    state.key_cache_order = {}
    state.last_choice_texts = nil
end

function dialogue_refresher.get_capture_state()
    return {
        current_request_id = state.current_request_id,
        current_revealed = state.current_revealed,
        last_dialogue_text = state.last_dialogue_text,
        last_matched_key = state.last_matched_key,
    }
end

--- 注册对话与本地化上下文捕获钩子（幂等）
function dialogue_refresher.register_hooks()
    if state.hooks_registered then
        return true
    end
    state.hooks_registered = true

    -- 1. 监听 BCS_LocalizedTextSubsystem:GetLocalizedText，建立译文 -> Key 反查缓存
    safe_register_hook(constants.HOOKS.GET_LOCALIZED_TEXT, function(_, key_param, ret_param)
        pcall(function()
            local key_str = safe_to_string(key_param and key_param:get())
            local text_str = safe_to_string(ret_param and ret_param:get())
            if key_str ~= "" and text_str ~= "" then
                cache_localized_key(text_str, key_str)
            end
        end)
    end)

    -- 2. 监听对话子系统台词更新
    local function on_new_dialogue_text(text_str, req_id)
        if type(req_id) == "number" then
            state.current_request_id = req_id
        end
        state.current_revealed = false
        state.last_dialogue_text = text_str or ""
        state.last_matched_key = state.text_to_key[state.last_dialogue_text]
        logger.debug(
            "捕获对话更新: req_id=%s, key=%s, text='%s'",
            tostring(state.current_request_id),
            tostring(state.last_matched_key or "<ftext>"),
            dialogue_refresher.utf8_truncate(state.last_dialogue_text:gsub("\n", "\\n"), 40)
        )
    end

    safe_register_hook(constants.HOOKS.CHANGE_CURRENT_DIALOGUE_TEXT, function(_, text_param)
        pcall(function()
            local s = safe_to_string(text_param and text_param:get())
            on_new_dialogue_text(s, nil)
        end)
    end)

    safe_register_hook(constants.HOOKS.CHANGE_CURRENT_DIALOGUE_TEXT_FOR_REQUEST, function(_, text_param, req_id_param)
        pcall(function()
            local s = safe_to_string(text_param and text_param:get())
            local rid = req_id_param and req_id_param:get()
            on_new_dialogue_text(s, rid)
        end)
    end)

    safe_register_hook(constants.HOOKS.CHANGE_CURRENT_DIALOGUE_FOR_REQUEST, function(_, req_param)
        pcall(function()
            local req = req_param and req_param:get()
            if req then
                on_new_dialogue_text(safe_to_string(req.Text), req.RequestID)
            end
        end)
    end)

    safe_register_hook(constants.HOOKS.HANDLE_DIALOGUE_REQUEST, function(_, req_param)
        pcall(function()
            local req = req_param and req_param:get()
            if req then
                on_new_dialogue_text(safe_to_string(req.Text), req.RequestID)
            end
        end)
    end)

    -- 3. 监听台词展开完成事件
    local function on_dialogue_revealed(req_id)
        state.current_revealed = true
        logger.debug("捕获对话展开完成: req_id=%s", tostring(req_id or state.current_request_id))
    end

    safe_register_hook(constants.HOOKS.NOTIFY_DIALOGUE_TEXT_REVEALED, function()
        on_dialogue_revealed(nil)
    end)
    safe_register_hook(constants.HOOKS.BROADCAST_FINISH_DIALOGUE_ANIM, function()
        on_dialogue_revealed(nil)
    end)
    safe_register_hook(constants.HOOKS.BROADCAST_FINISH_DIALOGUE_ANIM_FOR_REQ, function(_, req_id_param)
        pcall(function()
            on_dialogue_revealed(req_id_param and req_id_param:get())
        end)
    end)

    -- 4. 监听分支选项显示
    safe_register_hook(constants.HOOKS.CHOICE_LIST_SET_CHOICES, function(_, choices_param)
        pcall(function()
            local arr = choices_param and choices_param:get()
            if arr and arr.ForEach then
                local captured = {}
                arr:ForEach(function(idx, elem)
                    local s = safe_to_string(elem:get())
                    captured[idx] = {
                        text = s,
                        key = state.text_to_key[s],
                    }
                end)
                state.last_choice_texts = captured
                logger.debug("捕获分支选项列表: count=%d", #captured)
            end
        end)
    end)

    safe_register_hook(constants.HOOKS.WB_CHOISE_SET_CHOICES, function(_, choices_param)
        pcall(function()
            local arr = choices_param and choices_param:get()
            if arr and arr.ForEach then
                local count = 0
                arr:ForEach(function() count = count + 1 end)
                logger.debug("捕获左右手分支选项 (WB_Choise): count=%d", count)
            end
        end)
    end)

    safe_register_hook(constants.HOOKS.SHOW_CHOICE_DIALOGUE_TEXT, function()
        logger.debug("捕获 ShowChoiceDialogueText 事件")
    end)

    logger.info("对话与本地化上下文捕获钩子已注册")
    return true
end

--- 纯逻辑核心：原地刷新单个对话控件（支持离线单测与实机 UObject）
function dialogue_refresher.refresh_dialogue_widget(widget, opts)
    opts = opts or {}
    if widget == nil then
        return false, "nil_widget"
    end

    local ok, refreshed, reason = pcall(function()
        local is_show = widget[constants.PROPS.DLG_IS_SHOW] == true
        local old_goal_str = safe_to_string(widget[constants.PROPS.DLG_GOAL_STRING])
        local old_1line = ""
        if widget[constants.PROPS.DLG_TEXT_1LINE] and widget[constants.PROPS.DLG_TEXT_1LINE].GetText then
            old_1line = safe_to_string(widget[constants.PROPS.DLG_TEXT_1LINE]:GetText())
        end

        if not is_show and old_goal_str == "" and old_1line == "" then
            return false, "widget_inactive"
        end

        -- 解析新语言译文（优先级：widget["Goal Text"] -> subsystem_text -> 本地化键反查）
        local new_str = safe_to_string(widget[constants.PROPS.DLG_GOAL_TEXT])
        if (new_str == "" or new_str == old_goal_str) and type(opts.fallback_text) == "string" and opts.fallback_text ~= "" then
            if opts.fallback_text ~= old_goal_str or new_str == "" then
                new_str = opts.fallback_text
            end
        end

        if (new_str == "" or new_str == old_goal_str) and type(opts.key_resolver) == "function" then
            local key = state.text_to_key[old_goal_str] or state.last_matched_key
            if key then
                local resolved = opts.key_resolver(key)
                if type(resolved) == "string" and resolved ~= "" then
                    new_str = resolved
                end
            end
        end

        -- 安全降级：解析结果为空时不清空、不破坏现有文本
        if new_str == "" then
            logger.debug("当前台词无法解析新语言译文（空值），保留现有显示文本")
            return false, "empty_resolved_text"
        end

        -- 判断切换前是否已完成逐字展开
        local old_count = widget[constants.PROPS.DLG_CURRENT_STRING_COUNT]
        local old_len = dialogue_refresher.utf8_char_count(old_goal_str)
        local was_complete = (opts.is_waiting_for_next == true)
            or (state.current_revealed == true)
            or (old_len == 0)
            or (type(old_count) == "number" and old_count >= old_len)

        -- 1. 调用控件自带的 OnChangedCulture 切换文化字体（CJK/Latin/Thai 等）
        if opts.new_culture and widget.OnChangedCulture then
            pcall(function()
                widget:OnChangedCulture(opts.new_culture)
            end)
        end

        -- 2. 按单行/双行拆分并原地覆写状态字段与 TextBlock
        local use2line, line0, line1 = dialogue_refresher.split_dialogue_lines(new_str)
        local new_len = dialogue_refresher.utf8_char_count(new_str)

        widget[constants.PROPS.DLG_USE_2_LINE] = use2line
        widget[constants.PROPS.DLG_GOAL_STRING] = new_str
        widget[constants.PROPS.DLG_GOAL_STRING_LINE0] = use2line and line0 or ""
        widget[constants.PROPS.DLG_GOAL_STRING_LINE1] = use2line and line1 or ""
        widget[constants.PROPS.DLG_CURRENT_STRING_COUNT] = new_len

        local to_ftext = opts.make_ftext or make_ftext
        local switcher = widget[constants.PROPS.DLG_WIDGET_SWITCHER]
        if switcher and switcher.SetActiveWidgetIndex then
            pcall(function()
                switcher:SetActiveWidgetIndex(use2line and 1 or 0)
            end)
        end

        if use2line then
            local ft0 = to_ftext(line0)
            local ft1 = to_ftext(line1)
            local tb2_s0 = widget[constants.PROPS.DLG_TEXT_2LINE_SIZE_0]
            local tb2_s1 = widget[constants.PROPS.DLG_TEXT_2LINE_SIZE_1]
            local tb2_0 = widget[constants.PROPS.DLG_TEXT_2LINE_0]
            local tb2_1 = widget[constants.PROPS.DLG_TEXT_2LINE_1]
            if tb2_s0 and tb2_s0.SetText then tb2_s0:SetText(ft0) end
            if tb2_s1 and tb2_s1.SetText then tb2_s1:SetText(ft1) end
            if tb2_0 and tb2_0.SetText then tb2_0:SetText(ft0) end
            if tb2_1 and tb2_1.SetText then tb2_1:SetText(ft1) end
        else
            local ft0 = to_ftext(line0)
            local tb1_s = widget[constants.PROPS.DLG_TEXT_1LINE_SIZE]
            local tb1 = widget[constants.PROPS.DLG_TEXT_1LINE]
            if tb1_s and tb1_s.SetText then tb1_s:SetText(ft0) end
            if tb1 and tb1.SetText then tb1:SetText(ft0) end
        end

        -- 3. 若切换前处于逐字展开中，调用 CompleteTextReveal 干净终止计时器并确保可继续推进；
        --    若切换前已展开完毕，保持等待确认状态，不重复广播完成事件、不跳句、不重播语音。
        if not was_complete and widget.CompleteTextReveal then
            pcall(function()
                widget:CompleteTextReveal()
            end)
        end

        if new_str == old_goal_str then
            logger.debug(
                "台词文本未随文化变化（可能为硬编码/非本地化文本），已保持安全显示: '%s'",
                dialogue_refresher.utf8_truncate(new_str:gsub("\n", "\\n"), 30)
            )
            return true, "unchanged_safe"
        end

        logger.debug("对话框台词已原地刷新 (was_complete=%s, 2line=%s): '%s'",
            tostring(was_complete),
            tostring(use2line),
            dialogue_refresher.utf8_truncate(new_str:gsub("\n", "\\n"), 36)
        )
        return true, was_complete and "refreshed_complete" or "refreshed_revealing"
    end)

    if not ok then
        logger.warn("原地刷新对话控件时发生异常，已安全降级保留原文本: %s", tostring(refreshed))
        return false, "exception_degraded"
    end

    return refreshed, reason
end

--- 刷新当前可见的分支选项控件（BCS_ChoiceListWidget & WB_Choise_C）
local function refresh_active_choice_widgets()
    if type(_G.FindAllOf) ~= "function" then
        return 0
    end
    local updated = 0

    -- 1. BCS_ChoiceListWidget（搭配 BCS_ChobiCommand_WaitChoice.Choices）
    pcall(function()
        local wait_cmds = _G.FindAllOf(constants.CLASSES.CHOBI_WAIT_CHOICE)
        if wait_cmds then
            for _, cmd in ipairs(wait_cmds) do
                if is_valid_uobj(cmd) then
                    local aw = cmd.ActiveWidget
                    if is_runtime_widget_instance(aw) and aw.ChoiceButtons then
                        local texts = {}
                        pcall(function()
                            cmd.Choices:ForEach(function(idx, elem)
                                texts[idx] = elem:get()
                            end)
                        end)
                        if #texts > 0 then
                            aw.ChoiceButtons:ForEach(function(idx, belem)
                                local btn = belem:get()
                                local ft = texts[idx]
                                if is_valid_uobj(btn) and ft ~= nil then
                                    local s = safe_to_string(ft)
                                    if s ~= "" then
                                        if btn.SetText then
                                            btn:SetText(ft)
                                        elseif is_valid_uobj(btn.NavText) and btn.NavText.SetText then
                                            btn.NavText:SetText(ft)
                                        end
                                        updated = updated + 1
                                    end
                                end
                            end)
                        end
                    end
                end
            end
        end
    end)

    -- 2. WB_Choise_C（左右手分支选择界面：Text_Left / Text_Right 自动解析 FText）
    pcall(function()
        local hand_widgets = _G.FindAllOf(constants.CLASSES.HAND_CHOICE_WIDGET)
        if hand_widgets then
            for _, hw in ipairs(hand_widgets) do
                if is_runtime_widget_instance(hw) then
                    pcall(function()
                        if hw.Text_Left and is_valid_uobj(hw.TextBox_Left) then
                            local s = safe_to_string(hw.Text_Left)
                            if s ~= "" then
                                hw.TextBox_Left:SetText(hw.Text_Left)
                                updated = updated + 1
                            end
                        end
                    end)
                    pcall(function()
                        if hw.Text_Right and is_valid_uobj(hw.TextBox_Right) then
                            local s = safe_to_string(hw.Text_Right)
                            if s ~= "" then
                                hw.TextBox_Right:SetText(hw.Text_Right)
                                updated = updated + 1
                            end
                        end
                    end)
                end
            end
        end
    end)

    if updated > 0 then
        logger.debug("已原地刷新 %d 个分支选项文案", updated)
    end
    return updated
end

--- 通知全局 GameUserSettings UI 刷新链路
local function refresh_global_ui_notifications()
    if type(_G.FindFirstOf) ~= "function" then
        return
    end
    pcall(function()
        local gus = _G.FindFirstOf(constants.CLASSES.GAME_USER_SETTINGS)
        if is_valid_uobj(gus) and gus.OnGameUserSettingsUINeedsUpdate then
            local d = gus.OnGameUserSettingsUINeedsUpdate
            if d and d.Broadcast then
                d:Broadcast()
            end
        end
    end)
end

--- 从全部 BCS_DialogueSubsystem 实例中定位当前活跃世界（解决 LoadMap 切图后多 WorldSubsystem 问题）
function dialogue_refresher.select_active_dialogue_subsystem(subs)
    if type(subs) ~= "table" or #subs == 0 then
        return nil, "", false
    end

    local best_sub = nil
    local best_text = ""
    local best_waiting = false
    local best_score = -1

    for i = #subs, 1, -1 do
        local sub = subs[i]
        if is_valid_uobj(sub) then
            local ok_fn, fn = pcall(function() return sub:GetFullName() end)
            if not (ok_fn and type(fn) == "string" and fn:match("Default__")) then
                local visible = false
                local waiting = false
                local txt = ""
                pcall(function()
                    if sub.IsDialogueVisible then
                        visible = sub:IsDialogueVisible() == true
                    end
                end)
                pcall(function()
                    if sub.IsWaitingForNext then
                        waiting = sub:IsWaitingForNext() == true
                    end
                end)
                pcall(function()
                    txt = safe_to_string(sub.CurrentDialogueText)
                    if txt == "" and sub.GetCurrentDialogueRequest then
                        local req = sub:GetCurrentDialogueRequest()
                        if req then
                            txt = safe_to_string(req.Text)
                        end
                    end
                end)

                -- 评分优先级：可见且有台词(3) > 有台词(2) > 仅可见(1) > 最新世界的有效实例(0)
                local score = 0
                if visible and txt ~= "" then
                    score = 3
                elseif txt ~= "" then
                    score = 2
                elseif visible then
                    score = 1
                end

                if score > best_score then
                    best_score = score
                    best_sub = sub
                    best_text = txt
                    best_waiting = waiting
                end
            end
        end
    end

    return best_sub, best_text, best_waiting
end

--- 语言切换完成后的统一刷新入口
function dialogue_refresher.refresh_on_language_switch(switch_info)
    local new_culture = switch_info and switch_info.to_code or nil

    -- 1. 驱动全局 UI 刷新通知
    refresh_global_ui_notifications()

    -- 2. 遍历全部 BCS_DialogueSubsystem，定位当前活跃世界的对话状态
    local dsub = nil
    local fallback_text = ""
    local is_waiting_for_next = false
    if type(_G.FindAllOf) == "function" then
        pcall(function()
            local all_subs = _G.FindAllOf(constants.CLASSES.DIALOGUE_SUBSYSTEM)
            dsub, fallback_text, is_waiting_for_next = dialogue_refresher.select_active_dialogue_subsystem(all_subs)
        end)
    elseif type(_G.FindFirstOf) == "function" then
        pcall(function()
            local found = _G.FindFirstOf(constants.CLASSES.DIALOGUE_SUBSYSTEM)
            if is_valid_uobj(found) then
                dsub, fallback_text, is_waiting_for_next = dialogue_refresher.select_active_dialogue_subsystem({ found })
            end
        end)
    end

    -- 3. 原地刷新全部活跃运行期 WB_MainGame_DialogueText_C 控件
    local refreshed_widgets = 0
    if type(_G.FindAllOf) == "function" then
        pcall(function()
            local widgets = _G.FindAllOf(constants.CLASSES.DIALOGUE_TEXT_WIDGET)
            if widgets then
                for _, w in ipairs(widgets) do
                    if is_runtime_widget_instance(w) then
                        local ok_r = dialogue_refresher.refresh_dialogue_widget(w, {
                            new_culture = new_culture,
                            fallback_text = fallback_text,
                            is_waiting_for_next = is_waiting_for_next,
                            key_resolver = lookup_by_localized_key,
                        })
                        if ok_r then
                            refreshed_widgets = refreshed_widgets + 1
                        end
                    end
                end
            end
        end)
    end

    -- 4. 刷新活跃分支选项控件
    local refreshed_choices = refresh_active_choice_widgets()

    logger.debug(
        "即时刷新完成: culture=%s, 对话控件=%d, 分支选项=%d",
        tostring(new_culture or "?"),
        refreshed_widgets,
        refreshed_choices
    )
    return refreshed_widgets, refreshed_choices
end

return dialogue_refresher
