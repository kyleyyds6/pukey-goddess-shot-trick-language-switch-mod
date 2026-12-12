-- 语言桥接模块（动态枚举 SupportedLanguages、双向映射、会话临时切换与启动恢复原语言）
-- 支持通过 set_backend() 注入模拟后端进行离线单元测试

local logger = require("logger")
local constants = require("constants")

local language_bridge = {}

local backend = nil
local state = {
    initialized = false,
    languages = {},        -- 1-based array of { index = 0..N-1, code = "en", display_name = "English", steam_language = "english" }
    supported_codes = {},  -- 1-based array of CultureName strings
    code_to_index = {},    -- exact & lowercased code -> 0-based index
    index_to_entry = {},   -- 0-based index -> entry
    is_using_target = false,
    is_internal_switch = false,
    user_interacted = false,
    listeners = {},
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

-- 默认 UE4SS 实时后端
local ue4ss_backend = {}

function ue4ss_backend.get_user_settings_subsystem()
    if type(_G.FindFirstOf) ~= "function" then
        return nil
    end
    local ok, sub = pcall(_G.FindFirstOf, constants.CLASSES.USER_SETTINGS_SUBSYSTEM)
    if ok and is_valid_uobj(sub) then
        return sub
    end
    return nil
end

function ue4ss_backend.read_supported_languages()
    if type(_G.StaticFindObject) ~= "function" then
        return nil
    end

    local ok_cdo, cdo = pcall(_G.StaticFindObject, constants.CLASSES.DEV_USER_SETTINGS_CDO)
    if not ok_cdo or not is_valid_uobj(cdo) then
        if type(_G.FindFirstOf) == "function" then
            local ok_f, found = pcall(_G.FindFirstOf, constants.CLASSES.DEV_USER_SETTINGS_CLASS)
            if ok_f and is_valid_uobj(found) then
                cdo = found
            end
        end
    end

    if not is_valid_uobj(cdo) then
        return nil
    end

    local entries = {}
    local ok_iter, err = pcall(function()
        local arr = cdo[constants.PROPS.SUPPORTED_LANGUAGES]
        if not arr then
            return
        end
        arr:ForEach(function(arr_idx, elem)
            local item = elem:get()
            local code = safe_to_string(item[constants.PROPS.CULTURE_NAME])
            local display = safe_to_string(item[constants.PROPS.DISPLAY_NAME])
            local steam = safe_to_string(item[constants.PROPS.STEAM_LANGUAGE])
            if code ~= "" then
                entries[#entries + 1] = {
                    index = arr_idx - 1, -- UE TArray 在 Lua 中 1-based，C++ SetLanguageByIndex 为 0-based
                    code = code,
                    display_name = display ~= "" and display or code,
                    steam_language = steam,
                }
            end
        end)
    end)

    if not ok_iter then
        logger.warn("读取 SupportedLanguages 失败: %s", tostring(err))
        return nil
    end

    if #entries == 0 then
        return nil
    end
    return entries
end

function ue4ss_backend.get_current_language_index()
    local sub = ue4ss_backend.get_user_settings_subsystem()
    if not sub then
        return nil
    end
    local ok, idx = pcall(function()
        return sub:GetCurrentLanguageIndex()
    end)
    if ok and type(idx) == "number" then
        return idx
    end
    return nil
end

function ue4ss_backend.get_current_culture()
    if type(_G.StaticFindObject) ~= "function" then
        return nil
    end
    local ok, intl = pcall(_G.StaticFindObject, constants.CLASSES.KISMET_INTL_CDO)
    if not ok or not is_valid_uobj(intl) then
        return nil
    end
    local ok_c, culture = pcall(function()
        return intl:GetCurrentCulture()
    end)
    if ok_c then
        local s = safe_to_string(culture)
        if s ~= "" then
            return s
        end
    end
    return nil
end

function ue4ss_backend.set_language_by_index(index)
    local sub = ue4ss_backend.get_user_settings_subsystem()
    if not sub then
        return false, "BCS_UserSettingsSubsystem 不可用"
    end

    -- 若未来游戏版本将 PreviewLanguage 暴露为反射函数，可优先按配置探测；
    -- 当前实机校准已确认仅 SetLanguageByIndex 存在。
    if constants.LANGUAGE_SWITCH.HAS_REFLECTED_PREVIEW_LANGUAGE and sub.PreviewLanguage then
        local ok_p, err_p = pcall(function()
            sub:PreviewLanguage(index)
        end)
        if ok_p then
            return true, nil
        end
        logger.warn("PreviewLanguage(%d) 调用失败，回退至 SetLanguageByIndex: %s", index, tostring(err_p))
    end

    local ok, err = pcall(function()
        sub:SetLanguageByIndex(index)
    end)
    if not ok then
        return false, tostring(err)
    end
    return true, nil
end

function ue4ss_backend.is_setting_menu_open()
    local sub = ue4ss_backend.get_user_settings_subsystem()
    if not sub then
        return false
    end
    local ok, open = pcall(function()
        return sub:IsSettingMenuOpen()
    end)
    return ok and open == true
end

local function active_backend()
    return backend or ue4ss_backend
end

function language_bridge.set_backend(custom_backend)
    backend = custom_backend
end

function language_bridge.reset_state()
    state.initialized = false
    state.languages = {}
    state.supported_codes = {}
    state.code_to_index = {}
    state.index_to_entry = {}
    state.is_using_target = false
    state.is_internal_switch = false
    state.user_interacted = false
    state.listeners = {}
end

function language_bridge.is_internal_switch()
    return state.is_internal_switch
end

function language_bridge.mark_user_interacted()
    state.user_interacted = true
end

function language_bridge.has_user_interacted()
    return state.user_interacted
end

function language_bridge.on_language_switched(fn)
    if type(fn) ~= "function" then
        return
    end
    state.listeners[#state.listeners + 1] = fn
end

local function notify_listeners(info)
    for _, fn in ipairs(state.listeners) do
        local ok, err = pcall(fn, info)
        if not ok then
            logger.warn("语言切换后回调执行失败: %s", tostring(err))
        end
    end
end

--- 动态从游戏读取 SupportedLanguages 并构建双向映射表
function language_bridge.refresh_supported_languages()
    local entries = active_backend().read_supported_languages()
    if type(entries) ~= "table" or #entries == 0 then
        return false
    end

    local languages = {}
    local supported_codes = {}
    local code_to_index = {}
    local index_to_entry = {}

    for _, raw in ipairs(entries) do
        local idx = raw.index
        local code = raw.code
        if type(idx) == "number" and type(code) == "string" and code ~= "" then
            local entry = {
                index = idx,
                code = code,
                display_name = raw.display_name or code,
                steam_language = raw.steam_language or "",
            }
            languages[#languages + 1] = entry
            supported_codes[#supported_codes + 1] = code
            code_to_index[code] = idx
            code_to_index[code:lower()] = idx
            index_to_entry[idx] = entry
        end
    end

    if #languages == 0 then
        return false
    end

    state.languages = languages
    state.supported_codes = supported_codes
    state.code_to_index = code_to_index
    state.index_to_entry = index_to_entry
    state.initialized = true

    logger.info("动态枚举游戏支持语言完成，共 %d 种: %s", #supported_codes, table.concat(supported_codes, ", "))
    return true
end

function language_bridge.is_ready()
    return state.initialized and #state.languages > 0 and active_backend().get_current_language_index() ~= nil
end

function language_bridge.get_supported_languages()
    return state.languages
end

function language_bridge.get_supported_codes()
    return state.supported_codes
end

function language_bridge.get_index_by_code(code)
    if type(code) ~= "string" or code == "" then
        return nil
    end
    return state.code_to_index[code] or state.code_to_index[code:lower()]
end

function language_bridge.get_entry_by_index(index)
    if type(index) ~= "number" then
        return nil
    end
    return state.index_to_entry[index]
end

function language_bridge.get_entry_by_code(code)
    local idx = language_bridge.get_index_by_code(code)
    if idx == nil then
        return nil
    end
    return state.index_to_entry[idx]
end

function language_bridge.get_code_by_index(index)
    local entry = language_bridge.get_entry_by_index(index)
    return entry and entry.code or nil
end

function language_bridge.get_current_language_index()
    return active_backend().get_current_language_index()
end

function language_bridge.get_current_language_code()
    if not state.initialized then
        language_bridge.refresh_supported_languages()
    end
    local idx = language_bridge.get_current_language_index()
    if idx ~= nil then
        local code = language_bridge.get_code_by_index(idx)
        if code then
            return code
        end
    end
    return active_backend().get_current_culture()
end

function language_bridge.is_using_target()
    return state.is_using_target
end

function language_bridge.set_session_on_source()
    state.is_using_target = false
end

function language_bridge.is_setting_menu_open()
    return active_backend().is_setting_menu_open()
end

--- 应用指定索引对应的语言（内部统一入口）
function language_bridge.apply_language_by_index(target_idx, opts)
    opts = opts or {}
    if not state.initialized then
        language_bridge.refresh_supported_languages()
    end

    local target_entry = language_bridge.get_entry_by_index(target_idx)
    if not target_entry then
        logger.warn("无法切换语言：索引 %s 不在支持语言列表中", tostring(target_idx))
        return false, "invalid_index"
    end

    local from_idx = language_bridge.get_current_language_index()
    local from_code = from_idx ~= nil and language_bridge.get_code_by_index(from_idx) or nil

    state.is_internal_switch = true
    local ok, err = active_backend().set_language_by_index(target_idx)
    state.is_internal_switch = false

    if not ok then
        logger.error("切换语言到 '%s' (index=%d) 失败: %s", target_entry.code, target_idx, tostring(err))
        return false, err
    end

    if opts.is_using_target ~= nil then
        state.is_using_target = opts.is_using_target == true
    end

    local info = {
        from_index = from_idx,
        from_code = from_code,
        to_index = target_idx,
        to_code = target_entry.code,
        to_display_name = target_entry.display_name,
        is_using_target = state.is_using_target,
        is_temporary = opts.is_temporary == true,
        reason = opts.reason or "manual",
    }

    logger.info(
        "语言已切换 (%s): %s -> %s (index=%d)",
        info.reason,
        tostring(from_code or from_idx or "?"),
        target_entry.code,
        target_idx
    )

    notify_listeners(info)
    return true, info
end

function language_bridge.apply_language_by_code(code, opts)
    if not state.initialized then
        language_bridge.refresh_supported_languages()
    end
    local idx = language_bridge.get_index_by_code(code)
    if idx == nil then
        logger.warn("无法切换语言：未在游戏支持列表中找到语言 '%s'", tostring(code))
        return false, "unsupported_language"
    end
    return language_bridge.apply_language_by_index(idx, opts)
end

--- 在原语言与目标语言间执行会话内单键往返切换
function language_bridge.toggle_language(cfg)
    if type(cfg) ~= "table" then
        logger.warn("toggle_language 跳过：配置尚未加载")
        return false, "no_config"
    end

    if not state.initialized then
        if not language_bridge.refresh_supported_languages() then
            logger.warn("toggle_language 跳过：游戏支持语言列表尚未就绪")
            return false, "not_ready"
        end
    end

    local source_code = cfg.source_language
    local target_code = cfg.target_language

    if source_code == target_code then
        logger.info("原语言与目标语言均为 '%s'，跳过本次切换", tostring(source_code))
        return false, "same_language"
    end

    local source_idx = language_bridge.get_index_by_code(source_code)
    local target_idx = language_bridge.get_index_by_code(target_code)
    if source_idx == nil or target_idx == nil then
        logger.warn(
            "toggle_language 跳过：语言对无效 (source='%s' idx=%s, target='%s' idx=%s)",
            tostring(source_code), tostring(source_idx),
            tostring(target_code), tostring(target_idx)
        )
        return false, "unsupported_language"
    end

    state.user_interacted = true

    local cur_idx = language_bridge.get_current_language_index()
    local next_idx
    local next_using_target

    if cur_idx == target_idx then
        next_idx = source_idx
        next_using_target = false
    elseif cur_idx == source_idx then
        next_idx = target_idx
        next_using_target = true
    elseif state.is_using_target then
        next_idx = source_idx
        next_using_target = false
    else
        next_idx = target_idx
        next_using_target = true
    end

    return language_bridge.apply_language_by_index(next_idx, {
        reason = "hotkey_toggle",
        is_temporary = true,
        is_using_target = next_using_target,
    })
end

--- 启动初始化阶段恢复 config.ini 中的原语言（若上次会话停留在目标语言）
function language_bridge.restore_source_language_if_needed(cfg, reason)
    if type(cfg) ~= "table" or not cfg.source_language then
        return false, "no_config"
    end
    if state.user_interacted then
        logger.debug("玩家已进行语言交互，跳过延迟原语言恢复检查")
        return false, "user_interacted"
    end
    if not state.initialized then
        if not language_bridge.refresh_supported_languages() then
            return false, "not_ready"
        end
    end

    local source_idx = language_bridge.get_index_by_code(cfg.source_language)
    if source_idx == nil then
        logger.warn("启动恢复跳过：配置的原语言 '%s' 不受游戏支持", tostring(cfg.source_language))
        return false, "unsupported_language"
    end

    local cur_idx = language_bridge.get_current_language_index()
    if cur_idx == nil then
        return false, "subsystem_not_ready"
    end

    state.is_using_target = false
    if cur_idx == source_idx then
        logger.debug("启动检查：当前语言已与原语言 '%s' 一致，无需恢复", cfg.source_language)
        return false, "already_source"
    end

    logger.info(
        "启动自动恢复原语言：当前 '%s' (idx=%d) -> 原语言 '%s' (idx=%d)",
        tostring(language_bridge.get_code_by_index(cur_idx) or cur_idx),
        cur_idx,
        cfg.source_language,
        source_idx
    )
    return language_bridge.apply_language_by_index(source_idx, {
        reason = reason or "startup_restore",
        is_temporary = false,
        is_using_target = false,
    })
end

return language_bridge
