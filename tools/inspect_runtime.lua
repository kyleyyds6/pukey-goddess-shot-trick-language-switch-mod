-- 运行时反射探查与过场聊天现场诊断脚本（Phase 2 & Phase 8 / Task 8.1）
-- 操作方式：
--   - 游戏启动 3 秒后自动采集一次基线状态
--   - 进入正式游戏或过场聊天演出时按 F10 采集完整现场快照（不与 UE 全屏键 F11 冲突）：
--       1. 全部 PlayerController（含 IsLocalPlayerController、PlayerInput、IsInputKeyDown(Q/L3)）
--       2. BCS_InputLockSubsystem 反射结构与运行期锁定状态
--       3. BCS_UserSettingsSubsystem.IsSettingMenuOpen() 与全部 WB_Setting 实例的 IsInViewport/IsVisible/Visibility
--       4. 全部世界中的 BCS_DialogueSubsystem 实例状态（排查跨图多 WorldSubsystem）
--       5. 所有当前位于视口中的运行期 UserWidget 清单，以及过场/对话/漫画控件类 Schema 与可见 TextBlock 内容
--   - 按 F9 采集轻量现场快照（仅输入、设置页可见性、所有对话子系统与视口内对话/过场控件）

local TAG = "[PukeyInspect]"
local MAX_WIDGET_DEPTH = 12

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

local function safe_is_a(obj, target_class)
    if not is_valid_uobj(obj) or not is_valid_uobj(target_class) then
        return false
    end
    local ok, res = pcall(function()
        return obj:IsA(target_class)
    end)
    return ok and res == true
end

local CachedClasses = {}
local function get_cached_class(path)
    local c = CachedClasses[path]
    if c == nil then
        c = StaticFindObject(path)
        CachedClasses[path] = c or false
    end
    return c or nil
end

local function make_fname(name)
    if _G.FName == nil then
        return nil
    end
    if _G.EFindName ~= nil and _G.EFindName.FNAME_Add ~= nil then
        local ok_a, fn_a = pcall(_G.FName, name, _G.EFindName.FNAME_Add)
        if ok_a and fn_a ~= nil then return fn_a end
    end
    local ok, fn = pcall(_G.FName, name)
    return ok and fn or nil
end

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
                    if is_valid_uobj(inner_cls) then extra = " -> " .. safe_fname(inner_cls) end
                end
            end)
        elseif pclass == "StructProperty" then
            pcall(function()
                if prop.GetStruct then
                    local st = prop:GetStruct()
                    if is_valid_uobj(st) then extra = " -> Struct:" .. safe_fname(st) end
                end
            end)
        elseif pclass == "ArrayProperty" then
            pcall(function()
                if prop.GetInner then
                    local inner = prop:GetInner()
                    if inner then extra = " -> Inner:" .. describe_property(inner, depth + 1) end
                end
            end)
        elseif pclass == "EnumProperty" then
            pcall(function()
                if prop.GetEnum then
                    local en = prop:GetEnum()
                    if is_valid_uobj(en) then extra = " -> Enum:" .. safe_fname(en) end
                end
            end)
        end
    end

    return string.format("%s (%s @ %s%s)", pname, pclass, offset, extra)
end

