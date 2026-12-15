--
-- ItemAffix —— 物品词条（多词条绿字 + 实际装备效果）服务端脚本
--
-- 依赖 C++ 补丁（见 tools/cpp/custom_data/）：
--   Item:GetCustomData() / Item:SetCustomData(uint32)
--   数据保存在 classiccharacters.item_custom_data 表（item_guid, custom_data），
--   不改动 item_instance 等原有表结构。
--   该值在内存里复用 ITEM_FIELD_PROPERTY_SEED（即物品链接第 4 段 suffixFactor），
--   所以本人链接 / 可见装备字段 / 邮件 / 拍卖 / 交易都会自动带上这个词条掩码。
--
-- ============ 多词条存储（掩码） ============
--   一件物品的 customData 是一个 32 位掩码：每个词条定义占一个 bit（0..31），
--   同一件物品可以同时挂多个词条（最多 32 个）。
--     1001 -> bit 0 -> 掩码 1
--     1002 -> bit 1 -> 掩码 2
--     1003 -> bit 2 -> 掩码 4
--     同时挂 1001 + 1002 -> 掩码 3
--   新增词条时必须给它一个不重复的 bit（0..31），bit 一旦定下不要改，
--   否则已存在于物品上的掩码会错位（等价于换了词条）。
--   当前已用满 bit 0..31（词条 id 1001..1032）。要再加新词条需要先腾 bit。
--
-- ============ 如何新增 / 修改词条 ============
--   1. 在下面 AFFIXES 表里加一项（id 唯一正整数，bit 唯一 0..31）：
--        [1033] = {
--            bit = 3,                                    -- 0..31，决定掩码里的哪一位
--            lines = { "装备： 生命值提高 100 点。" },     -- 客户端 tooltip 绿字（服务端自动在最后一行追加 [ID:1033]）
--            effects = {                                 -- 装备后真正生效的效果（见下面两种写法）
--                { stat = "health", value = 100 },       -- 属性修正，stat 取值见 UNIT_MOD 表
--                { stat = "health", value = 10, mod = 3 }, -- 百分比修正，mod 见下
--                { aura = 28118 },                       -- 光环修正（暴击/命中/躲闪等，填隐藏被动法术 id）
--            },
--        },
--   2. effects 表达不了的复杂逻辑，写自定义回调（可以只用回调、不用 effects）：
--        on_equip   = function(player, item, slot, id) ... end   -- 装备时执行
--        on_unequip = function(player, item, slot, id) ... end   -- 卸下时执行（必须和 on_equip 对称地撤销）
--   3. 部署：把本文件放到 ~/cmangos/bin/lua_scripts/item/affix.lua，
--      服务器控制台执行 .reload eluna（或游戏内 GM 输入 .reload eluna），
--      客户端执行 /iaf reload 清掉词条文本缓存。
--   4. 给物品挂词条：客户端悬停物品后输入
--        /iaf add <id>     追加一个词条（保留已有词条）
--        /iaf remove <id>  移除一个词条
--        /iaf set <id>     替换为单个词条（清掉其它词条）
--        /iaf clear        清空全部词条
--      其它服务端 Lua 脚本可调用 ItemAffix.Add/Remove/Set/Clear(item, id)。
--
-- ============ effects 的两种写法 ============
--   A) 属性修正：{ stat = "...", value = 数字, mod = 0..3 }
--      Eluna 只有 Unit:AddFlatStatModifier(statType, modType, value, apply) 和
--      Unit:AddPctStatModifier(statType, pctType, value)，第一个参数实际是 mangos 的 UnitMods 索引：
--      mod 取值：
--        0（默认） BASE_VALUE  基础值  —— 生命/法力/五维/护甲/抗性常用
--        1         TOTAL_VALUE 总值    —— 攻强 / 武器伤害必须用这个（BASE_VALUE 会被 UpdateAttackPowerAndDamage 覆盖），
--                                       攻强的 TOTAL_VALUE 还会同步客户端攻强附魔字段，面板能直接看到
--        2         BASE_PCT    基础值百分比（只乘基础部分）
--        3         TOTAL_PCT   总值百分比（乘最终总值，词条里的「提高 X%」用这个）
--      注意：AddPctStatModifier 没有 apply 参数，内部是乘法 (100+x)/100，
--      撤销时本脚本自动传入 -100*x/(100+x)，正好乘回 100/(100+x)，不会残留。
--
--   B) 光环修正：{ aura = spellId }
--      暴击 / 命中 / 躲闪 / 招架 / 格挡 / 法术暴击 / 法伤 / 治疗 这些属性没有 UnitMods，
--      只能挂「隐藏被动 + 无限持续」的光环法术（AddAura / RemoveAura）。
--      选法术的要求：spell_template 里 Effect1=6（APPLY_AURA）、Attributes 含 0x40（被动）、
--      DurationIndex=21（无限），且不要选玩家能学到的天赋 / 真实物品在用的法术 id，
--      因为 RemoveAura 内部是 RemoveAurasDueToSpell，会清掉该法术的所有实例。
--      当前选用的都是「未被任何物品使用、不在天赋/技能线里」的隐藏被动法术。
--      被动光环可叠加：同一词条挂两件装备就 AddAura 两次；数量每次按已装备物品重新同步（幂等），
--      死亡清光环后复活时也会自动补回。
--
-- ============ 效果什么时候生效 / 撤销 ============
--   * 装备物品（PLAYER_EVENT_ON_EQUIP，地图状态）：按物品当前掩码加所有词条的 effects / 调 on_equip
--   * 卸下物品（ITEM_EVENT_ON_UNEQUIP，按物品 entry 动态注册，地图状态）：撤所有词条效果 / 调 on_unequip
--   * 登录（PLAYER_EVENT_ON_LOGIN，world 状态）：给身上已装备的词条物品重新加一遍
--     （属性修正只在内存里，下线自动消失，所以登录必须补）
--   * 复活（PLAYER_EVENT_ON_RESURRECT，地图状态）：重新同步光环类词条（死亡会清掉非死亡持久光环）
--   * 装备状态下增删 / 清空词条（/iaf add/remove/set/clear、ItemAffix.*）：按旧掩码和新掩码做差，
--     只撤掉被删的词条效果、只加上新增的词条效果
--   * 死亡 / 换装 / 背包移动不影响属性修正：修正挂在 Player 对象上，只有卸下 / 删词条 / 下线才会去掉
--   * .reload eluna 时在线玩家身上已有的修正保留（不会重复加），脚本重载后会给在线玩家补注册卸下钩子
--
-- ============ 注意 ============
--   * 词条文本不要包含 "|"（客户端 SendAddonMessage 会截断/报错），尽量也不要包含 ";"。
--   * 旧版单 id 数据（custom_data = 1001/1002/1003）需要迁移成掩码 1/2/4：
--       UPDATE classiccharacters.item_custom_data SET custom_data = CASE custom_data
--         WHEN 1001 THEN 1 WHEN 1002 THEN 2 WHEN 1003 THEN 4 ELSE custom_data END;
--

