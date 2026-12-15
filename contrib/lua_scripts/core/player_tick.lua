--
-- PlayerTick —— 公共玩家 tick 模块
--
-- 用法：
--   local id = PlayerTick.Register(function(player, step)
--       -- step = 本回调实际经过的毫秒数
--   end, 500)                        -- 可选：该回调的执行间隔（ms），默认 50
--   PlayerTick.Unregister(id)
--
-- 说明：
--   * 世界主循环 WORLD_SLEEP_CONST = 50，50ms 是能做到的最高精度
--   * 第二个参数让每个回调自带节流，重活（遍历 DB 候选集、扫范围生物）
--     不必跟着 50ms 空转。不传则保持 50ms，老调用方无需改动
--   * Eluna 是 multistate（每个 map 一个 Lua state），
--     GetPlayersInWorld 只在 world 状态（map = -1）可用。
--     本模块只在 world 状态建立循环，其他状态 Register 返回 nil，不会报错
--   * 每个回调都用 pcall 包起来，单个脚本出错不会拖垮整个 tick
--

local M = {}
M.INTERVAL = 50          -- 基础 tick，毫秒

local isWorld = pcall(GetPlayersInWorld)   -- 能调到 GetPlayersInWorld，是判断 world 状态的可靠方式

local callbacks = {}     -- [id] = { fn = function, interval = number, acc = number }
local nextId = 0
local acc = 0

--- 注册一个回调
-- @param fn function(player, step)
-- @param interval number|nil 该回调的执行间隔（ms），默认 M.INTERVAL，小于基础 tick 时按基础 tick
-- @return number|nil 句柄，用于注销
function M.Register(fn, interval)
    if not isWorld then
        return nil
    end
    if type(fn) ~= "function" then
        return nil
    end

    interval = tonumber(interval) or M.INTERVAL
    if interval < M.INTERVAL then
        interval = M.INTERVAL
    end

    nextId = nextId + 1
    callbacks[nextId] = { fn = fn, interval = interval, acc = 0 }
    print(string.format("[PlayerTick] 注册回调 #%d，间隔 %d ms", nextId, interval))
    return nextId
end

--- 注销回调
function M.Unregister(id)
    if id then
        callbacks[id] = nil
    end
end

--- 当前已注册的回调数量
function M.Count()
    local n = 0
    for _ in pairs(callbacks) do
        n = n + 1
    end
    return n
end

if isWorld then
    local EV = events and events.server and events.server.on_world_update
    if not EV then
        print("[PlayerTick] 致命错误：取不到 events.server.on_world_update")
    else
        RegisterServerEvent(EV, function(event, diff)
            acc = acc + (tonumber(diff) or 0)
            if acc < M.INTERVAL then
                return
            end

            local step = acc      -- 用累加值，避免 50ms 取整造成长期漂移
            acc = 0

            local players = GetPlayersInWorld()
            if #players == 0 then
                return
            end

            for id, cb in pairs(callbacks) do
                cb.acc = cb.acc + step
                if cb.acc >= cb.interval then
                    local cbStep = cb.acc
                    cb.acc = 0

                    for i = 1, #players do
                        local ok, err = pcall(cb.fn, players[i], cbStep)
                        if not ok then
                            print(string.format("[PlayerTick] 回调 #%d 出错: %s", id, tostring(err)))
                        end
                    end
                end
            end
        end)

        print(string.format("[PlayerTick] 已启动，基础间隔 %d ms", M.INTERVAL))
    end
end

_G.PlayerTick = M
return M
