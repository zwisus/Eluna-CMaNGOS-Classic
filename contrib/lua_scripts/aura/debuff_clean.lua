--
-- DebuffClean —— 自动清除玩家/宠物身上的负面光环
--
-- 为什么是「遍历候选集」这种笨办法：
--   1.12 版 Eluna 没有任何枚举单位光环的接口（无 GetAuras / GetAuraByIndex /
--   GetAuraCount），也没有按驱散类型批量移除的接口，只有 RemoveAura(spellId)。
--   所以只能预先算好「哪些法术是负面光环」，再逐个 HasAura 判断。
--
-- 关于筛选条件（重要）：
--   TARGET_UNIT_ENEMY      = 6   敌人 —— 这是 debuff 的正确来源
--   TARGET_LOCATION_CASTER_SRC = 22  施法者坐标 —— 地面 AOE，不是友方单位
--   网上常见的写法是 IN (6,22)，但那是照搬高版本枚举（高版本 22 另有含义）。
--   1.12 里这 478 条地面 AOE 的光环只会落在敌人身上，玩家身上不会出现，
--   保留它们对覆盖面零收益，却可能误伤「自身增益 + 坐标效果」组合的法术。
--   因此默认只用 6，需要时把 includeLocationTargets 打开。
--
-- 性能：
--   候选集约 1500 条，每条一次 HasAura。2 秒一轮，单人数千次调用/秒，
--   对单机服完全可接受；但不能跟着 50ms 跑，那是 20 倍开销。
--

local CFG = {
    interval              = 2000,   -- 检查间隔（ms）
    includeLocationTargets = false, -- 是否把目标类型 22 也纳入
    cleanPet              = true,   -- 同时清理宠物
    skipDead              = true,   -- 尸体不用清
}

local M = {}

M.Spells = {}       -- [spellId] = true
M.Count = 0

--- 启动加载（只在 world 状态执行一次）
function M.Load()
    if not WorldDBQuery then
        return false
    end

    local targets = CFG.includeLocationTargets and "(6,22)" or "(6)"

    local sql = [[
        SELECT Id FROM spell_template
        WHERE
        (EffectImplicitTargetA1 IN ]] .. targets .. [[ AND EffectApplyAuraName1 <> 0)
        OR (EffectImplicitTargetA2 IN ]] .. targets .. [[ AND EffectApplyAuraName2 <> 0)
        OR (EffectImplicitTargetA3 IN ]] .. targets .. [[ AND EffectApplyAuraName3 <> 0)
    ]]

    local query = WorldDBQuery(sql)
    if not query then
        print("[DebuffClean] 查询失败")
        return false
    end

    M.Spells = {}
    local n = 0
    repeat
        local spellId = query:GetUInt32(0)
        if spellId and spellId > 0 then
            M.Spells[spellId] = true
            n = n + 1
        end
    until not query:NextRow()

    M.Count = n
    print(string.format("[DebuffClean] 已载入 %d 条负面光环，间隔 %d ms", n, CFG.interval))

    return n > 0
end

--- 清除单个单位身上的所有已登记负面光环
-- @return number 实际移除数量
function M.RemoveFrom(unit)
    if not unit then
        return 0
    end

    local removed = 0
    for spellId in pairs(M.Spells) do
        if unit:HasAura(spellId) then
            unit:RemoveAura(spellId)
            removed = removed + 1
        end
    end
    return removed
end

--- tick 回调
function M.Update(player)
    if not player or not player:IsInWorld() then
        return
    end

    if CFG.skipDead and player:IsDead() then
        return
    end

    M.RemoveFrom(player)

    if CFG.cleanPet and Pet and Pet.GetMyPet then
        local pet = Pet.GetMyPet(player)
        if pet then
            M.RemoveFrom(pet)
        end
    end
end

-- 启动即加载
M.Load()

-- 只在 world 状态注册 tick（map 状态没有 GetPlayersInWorld，tick 也不在那里跑）
local isWorld = pcall(GetPlayersInWorld)

if isWorld then
    local registered = false
    local function tryRegister()
        if registered or not PlayerTick then
            return false
        end
        PlayerTick.Register(M.Update, CFG.interval)
        registered = true
        return true
    end

    if not tryRegister() then
        local EV_WAIT = events and events.server and events.server.on_world_update
        if EV_WAIT then
            RegisterServerEvent(EV_WAIT, function()
                tryRegister()
            end)
        end
    end
end

_G.DebuffClean = M
return M
