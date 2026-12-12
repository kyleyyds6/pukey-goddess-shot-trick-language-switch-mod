-- 键盘与手柄双端快捷键输入管理模块
-- 特性：
--   1. PC 键盘：UE4SS RegisterKeyBind + ExecuteInGameThread 安全派发（支持改键与留空禁用）
--   2. 游戏手柄：低开销定时轮询 + 边沿检测锁存（长按不连发，支持改键与留空禁用）
--   3. 统一防抖窗口（debounce_ms）与系统设置菜单冲突保护（打开 WB_Setting 时抑制键盘热键）

local logger = require("logger")
local constants = require("constants")
local language_bridge = require("language_bridge")

local input_manager = {}

local state = {
    started = false,
    stopped = false,
    cfg = nil,
    on_toggle = nil,
    last_trigger_ms = nil,
    prev_gamepad_down = false,
    poll_in_flight = false,
    gamepad_error_logged = false,
    gamepad_ready_logged = false,
    cached_pc = nil,
    cached_gamepad_fkey = nil,
    clock_fn = nil,
    setting_menu_checker = nil,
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

local function now_ms()
    if type(state.clock_fn) == "function" then
        return state.clock_fn()
    end
    return os.clock() * 1000
end

function input_manager.set_clock(fn)
    state.clock_fn = fn
end

function input_manager.set_setting_menu_checker(fn)
    state.setting_menu_checker = fn
end

function input_manager.reset_state()
    state.started = false
    state.stopped = false
    state.cfg = nil
    state.on_toggle = nil
    state.last_trigger_ms = nil
    state.prev_gamepad_down = false
    state.poll_in_flight = false
    state.gamepad_error_logged = false
    state.gamepad_ready_logged = false
    state.cached_pc = nil
    state.cached_gamepad_fkey = nil
    state.clock_fn = nil
    state.setting_menu_checker = nil
end

--- 检测系统设置菜单是否处于打开状态（主检 IsSettingMenuOpen，辅检活跃 WB_Setting 实例）
function input_manager.is_setting_menu_active()
    if type(state.setting_menu_checker) == "function" then
        return state.setting_menu_checker() == true
    end

    if language_bridge.is_setting_menu_open() then
        return true
    end

    if type(_G.FindAllOf) == "function" then
        local ok, widgets = pcall(_G.FindAllOf, constants.CLASSES.SETTING_MENU_WIDGET)
        if ok and widgets then
            for _, w in ipairs(widgets) do
                if is_valid_uobj(w) then
                    local ok_v, in_vp = pcall(function()
                        if w.IsInViewport then
                            return w:IsInViewport()
                        end
                        return false
                    end)
                    if ok_v and in_vp == true then
                        return true
                    end
                end
            end
        end
    end

    return false
end

--- 统一触发入口（含设备开关、菜单冲突保护与防抖窗口）
function input_manager.handle_trigger(source)
    local cfg = state.cfg
    if type(cfg) ~= "table" then
        return false, "no_config"
    end

    if source == "keyboard" then
        if not cfg.keyboard_key or cfg.keyboard_key == "" then
            return false, "keyboard_disabled"
        end
        if cfg.ignore_keyboard_in_setting_menu and input_manager.is_setting_menu_active() then
            logger.debug(
                "系统设置菜单已打开，抑制键盘热键 '%s' 以保留原生标签页导航 (IA_MenuPrevious)",
                cfg.keyboard_key
            )
            return false, "setting_menu_open"
        end
    elseif source == "gamepad" then
        if not cfg.gamepad_key or cfg.gamepad_key == "" then
            return false, "gamepad_disabled"
        end
    end

    local current_ms = now_ms()
    local debounce = tonumber(cfg.debounce_ms) or 200
    if state.last_trigger_ms ~= nil and debounce > 0 and (current_ms - state.last_trigger_ms) < debounce then
        logger.debug(
            "热键触发(%s)处于防抖窗口内 (%.1fms < %dms)，已忽略",
            tostring(source),
            current_ms - state.last_trigger_ms,
            debounce
        )
        return false, "debounced"
    end

    state.last_trigger_ms = current_ms

    if type(state.on_toggle) == "function" then
        local ok, res, detail = pcall(state.on_toggle, source)
        if not ok then
            logger.error("执行语言切换回调异常(%s): %s", tostring(source), tostring(res))
            return false, tostring(res)
        end
        return res ~= false, detail
    end

    return true, "ok"
end

--- 手柄按键状态边沿检测（false -> true 仅触发一次，长按不连发）
function input_manager.process_gamepad_state(is_down)
    local down = is_down == true
    if down and not state.prev_gamepad_down then
        state.prev_gamepad_down = true
        return input_manager.handle_trigger("gamepad")
    elseif not down then
        state.prev_gamepad_down = false
    end
    return false, "no_edge"
end

local function get_local_player_controller()
    if is_valid_uobj(state.cached_pc) then
        return state.cached_pc
    end

    if type(_G.FindAllOf) == "function" then
        local ok, pcs = pcall(_G.FindAllOf, constants.CLASSES.PLAYER_CONTROLLER_CLASS)
        if ok and pcs then
            for _, pc in ipairs(pcs) do
                if is_valid_uobj(pc) then
                    local is_local = true
                    pcall(function()
                        if pc.IsLocalPlayerController then
                            is_local = pc:IsLocalPlayerController() == true
                        end
                    end)
                    if is_local then
                        state.cached_pc = pc
                        return pc
                    end
                end
            end
        end
    end

    return nil
end

local function make_fname(key_name)
    -- UE4SS 中全局 FName 为 userdata/callable table，不可用 type(_G.FName) == "function" 判断
    if _G.FName == nil then
        return nil
    end
    if _G.EFindName ~= nil and _G.EFindName.FNAME_Add ~= nil then
        local ok_add, fn_add = pcall(_G.FName, key_name, _G.EFindName.FNAME_Add)
        if ok_add and fn_add ~= nil then
            return fn_add
        end
    end
    local ok, fname = pcall(_G.FName, key_name)
    if ok and fname ~= nil then
        return fname
    end
    return nil
end

function input_manager.build_gamepad_fkey(key_name)
    local fname = make_fname(key_name)
    if fname == nil then
        return nil
    end
    return { KeyName = fname }
end

local function poll_gamepad_once()
    if state.stopped or not state.cfg or not state.cfg.gamepad_key or state.cfg.gamepad_key == "" then
        return
    end

    local pc = get_local_player_controller()
    if not pc then
        state.prev_gamepad_down = false
        return
    end

    if not state.cached_gamepad_fkey then
        state.cached_gamepad_fkey = input_manager.build_gamepad_fkey(state.cfg.gamepad_key)
        if not state.cached_gamepad_fkey then
            if not state.gamepad_error_logged then
                state.gamepad_error_logged = true
                logger.warn("无法构造手柄 FKey '%s' (FName=%s)，手柄热键检测暂不可用",
                    tostring(state.cfg.gamepad_key), type(_G.FName))
            end
            return
        end
    end

    local ok, is_down = pcall(function()
        return pc:IsInputKeyDown(state.cached_gamepad_fkey)
    end)

    if not ok then
        -- 地图切换导致旧 PlayerController 失效时清理缓存
        state.cached_pc = nil
        if not state.gamepad_error_logged then
            state.gamepad_error_logged = true
            logger.warn(
                "读取手柄按键 '%s' 状态失败（若使用 Steam Input，请检查是否已透传原生手柄输入）: %s",
                tostring(state.cfg.gamepad_key),
                tostring(is_down)
            )
        end
        return
    end

    if not state.gamepad_ready_logged then
        state.gamepad_ready_logged = true
        logger.info("手柄按键轮询已就绪: %s (PlayerController 正常响应 IsInputKeyDown)", tostring(state.cfg.gamepad_key))
    end

    input_manager.process_gamepad_state(is_down == true)
end

local function schedule_gamepad_poll()
    if state.stopped then
        return
    end
    if type(_G.ExecuteWithDelay) ~= "function" or type(_G.ExecuteInGameThread) ~= "function" then
        return
    end

    local interval = constants.INPUT.GAMEPAD_POLL_INTERVAL_MS or 33
    ExecuteWithDelay(interval, function()
        if state.stopped then
            return
        end
        if not state.poll_in_flight then
            state.poll_in_flight = true
            ExecuteInGameThread(function()
                pcall(poll_gamepad_once)
                state.poll_in_flight = false
            end)
        end
        schedule_gamepad_poll()
    end)
end

local function register_keyboard_hotkey(kb_key)
    if not kb_key or kb_key == "" then
        logger.info("键盘语言切换热键已禁用（keyboard_key 为空）")
        return false
    end

    if type(_G.RegisterKeyBind) ~= "function" or type(_G.Key) ~= "table" then
        logger.debug("当前非 UE4SS 运行时，跳过键盘 RegisterKeyBind 注册")
        return false
    end

    local key_code = _G.Key[kb_key]
    if key_code == nil then
        logger.warn("未在 UE4SS Key 枚举中找到键盘按键 '%s'，跳过键盘热键注册", tostring(kb_key))
        return false
    end

    local ok, err = pcall(function()
        RegisterKeyBind(key_code, function()
            if state.stopped then
                return
            end
            if type(_G.ExecuteInGameThread) == "function" then
                ExecuteInGameThread(function()
                    input_manager.handle_trigger("keyboard")
                end)
            else
                input_manager.handle_trigger("keyboard")
            end
        end)
    end)

    if not ok then
        logger.error("注册键盘快捷键 '%s' 失败: %s", tostring(kb_key), tostring(err))
        return false
    end

    logger.info("已注册键盘切换快捷键: %s (防抖=%dms, 设置菜单冲突保护=%s)",
        kb_key,
        tonumber(state.cfg.debounce_ms) or 200,
        tostring(state.cfg.ignore_keyboard_in_setting_menu == true)
    )
    return true
end

--- 初始化并启动键鼠与手柄热键监听（幂等，避免重复注册）
function input_manager.start(cfg, on_toggle)
    state.cfg = cfg
    state.on_toggle = on_toggle
    state.stopped = false

    if state.started then
        logger.debug("input_manager 已启动，仅刷新配置引用")
        state.cached_gamepad_fkey = nil
        return true
    end

    state.started = true
    register_keyboard_hotkey(cfg.keyboard_key)

    if cfg.gamepad_key and cfg.gamepad_key ~= "" then
        logger.info("已启用手柄切换快捷键轮询: %s (周期=%dms)",
            cfg.gamepad_key,
            constants.INPUT.GAMEPAD_POLL_INTERVAL_MS
        )
        schedule_gamepad_poll()
    else
        logger.info("手柄语言切换热键已禁用（gamepad_key 为空）")
    end

    return true
end

function input_manager.stop()
    state.stopped = true
end

return input_manager