local function describe_function(func)
    local fname = safe_full_name(func)
    local params = {}
    pcall(function()
        func:ForEachProperty(function(prop)
            params[#params + 1] = describe_property(prop, 0)
        end)
    end)
    return string.format("%s ( %s )", fname, table.concat(params, "; "))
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

local function utf8_truncate(str, max_chars)
    if type(str) ~= "string" or str == "" then
        return ""
    end
    local limit = tonumber(max_chars) or 60
    if type(utf8) == "table" and type(utf8.offset) == "function" then
        local ok, byte_pos = pcall(utf8.offset, str, limit + 1)
        if ok and byte_pos then
            return str:sub(1, byte_pos - 1)
        elseif ok then
            return str
        end
    end
    local out = {}
    for ch in str:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        if #out >= limit then break end
        out[#out + 1] = ch
    end
    return table.concat(out)
end

local function dump_widget_texts(widget, depth, visited, out_lines)
    if not is_valid_uobj(widget) or depth > MAX_WIDGET_DEPTH then
        return
    end
    local full = safe_full_name(widget)
    if visited[full] then
        return
    end
    visited[full] = true

    local PanelClass = get_cached_class("/Script/UMG.PanelWidget")
    local ContentClass = get_cached_class("/Script/UMG.ContentWidget")
    local TextBlockClass = get_cached_class("/Script/UMG.TextBlock")
    local RichTextClass = get_cached_class("/Script/UMG.RichTextBlock")
    local UserWidgetClass = get_cached_class("/Script/UMG.UserWidget")

    local vis = "?"
    pcall(function()
        if widget.GetVisibility then vis = tostring(widget:GetVisibility()) end
    end)

    if safe_is_a(widget, TextBlockClass) or safe_is_a(widget, RichTextClass) then
        pcall(function()
            local t = widget:GetText()
            local s = format_safe_value(t)
            if s ~= "" then
                out_lines[#out_lines + 1] = string.format(
                    "%s- %s [%s] vis=%s text='%s'",
                    string.rep("  ", depth),
                    safe_fname(widget),
                    safe_class_name(widget),
                    vis,
                    utf8_truncate(s:gsub("\n", "\\n"), 50)
                )
            end
        end)
    end

    if safe_is_a(widget, PanelClass) then
        pcall(function()
            local count = widget:GetChildrenCount()
            if type(count) == "number" and count > 0 then
                for i = 0, math.min(count - 1, 64) do
                    local child = widget:GetChildAt(i)
                    if is_valid_uobj(child) then
                        dump_widget_texts(child, depth + 1, visited, out_lines)
                    end
                end
            end
        end)
    elseif safe_is_a(widget, ContentClass) then
        pcall(function()
            local content = widget:GetContent()
            if is_valid_uobj(content) then
                dump_widget_texts(content, depth + 1, visited, out_lines)
            end
        end)
    end

    if safe_is_a(widget, UserWidgetClass) then
        pcall(function()
            local wt = widget.WidgetTree
            if is_valid_uobj(wt) and is_valid_uobj(wt.RootWidget) then
                dump_widget_texts(wt.RootWidget, depth + 1, visited, out_lines)
            end
        end)
    end
end

local function dump_section_input_and_locks()
    log("============================================================")
    log("CUTSCENE SNAPSHOT 1: PlayerControllers, InputLocks & Settings Menu")
    log("============================================================")

    -- 1. BCS_UserSettingsSubsystem & WB_Setting 可见性
    local sub = FindFirstOf("BCS_UserSettingsSubsystem")
    if is_valid_uobj(sub) then
        log("  BCS_UserSettingsSubsystem: %s", safe_full_name(sub))
        pcall(function() log("    GetCurrentLanguageIndex() = %s", tostring(sub:GetCurrentLanguageIndex())) end)
        pcall(function() log("    IsSettingMenuOpen()       = %s", tostring(sub:IsSettingMenuOpen())) end)
        pcall(function() log("    IsGameMenuOpen()          = %s", tostring(sub:IsGameMenuOpen())) end)
    end

    local setting_widgets = FindAllOf("BCS_SettingMenuWidget")
    log("  BCS_SettingMenuWidget instances: %d", setting_widgets and #setting_widgets or 0)
    if setting_widgets then
        for i, w in ipairs(setting_widgets) do
            if is_valid_uobj(w) then
                local in_vp, is_vis, vis = "?", "?", "?"
                pcall(function() in_vp = tostring(w:IsInViewport()) end)
                pcall(function() is_vis = tostring(w:IsVisible()) end)
                pcall(function() vis = tostring(w:GetVisibility()) end)
                log("    [%d] %s | IsInViewport=%s | IsVisible=%s | Visibility=%s",
                    i, safe_full_name(w), in_vp, is_vis, vis)
            end
        end
    end

    -- 2. BCS_InputLockSubsystem Schema & Live Instances
    local lock_cls = StaticFindObject("/Script/Bacchus.BCS_InputLockSubsystem")
    if is_valid_uobj(lock_cls) then
        dump_struct_schema(lock_cls, "/Script/Bacchus.BCS_InputLockSubsystem")
    end
    local lock_subs = FindAllOf("BCS_InputLockSubsystem")
    log("  BCS_InputLockSubsystem instances: %d", lock_subs and #lock_subs or 0)
    if lock_subs then
        for i, ls in ipairs(lock_subs) do
            if is_valid_uobj(ls) then
                log("    [%d] %s", i, safe_full_name(ls))
                pcall(function()
                    if ls.IsInputLocked then log("      IsInputLocked() = %s", tostring(ls:IsInputLocked())) end
                end)
            end
        end
    end

    -- 3. 全部 PlayerController 状态与 Q / L3 键位读取
    local fkey_q = make_fname("Q") and { KeyName = make_fname("Q") } or nil
    local fkey_l3 = make_fname("Gamepad_LeftThumbstick") and { KeyName = make_fname("Gamepad_LeftThumbstick") } or nil

    local pcs = FindAllOf("PlayerController")
    log("  PlayerController instances: %d", pcs and #pcs or 0)
    if pcs then
        for i, pc in ipairs(pcs) do
            if is_valid_uobj(pc) then
                local is_local, has_pi, world_name = "?", "?", "?"
                local q_down, l3_down, l3_time = "?", "?", "?"
                pcall(function() is_local = tostring(pc:IsLocalPlayerController()) end)
                pcall(function() has_pi = tostring(is_valid_uobj(pc.PlayerInput)) end)
                pcall(function()
                    local w = pc:GetWorld()
                    world_name = is_valid_uobj(w) and safe_full_name(w) or "<nil>"
                end)
                if fkey_q then
                    pcall(function() q_down = tostring(pc:IsInputKeyDown(fkey_q)) end)
                end
                if fkey_l3 then
                    pcall(function() l3_down = tostring(pc:IsInputKeyDown(fkey_l3)) end)
                    pcall(function() l3_time = tostring(pc:GetInputKeyTimeDown(fkey_l3)) end)
                end
                log("    [%d] %s | local=%s | hasPlayerInput=%s | world=%s | Q=%s | L3=%s (time=%s)",
                    i, safe_full_name(pc), is_local, has_pi, world_name, q_down, l3_down, l3_time)
            end
        end
    end
end

local function dump_section_all_dialogue_subsystems()
    log("============================================================")
    log("CUTSCENE SNAPSHOT 2: All BCS_DialogueSubsystem Instances")
    log("============================================================")

    local subs = FindAllOf("BCS_DialogueSubsystem")
    log("  Total BCS_DialogueSubsystem instances: %d", subs and #subs or 0)
    if subs then
        for i, dsub in ipairs(subs) do
            if is_valid_uobj(dsub) then
                local vis, wait_next, req_id, cur_txt, req_txt = "?", "?", "?", "", ""
                pcall(function() vis = tostring(dsub:IsDialogueVisible()) end)
                pcall(function() wait_next = tostring(dsub:IsWaitingForNext()) end)
                pcall(function() req_id = tostring(dsub:GetDialogueRequestId()) end)
                pcall(function() cur_txt = format_safe_value(dsub.CurrentDialogueText) end)
                pcall(function()
                    local req = dsub:GetCurrentDialogueRequest()
                    if req then req_txt = format_safe_value(req.Text) end
                end)
                log("  [%d] %s", i, safe_full_name(dsub))
                log("      IsDialogueVisible=%s | IsWaitingForNext=%s | RequestId=%s", vis, wait_next, req_id)
                log("      CurrentDialogueText='%s' | Request.Text='%s'",
                    cur_txt:gsub("\n", "\\n"), req_txt:gsub("\n", "\\n"))
            end
        end
    end
end

local function dump_section_viewport_and_cutscene_widgets(include_schemas)
    log("============================================================")
    log("CUTSCENE SNAPSHOT 3: Active Viewport & Cutscene/Dialogue Widgets")
    log("============================================================")

    local dumped_classes = {}
    local widgets = FindAllOf("UserWidget")
    local runtime_in_vp = 0
    local dialogue_related = 0

    if widgets then
        for _, w in ipairs(widgets) do
            if is_valid_uobj(w) then
                local fn = safe_full_name(w)
                if not fn:match("^[^ ]+ /Game/") and not fn:match("Default__") then
                    local cn = safe_class_name(w)
                    local in_vp, is_vis, vis = false, false, "?"
                    pcall(function() in_vp = w:IsInViewport() == true end)
                    pcall(function() is_vis = w:IsVisible() == true end)
                    pcall(function() vis = tostring(w:GetVisibility()) end)

                    local lower_cn = cn:lower()
                    local is_interesting = lower_cn:find("dialogue", 1, true)
                        or lower_cn:find("comic", 1, true)
                        or lower_cn:find("chobi", 1, true)
                        or lower_cn:find("talk", 1, true)
                        or lower_cn:find("choice", 1, true)
                        or lower_cn:find("choise", 1, true)
                        or lower_cn:find("story", 1, true)
                        or lower_cn:find("event", 1, true)
                        or lower_cn:find("ending", 1, true)
                        or lower_cn:find("tutorial", 1, true)

                    if in_vp then
                        runtime_in_vp = runtime_in_vp + 1
                        log("  [IN_VIEWPORT %d] %s | class=%s | IsVisible=%s | vis=%s",
                            runtime_in_vp, fn, cn, tostring(is_vis), vis)
                    end

                    if is_interesting and (in_vp or is_vis) then
                        dialogue_related = dialogue_related + 1
                        if include_schemas and not dumped_classes[cn] then
                            dumped_classes[cn] = true
                            dump_struct_schema(w, cn)
                        end
                        local texts = {}
                        dump_widget_texts(w, 2, {}, texts)
                        if #texts > 0 then
                            log("    [VISIBLE TEXTS in %s] (%d items):", safe_fname(w), #texts)
                            for _, line in ipairs(texts) do
                                log("    %s", line)
                            end
                        end
                    end
                end
            end
        end
    end

    log("  Summary: runtime_in_viewport=%d, dialogue_or_cutscene_widgets=%d", runtime_in_vp, dialogue_related)

    -- 专门补充输出所有运行期 BCS_DialogueTextWidget 的 Goal Text / Goal String / IsShow
    local dws = FindAllOf("BCS_DialogueTextWidget")
    if dws then
        log("  --- Runtime BCS_DialogueTextWidget details ---")
        for i, dw in ipairs(dws) do
            if is_valid_uobj(dw) then
                local fn = safe_full_name(dw)
                if not fn:match("^[^ ]+ /Game/") then
                    local is_show, gstr, gtxt, cnt, use2, t1 = "?", "", "", "?", "?", ""
                    pcall(function() is_show = tostring(dw.IsShow) end)
                    pcall(function() gstr = format_safe_value(dw["Goal String"]) end)
                    pcall(function() gtxt = format_safe_value(dw["Goal Text"]) end)
                    pcall(function() cnt = tostring(dw["Current String Count"]) end)
                    pcall(function() use2 = tostring(dw.Use2Line) end)
                    pcall(function() if is_valid_uobj(dw.TextBlock_1Line) then t1 = format_safe_value(dw.TextBlock_1Line:GetText()) end end)
                    log("    [%d] %s | IsShow=%s | count=%s | use2=%s | 1Line='%s' | GoalStr='%s' | GoalText='%s'",
                        i, fn, is_show, cnt, use2,
                        t1:gsub("\n", "\\n"), gstr:gsub("\n", "\\n"), gtxt:gsub("\n", "\\n"))
                end
            end
        end
    end
end

local function run_cutscene_snapshot(reason, include_schemas)
    log(">>>>> START CUTSCENE & IN-GAME SNAPSHOT (reason=%s) <<<<<", tostring(reason))
    safe_call(dump_section_input_and_locks)
    safe_call(dump_section_all_dialogue_subsystems)
    safe_call(dump_section_viewport_and_cutscene_widgets, include_schemas == true)
    log(">>>>> END CUTSCENE & IN-GAME SNAPSHOT <<<<<")
end

if type(_G.ExecuteInGameThread) == "function" then
    log("过场/进游诊断探查脚本已加载：进入游戏与过场聊天后按 F10 采集完整现场（含控件 Schema），按 F9 采集轻量快照。")

    if type(_G.ExecuteInGameThreadWithDelay) == "function" then
        ExecuteInGameThreadWithDelay(3000, function()
            run_cutscene_snapshot("startup_delay_3s", false)
        end)
    elseif type(_G.ExecuteWithDelay) == "function" then
        ExecuteWithDelay(3000, function()
            ExecuteInGameThread(function()
                run_cutscene_snapshot("startup_delay_3s", false)
            end)
        end)
    end

    if type(_G.RegisterKeyBind) == "function" and type(_G.Key) == "table" then
        if Key.F10 then
            RegisterKeyBind(Key.F10, function()
                ExecuteInGameThread(function()
                    run_cutscene_snapshot("hotkey_F10", true)
                end)
            end)
        end
        if Key.F9 then
            RegisterKeyBind(Key.F9, function()
                ExecuteInGameThread(function()
                    run_cutscene_snapshot("hotkey_F9", false)
                end)
            end)
        end
    end
end

return {
    run_cutscene_snapshot = run_cutscene_snapshot,
}
