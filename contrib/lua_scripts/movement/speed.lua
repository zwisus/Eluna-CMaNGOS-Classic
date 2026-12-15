--
-- 非战斗加速（单机赶路用）
--
-- 思路：不进 spell_template、不碰 DBC，直接改服务端速度值。
-- 实测 CMaNGOS 的 SetSpeed 直接写 Unit::m_speedRate，光环重算不会冲掉它，
-- 所以只需要在战斗状态切换时改一次，外加定期校正即可。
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

local function apply(player, inCombat)
    local run, swim
    if inCombat then
        run, swim = CFG.inRun, CFG.inSwim
    else
        run, swim = CFG.outRun, CFG.outSwim
    end

    -- 只在值不对时才设，避免每 50ms 发一次速度包
    if player:GetSpeed(RUN) ~= run then
        player:SetSpeed(RUN, run)
    end
    if player:GetSpeed(SWIM) ~= swim then
        player:SetSpeed(SWIM, swim)
    end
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
    apply(player, inCombat)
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
