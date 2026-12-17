--
-- 非战斗加速（单机赶路用）
--
-- 思路：不进 spell_template、不碰 DBC，直接改服务端速度值。
-- 注意：SetSpeed 写的是 Unit::m_speed_rate；死亡/释放灵魂/复活时，核心的
-- 幽灵光环 8326、暗夜精灵灵魂状态 20584 的施加与移除会调用 UpdateSpeed()，
-- 按光环重新计算并把 m_speed_rate 覆盖回 1.0（或幽灵速度）。所以：
--   1. 玩家存活期间由 PlayerTick 每跳校正；
--   2. 复活事件 on_resurrect 里立即强制重发一次速度包（覆盖直接复活时
--      服务端 rate 仍是旧值、但客户端已被死亡重置的情况）；
--   3. 对玩家必须用 forced=true 发送 SMSG_FORCE_RUN/SWIM_SPEED_CHANGE，
--      与核心光环改速走同一条带 order counter / ACK 的路径，避免客户端不生效。
--
-- 依赖 player_tick.lua 提供的 PlayerTick 模块（50ms 一跳）
--
-- 速度类型：0 走 / 1 跑 / 2 倒退 / 3 游泳 / 4 游泳倒退
--

local CFG = {
    enabled  = true,
    outRun   = 2.5,   -- 非战斗跑速 250%
    outSwim  = 3.0,   -- 非战斗泳速 300%
    inRun    = 1.0,   -- 战斗跑速
    inSwim   = 1.0,   -- 战斗泳速
    skipMounted = false, -- true = 骑坐骑时不干预
    verbose  = true,  -- 状态切换时打印
}

local RUN, SWIM = 1, 3

local lastState = {}   -- guid -> "combat" / "peace"

-- 设置单个速度类型；返回是否实际下发了设置
local function setSpeed(player, mtype, target, forceResend)
    if player:GetSpeed(mtype) ~= target then
        player:SetSpeed(mtype, target, true)  -- forced=true：发 FORCE_*_SPEED_CHANGE，客户端必定生效
        return true
    end
    -- 服务端 rate 已经是目标值，但客户端可能因死亡/复活被重置；
    -- SetSpeedRate 仅在数值变化时发包，这里先设临时值再设回目标值强制重发。
    if forceResend and target ~= 1.0 then
        player:SetSpeed(mtype, 1.0, true)
        player:SetSpeed(mtype, target, true)
        return true
    end
    return false
end

local function apply(player, inCombat, forceResend)
    local run, swim
    if inCombat then
        run, swim = CFG.inRun, CFG.inSwim
    else
        run, swim = CFG.outRun, CFG.outSwim
    end

    -- 只在值不对（或复活强制重发）时才设，避免每 50ms 发一次速度包
    setSpeed(player, RUN, run, forceResend)
    setSpeed(player, SWIM, swim, forceResend)
end

local function onTick(player, step)
    if not CFG.enabled then return end
    if not player:IsAlive() then return end
    if CFG.skipMounted and player:IsMounted() then return end

    local guid = player:GetGUIDLow()
    local inCombat = player:IsInCombat()
    local want = inCombat and "combat" or "peace"

    if lastState[guid] ~= want then
        lastState[guid] = want
        if CFG.verbose then
            print(string.format("[Speed] %s 进入%s，跑速 %.1f 泳速 %.1f",
                player:GetName(), inCombat and "战斗" or "非战斗", 
                inCombat and CFG.inRun or CFG.outRun,
                inCombat and CFG.inSwim or CFG.outSwim))
        end
    end

    -- 每跳都校正一次（GetSpeed 是纯读，只有不一致才发包）
    apply(player, inCombat, false)
end

-- 复活时立即重新应用速度：
--   * 释放灵魂后复活：核心移除 8326/20584 光环时会把 m_speed_rate 重置为 1.0，
--     这里不等下一跳直接设回 2.5/3.0；
--   * 未释放灵魂被直接复活：服务端 rate 可能仍是 2.5/3.0，但客户端速度已被死亡
--     重置，此时 forceResend 会强制重发 FORCE 速度包。
local function onResurrect(player)
    if not CFG.enabled or not player or not player:IsAlive() then return end
    local guid = player:GetGUIDLow()
    lastState[guid] = nil
    local inCombat = player:IsInCombat()
    apply(player, inCombat, true)
    if CFG.verbose then
        print(string.format("[Speed] %s 复活，重新应用速度：跑速 %.1f 泳速 %.1f",
            player:GetName(),
            inCombat and CFG.inRun or CFG.outRun,
            inCombat and CFG.inSwim or CFG.outSwim))
    end
end

local EV_RESURRECT = events and events.player and events.player.on_resurrect
if EV_RESURRECT then
    RegisterPlayerEvent(EV_RESURRECT, function(event, player)
        onResurrect(player)
    end)
end

-- 注册到统一的 tick 调度器。
-- Eluna 扫脚本目录时用的是 directory_iterator，没有排序，加载顺序不可控，
-- 所以这里不能假设 player_tick.lua 已经加载过。拿不到就等下一次 world update 再试。
local registered = false

local function tryRegister()
    if registered then return true end
    if not PlayerTick then return false end
    PlayerTick.Register(onTick)
    registered = true
    print(string.format("[Speed] 非战斗加速已启用：跑速 %.0f%% / 泳速 %.0f%%，战斗恢复 %.0f%%",
        CFG.outRun * 100, CFG.outSwim * 100, CFG.inRun * 100))
    return true
end

if not tryRegister() then
    local EV_WAIT = events and events.server and events.server.on_world_update
    if EV_WAIT then
        RegisterServerEvent(EV_WAIT, function()
            tryRegister()
        end)
    else
        print("[Speed] 注册失败：PlayerTick 未加载且没有 on_world_update")
    end
end

-- ---------- 调试入口 ----------

_G.SpeedCfg = CFG

--- 临时开关：SpeedToggle()
_G.SpeedToggle = function()
    CFG.enabled = not CFG.enabled
    print("[Speed] " .. (CFG.enabled and "已开启" or "已关闭"))
    return CFG.enabled
end

--- 查看当前速度：SpeedShow(player)
_G.SpeedShow = function(player)
    if not player then return nil end
    return string.format("跑=%.2f 泳=%.2f 战斗=%s 骑乘=%s",
        player:GetSpeed(RUN), player:GetSpeed(SWIM),
        tostring(player:IsInCombat()), tostring(player:IsMounted()))
end
