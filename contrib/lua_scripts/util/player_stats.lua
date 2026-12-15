--
-- PlayerStats —— 玩家战斗属性读取
--
-- 纯查询库，不注册任何事件，不产生副作用。
--
-- 关于字段偏移（1.12）：
--   OBJECT_END = 0x06，Eluna 的 GetFloatValue/GetInt32Value 收的是「绝对下标」
--   UNIT_FIELD_BASEATTACKTIME = 0x78 + 6 = 0x7E
--   UNIT_FIELD_MINDAMAGE      = 0x80 + 6 = 0x86
--   UNIT_FIELD_MAXDAMAGE      = 0x81 + 6 = 0x87
--   UNIT_FIELD_ATTACK_POWER   = 0x9F + 6 = 0xA5
--

local M = {}

local UNIT_FIELD_BASEATTACKTIME  = 0x7E
local UNIT_FIELD_MINDAMAGE       = 0x86
local UNIT_FIELD_MAXDAMAGE       = 0x87
local UNIT_FIELD_ATTACK_POWER    = 0xA5

--- 攻击速度（秒）
function M.GetAttackSpeed(player)
    if not player then
        return 0
    end
    local ms = player:GetFloatValue(UNIT_FIELD_BASEATTACKTIME)
    if not ms or ms <= 0 then
        return 0
    end
    return ms / 1000
end

--- 最小伤害
function M.GetMinDamage(player)
    if not player then
        return 0
    end
    return player:GetFloatValue(UNIT_FIELD_MINDAMAGE) or 0
end

--- 最大伤害
function M.GetMaxDamage(player)
    if not player then
        return 0
    end
    return player:GetFloatValue(UNIT_FIELD_MAXDAMAGE) or 0
end

--- 平均伤害
function M.GetAverageDamage(player)
    return (M.GetMinDamage(player) + M.GetMaxDamage(player)) / 2
end

--- 每秒伤害
function M.GetDPS(player)
    if not player then
        return 0
    end
    local speed = M.GetAttackSpeed(player)
    if speed <= 0 then
        return 0
    end
    return M.GetAverageDamage(player) / speed
end

--- 攻击强度
function M.GetAttackPower(player)
    if not player then
        return 0
    end
    return player:GetInt32Value(UNIT_FIELD_ATTACK_POWER) or 0
end

--- 一次取全
function M.GetAll(player)
    if not player then
        return nil
    end
    return {
        MinDamage     = M.GetMinDamage(player),
        MaxDamage     = M.GetMaxDamage(player),
        AverageDamage = M.GetAverageDamage(player),
        AttackSpeed   = M.GetAttackSpeed(player),
        DPS           = M.GetDPS(player),
        AttackPower   = M.GetAttackPower(player),
    }
end

--- 打印到服务端控制台（调试用）
function M.Debug(player)
    if not player then
        return
    end
    local s = M.GetAll(player)
    print("====================")
    print("PLAYER      :", player:GetName())
    print("MIN DAMAGE  :", s.MinDamage)
    print("MAX DAMAGE  :", s.MaxDamage)
    print("AVG DAMAGE  :", s.AverageDamage)
    print("SPEED (sec) :", s.AttackSpeed)
    print("DPS         :", s.DPS)
    print("ATTACKPOWER :", s.AttackPower)
    print("====================")
end

_G.PlayerStats = M
return M
