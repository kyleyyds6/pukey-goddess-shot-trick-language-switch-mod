-- 运行时反射校准脚本（Phase 2 / Task 2.1 & 2.2）
-- 启动 3 秒后与按 F10 严格只读采集：
--   1. Default__BCS_DeveloperSettings_UserSettings.SupportedLanguages 全部语言条目
--   2. /Script/LocalizeSystem.* 全部类、结构体、函数签名，以及 Default__BCS_DeveloperSettings_LocalizedText
--   3. 全量搜索 PreviewLanguage / ShowChoiceDialogueText / OnCultureChanged / LocalizeText 等函数归属
--   4. 活跃 WB_Setting_C 的 LanguageButtons 文案、LanguageColumns 与 ViewModel 状态
--   5. 活跃 BCS_DialogueSubsystem / 对话控件 / 分支选项控件状态
-- 按 F11（手动触发，供 Task 2.2 校准）：
--   实测 PreviewLanguage（若存在）与 SetLanguageByIndex 对当前显示文化、对话 FText 及磁盘配置的影响，再按一次切回原索引。

local TAG = "[PukeyInspect]"
local MAX_ARRAY_ITEMS = 64

local function log(fmt, ...)
    local argc = select("#", ...)
    local msg
    if argc == 0 then
        msg = tostring(fmt)
    else
        local ok, res = pcall(string.format, tostring(fmt), ...)
        msg = ok and res or tostring(fmt)
    end
    if type(_G.ExecuteInGameThread) == "function" or type(_G.RegisterKeyBind) == "function" then
        print(TAG .. " " .. msg .. "\n")
    else
        print(TAG .. " " .. msg)
    end
end

local function safe_call(fn, ...)
    local ok, a, b, c, d = pcall(fn, ...)
    if not ok then
        log("  [ERR] %s", tostring(a))
        return false, tostring(a)
    end
    return true, a, b, c, d
end

local function is_valid_uobj(obj)
    if obj == nil then
        return false
    end
    local ok, valid = pcall(function()
        return obj:IsValid()
    end)
    return ok and valid == true
end

local function safe_full_name(obj)
    if not is_valid_uobj(obj) then
        return "<invalid>"
    end
    local ok, name = pcall(function()
        return obj:GetFullName()
    end)
    return ok and tostring(name) or "<GetFullName error>"
end

local function safe_fname(obj)
    if obj == nil then
        return "<nil>"
    end
    local ok, name = pcall(function()
        return obj:GetFName():ToString()
    end)
    return ok and tostring(name) or "<GetFName error>"
end

local function safe_class_name(obj)
    if not is_valid_uobj(obj) then
        return "<invalid>"
    end
    local ok, cls = pcall(function()
        return obj:GetClass()
    end)
    if not ok or not is_valid_uobj(cls) then
        return "<unknown class>"
    end
    return safe_full_name(cls)
end

local function format_safe_value(v)
    if v == nil then
        return "nil"
    end
    local tv = type(v)
    if tv == "string" or tv == "number" or tv == "boolean" then
        return tostring(v)
    end
    if tv == "userdata" then
        local ok_s, s = pcall(function()
            if v.ToString then
                return v:ToString()
            end
            return nil
        end)
        if ok_s and s ~= nil then
            return tostring(s)
        end
        if is_valid_uobj(v) then
            return safe_full_name(v)
        end
    end
    return tostring(v)
end

-- 严格按 FProperty 类型分流，避免非安全 C++ 强转
local function describe_property(prop, depth)
    depth = depth or 0
    local pname = safe_fname(prop)
    local pclass = "<unknown>"
    local offset = "?"
    local extra = ""

    pcall(function()
        local c = prop:GetClass()
        if c then pclass = c:GetFName():ToString() end
    end)
    pcall(function()
        offset = string.format("0x%X", prop:GetOffset_Internal())
    end)

    if depth < 2 then
        if pclass == "ObjectProperty" or pclass == "ClassProperty" then
            pcall(function()
                if prop.GetPropertyClass then
                    local inner_cls = prop:GetPropertyClass()
                    if is_valid_uobj(inner_cls) then
                        extra = " -> " .. safe_fname(inner_cls)
                    end
                end
            end)
        elseif pclass == "StructProperty" then
            pcall(function()
                if prop.GetStruct then
                    local st = prop:GetStruct()
                    if is_valid_uobj(st) then
                        extra = " -> Struct:" .. safe_fname(st)
                    end
                end
            end)
        elseif pclass == "ArrayProperty" then
            pcall(function()
                if prop.GetInner then
                    local inner = prop:GetInner()
                    if inner then
                        extra = " -> Inner:" .. describe_property(inner, depth + 1)
                    end
                end
            end)
        elseif pclass == "EnumProperty" then
            pcall(function()
                if prop.GetEnum then
                    local en = prop:GetEnum()
                    if is_valid_uobj(en) then
                        extra = " -> Enum:" .. safe_fname(en)
                    end
                end
            end)
        end
    end

    return string.format("%s (%s @ %s%s)", pname, pclass, offset, extra), pclass
