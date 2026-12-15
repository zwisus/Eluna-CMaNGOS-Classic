--
-- PetCore —— 宠物生命周期 / 血量 / 光环
--
-- 关键优化：
--   * CanSummon 原本每 tick 扫一次 100 码内所有生物，现在缓存 3 秒
--     并且只扫活着的（GetCreaturesInRange 的 dead 参数默认是 1，含尸体，很浪费）
--   * ManageHealth 按 guid 缓存目标血量，避免每 tick 重设
--

local CFG = {
    scanRange       = 60,        -- 判定「附近有精英」的半径
    canSummonTTL    = 3,         -- CanSummon 结果缓存秒数
    healthPerLevel  = 2,         -- 宠物最大生命 = level * level * N
    interval        = 500,       -- tick 间隔
    auraInterval    = 500,
}

local M = {}

-- 宠物光环配置
-- value 可以是数字，也可以是 function(player) 动态计算
local AURAS = {
    -- 次级移动速度：跑速 / 泳速
    { spell = 24090, v1 = 150, v2 = 200, v3 = 0 },

    -- 邪恶之盾
    { spell = 8909,  v1 = -20, v2 = 100000, v3 = 100000 },

    -- 荆棘：伤害随玩家属性总和走
    { spell = 467,   v1 = function(player) return math.floor(M.GetStatsSum(player) / 5) end,
                     v2 = 0, v3 = 0 },
}

local canSummonCache = {}   -- [guidLow] = { ok = bool, t = 秒 }
local healthCache    = {}   -- [petGuidLow] = 已设置过的最大生命

--- 取玩家当前宠物
--
-- 1.12 版 Eluna 没有 GetPet()，RemovePet/SummonPet 也是 METHOD_REG_NONE（未实现），
-- 只能「拿 guid 再回查对象」这一条路：
--   GetPetGUID() 推的是 ObjectGuid（userdata），Map:GetWorldObject() 收的也是 ObjectGuid，
--   类型闭环。内部走 Map 的 objectsStore 索引查找，不是网格扫描，开销可以忽略。
--
-- 注意：GetPetGUID 永远返回一个 ObjectGuid（没宠物时是全零），不会返回 nil；
-- 而 ObjectGuid 是纯 userdata，没有任何方法（无 IsEmpty/GetLow），
-- 所以判空只能靠 GetWorldObject 的结果。不要写 guid == 0，那永远为假。
--
-- 坑：宠物刚消失（被打死、被解散、跨地图）时，objectsStore 里可能还留着一个
-- 已失效的指针，GetWorldObject 会把它交出来，之后任何方法调用都报
-- "pointer to nonexisting (invalidated) object"。所以必须再试调一次做存活校验。
local function isValidObject(obj)
    if not obj then
        return false
    end
    local ok = pcall(function() return obj:GetEntry() end)
    return ok
end

function M.GetMyPet(player)
    if not player then
        return nil
    end

    local map = player:GetMap()
    if not map then
        return nil
    end

    local ok, pet = pcall(function() return map:GetWorldObject(player:GetPetGUID()) end)
    if not ok or not isValidObject(pet) then
        return nil
    end

    return pet
end

--- 玩家五维总和
function M.GetStatsSum(player)
    if not player then
        return 0
    end
    local sum = 0
    for i = 0, 4 do
        sum = sum + (player:GetStat(i) or 0)
    end
    return sum
end

--- 当前区域是否允许带宠物
-- 地下城一律允许；野外要求附近有精英/稀有/BOSS
function M.CanSummon(player)
    if not player then
        return false
    end

    local guid = player:GetGUIDLow()
    local now = GetGameTime()
    local cached = canSummonCache[guid]
    if cached and (now - cached.t) < CFG.canSummonTTL then
        return cached.ok
    end

    local ok = false

    local map = player:GetMap()
    if map and map:IsDungeon() then
        ok = true
    else
        -- dead = 0：只要活着的
        local creatures = player:GetCreaturesInRange(CFG.scanRange, 0, 0, 0)
        if creatures then
            for i = 1, #creatures do
                local creature = creatures[i]
                if creature and creature:IsAlive() then
                    local rank = creature:GetRank()
                    if rank and rank > 0 then
                        ok = true
                        break
                    end
                end
            end
        end
    end

    canSummonCache[guid] = { ok = ok, t = now }
    return ok
end

--- 按等级重设宠物血量，保持当前血量百分比
function M.ManageHealth(player, pet)
    if not pet then
        return
    end

    local level = pet:GetLevel() or 1
    local target = level * level * CFG.healthPerLevel

    local petGuid = pet:GetGUIDLow()
    if healthCache[petGuid] == target then
        return
    end

    local oldMax = pet:GetMaxHealth() or 0
    local oldHp  = pet:GetHealth() or 0

    local pct = 1
    if oldMax > 0 then
        pct = oldHp / oldMax
    end

    pet:SetMaxHealth(target)
    pet:SetHealth(math.floor(target * pct))

    healthCache[petGuid] = target
end

--- 给宠物补光环
function M.ManageAura(player, pet)
    if not pet then
        return
    end

    for i = 1, #AURAS do
        local aura = AURAS[i]
        if not pet:HasAura(aura.spell) then
            local v1 = aura.v1
            local v2 = aura.v2
            local v3 = aura.v3

            if type(v1) == "function" then v1 = v1(player) end
            if type(v2) == "function" then v2 = v2(player) end
            if type(v3) == "function" then v3 = v3(player) end

            pet:CastCustomSpell(pet, aura.spell, true, v1 or 0, v2 or 0, v3 or 0)
        end
    end
end

--- 区域不允许时把宠物收回去（只在非战斗时执行，避免战斗中被硬拔）
function M.UpdateCheck(player, pet)
    if not pet then
        return
    end

    if M.CanSummon(player) then
        return
    end

    if player:IsInCombat() then
        return
    end

    healthCache[pet:GetGUIDLow()] = nil
    pet:DespawnOrUnsummon()
    player:SendBroadcastMessage("|cffffcc00[宠物]|r 当前区域无法维持宠物。")
end

--- tick 回调
function M.Update(player)
    if not player or not player:IsInWorld() then
        return
    end

    -- 猎人和术士有自己的宠物系统，不接管
    local class = player:GetClass()
    if class == 3 or class == 9 then
        return
    end

    local pet = M.GetMyPet(player)
    if not pet then
        return
    end

    M.UpdateCheck(player, pet)
    M.ManageHealth(player, pet)
    M.ManageAura(player, pet)
end

--- 玩家登出时清缓存
local EV_LOGOUT = events and events.player and events.player.on_logout
if EV_LOGOUT then
    RegisterPlayerEvent(EV_LOGOUT, function(event, player)
        if player then
            canSummonCache[player:GetGUIDLow()] = nil
        end
    end)
end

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

_G.Pet = M
return M
