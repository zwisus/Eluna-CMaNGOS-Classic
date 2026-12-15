--
-- PetCombat —— 宠物自动攻击与仇恨管理
--
-- 关于 CastCustomSpell 的目标参数：
--   传 0 表示不给显式目标，法术会按自身的 EffectImplicitTarget 解析，
--   攻击类法术（TARGET_UNIT_ENEMY）会落到施法者的当前受害者身上，行为正确。
--   所以这里保持原样传 0，不要改成显式目标。
--
-- 优化：仇恨扫描半径从 100 码收到 40 码。100 码会把半个区域都拉进来，
--   宠物一进场就变群嘲。40 码足够覆盖近战范围加一圈。
--

local CFG = {
    attackCd       = 2,      -- 攻击间隔（秒）
    threatRange    = 40,     -- 仇恨扫描半径
    threatCd       = 2,      -- 仇恨刷新间隔（秒）
    attackSpell    = 5568,   -- Trample
    lifestealSpell = 20810,  -- Vampiric Aura
    damageDivisor  = 5,      -- 伤害 = 玩家五维总和 / N
}

local M = {}

local function ready(player, key, cd)
    if not Cd then
        return true
    end
    return not Cd.Check(player, key, cd)
end

--- 宠物对当前目标出手
function M.CastOnTarget(player, pet)
    if not pet then
        return
    end

    if not player:IsInCombat() or not pet:IsInCombat() then
        return
    end

    if not Pet.CanSummon(player) then
        return
    end

    if not ready(player, "pet_attack", CFG.attackCd) then
        return
    end

    local damage = math.floor(Pet.GetStatsSum(player) / CFG.damageDivisor)
    if damage <= 0 then
        return
    end

    pet:CastCustomSpell(0, CFG.attackSpell, true, damage, 0, 0)
    pet:CastCustomSpell(pet, CFG.lifestealSpell, true, damage * 2, 0, 0)
end

--- 把周围进入战斗的敌人仇恨拉到宠物身上
function M.ManageAOEThreat(player, pet)
    if not pet then
        return
    end

    if not Pet.CanSummon(player) then
        return
    end

    if not ready(player, "pet_threat", CFG.threatCd) then
        return
    end

    local units = pet:GetUnfriendlyUnitsInRange(CFG.threatRange)
    if not units then
        return
    end

    for i = 1, #units do
        local creature = units[i]:ToCreature()
        if creature and not creature:IsDead() and creature:IsInCombat() then
            creature:AddThreat(pet, creature:GetMaxHealth())
        end
    end
end

--- tick 回调
function M.Update(player)
    if not player or not player:IsInWorld() then
        return
    end

    local class = player:GetClass()
    if class == 3 or class == 9 then
        return
    end

    local pet = Pet.GetMyPet(player)
    if not pet then
        return
    end

    M.CastOnTarget(player, pet)
    M.ManageAOEThreat(player, pet)
end

-- 只在 world 状态注册 tick（map 状态没有 GetPlayersInWorld，tick 也不在那里跑）
local isWorld = pcall(GetPlayersInWorld)

if isWorld then
    local registered = false
    local function tryRegister()
        if registered or not PlayerTick then
            return false
        end
        PlayerTick.Register(M.Update, CFG.attackCd * 1000)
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

_G.PetCombat = M
return M