end

local function describe_function(func)
    local fname = safe_full_name(func)
    local params = {}
    local flags_str = ""
    pcall(function()
        if func.GetFunctionFlags then
            flags_str = string.format(" [flags=0x%X]", func:GetFunctionFlags())
        end
    end)
    pcall(function()
        func:ForEachProperty(function(prop)
            params[#params + 1] = describe_property(prop, 0)
        end)
    end)
    return string.format("%s%s ( %s )", fname, flags_str, table.concat(params, "; "))
end

local function dump_struct_schema(uobj_or_struct, label)
    if not is_valid_uobj(uobj_or_struct) then
        log("  [MISS] %s -> invalid/nil", label)
        return
    end
    local target = uobj_or_struct
    local full = safe_full_name(target)
    if not full:match("^Class ")
        and not full:match("^BlueprintGeneratedClass ")
        and not full:match("^WidgetBlueprintGeneratedClass ")
        and not full:match("^ScriptStruct ")
    then
        local ok, cls = pcall(function() return target:GetClass() end)
        if ok and is_valid_uobj(cls) then
            target = cls
        end
    end

    log("  [SCHEMA] %s => %s", label, safe_full_name(target))
    pcall(function()
        target:ForEachProperty(function(prop)
            log("      PROP: %s", describe_property(prop, 0))
        end)
    end)
    pcall(function()
        if target.ForEachFunction then
            target:ForEachFunction(function(func)
                log("      FUNC: %s", describe_function(func))
            end)
        end
    end)
end

local function dump_supported_languages()
    log("============================================================")
    log("CALIBRATION 1: SupportedLanguages (Default__BCS_DeveloperSettings_UserSettings)")
    log("============================================================")

    local cdo = StaticFindObject("/Script/Bacchus.Default__BCS_DeveloperSettings_UserSettings")
    if not is_valid_uobj(cdo) then
        log("  [MISS] Default__BCS_DeveloperSettings_UserSettings not found; trying FindFirstOf...")
        cdo = FindFirstOf("BCS_DeveloperSettings_UserSettings")
    end
    if not is_valid_uobj(cdo) then
        log("  [MISS] BCS_DeveloperSettings_UserSettings CDO unavailable")
        return nil
    end

    log("  CDO: %s", safe_full_name(cdo))
    local results = {}
    pcall(function()
        local langs = cdo.SupportedLanguages
        if langs then
            langs:ForEach(function(arr_idx, elem)
                if arr_idx <= MAX_ARRAY_ITEMS then
                    local item = elem:get()
                    local culture = format_safe_value(item.CultureName)
                    local display = format_safe_value(item.DisplayName)
                    local steam = format_safe_value(item.SteamLanguage)
                    log("  [%d] (0-based=%d) CultureName='%s' | DisplayName='%s' | SteamLanguage='%s'",
                        arr_idx, arr_idx - 1, culture, display, steam)
                    results[#results + 1] = {
                        index0 = arr_idx - 1,
                        culture = culture,
                        display = display,
                        steam = steam,
                    }
                end
            end)
        else
            log("  SupportedLanguages property is nil")
        end
    end)
    log("  Total SupportedLanguages = %d", #results)

    -- 同时读取当前生效文化与索引
    local sub = FindFirstOf("BCS_UserSettingsSubsystem")
    if is_valid_uobj(sub) then
        log("  BCS_UserSettingsSubsystem: %s", safe_full_name(sub))
        pcall(function() log("    GetCurrentLanguageIndex() = %s", tostring(sub:GetCurrentLanguageIndex())) end)
        pcall(function() log("    GetDefaultCulture()       = %s", format_safe_value(sub:GetDefaultCulture())) end)
        pcall(function() log("    IsSettingMenuOpen()       = %s", tostring(sub:IsSettingMenuOpen())) end)
        pcall(function() log("    IsGameMenuOpen()          = %s", tostring(sub:IsGameMenuOpen())) end)
    end

    local intl = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
    if is_valid_uobj(intl) then
        pcall(function()
            log("  KismetInternationalizationLibrary:GetCurrentCulture()  = %s", format_safe_value(intl:GetCurrentCulture()))
            log("  KismetInternationalizationLibrary:GetCurrentLanguage() = %s", format_safe_value(intl:GetCurrentLanguage()))
        end)
    end

    return results
end

local function dump_localize_system_and_target_functions()
    log("============================================================")
    log("CALIBRATION 2: /Script/LocalizeSystem & Global Symbol Search")
    log("============================================================")

    local loc_cdo = StaticFindObject("/Script/Bacchus.Default__BCS_DeveloperSettings_LocalizedText")
    if is_valid_uobj(loc_cdo) then
        log("  Default__BCS_DeveloperSettings_LocalizedText: %s", safe_full_name(loc_cdo))
        pcall(function()
            local arr = loc_cdo.LocalizeTextDataAsset
            if arr then
                arr:ForEach(function(i, elem)
                    log("    LocalizeTextDataAsset[%d] = %s", i, format_safe_value(elem:get()))
                end)
            end
        end)
    end

    local loc_sub = FindFirstOf("BCS_LocalizedTextSubsystem")
    if is_valid_uobj(loc_sub) then
        log("  Live BCS_LocalizedTextSubsystem: %s", safe_full_name(loc_sub))
        pcall(function()
            log("    LocalizedTextDataTable = %s", format_safe_value(loc_sub.LocalizedTextDataTable))
        end)
    end

    local loc_objs = {}
    local target_funcs = {}
    local choice_classes = {}

    if type(_G.ForEachUObject) == "function" then
        ForEachUObject(function(obj)
            if not is_valid_uobj(obj) then return end
            local fn = safe_full_name(obj)
            if fn:match("^Class /Script/LocalizeSystem%.")
                or fn:match("^ScriptStruct /Script/LocalizeSystem%.")
                or fn:match("^Enum /Script/LocalizeSystem%.")
            then
                loc_objs[#loc_objs + 1] = { name = fn, obj = obj }
            elseif fn:match("^Function ") then
                if fn:find("PreviewLanguage", 1, true)
                    or fn:find("ShowChoiceDialogueText", 1, true)
                    or fn:find("OnCultureChanged", 1, true)
                    or fn:find("SetLanguage", 1, true)
                    or fn:find("LocalizeText", 1, true)
                    or fn:find("GetLocalizedText", 1, true)
                    or fn:find("HandleLanguage", 1, true)
                    or fn:find("ChoiceDialogue", 1, true)
                then
                    target_funcs[#target_funcs + 1] = { name = fn, obj = obj }
                end
            elseif (fn:match("^Class /Script/Bacchus%.") or fn:match("^WidgetBlueprintGeneratedClass "))
                and (fn:find("Choice", 1, true) or fn:find("Dialogue", 1, true))
            then
                choice_classes[#choice_classes + 1] = { name = fn, obj = obj }
            end
        end)
    end

    local by_name = function(a, b) return a.name < b.name end
    table.sort(loc_objs, by_name)
    table.sort(target_funcs, by_name)
    table.sort(choice_classes, by_name)

    log("  --- /Script/LocalizeSystem objects (%d) ---", #loc_objs)
    for _, item in ipairs(loc_objs) do
        dump_struct_schema(item.obj, item.name)
    end

    log("  --- Global target functions (%d) ---", #target_funcs)
    for _, item in ipairs(target_funcs) do
        log("    FUNC: %s", describe_function(item.obj))
    end

    log("  --- Choice / Dialogue classes (%d) ---", #choice_classes)
    for _, item in ipairs(choice_classes) do
        if item.name:find("Choice", 1, true) or item.name:find("WB_MainGame_Dialogue", 1, true) or item.name:find("WB_Dialogue", 1, true) then
            dump_struct_schema(item.obj, item.name)
        else
            log("    * %s", item.name)
        end
    end
end

local function dump_live_dialogue_and_setting_details()
    log("============================================================")
    log("CALIBRATION 3: Live Dialogue & WB_Setting Details")
    log("============================================================")

    local dsub = FindFirstOf("BCS_DialogueSubsystem")
    if is_valid_uobj(dsub) then
        log("  Live BCS_DialogueSubsystem: %s", safe_full_name(dsub))
        pcall(function() log("    IsDialogueVisible() = %s", tostring(dsub:IsDialogueVisible())) end)
        pcall(function() log("    IsWaitingForNext()  = %s", tostring(dsub:IsWaitingForNext())) end)
        pcall(function() log("    GetDialogueRequestId() = %s", tostring(dsub:GetDialogueRequestId())) end)
        pcall(function() log("    CurrentDialogueText = '%s'", format_safe_value(dsub.CurrentDialogueText)) end)
        pcall(function()
            local req = dsub:GetCurrentDialogueRequest()
            if req then
                log("    CurrentDialogueRequest: RequestID=%s, Speaker=%s, Style=%s, Text='%s'",
                    tostring(req.RequestID),
                    format_safe_value(req.Speaker),
                    tostring(req.Style),
                    format_safe_value(req.Text)
                )
            end
        end)
    end

    local settings_list = FindAllOf("BCS_SettingMenuWidget")
    if settings_list and #settings_list > 0 then
        for i, w in ipairs(settings_list) do
            if is_valid_uobj(w) then
                log("  [WB_Setting %d] %s", i, safe_full_name(w))
                pcall(function() log("    GetCurrentTab() = %s", tostring(w:GetCurrentTab())) end)
                pcall(function() log("    LanguageColumns = %s", tostring(w.LanguageColumns)) end)
                pcall(function() log("    LanguageButtonClass = %s", format_safe_value(w.LanguageButtonClass)) end)
                pcall(function() log("    LanguageButtonPanel = %s", format_safe_value(w.LanguageButtonPanel)) end)
                pcall(function()
                    local vm = w:GetSettingViewModel()
                    if is_valid_uobj(vm) then
                        log("    ViewModel: %s, HasPendingChanges=%s, LangIdx(item=9)=%s",
                            safe_full_name(vm),
                            tostring(vm:HasPendingChanges()),
                            tostring(vm:GetSelectedIndex(9))
                        )
                    end
                end)
                pcall(function()
                    local btns = w.LanguageButtons
                    if btns then
                        btns:ForEach(function(bidx, belem)
                            local btn = belem:get()
                            if is_valid_uobj(btn) then
                                local txt = "?"
                                local sel = "?"
                                pcall(function()
                                    if is_valid_uobj(btn.NavText) then
                                        txt = format_safe_value(btn.NavText:GetText())
                                    elseif btn.ComponentText then
                                        txt = format_safe_value(btn.ComponentText)
                                    end
                                end)
                                pcall(function() sel = tostring(btn:IsChoiceSelected()) end)
                                log("    LanguageButtons[%d] (0-based=%d): text='%s' selected=%s",
                                    bidx, bidx - 1, txt, sel)
                            end
                        end)
                    end
                end)
            end
        end
    else
        log("  (当前无活跃 WB_Setting 实例)")
    end

    -- 同时检查当前活体对话文本控件
    local dw_list = FindAllOf("BCS_DialogueTextWidget")
    if dw_list and #dw_list > 0 then
        for i, dw in ipairs(dw_list) do
            if is_valid_uobj(dw) then
                local t1 = ""
                local t20 = ""
                local t21 = ""
                pcall(function() if is_valid_uobj(dw.TextBlock_1Line) then t1 = format_safe_value(dw.TextBlock_1Line:GetText()) end end)
                pcall(function() if is_valid_uobj(dw.TextBlock_2Line_0) then t20 = format_safe_value(dw.TextBlock_2Line_0:GetText()) end end)
                pcall(function() if is_valid_uobj(dw.TextBlock_2Line_1) then t21 = format_safe_value(dw.TextBlock_2Line_1:GetText()) end end)
                log("  [BCS_DialogueTextWidget %d] %s | 1Line='%s' | 2Line0='%s' | 2Line1='%s'",
                    i, safe_full_name(dw), t1, t20, t21)
            end
        end
    end
end

local function run_calibration_dump(reason)
    log(">>>>> START CALIBRATION INSPECTION (reason=%s) <<<<<", tostring(reason))
    safe_call(dump_supported_languages)
    safe_call(dump_localize_system_and_target_functions)
    safe_call(dump_live_dialogue_and_setting_details)
    log(">>>>> END CALIBRATION INSPECTION <<<<<")
end

-- 可选手动探针（仅当按 F11 时触发）：测试 SetLanguageByIndex 与 FText 实时变化
local probe_original_index = nil
local function run_language_switch_probe()
    log(">>>>> START F11 LANGUAGE SWITCH PROBE <<<<<")
    local sub = FindFirstOf("BCS_UserSettingsSubsystem")
    local cdo = StaticFindObject("/Script/Bacchus.Default__BCS_DeveloperSettings_UserSettings")
    local intl = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
    local dsub = FindFirstOf("BCS_DialogueSubsystem")

    if not is_valid_uobj(sub) or not is_valid_uobj(cdo) then
        log("  [ABORT] BCS_UserSettingsSubsystem or DeveloperSettings CDO not ready")
        return
    end

    local count = 0
    local cultures = {}
    pcall(function()
        cdo.SupportedLanguages:ForEach(function(i, elem)
            count = count + 1
            cultures[i - 1] = format_safe_value(elem:get().CultureName)
        end)
    end)

    local cur = sub:GetCurrentLanguageIndex()
    if probe_original_index == nil then
        probe_original_index = cur
    end

    local target_idx
    if cur == probe_original_index then
        -- 优先挑一个不同语言（若原语言非 0 则 0，否则 1）
        target_idx = (cur == 0) and 1 or 0
        if target_idx >= count then target_idx = cur end
    else
        target_idx = probe_original_index
    end

    local before_culture = is_valid_uobj(intl) and format_safe_value(intl:GetCurrentCulture()) or "?"
    local before_dlg = is_valid_uobj(dsub) and format_safe_value(dsub.CurrentDialogueText) or "?"
    log("  BEFORE: idx=%d (%s), Culture='%s', CurrentDialogueText='%s'",
        cur, tostring(cultures[cur]), before_culture, before_dlg)

    local ok, err = pcall(function()
        sub:SetLanguageByIndex(target_idx)
    end)
    log("  SetLanguageByIndex(%d -> %s): ok=%s err=%s",
        target_idx, tostring(cultures[target_idx]), tostring(ok), tostring(err))

    local after_idx = sub:GetCurrentLanguageIndex()
    local after_culture = is_valid_uobj(intl) and format_safe_value(intl:GetCurrentCulture()) or "?"
    local after_dlg = is_valid_uobj(dsub) and format_safe_value(dsub.CurrentDialogueText) or "?"
    local after_req_txt = "?"
    if is_valid_uobj(dsub) then
        pcall(function()
            after_req_txt = format_safe_value(dsub:GetCurrentDialogueRequest().Text)
        end)
    end
    log("  AFTER:  idx=%d (%s), Culture='%s', CurrentDialogueText='%s', CurrentDialogueRequest.Text='%s'",
        after_idx, tostring(cultures[after_idx]), after_culture, after_dlg, after_req_txt)
    log("  提示：再次按 F11 可切回初始索引 %d (%s)", probe_original_index, tostring(cultures[probe_original_index]))
    log(">>>>> END F11 LANGUAGE SWITCH PROBE <<<<<")
end

local seen_setting_widgets = {}

if type(_G.ExecuteInGameThread) == "function" then
    log("校准探查脚本已加载：3 秒后自动只读采集；按 F10 再次采集；按 F11 测试 SetLanguageByIndex 实时刷新与持久化行为。")

    if type(_G.ExecuteWithDelay) == "function" then
        ExecuteWithDelay(3000, function()
            ExecuteInGameThread(function()
                run_calibration_dump("startup_delay_3s")
            end)
        end)
    end

    if type(_G.NotifyOnNewObject) == "function" then
        pcall(function()
            NotifyOnNewObject("/Script/UMG.UserWidget", function(widget)
                local cn = safe_class_name(widget)
                if cn:find("WB_Setting.WB_Setting_C", 1, true) then
                    local fn = safe_full_name(widget)
                    if not seen_setting_widgets[fn] then
                        seen_setting_widgets[fn] = true
                        log("检测到新建 WB_Setting_C 实例: %s，500ms 后自动抓取详情...", fn)
                        if type(_G.ExecuteWithDelay) == "function" then
                            ExecuteWithDelay(500, function()
                                ExecuteInGameThread(function()
                                    safe_call(dump_live_dialogue_and_setting_details)
                                end)
                            end)
                        end
                    end
                end
            end)
        end)
    end

    if type(_G.RegisterKeyBind) == "function" and type(_G.Key) == "table" then
        if Key.F10 then
            RegisterKeyBind(Key.F10, function()
                ExecuteInGameThread(function()
                    run_calibration_dump("hotkey_F10")
                end)
            end)
        end
        if Key.F11 then
            RegisterKeyBind(Key.F11, function()
                ExecuteInGameThread(function()
                    safe_call(run_language_switch_probe)
                end)
            end)
        end
    end
end

return {
    run_calibration_dump = run_calibration_dump,
    run_language_switch_probe = run_language_switch_probe,
}