-- Eluna 事件常量（数值与 hooks/Hooks.h 一致；Eluna 只提供 events.<category>.<name> 表，没有裸全局常量）
local PACKET_EVENT_ON_PACKET_RECEIVE = 5
local PLAYER_EVENT_ON_LOGIN = 3
local PLAYER_EVENT_ON_LOGOUT = 4
local PLAYER_EVENT_ON_EQUIP = 29
local PLAYER_EVENT_ON_MAP_CHANGE = 28
local PLAYER_EVENT_ON_RESURRECT = 36
local ITEM_EVENT_ON_UNEQUIP = 8

local CFG = {
    enabled = true,
    debug = true,
    prefix = "IAF",
    queryPrefix = "#IAF#",
    replyChannel = 6,         -- CHAT_MSG_WHISPER：与 Eluna SendAddonMessage 的 1.12 包结构一致
    allowSetWithoutGM = true, -- true = 任何玩家都能用 /iaf 命令测试；正式服可改 false（需要 GM）
}

-- ============ 效果属性表 ============
-- 底层调用的是 Eluna 的 Unit:AddFlatStatModifier / Unit:AddPctStatModifier，
-- 它的第一个参数实际是 mangos 的 UnitMods 索引（UNIT_MOD_STAT_START=0），
-- 0..4 是五维，5 之后是生命/法力/护甲/抗性/攻强等，mangos 这个枚举顺序固定：
--   STRENGTH=0, AGILITY=1, STAMINA=2, INTELLECT=3, SPIRIT=4, HEALTH=5, MANA=6,
--   RAGE=7, FOCUS=8, ENERGY=9, HAPPINESS=10, ARMOR=11,
--   RES_HOLY=12, RES_FIRE=13, RES_NATURE=14, RES_FROST=15, RES_SHADOW=16, RES_ARCANE=17,
--   ATTACK_POWER=18, ATTACK_POWER_RANGED=19, DAMAGE_MAINHAND=20, DAMAGE_OFFHAND=21, DAMAGE_RANGED=22
local UNIT_MOD = {
    str = 0, strength = 0,
    agi = 1, agility = 1,
    sta = 2, stamina = 2,
    int = 3, intellect = 3,
    spi = 4, spirit = 4,
    health = 5, hp = 5, maxhealth = 5,
    mana = 6, mp = 6, maxmana = 6,
    rage = 7, focus = 8, energy = 9, happiness = 10,
    armor = 11,
    res_holy = 12, res_fire = 13, res_nature = 14, res_frost = 15, res_shadow = 16, res_arcane = 17,
    ap = 18, attack_power = 18,
    rap = 19, ranged_ap = 19,
    dmg_main = 20, dmg_off = 21, dmg_ranged = 22,
}

