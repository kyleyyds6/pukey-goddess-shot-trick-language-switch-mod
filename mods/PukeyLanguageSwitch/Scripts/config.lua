-- 配置文件管理模块（config.ini 读取、首次生成、合法性校验与幂等写回）
-- 纯 Lua 5.4 实现，无第三方依赖，可在 UE4SS 与离线单元测试环境直接运行

local logger = require("logger")

local config = {}

config.DEFAULTS = {
    source_language = "zh-Hans",
    target_language = "ja",
    keyboard_key = "Q",
    gamepad_key = "Gamepad_LeftThumbstick",
    debounce_ms = 200,
    ignore_keyboard_in_setting_menu = true,
    enable_settings_ui_integration = true,
    debug_log = false,
}

config.MIN_DEBOUNCE_MS = 0
config.MAX_DEBOUNCE_MS = 5000

-- 标准 UE4SS Key 枚举白名单（离线校验兜底；UE4SS 运行时同时兼容 _G.Key）
local VALID_KEYBOARD_KEYS = {}
do
    local key_list = {
        -- 字母键
        "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M",
        "N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z",
        -- 主键盘数字键
        "ZERO", "ONE", "TWO", "THREE", "FOUR", "FIVE", "SIX", "SEVEN", "EIGHT", "NINE",
        -- 小键盘
        "NUM_ZERO", "NUM_ONE", "NUM_TWO", "NUM_THREE", "NUM_FOUR",
        "NUM_FIVE", "NUM_SIX", "NUM_SEVEN", "NUM_EIGHT", "NUM_NINE",
        "MULTIPLY", "ADD", "SEPARATOR", "SUBTRACT", "DECIMAL", "DIVIDE",
        -- 功能键
        "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12",
        "F13", "F14", "F15", "F16", "F17", "F18", "F19", "F20", "F21", "F22", "F23", "F24",
        -- 控制与导航键
        "BACKSPACE", "TAB", "CLEAR", "RETURN", "PAUSE", "CAPS_LOCK", "ESCAPE", "SPACE",
        "PAGE_UP", "PAGE_DOWN", "END", "HOME",
        "LEFT_ARROW", "UP_ARROW", "RIGHT_ARROW", "DOWN_ARROW",
        "SELECT", "PRINT", "EXECUTE", "PRINT_SCREEN", "INS", "DEL", "HELP",
        "NUM_LOCK", "SCROLL_LOCK",
        -- OEM 符号键
        "OEM_PLUS", "OEM_COMMA", "OEM_MINUS", "OEM_PERIOD",
        "OEM_ONE", "OEM_TWO", "OEM_THREE", "OEM_FOUR", "OEM_FIVE",
        "OEM_SIX", "OEM_SEVEN", "OEM_EIGHT", "OEM_102",
        -- 鼠标侧键等
        "LEFT_MOUSE_BUTTON", "RIGHT_MOUSE_BUTTON", "MIDDLE_MOUSE_BUTTON",
        "XBUTTON_ONE", "XBUTTON_TWO",
    }
    for _, k in ipairs(key_list) do
        VALID_KEYBOARD_KEYS[k] = true
    end
end

-- Unreal Engine 标准手柄 FKey 白名单（小写 -> 规范大小写）
local VALID_GAMEPAD_KEYS = {}
do
    local gamepad_list = {
        "Gamepad_LeftThumbstick",
        "Gamepad_RightThumbstick",
        "Gamepad_LeftShoulder",
        "Gamepad_RightShoulder",
        "Gamepad_LeftTrigger",
        "Gamepad_RightTrigger",
        "Gamepad_FaceButton_Bottom",
        "Gamepad_FaceButton_Right",
        "Gamepad_FaceButton_Left",
        "Gamepad_FaceButton_Top",
        "Gamepad_DPad_Up",
        "Gamepad_DPad_Down",
        "Gamepad_DPad_Left",
        "Gamepad_DPad_Right",
        "Gamepad_Special_Left",
        "Gamepad_Special_Right",
        "Gamepad_LeftStick_Up",
        "Gamepad_LeftStick_Down",
        "Gamepad_LeftStick_Left",
        "Gamepad_LeftStick_Right",
        "Gamepad_RightStick_Up",
        "Gamepad_RightStick_Down",
        "Gamepad_RightStick_Left",
        "Gamepad_RightStick_Right",
    }
    for _, k in ipairs(gamepad_list) do
        VALID_GAMEPAD_KEYS[k:lower()] = k
    end
