--
-- PetUnlock —— 非猎人/术士职业解锁宠物
--
-- 原 AllClass.lua 里真正有效的只有「登录时学召唤法术」这一条，
-- 移动速度交给 movement/speed.lua，全机制免疫那段是注释掉的核弹级作弊，一并去掉。
--
-- on_login 触发时玩家不一定已经进世界，所以带一个短重试。
--

local CFG = {
    unlockSpell    = 7107,   -- Summon Wolfguard Worg
    excludeClasses = {
        [3] = true,          -- Hunter，自带宠物
        [9] = true,          -- Warlock，自带宠物
    },
}

local M = {}

--- 给单个玩家补上召唤法术
function M.Apply(player)
    if not player or not player:IsInWorld() then
        return false
    end

    local classId = player:GetClass()
    if CFG.excludeClasses[classId] then
        return true
    end

    if not player:HasSpell(CFG.unlockSpell) then
        player:LearnSpell(CFG.unlockSpell)
    end

    return true
end

local EV_LOGIN = events and events.player and events.player.on_login
if EV_LOGIN then
    RegisterPlayerEvent(EV_LOGIN, function(event, player)
        if not player then
            return
        end

        if M.Apply(player) then
            return
        end

        -- 还没进世界，稍后重试几次
        player:RegisterEvent(function(_, _, _, p)
            M.Apply(p)
        end, 500, 5)
    end)
end

_G.PetUnlock = M
return M