-- 词条定义表：id（正整数）-> 定义
--   bit        = 掩码位（0..31，必填且唯一；决定该词条在 customData 掩码里的位置）
--   lines      = { "绿字第一行", "绿字第二行", ... }（服务端在最后一行末尾追加 [ID:xxx]）
--   effects    = { { stat = "health", value = 100, mod = 0 }, { aura = 28118 }, ... }（可选，装备生效）
--   on_equip   = function(player, item, slot, id) ... end   -- 可选，装备时回调
--   on_unequip = function(player, item, slot, id) ... end   -- 可选，卸下时回调
--
-- 词条一览（id / bit / 效果）：
--   1001 bit0  生命值 +100
--   1002 bit1  力量 +15
--   1003 bit2  耐力 +10、护甲 +50、法力值 +100
--   1004 bit3  敏捷 +15
--   1005 bit4  智力 +15
--   1006 bit5  精神 +15
--   1007 bit6  耐力 +15
--   1008 bit7  法力值 +150
--   1009 bit8  护甲 +150
--   1010 bit9  所有属性 +10
--   1011 bit10 攻击强度 +30
--   1012 bit11 远程攻击强度 +30
--   1013 bit12 武器伤害 +5
--   1014 bit13 所有抗性 +10
--   1015 bit14 火焰/冰霜/自然抗性 +15
--   1016 bit15 暗影/奥术/神圣抗性 +15
--   1017 bit16 生命值上限 +10%
--   1018 bit17 法力值上限 +10%
--   1019 bit18 所有属性 +5%
--   1020 bit19 护甲 +20%
--   1021 bit20 攻击强度 +10%
--   1022 bit21 武器伤害 +10%
--   1023 bit22 所有抗性 +10%
--   1024 bit23 暴击率 +1%            （光环 28118）
--   1025 bit24 命中率 +4%            （光环 15467）
--   1026 bit25 躲闪率 +1%            （光环 25071）
--   1027 bit26 招架率 +3%            （光环 13668）
--   1028 bit27 格挡率 +2%            （光环 21471）
--   1029 bit28 法术暴击率 +2%        （光环 29159）
--   1030 bit29 法术伤害 +4            （光环 9394）
--   1031 bit30 治疗效果 +7            （光环 7677）
--   1032 bit31 躲闪率 +3%            （光环 13671）
local AFFIXES = {
    [1001] = {
        bit = 0,
        lines = {
            "装备： 生命值提高 100 点。",
        },
        effects = {
            { stat = "health", value = 100 },
        },
    },
    [1002] = {
        bit = 1,
        lines = {
            "装备： 力量提高 15 点。",
        },
        effects = {
            { stat = "str", value = 15 },
        },
    },
    [1003] = {
        bit = 2,
        lines = {
            "装备： 耐力提高 10 点，护甲提高 50 点。",
            "装备： 法力值提高 100 点。",
        },
        effects = {
            { stat = "sta", value = 10 },
            { stat = "armor", value = 50 },
            { stat = "mana", value = 100 },
        },
    },
    [1004] = {
        bit = 3,
        lines = {
            "装备： 敏捷提高 15 点。",
        },
        effects = {
            { stat = "agi", value = 15 },
        },
    },
    [1005] = {
        bit = 4,
        lines = {
            "装备： 智力提高 15 点。",
        },
        effects = {
            { stat = "int", value = 15 },
        },
    },
    [1006] = {
        bit = 5,
        lines = {
            "装备： 精神提高 15 点。",
        },
        effects = {
            { stat = "spi", value = 15 },
        },
    },
    [1007] = {
        bit = 6,
        lines = {
            "装备： 耐力提高 15 点。",
        },
        effects = {
            { stat = "sta", value = 15 },
        },
    },
    [1008] = {
        bit = 7,
        lines = {
            "装备： 法力值提高 150 点。",
        },
        effects = {
            { stat = "mana", value = 150 },
        },
    },
    [1009] = {
        bit = 8,
        lines = {
            "装备： 护甲提高 150 点。",
        },
        effects = {
            { stat = "armor", value = 150 },
        },
    },
    [1010] = {
        bit = 9,
        lines = {
            "装备： 所有属性提高 10 点。",
        },
        effects = {
            { stat = "str", value = 10 },
            { stat = "agi", value = 10 },
            { stat = "sta", value = 10 },
            { stat = "int", value = 10 },
            { stat = "spi", value = 10 },
        },
    },
    [1011] = {
        bit = 10,
        lines = {
            "装备： 攻击强度提高 30 点。",
        },
        effects = {
            { stat = "ap", value = 30, mod = 1 },
        },
    },
    [1012] = {
        bit = 11,
        lines = {
            "装备： 远程攻击强度提高 30 点。",
        },
        effects = {
            { stat = "rap", value = 30, mod = 1 },
        },
    },
    [1013] = {
        bit = 12,
        lines = {
            "装备： 武器伤害提高 5 点。",
        },
        effects = {
            { stat = "dmg_main", value = 5, mod = 1 },
            { stat = "dmg_off", value = 5, mod = 1 },
            { stat = "dmg_ranged", value = 5, mod = 1 },
        },
    },
    [1014] = {
        bit = 13,
        lines = {
            "装备： 所有抗性提高 10 点。",
        },
        effects = {
            { stat = "res_holy", value = 10 },
            { stat = "res_fire", value = 10 },
            { stat = "res_nature", value = 10 },
            { stat = "res_frost", value = 10 },
            { stat = "res_shadow", value = 10 },
            { stat = "res_arcane", value = 10 },
        },
    },
    [1015] = {
        bit = 14,
        lines = {
            "装备： 火焰、冰霜和自然抗性提高 15 点。",
        },
        effects = {
            { stat = "res_fire", value = 15 },
            { stat = "res_frost", value = 15 },
            { stat = "res_nature", value = 15 },
        },
    },
    [1016] = {
        bit = 15,
        lines = {
            "装备： 暗影、奥术和神圣抗性提高 15 点。",
        },
        effects = {
            { stat = "res_shadow", value = 15 },
            { stat = "res_arcane", value = 15 },
            { stat = "res_holy", value = 15 },
        },
    },
    [1017] = {
        bit = 16,
        lines = {
            "装备： 生命值上限提高 10%。",
        },
        effects = {
            { stat = "health", value = 10, mod = 3 },
        },
    },
    [1018] = {
        bit = 17,
        lines = {
            "装备： 法力值上限提高 10%。",
        },
        effects = {
            { stat = "mana", value = 10, mod = 3 },
        },
    },
    [1019] = {
        bit = 18,
        lines = {
            "装备： 所有属性提高 5%。",
        },
        effects = {
            { stat = "str", value = 5, mod = 3 },
            { stat = "agi", value = 5, mod = 3 },
            { stat = "sta", value = 5, mod = 3 },
            { stat = "int", value = 5, mod = 3 },
            { stat = "spi", value = 5, mod = 3 },
        },
    },
    [1020] = {
        bit = 19,
        lines = {
            "装备： 护甲提高 20%。",
        },
        effects = {
            { stat = "armor", value = 20, mod = 3 },
        },
    },
    [1021] = {
        bit = 20,
        lines = {
            "装备： 攻击强度提高 10%。",
        },
        effects = {
            { stat = "ap", value = 10, mod = 3 },
        },
    },
    [1022] = {
        bit = 21,
        lines = {
            "装备： 武器伤害提高 10%。",
        },
        effects = {
            { stat = "dmg_main", value = 10, mod = 3 },
            { stat = "dmg_off", value = 10, mod = 3 },
            { stat = "dmg_ranged", value = 10, mod = 3 },
        },
    },
    [1023] = {
        bit = 22,
        lines = {
            "装备： 所有抗性提高 10%。",
        },
        effects = {
            { stat = "res_holy", value = 10, mod = 3 },
            { stat = "res_fire", value = 10, mod = 3 },
            { stat = "res_nature", value = 10, mod = 3 },
            { stat = "res_frost", value = 10, mod = 3 },
            { stat = "res_shadow", value = 10, mod = 3 },
            { stat = "res_arcane", value = 10, mod = 3 },
        },
    },
    [1024] = {
        bit = 23,
        lines = {
            "装备： 暴击率提高 1%。",
        },
        effects = {
            { aura = 28118 }, -- PvP Armor Increased Critical 1：隐藏被动，+1% 暴击（aura 52）
        },
    },
    [1025] = {
        bit = 24,
        lines = {
            "装备： 命中率提高 4%。",
        },
        effects = {
            { aura = 15467 }, -- Increased Hit Chance 4：隐藏被动，+4% 命中（aura 54）
        },
    },
    [1026] = {
        bit = 25,
        lines = {
            "装备： 躲闪率提高 1%。",
        },
        effects = {
            { aura = 25071 }, -- Dodge：隐藏被动，+1% 躲闪（aura 49）
        },
    },
    [1027] = {
        bit = 26,
        lines = {
            "装备： 招架率提高 3%。",
        },
        effects = {
            { aura = 13668 }, -- Increased Parry 3：隐藏被动，+3% 招架（aura 47）
        },
    },
    [1028] = {
        bit = 27,
        lines = {
            "装备： 格挡率提高 2%。",
        },
        effects = {
            { aura = 21471 }, -- Increased Block 2：隐藏被动，+2% 格挡（aura 51）
        },
    },
    [1029] = {
        bit = 28,
        lines = {
            "装备： 法术暴击率提高 2%。",
        },
        effects = {
            { aura = 29159 }, -- Increased Critical 2 Spells：隐藏被动，+2% 法术暴击（aura 57）
        },
    },
    [1030] = {
        bit = 29,
        lines = {
            "装备： 法术伤害提高 4 点。",
        },
        effects = {
            { aura = 9394 }, -- Increase Spell Dam 4：隐藏被动，+4 全系法术伤害（aura 13, misc 126）
        },
    },
    [1031] = {
        bit = 30,
        lines = {
            "装备： 治疗效果提高 7 点。",
        },
        effects = {
            { aura = 7677 }, -- Increase Healing 7：隐藏被动，+7 治疗效果（aura 135）
        },
    },
    [1032] = {
        bit = 31,
        lines = {
            "装备： 躲闪率提高 3%。",
        },
        effects = {
            { aura = 13671 }, -- Increased Dodge 3：隐藏被动，+3% 躲闪（aura 49）
        },
    },
}

