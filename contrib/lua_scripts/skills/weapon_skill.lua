--
-- 自动学习本职业的武器熟练 + 护甲熟练
--
-- 1.12 角色创建时只给 2~3 个武器技能（战士也只给 3 个），其余要跑训练师。
-- 护甲更隐蔽：战士/圣骑士创建时只有锁甲，40 级的板甲要自己去找训练师学；
-- 猎人/萨满创建时只有皮甲，40 级的锁甲同理。不补的话 40 级后的奖励穿不上。
--
-- 只学"本职业本来就能用"的，不越界。
-- 技能数值上限由 mangosd.conf 的 AlwaysMaxSkillForLevel 控制，配合使用。
--

-- 武器技能 spell id（1.12）
local AXE_1H, AXE_2H     = 196, 197
local MACE_1H, MACE_2H   = 198, 199
local POLEARM            = 200
local SWORD_1H, SWORD_2H = 201, 202
local STAFF              = 227
local BOW, GUN           = 264, 266
local DAGGER             = 1180
local THROWN             = 2567
local WAND               = 5009
local CROSSBOW           = 5011
local FIST               = 15590

-- 护甲技能 spell id
local CLOTH, LEATHER     = 9078, 9077
local MAIL, PLATE        = 8737, 750
local SHIELD             = 9116

-- 武器：无等级要求，一次给全
local WEAPON_SPELLS = {
    -- 战士：斧锤剑单双手 + 长柄 + 匕首 + 拳套 + 弓枪弩投掷
    [1]  = { AXE_1H, AXE_2H, MACE_1H, MACE_2H, POLEARM, SWORD_1H, SWORD_2H,
             DAGGER, FIST, BOW, GUN, CROSSBOW, THROWN },
    -- 圣骑士：锤剑
    [2]  = { MACE_1H, MACE_2H, SWORD_1H, SWORD_2H },
    -- 猎人：斧剑单双手 + 长柄 + 法杖 + 匕首 + 拳套 + 弓枪弩投掷
    [3]  = { AXE_1H, AXE_2H, POLEARM, SWORD_1H, SWORD_2H, STAFF,
             DAGGER, FIST, BOW, GUN, CROSSBOW, THROWN },
    -- 盗贼：单手锤 + 单手剑 + 匕首 + 拳套 + 弓枪弩投掷
    [4]  = { MACE_1H, SWORD_1H, DAGGER, FIST, BOW, GUN, CROSSBOW, THROWN },
    -- 牧师：单手锤 + 法杖 + 匕首 + 魔杖
    [5]  = { MACE_1H, STAFF, DAGGER, WAND },
    -- 萨满：单手斧 + 单手锤 + 双手锤 + 法杖 + 匕首 + 拳套
    [7]  = { AXE_1H, MACE_1H, MACE_2H, STAFF, DAGGER, FIST },
    -- 法师 / 术士：单手剑 + 法杖 + 匕首 + 魔杖
    [8]  = { SWORD_1H, STAFF, DAGGER, WAND },
    [9]  = { SWORD_1H, STAFF, DAGGER, WAND },
    -- 德鲁伊：单手锤 + 双手锤 + 长柄 + 法杖 + 匕首 + 拳套
    [11] = { MACE_1H, MACE_2H, POLEARM, STAFF, DAGGER, FIST },
}

-- 护甲：{ spell, 需要等级 }，按 1.12 的香草节奏
local ARMOR_SPELLS = {
    [1]  = { { CLOTH, 0 }, { LEATHER, 0 }, { MAIL, 0 }, { SHIELD, 0 }, { PLATE, 40 } },  -- 战士
    [2]  = { { CLOTH, 0 }, { LEATHER, 0 }, { MAIL, 0 }, { SHIELD, 0 }, { PLATE, 40 } },  -- 圣骑士
    [3]  = { { CLOTH, 0 }, { LEATHER, 0 }, { MAIL, 40 } },                               -- 猎人
    [4]  = { { CLOTH, 0 }, { LEATHER, 0 } },                                             -- 盗贼
    [5]  = { { CLOTH, 0 } },                                                             -- 牧师
    [7]  = { { CLOTH, 0 }, { LEATHER, 0 }, { MAIL, 40 }, { SHIELD, 0 } },                 -- 萨满
    [8]  = { { CLOTH, 0 } },                                                             -- 法师
    [9]  = { { CLOTH, 0 } },                                                             -- 术士
    [11] = { { CLOTH, 0 }, { LEATHER, 0 } },                                             -- 德鲁伊
}

local function grant(player, quiet)
    local class = player:GetClass()
    local level = player:GetLevel()
    local n = 0

    for _, id in ipairs(WEAPON_SPELLS[class] or {}) do
        if not player:HasSpell(id) then
            player:LearnSpell(id)
            n = n + 1
        end
    end

    for _, pair in ipairs(ARMOR_SPELLS[class] or {}) do
        local id, need = pair[1], pair[2]
        if level >= need and not player:HasSpell(id) then
            player:LearnSpell(id)
            n = n + 1
        end
    end

    if n > 0 and not quiet then
        print(string.format("[Skill] %s 补学 %d 项熟练（等级 %d）", player:GetName(), n, level))
    end
    return n
end

local EV_LOGIN = events and events.player and events.player.on_login
if EV_LOGIN then
    RegisterPlayerEvent(EV_LOGIN, function(event, player)
        if player then grant(player) end
    end)
end

-- 升级时再检查一次（40 级补板甲/锁甲）
-- 注意：这版 Eluna 没有 on_level_up，升级事件叫 on_level_change
local EV_LEVEL_UP = events and events.player and events.player.on_level_change
if EV_LEVEL_UP then
    RegisterPlayerEvent(EV_LEVEL_UP, function(event, player)
        if player then grant(player) end
    end)
else
    print("[Skill] 取不到 events.player.on_level_change，升级时不会补护甲（登录时会补）")
end

-- 重载脚本时对已在线玩家补一次（登录事件不会重放）
local done = false
local EV_UPDATE = events and events.server and events.server.on_world_update
if EV_UPDATE then
    RegisterServerEvent(EV_UPDATE, function(event, diff)
        if done then return end
        local ok, players = pcall(GetPlayersInWorld)
        if not ok or not players or #players == 0 then return end
        done = true
        for i = 1, #players do
            grant(players[i])
        end
    end)
end

print("[Skill] 武器/护甲熟练自动学习已启用")
