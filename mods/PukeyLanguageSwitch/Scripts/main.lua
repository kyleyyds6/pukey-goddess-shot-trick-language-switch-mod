-- PukeyLanguageSwitch UE4SS Mod 主入口
-- 生命周期编排：
--   1. 将 Scripts 目录加入 package.path，防止 UE4SS 工作目录差异导致模块加载失败
--   2. 幂等防重复加载守卫
--   3. 挂接对话捕获与语言切换后即时刷新链路
--   4. 等待游戏 BCS_UserSettingsSubsystem 与 SupportedLanguages 就绪后：
--      - 加载/首次自动生成 config.ini 并以游戏实时支持语言列表校验
--      - 若为既有配置，自动将游戏恢复为 config.ini 中保存的原语言（会话临时切换语义）
--      - 启动原生系统设置语言页集成（settings_ui）与键鼠/手柄快捷键监听（input_manager）

local function ensure_scripts_in_package_path()
    if type(debug) ~= "table" or type(debug.getinfo) ~= "function" then
        return
    end
    local info = debug.getinfo(1, "S")
    local src = info and info.source
    if type(src) == "string" and src:sub(1, 1) == "@" then
        local dir = src:sub(2):gsub("\\", "/"):match("^(.*)/[^/]+$")
        if dir and dir ~= "" then
            local pattern = dir .. "/?.lua"
            if not package.path:find(pattern, 1, true) then
                package.path = pattern .. ";" .. package.path
            end
        end
    end
end

ensure_scripts_in_package_path()

local logger = require("logger")
local constants = require("constants")
local config = require("config")
local language_bridge = require("language_bridge")
local dialogue_refresher = require("dialogue_refresher")
local input_manager = require("input_manager")
local settings_ui = require("settings_ui")

local M = {
    booted = false,
    cfg = nil,
    config_path = nil,
}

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

local function finish_bootstrap(config_path, used_live_game)
    local supported_codes = used_live_game and language_bridge.get_supported_codes() or nil
    local current_code = used_live_game and language_bridge.get_current_language_code() or nil

    local cfg, meta = config.load({
        path = config_path,
        supported_languages = supported_codes,
        current_language = current_code,
    })

    M.cfg = cfg
    M.config_path = meta.path or config_path

    -- 若存在既有 config.ini，则在启动初始化阶段恢复玩家保存的原语言
    if used_live_game and not meta.created then
        language_bridge.restore_source_language_if_needed(cfg, "startup_restore")

        -- 延迟二次确认（防止 BootFlow 在子系统初次出现后稍晚覆盖 SystemData.sav 语言）
        local scheduled = run_on_game_thread_after(1500, function()
            language_bridge.restore_source_language_if_needed(cfg, "startup_restore_confirm")
            settings_ui.set_startup_ready(true)
        end)
        if not scheduled then
            settings_ui.set_startup_ready(true)
        end
    else
        settings_ui.set_startup_ready(true)
    end

    settings_ui.start(cfg, M.config_path)
    input_manager.start(cfg, function(source)
        logger.debug("收到语言切换触发信号: source=%s", tostring(source))
        return language_bridge.toggle_language(cfg)
    end)

    logger.info(
        "PukeyLanguageSwitch 初始化完成 (source=%s, target=%s, kb=%s, gp=%s, ui=%s)",
        tostring(cfg.source_language),
        tostring(cfg.target_language),
        cfg.keyboard_key == "" and "<disabled>" or cfg.keyboard_key,
        cfg.gamepad_key == "" and "<disabled>" or cfg.gamepad_key,
        tostring(cfg.enable_settings_ui_integration)
    )
    return cfg, meta
end

local function wait_for_game_ready_and_boot(attempt, config_path)
    local max_attempts = constants.LANGUAGE_SWITCH.STARTUP_RESTORE_MAX_ATTEMPTS or 24
    local retry_ms = constants.LANGUAGE_SWITCH.STARTUP_RESTORE_RETRY_MS or 500

    local ready = false
    pcall(function()
        if language_bridge.refresh_supported_languages() and language_bridge.get_current_language_index() ~= nil then
            ready = true
        end
    end)

    if ready then
        finish_bootstrap(config_path, true)
        return
    end

    if attempt >= max_attempts then
        logger.warn("等待游戏语言子系统就绪超时（已重试 %d 次），使用延迟加载模式启动", max_attempts)
        finish_bootstrap(config_path, false)
        return
    end

    local scheduled = run_on_game_thread_after(retry_ms, function()
        wait_for_game_ready_and_boot(attempt + 1, config_path)
    end)
    if not scheduled then
        finish_bootstrap(config_path, false)
    end
end

function M.bootstrap(opts)
    opts = opts or {}
    if M.booted and not opts.force then
        logger.warn("检测到重复调用 main.bootstrap，已跳过重复注册")
        return M.cfg
    end
    M.booted = true

    local config_path = opts.config_path or config.get_default_path()
    logger.info("正在启动 %s Mod...", constants.MOD_NAME)

    -- 1. 提前绑定语言切换后的即时刷新与状态同步回调，确保启动恢复与热键切换统一触发
    language_bridge.on_language_switched(function(info)
        settings_ui.on_internal_language_switched(info)
        dialogue_refresher.refresh_on_language_switch(info)
    end)

    -- 2. 注册对话与本地化上下文捕获钩子
    dialogue_refresher.register_hooks()

    -- 3. 同步或异步等待游戏语言子系统就绪并完成配置与输入注册
    if opts.sync then
        local ready = language_bridge.refresh_supported_languages()
            and language_bridge.get_current_language_index() ~= nil
        return finish_bootstrap(config_path, ready)
    end

    if type(_G.ExecuteInGameThread) == "function" then
        ExecuteInGameThread(function()
            wait_for_game_ready_and_boot(1, config_path)
        end)
    else
        finish_bootstrap(config_path, false)
    end
    return M.cfg
end

-- 仅在 UE4SS 运行时自动执行入口编排（避免离线单元测试加载时产生副作用）
if type(_G.ExecuteInGameThread) == "function" then
    if _G.__PUKEY_LANGUAGE_SWITCH_LOADED then
        logger.warn("PukeyLanguageSwitch 已加载，忽略重复初始化")
    else
        _G.__PUKEY_LANGUAGE_SWITCH_LOADED = true
        M.bootstrap()
    end
end

return M
