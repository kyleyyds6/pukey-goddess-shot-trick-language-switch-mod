-- 统一分级日志模块（INFO / WARN / ERROR / DEBUG）
-- 兼容 UE4SS（print 不自动追加换行）与标准 Lua 5.4 运行时（离线单测）

local logger = {}

local MOD_TAG = "PukeyLanguageSwitch"
local debug_enabled = false
local custom_sink = nil

local LEVELS = {
    INFO = "INFO",
    WARN = "WARN",
    ERROR = "ERROR",
    DEBUG = "DEBUG",
}

local function is_ue4ss_runtime()
    return type(_G.ExecuteInGameThread) == "function"
        or type(_G.RegisterKeyBind) == "function"
        or type(_G.UEHelpers) == "table"
end

local function format_message(fmt, ...)
    local argc = select("#", ...)
    if argc == 0 then
        return tostring(fmt)
    end

    local ok, formatted = pcall(string.format, tostring(fmt), ...)
    if ok then
        return formatted
    end

    local parts = { tostring(fmt) }
    for i = 1, argc do
        parts[#parts + 1] = tostring(select(i, ...))
    end
    return table.concat(parts, " ")
end

function logger.format_line(level, fmt, ...)
    local lvl = LEVELS[level] or tostring(level or "INFO")
    local msg = format_message(fmt, ...)
    return string.format("[%s][%s] %s", MOD_TAG, lvl, msg)
end

local function emit(level, fmt, ...)
    if level == LEVELS.DEBUG and not debug_enabled then
        return nil
    end

    local line = logger.format_line(level, fmt, ...)

    if type(custom_sink) == "function" then
        custom_sink(line, level)
        return line
    end

    if is_ue4ss_runtime() then
        print(line .. "\n")
    else
        print(line)
    end

    return line
end

function logger.set_debug(enabled)
    debug_enabled = not not enabled
end

function logger.is_debug()
    return debug_enabled
end

function logger.set_sink(fn)
    if fn ~= nil and type(fn) ~= "function" then
        error("logger.set_sink expects a function or nil", 2)
    end
    custom_sink = fn
end

function logger.info(fmt, ...)
    return emit(LEVELS.INFO, fmt, ...)
end

function logger.warn(fmt, ...)
    return emit(LEVELS.WARN, fmt, ...)
end

function logger.error(fmt, ...)
    return emit(LEVELS.ERROR, fmt, ...)
end

function logger.debug(fmt, ...)
    return emit(LEVELS.DEBUG, fmt, ...)
end

return logger
