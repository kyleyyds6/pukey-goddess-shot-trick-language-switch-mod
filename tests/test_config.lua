-- 离线单元测试：验证 logger.lua 与 config.lua 全部核心场景
-- 运行方式：lua tests/test_config.lua（或通过 Python lupa Lua 5.4 运行）

local script_path = debug.getinfo(1, "S").source:sub(2):gsub("\\", "/")
local repo_root = script_path:match("^(.*)/tests/[^/]+$") or "."
package.path = repo_root .. "/mods/PukeyLanguageSwitch/Scripts/?.lua;" .. package.path

local logger = require("logger")
local config = require("config")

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
    return base:gsub("\\", "/") .. "/pukey_lang_switch_test_" .. suffix .. ".ini"
end

local function read_all(path)
    local fh = assert(io.open(path, "rb"))
    local data = fh:read("*a")
    fh:close()
    return data
end

local function write_all(path, content)
    local fh = assert(io.open(path, "wb"))
    assert(fh:write(content))
    assert(fh:close())
end

local SUPPORTED = { "ja", "en", "zh-Hans" }

-- 1. logger.lua 分级前缀与 DEBUG 开关测试
run_test("logger: INFO/WARN/ERROR/DEBUG prefixes and debug toggle", function()
    local captured = {}
    logger.set_sink(function(line, level)
        captured[#captured + 1] = { line = line, level = level }
    end)

    logger.set_debug(false)
    logger.info("hello %s", "world")
    logger.warn("warn %d", 1)
    logger.error("err %s", "boom")
    logger.debug("should not emit")

    assert_eq(#captured, 3, "debug disabled should emit 3 lines")
    assert_eq(captured[1].line, "[PukeyLanguageSwitch][INFO] hello world", "INFO prefix")
    assert_eq(captured[2].line, "[PukeyLanguageSwitch][WARN] warn 1", "WARN prefix")
    assert_eq(captured[3].line, "[PukeyLanguageSwitch][ERROR] err boom", "ERROR prefix")

    logger.set_debug(true)
    logger.debug("debug visible %d", 42)
    assert_eq(#captured, 4, "debug enabled should emit 4th line")
    assert_eq(captured[4].line, "[PukeyLanguageSwitch][DEBUG] debug visible 42", "DEBUG prefix")

    -- 格式化参数不匹配时不抛异常
    logger.info("bad format %d", "not_a_number")
    assert_eq(#captured, 5, "safe fallback on format mismatch")

    logger.set_sink(nil)
    logger.set_debug(false)
end)

-- 2. 首次启动自动生成默认配置（当前游戏语言非日文 -> 目标默认日文）
run_test("config: first launch generates default config (zh-Hans -> ja)", function()
    local p = make_temp_path("first_zh")
    os.remove(p)

    local cfg, meta = config.load({
        path = p,
        supported_languages = SUPPORTED,
        current_language = "zh-Hans",
    })

    assert_true(meta.created, "should mark created=true")
    assert_true(meta.saved, "should save generated config")
    assert_eq(cfg.source_language, "zh-Hans", "source defaults to current game language")
    assert_eq(cfg.target_language, "ja", "target defaults to ja when source is not ja")
    assert_eq(cfg.keyboard_key, "Q", "default keyboard_key")
    assert_eq(cfg.gamepad_key, "Gamepad_LeftThumbstick", "default gamepad_key")
    assert_eq(cfg.debounce_ms, 200, "default debounce_ms")
    assert_eq(cfg.ignore_keyboard_in_setting_menu, true, "default ignore_keyboard_in_setting_menu")
    assert_eq(cfg.enable_settings_ui_integration, true, "default enable_settings_ui_integration")
    assert_eq(cfg.debug_log, false, "default debug_log")

    -- 验证文件确实被写出且可再次读取
    local content = read_all(p)
    assert_true(content:find("source_language=zh-Hans", 1, true) ~= nil, "written source_language")
    assert_true(content:find("target_language=ja", 1, true) ~= nil, "written target_language")
    os.remove(p)
end)

-- 3. 首次启动自动生成默认配置（当前游戏语言为日文 -> 目标默认简体中文）
run_test("config: first launch generates default config (ja -> zh-Hans)", function()
    local p = make_temp_path("first_ja")
    os.remove(p)

    local cfg, meta = config.load({
        path = p,
        supported_languages = SUPPORTED,
        current_language = "ja",
    })

    assert_true(meta.created, "created=true")
    assert_eq(cfg.source_language, "ja", "source=ja")
    assert_eq(cfg.target_language, "zh-Hans", "target defaults to zh-Hans when source is ja")
    os.remove(p)
end)

-- 4. 正常读取自定义合法配置（含 UTF-8 BOM、CRLF、大小写归一化、禁用单一设备热键）
run_test("config: read valid custom config with BOM, CRLF, and disabled gamepad", function()
    local p = make_temp_path("valid_custom")
    local raw = "\239\187\191" .. table.concat({
        "; custom user config",
        "[General]",
        "source_language = en",
        "target_language = zh-hans  ; case insensitive",
        "keyboard_key = f8",
        "gamepad_key = ",
        "debounce_ms = 350",
        "ignore_keyboard_in_setting_menu = false",
        "enable_settings_ui_integration = false",
        "debug_log = true",
    }, "\r\n")
    write_all(p, raw)

    local cfg, meta = config.load({
        path = p,
        supported_languages = SUPPORTED,
        current_language = "zh-Hans",
    })

    assert_eq(meta.created, false, "existing file")
    assert_eq(meta.recovered, false, "no recovery needed")
    assert_eq(cfg.source_language, "en", "source_language")
    assert_eq(cfg.target_language, "zh-Hans", "canonical target_language")
    assert_eq(cfg.keyboard_key, "F8", "normalized keyboard_key")
    assert_eq(cfg.gamepad_key, "", "empty gamepad_key disables gamepad")
    assert_eq(cfg.debounce_ms, 350, "debounce_ms")
    assert_eq(cfg.ignore_keyboard_in_setting_menu, false, "ignore_keyboard_in_setting_menu")
    assert_eq(cfg.enable_settings_ui_integration, false, "enable_settings_ui_integration")
    assert_eq(cfg.debug_log, true, "debug_log")
    assert_eq(logger.is_debug(), true, "logger debug synced")

    logger.set_debug(false)
    os.remove(p)
end)

-- 5. 非法语言码、非法热键、非法数值及局部行损坏容错回退
run_test("config: invalid language codes, keys, and malformed lines recover safely", function()
    local p = make_temp_path("invalid_fields")
    local captured_warns = {}
    logger.set_sink(function(line, level)
        if level == "WARN" then
            captured_warns[#captured_warns + 1] = line
        end
    end)

    local broken = table.concat({
        "not_even_a_key_value_line",
        "===bad===",
        "unknown_setting=123",
        "source_language=fr-FR",
        "target_language=klingon",
        "keyboard_key=INVALID_KEY_XYZ",
        "gamepad_key=Gamepad_FakeButton",
        "debounce_ms=-99",
        "ignore_keyboard_in_setting_menu=maybe",
        "enable_settings_ui_integration=notabool",
        "debug_log=definitely",
    }, "\n")
    write_all(p, broken)

    local cfg, meta = config.load({
        path = p,
        supported_languages = SUPPORTED,
        current_language = "en",
    })

    logger.set_sink(nil)

    assert_true(meta.recovered, "should report recovered=true")
    assert_true(#captured_warns >= 8, "should emit clear WARN logs for malformed/invalid items")
    assert_eq(cfg.source_language, "en", "invalid source falls back to current game language")
    assert_eq(cfg.target_language, "ja", "invalid target falls back to ja when source is en")
    assert_eq(cfg.keyboard_key, "Q", "invalid keyboard falls back to Q")
    assert_eq(cfg.gamepad_key, "Gamepad_LeftThumbstick", "invalid gamepad falls back to L3")
    assert_eq(cfg.debounce_ms, 200, "invalid debounce falls back to 200")
    assert_eq(cfg.ignore_keyboard_in_setting_menu, true, "invalid bool fallback")
    assert_eq(cfg.enable_settings_ui_integration, true, "invalid bool fallback")
    assert_eq(cfg.debug_log, false, "invalid bool fallback")
    os.remove(p)
end)

-- 6. 二进制完全损坏文件不崩溃且安全回退
run_test("config: binary corrupted file falls back cleanly without crash", function()
    local p = make_temp_path("binary_corrupt")
    write_all(p, "\0\1\2\255corrupted\0binary\0garbage")

    local cfg, meta = config.load({
        path = p,
        supported_languages = SUPPORTED,
        current_language = "zh-Hans",
    })

    assert_true(meta.recovered, "corrupted file triggers recovery")
    assert_eq(cfg.source_language, "zh-Hans", "fallback source")
    assert_eq(cfg.target_language, "ja", "fallback target")
    assert_eq(cfg.keyboard_key, "Q", "fallback keyboard")
    os.remove(p)
end)

-- 7. 原语言与目标语言相同时保留合法值并输出告警日志（供运行时跳过切换）
run_test("config: same source and target language warns without error", function()
    local p = make_temp_path("same_lang")
    write_all(p, "source_language=ja\ntarget_language=ja\n")

    local warned = false
    logger.set_sink(function(line, level)
        if level == "WARN" and line:find("ja", 1, true) then
            warned = true
        end
    end)

    local cfg, meta = config.load({
        path = p,
        supported_languages = SUPPORTED,
        current_language = "zh-Hans",
    })
    logger.set_sink(nil)

    assert_eq(meta.recovered, false, "both languages are valid supported codes")
    assert_true(warned, "should warn when source == target")
    assert_eq(cfg.source_language, "ja", "keeps explicit source")
    assert_eq(cfg.target_language, "ja", "keeps explicit target for runtime no-op guard")
    os.remove(p)
end)

-- 8. 重复写回字节级幂等性测试
run_test("config: repeated save -> load -> save is byte-for-byte idempotent", function()
    local p = make_temp_path("idempotent")
    os.remove(p)

    local cfg1 = config.load({
        path = p,
        supported_languages = SUPPORTED,
        current_language = "zh-Hans",
    })
    local bytes1 = read_all(p)

    local ok2 = config.save(p, cfg1)
    assert_true(ok2, "second save ok")
    local bytes2 = read_all(p)
    assert_eq(bytes2, bytes1, "first and second save must be identical")

    local cfg2 = config.load({
        path = p,
        supported_languages = SUPPORTED,
        current_language = "zh-Hans",
    })
    local ok3 = config.save(p, cfg2)
    assert_true(ok3, "third save ok")
    local bytes3 = read_all(p)
    assert_eq(bytes3, bytes1, "save -> load -> save must be byte-for-byte identical")
    os.remove(p)
end)

-- 9. 布尔值 false 与空键位/0ms 防抖写回幂等性测试
run_test("config: save and reload preserves false booleans, empty keys, and 0 debounce", function()
    local p = make_temp_path("false_roundtrip")
    os.remove(p)

    local custom = {
        source_language = "en",
        target_language = "ja",
        keyboard_key = "",
        gamepad_key = "",
        debounce_ms = 0,
        ignore_keyboard_in_setting_menu = false,
        enable_settings_ui_integration = false,
        debug_log = true,
    }
    assert_true(config.save(p, custom), "save custom false booleans")
    local bytes1 = read_all(p)

    local loaded, meta = config.load({
        path = p,
        supported_languages = SUPPORTED,
        current_language = "zh-Hans",
    })
    assert_eq(meta.recovered, false, "clean load")
    assert_eq(loaded.keyboard_key, "", "empty keyboard_key preserved")
    assert_eq(loaded.gamepad_key, "", "empty gamepad_key preserved")
    assert_eq(loaded.debounce_ms, 0, "0 debounce preserved")
    assert_eq(loaded.ignore_keyboard_in_setting_menu, false, "false ignore_keyboard_in_setting_menu preserved")
    assert_eq(loaded.enable_settings_ui_integration, false, "false enable_settings_ui_integration preserved")
    assert_eq(loaded.debug_log, true, "true debug_log preserved")

    assert_true(config.save(p, loaded), "resave loaded")
    local bytes2 = read_all(p)
    assert_eq(bytes2, bytes1, "byte-for-byte idempotent for false booleans & empty keys")

    logger.set_debug(false)
    os.remove(p)
end)

-- 10. reconcile_supported_languages 测试
run_test("config: reconcile_supported_languages fixes unsupported offline values", function()
    local cfg = config.create_default({})
    cfg.source_language = "fr"
    cfg.target_language = "zh-hans"

    local reconciled, info = config.reconcile_supported_languages(cfg, SUPPORTED, "en")
    assert_true(info.changed, "should detect changed languages")
    assert_eq(reconciled.source_language, "en", "unsupported fr falls back to current en")
    assert_eq(reconciled.target_language, "zh-Hans", "zh-hans normalized to zh-Hans")
end)

print(string.format("\nSummary: %d passed, %d failed", passed, failed))
if failed > 0 then
    os.exit(1)
end
