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
    hooks_registered = false,
    cfg = nil,
    on_toggle = nil,
    last_trigger_ms = nil,
    prev_gamepad_down = false,
    poll_in_flight = false,
    gamepad_loop_handle = nil,
    gamepad_error_logged = false,
    gamepad_ready_logged = false,
    cached_pc = nil,
    cached_gamepad_fkey = nil,
    clock_fn = nil,
    setting_menu_checker = nil,
    setting_widgets_provider = nil,
    player_controllers_provider = nil,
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

function input_manager.set_setting_widgets_provider(fn)
    state.setting_widgets_provider = fn
end

function input_manager.set_player_controllers_provider(fn)
    state.player_controllers_provider = fn
end

function input_manager.invalidate_player_controller_cache()
    state.cached_pc = nil
    state.prev_gamepad_down = false
end

function input_manager.reset_state()
    state.started = false
    state.stopped = false
    state.hooks_registered = false
    state.cfg = nil
    state.on_toggle = nil
    state.last_trigger_ms = nil
    state.prev_gamepad_down = false
    state.poll_in_flight = false
    state.gamepad_loop_handle = nil
    state.gamepad_error_logged = false
    state.gamepad_ready_logged = false
    state.cached_pc = nil
    state.cached_gamepad_fkey = nil
    state.clock_fn = nil
    state.setting_menu_checker = nil
    state.setting_widgets_provider = nil
    state.player_controllers_provider = nil
end

local function is_widget_actually_visible(w)
    if not is_valid_uobj(w) then
        return false
    end
    local ok_fn, fn = pcall(function() return w:GetFullName() end)
    if ok_fn and type(fn) == "string" and (fn:match("^[^ ]+ /Game/") or fn:match("Default__")) then
        return false
    end

    local in_vp = false
    pcall(function()
        if w.IsInViewport then
            in_vp = w:IsInViewport() == true
        end
    end)
    if not in_vp then
        return false
    end

    -- 必须同时满足实际可见（排除已关闭但仍缓存为 Collapsed=1 / Hidden=2 的 WB_Setting 实例）
    local visible = true
    pcall(function()
        if w.IsVisible then
            visible = w:IsVisible() == true
        end
    end)
    if not visible then
        return false
    end

    local vis_enum = nil
    pcall(function()
        if w.GetVisibility then
            vis_enum = w:GetVisibility()
        end
    end)
    if vis_enum == 1 or vis_enum == 2 then
        return false
    end

    return true
end

--- 检测系统设置菜单是否处于实际打开且可见状态（主检 IsSettingMenuOpen，辅检视口内可见的 WB_Setting）
function input_manager.is_setting_menu_active()
    if type(state.setting_menu_checker) == "function" then
        return state.setting_menu_checker() == true
    end

    if language_bridge.is_setting_menu_open() then
        return true
    end

    local widgets = nil
    if type(state.setting_widgets_provider) == "function" then
        widgets = state.setting_widgets_provider()
    elseif type(_G.FindAllOf) == "function" then
        local ok, found = pcall(_G.FindAllOf, constants.CLASSES.SETTING_MENU_WIDGET)
        if ok then widgets = found end
    end

    if widgets then
        for _, w in ipairs(widgets) do
            if is_widget_actually_visible(w) then
                return true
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

local function is_usable_player_controller(pc)
    if not is_valid_uobj(pc) then
        return false, false
    end
    local ok_fn, fn = pcall(function() return pc:GetFullName() end)
    if ok_fn and type(fn) == "string" and fn:match("Default__") then
        return false, false
    end

    local is_local = true
    pcall(function()
        if pc.IsLocalPlayerController then
            is_local = pc:IsLocalPlayerController() == true
        end
    end)
    if not is_local then
        return false, false
    end

    local has_input = false
    pcall(function()
        if pc.PlayerInput ~= nil then
            has_input = is_valid_uobj(pc.PlayerInput)
        end
    end)
    return true, has_input
end