end

local KNOWN_KEYS = {
    source_language = true,
    target_language = true,
    keyboard_key = true,
    gamepad_key = true,
    debounce_ms = true,
    ignore_keyboard_in_setting_menu = true,
    enable_settings_ui_integration = true,
    debug_log = true,
}

local DISABLED_TOKENS = {
    [""] = true,
    ["none"] = true,
    ["disabled"] = true,
    ["off"] = true,
}

local function trim(s)
    if type(s) ~= "string" then
        return ""
    end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function strip_inline_comment(val)
    -- 仅移除空白后紧跟 ; 或 # 的行尾注释
    local cleaned = val:gsub("%s+[;#].*$", "")
    cleaned = trim(cleaned)
    -- 移除成对双引号/单引号
    if (#cleaned >= 2) then
        local first = cleaned:sub(1, 1)
        local last = cleaned:sub(-1, -1)
        if (first == '"' and last == '"') or (first == "'" and last == "'") then
            cleaned = trim(cleaned:sub(2, -2))
        end
    end
    return cleaned
end

local function record_warning(warnings, fmt, ...)
    local msg = logger.warn(fmt, ...)
    if warnings then
        warnings[#warnings + 1] = msg
    end
end

local function is_japanese_code(code)
    if type(code) ~= "string" then
        return false
    end
    local lower = code:lower()
    return lower == "ja" or lower:match("^ja%-") ~= nil or lower == "jp"
end

local function is_simplified_chinese_code(code)
    if type(code) ~= "string" then
        return false
    end
    local lower = code:lower()
    return lower == "zh-hans"
        or lower:match("^zh%-hans%-") ~= nil
        or lower == "zh-cn"
        or lower == "zh"
end

--- 返回 Mod 根目录（基于 Scripts/config.lua 的源码路径向上推算）
function config.get_mod_dir()
    if type(debug) == "table" and type(debug.getinfo) == "function" then
        local info = debug.getinfo(1, "S")
        local src = info and info.source
        if type(src) == "string" and src:sub(1, 1) == "@" then
            local path = src:sub(2):gsub("\\", "/")
            local mod_dir = path:match("^(.*)/[Ss]cripts/[^/]+$")
            if mod_dir and mod_dir ~= "" then
                return mod_dir
            end
        end
    end
    return "Mods/PukeyLanguageSwitch"
end

--- 返回默认 config.ini 路径
function config.get_default_path()
    return config.get_mod_dir() .. "/config.ini"
end

--- 校验并规范化语言标识
function config.normalize_language(code, supported_languages)
    if type(code) ~= "string" then
        return nil
    end
    local cleaned = trim(code)
    if cleaned == "" then
        return nil
    end

    if type(supported_languages) == "table" and #supported_languages > 0 then
        for _, lang in ipairs(supported_languages) do
            if lang == cleaned then
                return lang
            end
        end
        local lower = cleaned:lower()
        for _, lang in ipairs(supported_languages) do
            if type(lang) == "string" and lang:lower() == lower then
                return lang
            end
        end
        return nil
    end

    -- 离线未提供支持列表时执行基础 BCP-47 字符合法性校验
    if #cleaned <= 32 and cleaned:match("^[A-Za-z][A-Za-z0-9%-]*$") then
        return cleaned
    end
    return nil
end

--- 根据原语言与游戏支持语言列表，挑选默认目标语言
--- 规则：若当前原语言非日文则优先默认日文，否则默认简体中文，再回退到首个不同支持语言
function config.pick_default_target_language(source_language, supported_languages)
    if type(supported_languages) == "table" and #supported_languages > 0 then
        if not is_japanese_code(source_language) then
            for _, lang in ipairs(supported_languages) do
                if lang ~= source_language and is_japanese_code(lang) then
                    return lang
                end
            end
        end

        for _, lang in ipairs(supported_languages) do
            if lang ~= source_language and is_simplified_chinese_code(lang) then
                return lang
            end
        end

        for _, lang in ipairs(supported_languages) do
            if lang ~= source_language then
                return lang
            end
        end

        return supported_languages[1]
    end

    if is_japanese_code(source_language) then
        return "zh-Hans"
    end
    return "ja"
end

--- 校验键盘快捷键（允许空值表示禁用）
function config.validate_keyboard_key(value)
    if value == nil then
        return nil, false
    end
    local cleaned = trim(tostring(value))
    if DISABLED_TOKENS[cleaned:lower()] then
        return "", true
    end

    local upper = cleaned:upper()
    if type(_G.Key) == "table" and _G.Key[upper] ~= nil then
        return upper, true
    end
    if VALID_KEYBOARD_KEYS[upper] then
        return upper, true
    end
    return nil, false
end

--- 校验手柄快捷键（允许空值表示禁用）
function config.validate_gamepad_key(value)
    if value == nil then
        return nil, false
    end
    local cleaned = trim(tostring(value))
    if DISABLED_TOKENS[cleaned:lower()] then
        return "", true
    end

    local canonical = VALID_GAMEPAD_KEYS[cleaned:lower()]
    if canonical then
        return canonical, true
    end
    return nil, false
end

local function parse_boolean(value)
    if type(value) == "boolean" then
        return value, true
    end
    if value == nil then
        return nil, false
    end
    local lower = trim(tostring(value)):lower()
    if lower == "true" or lower == "1" or lower == "yes" then
        return true, true
    end
    if lower == "false" or lower == "0" or lower == "no" then
        return false, true
    end
    return nil, false
end

local function parse_debounce_ms(value)
    if value == nil then
        return nil, false
    end
    local s = trim(tostring(value))
    if not s:match("^%d+$") then
        return nil, false
    end
    local n = tonumber(s)
    if not n or math.floor(n) ~= n then
        return nil, false
    end
    if n < config.MIN_DEBOUNCE_MS or n > config.MAX_DEBOUNCE_MS then
        return nil, false
    end
    return n, true
end

--- 解析 INI 文本内容为原始键值表，不抛异常
function config.parse_ini(content)
    local raw = {}
    local diag = {
        malformed_lines = {},
        unknown_keys = {},
        had_errors = false,
        has_binary_garbage = false,
    }

    if type(content) ~= "string" then
        diag.had_errors = true
        return raw, diag
    end

    -- 去除 Windows 记事本常见的 UTF-8 BOM
    if content:sub(1, 3) == "\239\187\191" then
        content = content:sub(4)
    end

    -- 检测空字节（二进制损坏文件保护）
    if content:find("\0", 1, true) then
        diag.has_binary_garbage = true
        diag.had_errors = true
        return raw, diag
    end

    -- 统一换行符
    local normalized = content:gsub("\r\n", "\n"):gsub("\r", "\n")
    local line_no = 0
    for line in (normalized .. "\n"):gmatch("(.-)\n") do
        line_no = line_no + 1
        local trimmed = trim(line)
        if trimmed ~= "" then
            local first_char = trimmed:sub(1, 1)
            if first_char == ";" or first_char == "#" then
                -- 注释行，忽略
            elseif trimmed:match("^%[[^%[%]]+%]$") then
                -- INI 节标题（如 [General]），兼容忽略
            else
                local eq_pos = trimmed:find("=", 1, true)
                if not eq_pos then
                    diag.had_errors = true
                    diag.malformed_lines[#diag.malformed_lines + 1] = {
                        line = line_no,
                        text = trimmed,
                    }
                else
                    local key = trim(trimmed:sub(1, eq_pos - 1))
                    local val = strip_inline_comment(trimmed:sub(eq_pos + 1))
                    if key == "" or not key:match("^[A-Za-z0-9_%-]+$") then
                        diag.had_errors = true
                        diag.malformed_lines[#diag.malformed_lines + 1] = {
                            line = line_no,
                            text = trimmed,
                        }
                    else
                        local lower_key = key:lower()
                        if not KNOWN_KEYS[lower_key] then
                            diag.unknown_keys[#diag.unknown_keys + 1] = {
                                line = line_no,
                                key = key,
                            }
                        else
                            raw[lower_key] = val
                        end
                    end
                end
            end
        end
    end

    return raw, diag
end

--- 生成一份安全默认配置
function config.create_default(opts)
    opts = opts or {}
    local supported = opts.supported_languages
    local current = opts.current_language

    local source_lang = config.normalize_language(current, supported)
    if not source_lang then
        source_lang = config.normalize_language(config.DEFAULTS.source_language, supported)
    end
    if not source_lang and type(supported) == "table" and #supported > 0 then
        source_lang = supported[1]
    end
    source_lang = source_lang or config.DEFAULTS.source_language

    local target_lang = config.pick_default_target_language(source_lang, supported)

    return {
        source_language = source_lang,
        target_language = target_lang,
        keyboard_key = config.DEFAULTS.keyboard_key,
        gamepad_key = config.DEFAULTS.gamepad_key,
        debounce_ms = config.DEFAULTS.debounce_ms,
        ignore_keyboard_in_setting_menu = config.DEFAULTS.ignore_keyboard_in_setting_menu,
        enable_settings_ui_integration = config.DEFAULTS.enable_settings_ui_integration,
        debug_log = config.DEFAULTS.debug_log,
    }
end

--- 对原始配置表执行字段级合法性校验并回退异常值
function config.validate(raw, opts)
    opts = opts or {}
    local supported = opts.supported_languages
    local defaults = config.create_default(opts)
    local warnings = {}
    local recovered = false

    local cfg = {}

    -- source_language
    if raw.source_language == nil then
        cfg.source_language = defaults.source_language
        record_warning(warnings, "配置缺少 source_language，已回退为默认值: %s", cfg.source_language)
        recovered = true
    else
        local norm = config.normalize_language(raw.source_language, supported)
        if norm then
            cfg.source_language = norm
        else
            cfg.source_language = defaults.source_language
            record_warning(
                warnings,
                "配置项 source_language='%s' 不在支持语言列表中，已回退为默认值: %s",
                tostring(raw.source_language),
                cfg.source_language
            )
            recovered = true
        end
    end

    -- target_language（回退时依据已确定的 source_language 选择不同语言）
    local fallback_target = config.pick_default_target_language(cfg.source_language, supported)
    if raw.target_language == nil then
        cfg.target_language = fallback_target
        record_warning(warnings, "配置缺少 target_language，已回退为默认值: %s", cfg.target_language)
        recovered = true
    else
        local norm = config.normalize_language(raw.target_language, supported)
        if norm then
            cfg.target_language = norm
        else
            cfg.target_language = fallback_target
            record_warning(
                warnings,
                "配置项 target_language='%s' 不在支持语言列表中，已回退为默认值: %s",
                tostring(raw.target_language),
                cfg.target_language
            )
            recovered = true
        end
    end

    if cfg.source_language == cfg.target_language then
        record_warning(
            warnings,
            "source_language 与 target_language 均为 '%s'，按快捷键切换时将保持当前语言不变",
            cfg.source_language
        )
    end

    -- keyboard_key
    if raw.keyboard_key == nil then
        cfg.keyboard_key = defaults.keyboard_key
    else
        local kb, ok = config.validate_keyboard_key(raw.keyboard_key)
        if ok then
            cfg.keyboard_key = kb
        else
            cfg.keyboard_key = defaults.keyboard_key
            record_warning(
                warnings,
                "配置项 keyboard_key='%s' 无效，已回退为默认值: %s",
                tostring(raw.keyboard_key),
                cfg.keyboard_key
            )
            recovered = true
        end
    end

    -- gamepad_key
    if raw.gamepad_key == nil then
        cfg.gamepad_key = defaults.gamepad_key
    else
        local gp, ok = config.validate_gamepad_key(raw.gamepad_key)
        if ok then
            cfg.gamepad_key = gp
        else
            cfg.gamepad_key = defaults.gamepad_key
            record_warning(
                warnings,
                "配置项 gamepad_key='%s' 无效，已回退为默认值: %s",
                tostring(raw.gamepad_key),
                cfg.gamepad_key
            )
            recovered = true
        end
    end

    -- debounce_ms
    if raw.debounce_ms == nil then
        cfg.debounce_ms = defaults.debounce_ms
    else
        local ms, ok = parse_debounce_ms(raw.debounce_ms)
        if ok then
            cfg.debounce_ms = ms
        else
            cfg.debounce_ms = defaults.debounce_ms
            record_warning(
                warnings,
                "配置项 debounce_ms='%s' 无效（需为 %d~%d 整数），已回退为默认值: %d",
                tostring(raw.debounce_ms),
                config.MIN_DEBOUNCE_MS,
                config.MAX_DEBOUNCE_MS,
                cfg.debounce_ms
            )
            recovered = true
        end
    end

    -- 布尔字段
    local bool_fields = {
        { name = "ignore_keyboard_in_setting_menu", default = defaults.ignore_keyboard_in_setting_menu },
        { name = "enable_settings_ui_integration", default = defaults.enable_settings_ui_integration },
        { name = "debug_log", default = defaults.debug_log },
    }
    for _, field in ipairs(bool_fields) do
        local raw_val = raw[field.name]
        if raw_val == nil then
            cfg[field.name] = field.default
        else
            local parsed, ok = parse_boolean(raw_val)
            if ok then
                cfg[field.name] = parsed
            else
                cfg[field.name] = field.default
                record_warning(
                    warnings,
                    "配置项 %s='%s' 无效（需为 true/false），已回退为默认值: %s",
                    field.name,
                    tostring(raw_val),
                    tostring(cfg[field.name])
                )
                recovered = true
            end
        end
    end

    return cfg, {
        recovered = recovered,
        warnings = warnings,
    }
end

--- 将配置对象确定性序列化为 config.ini 文本（重复写回字节级幂等）
function config.serialize(cfg)
    local function value_or(val, default)
        if val == nil then
            return default
        end
        return val
    end

    local function bool_str(val, default)
        if val == nil then
            return tostring(default == true)
        end
        return tostring(val == true)
    end

    local lines = {
        "; PukeyLanguageSwitch 配置文件（由 Mod 自动维护，也可使用记事本手动编辑）",
        "; 修改后重启游戏即可生效；键盘或手柄键位留空表示禁用对应输入设备。",
        "",
        "; 原语言（重启游戏后默认恢复为此语言）",
        "source_language=" .. tostring(value_or(cfg.source_language, config.DEFAULTS.source_language)),
        "",
        "; 目标语言（按快捷键时与原语言来回切换）",
        "target_language=" .. tostring(value_or(cfg.target_language, config.DEFAULTS.target_language)),
        "",
        "; PC 键盘快捷键（UE4SS Key 枚举名，如 Q / F8；留空禁用）",
        "keyboard_key=" .. tostring(value_or(cfg.keyboard_key, config.DEFAULTS.keyboard_key)),
        "",
        "; 手柄快捷键（UE FKey 名，默认 Gamepad_LeftThumbstick 即 L3；留空禁用）",
        "gamepad_key=" .. tostring(value_or(cfg.gamepad_key, config.DEFAULTS.gamepad_key)),
        "",
        "; 防抖时间窗口（毫秒，0~5000）",
        "debounce_ms=" .. tostring(value_or(cfg.debounce_ms, config.DEFAULTS.debounce_ms)),
        "",
        "; 系统设置菜单打开时忽略键盘快捷键（避免与 Q 键切换标签页冲突）",
        "ignore_keyboard_in_setting_menu=" .. bool_str(
            cfg.ignore_keyboard_in_setting_menu,
            config.DEFAULTS.ignore_keyboard_in_setting_menu
        ),
        "",
        "; 是否启用游戏原生「系统设置 -> 语言」界面集成",
        "enable_settings_ui_integration=" .. bool_str(
            cfg.enable_settings_ui_integration,
            config.DEFAULTS.enable_settings_ui_integration
        ),
        "",
        "; 是否开启详细调试日志",
        "debug_log=" .. bool_str(cfg.debug_log, config.DEFAULTS.debug_log),
        "",
    }
    return table.concat(lines, "\n")
end

--- 写回 config.ini 到指定路径
function config.save(path, cfg)
    local target_path = path or config.get_default_path()
    local content = config.serialize(cfg)

    local fh, open_err = io.open(target_path, "wb")
    if not fh then
        logger.error("无法写入配置文件 '%s': %s", tostring(target_path), tostring(open_err))
        return false, open_err
    end

    local write_ok, write_err = fh:write(content)
    local close_ok, close_err = fh:close()
    if not write_ok then
        logger.error("写入配置文件内容失败 '%s': %s", tostring(target_path), tostring(write_err))
        return false, write_err
    end
    if not close_ok then
        logger.error("关闭配置文件失败 '%s': %s", tostring(target_path), tostring(close_err))
        return false, close_err
    end

    return true, nil
end

--- 从磁盘加载 config.ini；若不存在则自动生成默认配置并持久化
function config.load(opts)
    opts = opts or {}
    local target_path = opts.path or config.get_default_path()
    local create_if_missing = opts.create_if_missing ~= false

    local fh = io.open(target_path, "rb")
    if not fh then
        local cfg = config.create_default(opts)
        logger.set_debug(cfg.debug_log)
        local saved = false
        if create_if_missing then
            local ok, err = config.save(target_path, cfg)
            if ok then
                saved = true
                logger.info(
                    "未检测到配置文件，已自动生成默认配置: %s (source=%s, target=%s, kb=%s, gp=%s)",
                    target_path,
                    cfg.source_language,
                    cfg.target_language,
                    cfg.keyboard_key,
                    cfg.gamepad_key
                )
            else
                logger.warn("自动生成默认配置文件失败（将在内存中使用默认配置）: %s", tostring(err))
            end
        end
        return cfg, {
            path = target_path,
            created = true,
            saved = saved,
            recovered = false,
            warnings = {},
        }
    end

    local content = fh:read("*a")
    fh:close()

    local raw, parse_diag = config.parse_ini(content)
    local warnings = {}

    if parse_diag.has_binary_garbage then
        record_warning(warnings, "配置文件 '%s' 包含非法二进制数据或已损坏，已全部回退为安全默认值", target_path)
    end
    for _, item in ipairs(parse_diag.malformed_lines) do
        record_warning(warnings, "配置文件第 %d 行格式无效已忽略: %s", item.line, item.text)
    end
    for _, item in ipairs(parse_diag.unknown_keys) do
        record_warning(warnings, "配置文件第 %d 行包含未知配置项已忽略: %s", item.line, item.key)
    end

    local cfg, val_diag = config.validate(raw, opts)
    for _, w in ipairs(val_diag.warnings) do
        warnings[#warnings + 1] = w
    end

    logger.set_debug(cfg.debug_log)
    logger.info(
        "已加载配置文件: %s (source=%s, target=%s, kb=%s, gp=%s, debounce=%dms)",
        target_path,
        cfg.source_language,
        cfg.target_language,
        cfg.keyboard_key == "" and "<disabled>" or cfg.keyboard_key,
        cfg.gamepad_key == "" and "<disabled>" or cfg.gamepad_key,
        cfg.debounce_ms
    )

    return cfg, {
        path = target_path,
        created = false,
        saved = false,
        recovered = parse_diag.had_errors or val_diag.recovered,
        warnings = warnings,
    }
end

--- 在运行时获知游戏实际支持的语言列表后，对已加载配置执行二次校验与校准
function config.reconcile_supported_languages(cfg, supported_languages, current_language)
    if type(cfg) ~= "table" or type(supported_languages) ~= "table" or #supported_languages == 0 then
        return cfg, { changed = false, warnings = {} }
    end

    local raw = {
        source_language = cfg.source_language,
        target_language = cfg.target_language,
        keyboard_key = cfg.keyboard_key,
        gamepad_key = cfg.gamepad_key,
        debounce_ms = tostring(cfg.debounce_ms),
        ignore_keyboard_in_setting_menu = tostring(cfg.ignore_keyboard_in_setting_menu),
        enable_settings_ui_integration = tostring(cfg.enable_settings_ui_integration),
        debug_log = tostring(cfg.debug_log),
    }

    local validated, diag = config.validate(raw, {
        supported_languages = supported_languages,
        current_language = current_language,
    })

    local changed = (validated.source_language ~= cfg.source_language)
        or (validated.target_language ~= cfg.target_language)

    cfg.source_language = validated.source_language
    cfg.target_language = validated.target_language

    return cfg, {
        changed = changed,
        warnings = diag.warnings,
    }
end

return config