-- ============ 掩码索引 ============
local DEFS_BY_BIT = {}   -- 按 bit 升序：{ id, bit, mask, def }
local ID_TO_MASK = {}    -- id -> 掩码位值（1, 2, 4, ...）

local function has_bit(mask, bitValue)
    if not mask or mask <= 0 or not bitValue or bitValue <= 0 then return false end
    return math.floor(mask / bitValue) % 2 == 1
end

local function build_index()
    local list = {}
    local used = {}
    for id, def in pairs(AFFIXES) do
        local b = tonumber(def.bit)
        if not b or b < 0 or b > 31 or b ~= math.floor(b) then
            print("[ItemAffix] warning: affix " .. tostring(id) .. " missing/invalid bit (need 0..31), skipped")
        elseif used[b] then
            print("[ItemAffix] warning: affix " .. tostring(id) .. " bit " .. tostring(b) .. " already used by " .. tostring(used[b]) .. ", skipped")
        else
            used[b] = id
            local entry = { id = id, bit = b, mask = 2 ^ b, def = def }
            list[#list + 1] = entry
            ID_TO_MASK[id] = entry.mask
        end
    end
    table.sort(list, function(a, b) return a.bit < b.bit end)
    for i = 1, #list do
        DEFS_BY_BIT[i] = list[i]
    end
end
build_index()

local function id_to_mask(id)
    return ID_TO_MASK[tonumber(id) or 0]
end

-- 把掩码展开成词条条目列表（按 bit 升序）
local function expand_mask(mask)
    local out = {}
    mask = tonumber(mask) or 0
    if mask <= 0 then return out end
    for i = 1, #DEFS_BY_BIT do
        local e = DEFS_BY_BIT[i]
        if has_bit(mask, e.mask) then
            out[#out + 1] = e
        end
    end
    return out
end

local function mask_to_ids(mask)
    local out = {}
    local entries = expand_mask(mask)
    for i = 1, #entries do
        out[#out + 1] = entries[i].id
    end
    return out
end

local function log(fmt, ...)
    if not CFG.debug then return end
    print("[ItemAffix] " .. string.format(fmt, ...))
end

local function split(str, sep)
    local t = {}
    local pattern = "([^" .. sep .. "]+)"
    for m in string.gmatch(str, pattern) do
        t[#t + 1] = m
    end
    return t
end

local function item_custom_id(item)
    if not item then return 0 end
    local ok, id = pcall(function() return item:GetCustomData() end)
    if ok and type(id) == "number" then
        return math.floor(id)
    end
    return 0
end

local function item_desc(item)
    if not item then return "nil" end
    local ok, entry = pcall(function() return item:GetItemId() end)
    local ok2, guid = pcall(function() return item:GetGUIDLow() end)
    return string.format("entry=%s guid=%s", tostring(ok and entry or "?"), tostring(ok2 and guid or "?"))
end

local function send_addon(player, text)
    if CFG.debug then
        print("[ItemAffix] -> " .. tostring(text))
    end
    player:SendAddonMessage(CFG.prefix, text, CFG.replyChannel, player)
end

-- 按掩码把该物品所有词条的绿字拼成扁平列表（每个词条最后一行末尾带 [ID:xxx]）
local function reply_affix(player, token, mask)
    token = tonumber(token) or 0
    mask = math.floor(tonumber(mask) or 0)
    if mask <= 0 then
        send_addon(player, string.format("N;%d;0", token))
        return
    end

    local lines = {}
    local entries = expand_mask(mask)
    for i = 1, #entries do
        local e = entries[i]
        local def = e.def
        if def and def.lines and #def.lines > 0 then
            local n = #def.lines
            for j = 1, n do
                local text = def.lines[j]
                if j == n then
                    text = text .. "  [ID:" .. tostring(e.id) .. "]"
                end
                lines[#lines + 1] = text
            end
        end
    end

    local total = #lines
    if total == 0 then
        send_addon(player, string.format("N;%d;0", token))
        return
    end
    for i = 1, total do
        send_addon(player, string.format("A;%d;%d;%d;%d;%s", token, mask, i, total, lines[i]))
    end
end

-- ============ 词条效果（装备生效 / 卸下撤销） ============

-- 已生效记录：playerGuid:itemGuid -> 词条掩码
-- 仅用于装备/登录事件去重（防止重复加减），卸下时按物品当前掩码撤销
local applied = {}

local function item_key(player, item)
    local ok1, pg = pcall(function() return player:GetGUIDLow() end)
    local ok2, ig = pcall(function() return item:GetGUIDLow() end)
    if not ok1 or not ok2 then return nil end
    return tostring(pg) .. ":" .. tostring(ig)
end

-- 单条属性修正（apply=true 加，false 撤）
local function apply_stat_effect(player, eff, apply)
    local idx = UNIT_MOD[eff.stat]
    if not idx then
        print("[ItemAffix] unknown effect stat: " .. tostring(eff.stat))
        return
    end
    local value = tonumber(eff.value) or 0
    local mod = eff.mod or 0

    if mod == 2 or mod == 3 then
        -- 百分比：AddPctStatModifier(statType, pctType, value)，没有 apply 参数
        --   内部是乘法：m *= (100+amount)/100，所以撤销时传 -100*x/(100+x) 正好乘回 1
        if value <= -100 then
            print("[ItemAffix] invalid pct value " .. tostring(value) .. " (stat=" .. tostring(eff.stat) .. ")")
            return
        end
        local pctType = (mod == 2) and 0 or 1   -- 0 = BASE_PCT，非 0 = TOTAL_PCT
        local amount = value
        if not apply then
            amount = -100 * value / (100 + value)
        end
        local ok, err = pcall(function()
            player:AddPctStatModifier(idx, pctType, amount)
        end)
        if not ok then
            print("[ItemAffix] pct effect error (stat=" .. tostring(eff.stat) .. "): " .. tostring(err))
        end
    else
        -- 固定值：AddFlatStatModifier(statType, modType, value, apply)
        --   modType 0 = BASE_VALUE，非 0 = TOTAL_VALUE
        local flatType = (mod == 1) and 1 or 0
        local ok, err = pcall(function()
            player:AddFlatStatModifier(idx, flatType, value, apply and true or false)
        end)
        if not ok then
            print("[ItemAffix] effect error (stat=" .. tostring(eff.stat) .. "): " .. tostring(err))
        end
    end
end

-- ============ 光环类效果（暴击/命中/躲闪/招架/格挡/法暴/法伤/治疗等） ============
-- 这些属性没有 UnitMods，只能挂隐藏被动光环（AddAura / RemoveAura）。
-- 光环数量不单独记状态，每次都按「当前已装备物品的掩码」重新同步（幂等）：
-- 先 RemoveAura 清空，再按件数 AddAura；这样 world / map 两个 Lua 状态各自操作也不会算错。

-- 该掩码里提供 spellId 光环的件数（一个词条的多个 effect 列同一法术也算多次）
local function aura_effects_of_mask(mask, spellId)
    local n = 0
    if not mask or mask <= 0 then return 0 end
    local entries = expand_mask(mask)
    for i = 1, #entries do
        local def = entries[i].def
        if def and def.effects then
            for j = 1, #def.effects do
                if def.effects[j].aura == spellId then
                    n = n + 1
                end
            end
        end
    end
    return n
end

-- 统计玩家已装备物品里能提供 spellId 光环的件数
-- overrideItem + overrideMask：把该装备的掩码临时当作 overrideMask 来算
--   （卸下时物品还在槽里，应传 0；穿在身上改词条时传新掩码）
local function count_aura_sources(player, spellId, overrideItem, overrideMask)
    local overrideGuid = nil
    if overrideItem then
        local ok, g = pcall(function() return overrideItem:GetGUIDLow() end)
        if ok then overrideGuid = g end
    end
    local count = 0
    for slot = 0, 18 do
        local it = player:GetEquippedItemBySlot(slot)
        if it then
            local isOverride = false
            if overrideGuid then
                local ok, g = pcall(function() return it:GetGUIDLow() end)
                if ok and g == overrideGuid then isOverride = true end
            end
            if isOverride then
                count = count + aura_effects_of_mask(overrideMask or 0, spellId)
            else
                count = count + aura_effects_of_mask(item_custom_id(it), spellId)
            end
        end
    end
    return count
end

-- 让玩家身上该光环法术的实例数 = 已装备物品提供的件数
local function reconcile_aura(player, spellId, overrideItem, overrideMask)
    if not player or not spellId then return end
    local want = count_aura_sources(player, spellId, overrideItem, overrideMask)
    local ok, err = pcall(function()
        if player:HasAura(spellId) then
            player:RemoveAura(spellId)
        end
        for _ = 1, want do
            player:AddAura(spellId, player)
        end
    end)
    if not ok then
        print("[ItemAffix] aura sync error (spell=" .. tostring(spellId) .. "): " .. tostring(err))
    end
end

-- 所有词条里用到的光环法术 id（复活时逐个重新同步）
local ALL_AURA_SPELLS = {}
do
    local seen = {}
    for _, def in pairs(AFFIXES) do
        if def.effects then
            for i = 1, #def.effects do
                local sp = def.effects[i].aura
                if sp and not seen[sp] then
                    seen[sp] = true
                    ALL_AURA_SPELLS[#ALL_AURA_SPELLS + 1] = sp
                end
            end
        end
    end
end

local function reconcile_all_auras(player)
    if not player then return end
    for i = 1, #ALL_AURA_SPELLS do
        reconcile_aura(player, ALL_AURA_SPELLS[i])
    end
end

local function apply_effects(player, def, apply, item, overrideMask)
    if not player or not def or not def.effects then return end
    local effects = def.effects
    for i = 1, #effects do
        local eff = effects[i]
        if eff.aura then
            if apply then
                reconcile_aura(player, eff.aura)
            else
                reconcile_aura(player, eff.aura, item, overrideMask or 0)
            end
        else
            apply_stat_effect(player, eff, apply)
        end
    end
end

-- 单个词条条目：apply = true 加效果，false 撤效果（effects + on_equip / on_unequip 回调）
-- overrideMask：仅撤销光环时使用（该物品此刻仍占着槽位时，用这个掩码代替它的当前掩码）
local function apply_entry_effects(player, item, slot, e, apply, overrideMask)
    if not player or not e then return end
    local def = e.def
    apply_effects(player, def, apply, item, overrideMask)
    local fn = apply and def.on_equip or def.on_unequip
    if fn then
        local ok, err = pcall(fn, player, item, slot, e.id)
        if not ok then
            print("[ItemAffix] " .. (apply and "on_equip" or "on_unequip") .. " error (id=" .. tostring(e.id) .. "): " .. tostring(err))
        end
    end
end

-- 按掩码加 / 撤该物品所有词条的效果
local function apply_affix_effects(player, item, slot, mask, apply, overrideMask)
    if not player then return end
    local entries = expand_mask(mask)
    for i = 1, #entries do
        apply_entry_effects(player, item, slot, entries[i], apply, overrideMask)
    end
end

-- 按物品 entry 动态注册 ITEM_EVENT_ON_UNEQUIP（一个 entry 只注册一次）
local unequip_hooks = {}
local function ensure_unequip_hook(item)
    if not item then return end
    local ok, entry = pcall(function() return item:GetItemId() end)
    if not ok or not entry or entry <= 0 then return end
    if unequip_hooks[entry] then return end
    unequip_hooks[entry] = true

    RegisterItemEvent(entry, ITEM_EVENT_ON_UNEQUIP, function(event, player, it, slot)
        if not player or not it then return end
        local key = item_key(player, it)
        if key then applied[key] = nil end
        -- 卸下时按物品当前掩码撤销；掩码为 0 说明词条已清（效果在清词条时已撤过），直接返回
        local mask = item_custom_id(it)
        if mask <= 0 then return end
        -- 注意：此时物品还在槽位里（m_items[slot] 尚未清空），光环同步时把它当作 0 件
        apply_affix_effects(player, it, slot, mask, false, 0)
        log("unequip remove mask=%d (%s) on %s slot=%d", mask, table.concat(mask_to_ids(mask), ","), item_desc(it), slot)
    end)
end

local function on_player_equip(player, item, slot)
    if not player or not item then return end
    -- 所有被装备的物品都注册卸下钩子：这样之后即使给已装备物品加词条，卸下也能正常撤销
    ensure_unequip_hook(item)
    local mask = item_custom_id(item)
    if mask <= 0 then return end
    local key = item_key(player, item)
    if key and applied[key] ~= nil then
        -- 已有记录（重复触发，或世界状态里刚改过词条并已处理效果）：只更新记录，不重复加减
        applied[key] = mask
        return
    end
    apply_affix_effects(player, item, slot, mask, true)
    if key then applied[key] = mask end
    log("equip apply mask=%d (%s) on %s slot=%d", mask, table.concat(mask_to_ids(mask), ","), item_desc(item), slot)
end

local function clear_applied_for(player)
    if not player then return end
    local ok, pg = pcall(function() return player:GetGUIDLow() end)
    if not ok then return end
    local prefix = tostring(pg) .. ":"
    for k in pairs(applied) do
        if string.sub(k, 1, #prefix) == prefix then
            applied[k] = nil
        end
    end
end

local function on_player_login(player)
    if not player then return end
    -- 新会话：先清掉该玩家可能残留的旧记录，再给已装备的词条物品加效果
    clear_applied_for(player)
    for slot = 0, 18 do
        local item = player:GetEquippedItemBySlot(slot)
        if item then
            local mask = item_custom_id(item)
            if mask > 0 then
                apply_affix_effects(player, item, slot, mask, true)
                local key = item_key(player, item)
                if key then applied[key] = mask end
                log("login apply mask=%d (%s) on %s slot=%d", mask, table.concat(mask_to_ids(mask), ","), item_desc(item), slot)
            end
        end
    end
end

-- 地图状态：玩家进入地图（登录 / 切换地图）时，给其身上所有已装备物品注册卸下钩子
-- （属性效果不在这里加：登录时 world 状态已加过，切地图不会丢）
local function on_map_enter(player)
    if not player then return end
    clear_applied_for(player)
    for slot = 0, 18 do
        local item = player:GetEquippedItemBySlot(slot)
        if item then
            ensure_unequip_hook(item)
        end
    end
end

-- 地图状态：复活后重新同步光环类词条（死亡时非死亡持久光环会被清掉）
local function on_player_resurrect(player)
    if not player then return end
    reconcile_all_auras(player)
end

-- 设置物品词条掩码（统一入口）：
--   * 背包里只改数据
--   * 穿在身上则按旧掩码/新掩码做差：只撤被删词条的效果，只加新增词条的效果
local function set_item_affix(item, new_mask)
    if not item then return 0 end
    new_mask = math.floor(tonumber(new_mask) or 0)
    if new_mask < 0 then new_mask = 0 end
    local old_mask = item_custom_id(item)
    if old_mask == new_mask then return old_mask end

    local owner = nil
    local ok, o = pcall(function() return item:GetOwner() end)
    if ok then owner = o end

    local equipped = false
    local slot = 0
    if owner then
        local ok2, eq = pcall(function() return item:IsEquipped() end)
        equipped = (ok2 and eq) and true or false
        if equipped then
            local ok3, s = pcall(function() return item:GetSlot() end)
            slot = (ok3 and tonumber(s)) or 0
        end
    end

    local key = nil
    if owner then key = item_key(owner, item) end

    if equipped and old_mask > 0 then
        local old_entries = expand_mask(old_mask)
        for i = 1, #old_entries do
            local e = old_entries[i]
            if not has_bit(new_mask, e.mask) then
                -- 物品此刻还挂着旧掩码，光环同步要按新掩码算
                apply_entry_effects(owner, item, slot, e, false, new_mask)
            end
        end
        if key then applied[key] = nil end
    end

    item:SetCustomData(new_mask)

    if new_mask > 0 then
        ensure_unequip_hook(item)
        if equipped then
            local new_entries = expand_mask(new_mask)
            for i = 1, #new_entries do
                local e = new_entries[i]
                if not has_bit(old_mask, e.mask) then
                    -- SetCustomData 之后物品当前掩码已是 new_mask，光环同步直接按当前掩码统计
                    apply_entry_effects(owner, item, slot, e, true)
                end
            end
            if key then applied[key] = new_mask end
        end
    end
    return old_mask
end

-- ============ 客户端查询 / 设置协议 ============

-- 客户端槽位编号 -> 服务端槽位（1.12 客户端 API 的编号和服务端 m_items 索引不一致！）
--   装备：客户端 GetInventorySlotInfo / SetInventoryItem 的 slot 是 1..19
--         （1=头, 2=颈, 3=肩, 4=衬衣, 5=胸, 6=腰, 7=腿, 8=脚, 9=腕, 10=手,
--           11=戒1, 12=戒2, 13=饰品1, 14=饰品2, 15=披风, 16=主手, 17=副手, 18=远程, 19=战袍）
--         服务端 EQUIPMENT_SLOT_* 是 0..18（头=0 ... 战袍=18），所以 serverSlot = clientSlot - 1。
--   背包：客户端 SetBagItem(bag, slot)：bag 0=主背包、1..4=装备的包；slot 从 1 开始。
--         服务端：主背包 bag=255(INVENTORY_SLOT_BAG_0)，slot=23..38（= 22 + clientSlot）；
--                 装备的包 bag=19..22（= 18 + clientBag），slot=0 起（= clientSlot - 1）。
local function resolve_bag_item(player, cbag, cslot)
    cbag = tonumber(cbag) or 0
    cslot = tonumber(cslot) or 0
    if cbag == 0 then
        if cslot < 1 or cslot > 16 then return nil end
        return player:GetItemByPos(255, 22 + cslot)
    elseif cbag >= 1 and cbag <= 4 then
        if cslot < 1 then return nil end
        return player:GetItemByPos(18 + cbag, cslot - 1)
    end
    return nil
end

local function resolve_equip_item(player, cslot)
    cslot = tonumber(cslot) or 0
    if cslot < 1 or cslot > 19 then return nil end
    return player:GetEquippedItemBySlot(cslot - 1)
end

local function can_set(player)
    if CFG.allowSetWithoutGM then
        return true
    end
    local ok, gm = pcall(function() return player:IsGM() end)
    return ok and gm
end

local function handle_query(player, payload)
    local parts = split(payload, ";")
    local cmd = parts[1]
    if not cmd then return end
    log("recv %s: %s", tostring(player:GetName()), payload)

    if cmd == "Q" then
        local token = tonumber(parts[2]) or 0
        local kind = parts[3]
        if kind == "I" then
            reply_affix(player, token, tonumber(parts[4]) or 0)
        elseif kind == "S" then
            local item = resolve_bag_item(player, parts[4], parts[5])
            log("  bag bag=%s slot=%s -> %s mask=%d", tostring(parts[4]), tostring(parts[5]), item_desc(item), item_custom_id(item))
            reply_affix(player, token, item_custom_id(item))
        elseif kind == "E" then
            local item = resolve_equip_item(player, parts[4])
            log("  equip slot=%s -> %s mask=%d", tostring(parts[4]), item_desc(item), item_custom_id(item))
            reply_affix(player, token, item_custom_id(item))
        elseif kind == "U" then
            local name = parts[4]
            local slot = tonumber(parts[5]) or 0
            local target = GetPlayerByName(name)
            local mask = 0
            if target then
                local item = resolve_equip_item(target, slot)
                mask = item_custom_id(item)
                log("  unit %s slot=%s -> %s mask=%d", tostring(name), tostring(slot), item_desc(item), mask)
            else
                log("  unit %s not found", tostring(name))
            end
            reply_affix(player, token, mask)
        end
        return
    end

    -- 修改类命令：SET/SETE（替换单个）、ADD/ADDE（追加）、REM/REME（移除）、CLR/CLRE（清空）
    if cmd == "SET" or cmd == "SETE" or cmd == "CLR" or cmd == "CLRE"
        or cmd == "ADD" or cmd == "ADDE" or cmd == "REM" or cmd == "REME" then
        if not can_set(player) then
            send_addon(player, "K;0;0")
            return
        end
        local token = tonumber(parts[2]) or 0
        local is_bag = (cmd == "SET" or cmd == "CLR" or cmd == "ADD" or cmd == "REM")
        local id = 0
        local item = nil
        if is_bag then
            -- SET/CLR/ADD/REM;token;bag;slot[;id]
            item = resolve_bag_item(player, parts[3], parts[4])
            if cmd ~= "CLR" then id = tonumber(parts[5]) or 0 end
        else
            -- SETE/CLRE/ADDE/REME;token;slot[;id]（客户端装备槽 1..19）
            item = resolve_equip_item(player, parts[3])
            if cmd ~= "CLRE" then id = tonumber(parts[4]) or 0 end
        end

        local old_mask = item_custom_id(item)
        local new_mask = old_mask
        if cmd == "CLR" or cmd == "CLRE" then
            new_mask = 0
        else
            local bit = id_to_mask(id)
            if not bit then
                log("warning: unknown affix id %s", tostring(id))
                new_mask = old_mask
            elseif cmd == "SET" or cmd == "SETE" then
                new_mask = bit
            elseif cmd == "ADD" or cmd == "ADDE" then
                new_mask = has_bit(old_mask, bit) and old_mask or (old_mask + bit)
            elseif cmd == "REM" or cmd == "REME" then
                new_mask = has_bit(old_mask, bit) and (old_mask - bit) or old_mask
            end
        end

        if item then
            local old = set_item_affix(item, new_mask)
            log("%s affix=%s mask %d -> %d on %s by %s", cmd, tostring(id), old or 0, new_mask, item_desc(item), player:GetName())
        else
            log("%s failed: item not found (payload=%s)", cmd, payload)
            new_mask = 0
        end
        send_addon(player, string.format("K;%d;%d", token, new_mask))
        return
    end
end

-- 拦截 CMSG_MESSAGECHAT (0x095) 里以 #IAF# 开头的隐藏 SAY 消息
local CMSG_MESSAGECHAT = 0x095
local function on_packet_receive(event, packet, player)
    if not player then return end

    local ok, handled = pcall(function()
        local msgType = packet:ReadULong()
        local lang = packet:ReadULong()
        if msgType ~= 0 then -- 只处理 CHAT_MSG_SAY (0)
            return false
        end
        local msg = packet:ReadString()
        if not msg or msg:sub(1, #CFG.queryPrefix) ~= CFG.queryPrefix then
            return false
        end
        handle_query(player, msg:sub(#CFG.queryPrefix + 1))
        return true
    end)

    if not ok then
        print("[ItemAffix] on_packet_receive error: " .. tostring(handled))
        return
    end
    if handled then
        return false -- 阻止 C++ 默认聊天处理：不广播、不进聊天框
    end
end

-- 对外 API：其他脚本可直接调用
ItemAffix = {
    CFG = CFG,
    Defs = AFFIXES,
    UnitMod = UNIT_MOD,
    AuraSpells = ALL_AURA_SPELLS,
    Get = function(item) return item_custom_id(item) end,          -- 返回掩码
    GetMask = function(item) return item_custom_id(item) end,
    GetIds = function(item) return mask_to_ids(item_custom_id(item)) end,
    IdToMask = function(id) return id_to_mask(id) end,
    Set = function(item, id)
        local bit = id_to_mask(id)
        if not bit then return nil end
        return set_item_affix(item, bit)
    end,
    Add = function(item, id)
        local bit = id_to_mask(id)
        if not bit then return nil end
        local old = item_custom_id(item)
        return set_item_affix(item, has_bit(old, bit) and old or (old + bit))
    end,
    Remove = function(item, id)
        local bit = id_to_mask(id)
        if not bit then return nil end
        local old = item_custom_id(item)
        return set_item_affix(item, has_bit(old, bit) and (old - bit) or old)
    end,
    Clear = function(item) return set_item_affix(item, 0) end,
    GetDef = function(id) return AFFIXES[tonumber(id) or 0] end,
    ReconcileAuras = reconcile_all_auras,
}

-- ============ 事件注册 ============
-- 注意：Eluna 是多实例（multistate）的：
--   * world 状态（map = -1）：登录 / 登出 / 收包（CMSG_MESSAGECHAT）由 sWorld.GetEluna() 派发
--   * 每个地图实例各有独立的 Lua 状态和 hook 绑定：装备（Player::EquipItem 里 GetEluna()）、
--     卸下（ITEM_EVENT_ON_UNEQUIP）、进入地图（PLAYER_EVENT_ON_MAP_CHANGE）、
--     复活（Player::ResurrectPlayer 里 GetEluna()）都走地图状态
--   所以两类事件必须在各自的状态里分别注册，否则装备/卸下回调根本不会触发。
local isWorld = pcall(GetPlayersInWorld)
if CFG.enabled then
    local defCount = #DEFS_BY_BIT

    if isWorld then
        -- ===== world 状态 =====
        RegisterPacketEvent(CMSG_MESSAGECHAT, PACKET_EVENT_ON_PACKET_RECEIVE, on_packet_receive)

        -- 登录：给身上已装备的词条物品补加效果（属性修正只在内存里，重登会清空）
        RegisterPlayerEvent(PLAYER_EVENT_ON_LOGIN, function(event, player)
            on_player_login(player)
        end)

        -- 下线：清掉该玩家的已生效记录
        RegisterPlayerEvent(PLAYER_EVENT_ON_LOGOUT, function(event, player)
            clear_applied_for(player)
        end)

        log("loaded %d affix definitions (world state), queryPrefix=%s", defCount, CFG.queryPrefix)
    else
        -- ===== 地图状态 =====
        -- 装备：加词条效果 + 注册该物品的卸下钩子
        RegisterPlayerEvent(PLAYER_EVENT_ON_EQUIP, function(event, player, item, bag, slot)
            on_player_equip(player, item, slot)
        end)

        -- 进入地图（登录进图 / 切换地图）：给身上所有已装备物品注册卸下钩子
        RegisterPlayerEvent(PLAYER_EVENT_ON_MAP_CHANGE, function(event, player)
            on_map_enter(player)
        end)

        -- 复活：重新同步光环类词条
        RegisterPlayerEvent(PLAYER_EVENT_ON_RESURRECT, function(event, player)
            on_player_resurrect(player)
        end)

        -- 脚本重载时：给本地图内在线玩家身上已装备的物品补注册卸下钩子
        local okp, players = pcall(GetPlayersOnMap)
        if okp and type(players) == "table" then
            for _, p in ipairs(players) do
                pcall(on_map_enter, p)
            end
        end
    end
end