function input_manager.get_local_player_controller()
    -- 稳态快路径：已缓存的本地 PlayerController 若仍有效则直接返回（避免每 33ms 重复反射查询属性）；
    -- 跨地图 LoadMap、新建 PlayerController 或 IsInputKeyDown 异常时会自动清缓存触发重扫。
    if state.cached_pc ~= nil then
        if is_valid_uobj(state.cached_pc) then
            return state.cached_pc
        end
        state.cached_pc = nil
    end

    local pcs = nil
    if type(state.player_controllers_provider) == "function" then
        pcs = state.player_controllers_provider()
    elseif type(_G.FindAllOf) == "function" then
        local ok, found = pcall(_G.FindAllOf, constants.CLASSES.PLAYER_CONTROLLER_CLASS)
        if ok then pcs = found end
    end

    if pcs then
        -- 反向遍历优先选取最新关卡（LoadMap 后新创建的）且拥有有效 PlayerInput 的本地 PlayerController
        local fallback_pc = nil
        for i = #pcs, 1, -1 do
            local pc = pcs[i]
            local usable, has_input = is_usable_player_controller(pc)
            if usable then
                if has_input then
                    state.cached_pc = pc
                    return pc
                elseif not fallback_pc then
                    fallback_pc = pc
                end
            end
        end
        if fallback_pc then
            -- 尚未绑定 PlayerInput 的兜底控制器不锁死缓存，下轮轮询自动重新检测
            return fallback_pc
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

    local pc = input_manager.get_local_player_controller()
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

local function schedule_gamepad_poll_legacy()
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
        schedule_gamepad_poll_legacy()
    end)
end

local function start_gamepad_poll_loop()
    if state.stopped then
        return
    end

    local interval = constants.INPUT.GAMEPAD_POLL_INTERVAL_MS or 33
    -- 优先使用 UE4SS v4 原生游戏线程定时循环，杜绝跨线程 ExecuteWithDelay -> ExecuteInGameThread 并发写 Lua 栈导致闪退
    if type(_G.LoopInGameThreadWithDelay) == "function" then
        local ok, handle = pcall(_G.LoopInGameThreadWithDelay, interval, function()
            if state.stopped then
                if state.gamepad_loop_handle ~= nil and type(_G.CancelDelayedAction) == "function" then
                    pcall(_G.CancelDelayedAction, state.gamepad_loop_handle)
                    state.gamepad_loop_handle = nil
                end
                return
            end
            pcall(poll_gamepad_once)
        end)
        if ok then
            state.gamepad_loop_handle = handle
            return
        end
        logger.warn("LoopInGameThreadWithDelay 启动手柄轮询失败，回退至兼容模式: %s", tostring(handle))
    end

    schedule_gamepad_poll_legacy()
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

    -- 跨地图（LoadMap）或新 PlayerController 创建时自动清理旧缓存，防止切图后失效
    if not state.hooks_registered then
        state.hooks_registered = true
        if type(_G.NotifyOnNewObject) == "function" then
            pcall(function()
                _G.NotifyOnNewObject("/Script/Engine.PlayerController", function()
                    input_manager.invalidate_player_controller_cache()
                end)
            end)
        end
        if type(_G.RegisterLoadMapPostHook) == "function" then
            pcall(function()
                _G.RegisterLoadMapPostHook(function()
                    input_manager.invalidate_player_controller_cache()
                    logger.debug("检测到 LoadMap 切图完成，已刷新 PlayerController 缓存")
                end)
            end)
        end
    end

    register_keyboard_hotkey(cfg.keyboard_key)

    if cfg.gamepad_key and cfg.gamepad_key ~= "" then
        logger.info("已启用手柄切换快捷键轮询: %s (周期=%dms)",
            cfg.gamepad_key,
            constants.INPUT.GAMEPAD_POLL_INTERVAL_MS
        )
        start_gamepad_poll_loop()
    else
        logger.info("手柄语言切换热键已禁用（gamepad_key 为空）")
    end

    return true
end

function input_manager.stop()
    state.stopped = true
    if state.gamepad_loop_handle ~= nil and type(_G.CancelDelayedAction) == "function" then
        pcall(_G.CancelDelayedAction, state.gamepad_loop_handle)
        state.gamepad_loop_handle = nil
    end
end

return input_manager
