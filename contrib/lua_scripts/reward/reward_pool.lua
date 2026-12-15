--
-- RewardPool —— 保底装备池
--
-- 主池：绿/蓝/紫，bonding = 2（装备绑定），RequiredLevel 1~59
-- 兜底：白装，bonding IN (0,2)，RequiredLevel 1~10
--       （白装基本都是不绑定的，只在低等级没绿装可穿时用）
-- 两个池都排除饰品、Deprecated / Monster - / TEST 残次品
--
-- 选装：
--   1. 按职业决定护甲类型（40 级前后不同）和可用武器类型
--   2. 武器按职业偏好先试双手或先试单手
--   3. 属性打分：物理 = 力+敏+0.5耐，法系 = 智+0.5精+0.5耐
--   4. 等级窗口 [level-4, level]，取不到逐步放宽到 8 / 12 / 不限
--

local M = {}

M.SLOTS = {
    "weapon", "head", "shoulder", "chest", "wrist", "hands",
    "waist", "legs", "feet", "back", "neck", "finger",
    "shield", "ranged",
}

M.SLOT_CN = {
    weapon = "武器", head = "头部", neck = "颈部", shoulder = "肩部",
    back = "背部", chest = "胸部", wrist = "手腕", hands = "手部",
    waist = "腰部", legs = "腿部", feet = "脚部", finger = "手指",
    shield = "盾牌", ranged = "远程",
}

-- 槽位 -> 玩家装备栏位（EquipmentSlots）
M.EQUIP_SLOT = {
    head     = { 0 },
    neck     = { 1 },
    shoulder = { 2 },
    chest    = { 4 },
    waist    = { 5 },
    legs     = { 6 },
    feet     = { 7 },
    wrist    = { 8 },
    hands    = { 9 },
    finger   = { 10, 11 },
    back     = { 14 },
    weapon   = { 15 },
    shield   = { 16 },
    ranged   = { 17 },
}

-- 槽位 -> InventoryType
local INV = {
    head     = { 1 },
    neck     = { 2 },
    shoulder = { 3 },
    chest    = { 5, 20 },     -- 胸甲 / 长袍
    waist    = { 6 },
    legs     = { 7 },
    feet     = { 8 },
    wrist    = { 9 },
    hands    = { 10 },
    finger   = { 11 },
    back     = { 16 },
    shield   = { 14 },
    ranged   = { 15, 26 },
}

local INV_1H = { 13, 21, 22 }   -- 单手 / 主手 / 副手
local INV_2H = { 17 }           -- 双手

-- InventoryType -> 槽位名（反查，扫描背包用）
local INV_TO_SLOT = {}
for name, list in pairs(INV) do
    for _, v in ipairs(list) do INV_TO_SLOT[v] = name end
end
for _, v in ipairs(INV_1H) do INV_TO_SLOT[v] = "weapon" end
for _, v in ipairs(INV_2H) do INV_TO_SLOT[v] = "weapon" end

-- 这几个部位在 item_template 里 subclass 不代表护甲类型
local SUBCLASS_FREE = { neck = true, finger = true, back = true }

-- 职业配置
--   route   : phys 物理 / cast 法系
--   weapons : 可用武器 subclass 白名单
--   ranged  : 可用远程 subclass 白名单
--   shield  : 能否持盾
--   twoHand : true 优先双手 / false 优先单手 / "low" 20 级前优先双手
local CLASS_CFG = {
    [1]  = { route = "phys", weapons = { 0, 1, 4, 5, 6, 7, 8, 13, 15 },     ranged = { 2, 3, 18, 16 }, shield = true,  twoHand = "low" },  -- 战士
    [2]  = { route = "phys", weapons = { 4, 5, 7, 8 },                       ranged = {},               shield = true,  twoHand = true },   -- 圣骑士
    [3]  = { route = "phys", weapons = { 0, 1, 2, 3, 6, 7, 8, 10, 15, 18 },  ranged = { 2, 3, 18, 16 }, shield = false, twoHand = false },  -- 猎人
    [4]  = { route = "phys", weapons = { 4, 7, 13, 15 },                     ranged = { 2, 3, 18, 16 }, shield = false, twoHand = false },  -- 盗贼
    [5]  = { route = "cast", weapons = { 4, 10, 15 },                        ranged = { 19 },           shield = false, twoHand = false },  -- 牧师
    [7]  = { route = "phys", weapons = { 0, 4, 5, 10, 13, 15 },              ranged = {},               shield = true,  twoHand = true },   -- 萨满
    [8]  = { route = "cast", weapons = { 7, 10, 15 },                        ranged = { 19 },           shield = false, twoHand = false },  -- 法师
    [9]  = { route = "cast", weapons = { 7, 10, 15 },                        ranged = { 19 },           shield = false, twoHand = false },  -- 术士
    [11] = { route = "phys", weapons = { 4, 5, 6, 10, 13, 15 },              ranged = {},               shield = false, twoHand = true },   -- 德鲁伊
}

-- 猎人把远程排在前面（同为缺装备时先拿弓）
local SLOT_ORDER = {
    default = M.SLOTS,
    [3] = { "ranged", "weapon", "head", "shoulder", "chest", "wrist", "hands",
            "waist", "legs", "feet", "back", "neck", "finger", "shield" },
}

local function armorSubclass(class, level)
    if class == 1 or class == 2 then
        return level >= 40 and 4 or 3
    elseif class == 3 or class == 7 then
        return level >= 40 and 3 or 2
    elseif class == 4 or class == 11 then
        return 2
    end
    return 1
end

local function wantTwoHand(cfg, level)
    if cfg.twoHand == "low" then return level < 20 end
    return cfg.twoHand == true
end

local QUALITY_COLOR = { [1] = "9d9d9d", [2] = "1eff00", [3] = "0070dd", [4] = "a335ee" }

local STAT_STR, STAT_AGI, STAT_INT, STAT_SPI, STAT_STA = 4, 3, 5, 6, 7

local COLS = [[entry,name,class,subclass,InventoryType,RequiredLevel,Quality,
stat_type1,stat_value1,stat_type2,stat_value2,stat_type3,stat_value3,stat_type4,stat_value4,stat_type5,stat_value5,
stat_type6,stat_value6,stat_type7,stat_value7,stat_type8,stat_value8,stat_type9,stat_value9,stat_type10,stat_value10]]

local SQL_MAIN = "SELECT " .. COLS .. [[
 FROM item_template
 WHERE Quality BETWEEN 2 AND 4 AND bonding = 2
   AND RequiredLevel BETWEEN 1 AND 59
   AND class IN (2,4) AND InventoryType <> 12
   AND name NOT LIKE 'Deprecated%' AND name NOT LIKE 'Monster -%' AND name NOT LIKE '%TEST%'
   AND name NOT LIKE '%Shovel%' AND name NOT LIKE '%Pick%'
   AND entry NOT IN (3529,3536)
 ORDER BY RequiredLevel]]

local SQL_WHITE = "SELECT " .. COLS .. [[
 FROM item_template
 WHERE Quality = 1 AND bonding IN (0,2)
   AND RequiredLevel BETWEEN 1 AND 10
   AND class IN (2,4) AND InventoryType <> 12
   AND name NOT LIKE 'Deprecated%' AND name NOT LIKE 'Monster -%' AND name NOT LIKE '%TEST%'
   AND name NOT LIKE '%Shovel%' AND name NOT LIKE '%Pick%'
   AND entry NOT IN (3529,3536)
 ORDER BY RequiredLevel]]

local items, whites = {}, {}
local loaded = false

local function loadInto(list, sql, tag)
    local t0 = os.clock()
    local Q = WorldDBQuery(sql)
    if not Q then
        print("[RewardPool] " .. tag .. " 查询失败")
        return 0
    end
    local n = 0
    repeat
        local id = Q:GetUInt32(0)
        if id and id > 0 then
            local str, agi, int, spi, sta = 0, 0, 0, 0, 0
            local p1 = Q:GetUInt32(7)
            for i = 0, 9 do
                local st = Q:GetUInt32(7 + i * 2)
                local sv = Q:GetUInt32(8 + i * 2)
                if st == STAT_STR then str = str + sv
                elseif st == STAT_AGI then agi = agi + sv
                elseif st == STAT_INT then int = int + sv
                elseif st == STAT_SPI then spi = spi + sv
                elseif st == STAT_STA then sta = sta + sv end
            end
            n = n + 1
            list[n] = {
                id = id, name = Q:GetString(1),
                cat = Q:GetUInt32(2), sub = Q:GetUInt32(3),
                inv = Q:GetUInt32(4), req = Q:GetUInt32(5),
                q = Q:GetUInt32(6), p1 = p1,
                sp = str + agi + sta * 0.5,
                sc = int + spi * 0.5 + sta * 0.5,
            }
        end
    until not Q:NextRow()
    print(string.format("[RewardPool] %s 载入 %d 件，耗时 %.0f ms", tag, n, (os.clock() - t0) * 1000))
    return n
end

local function build()
    if loaded then return end
    loaded = true
    loadInto(items, SQL_MAIN, "主池(绿蓝紫)")
    loadInto(whites, SQL_WHITE, "兜底(白装)")
end

-- ---------- 选装 ----------

local function pickFrom(list, cfg, level, slotName, aSub, invSet, wSet)
    local isPhys = (cfg.route == "phys")
    local freeSub = SUBCLASS_FREE[slotName]

    for _, win in ipairs({ 4, 8, 12, 999 }) do
        local lo = (win >= 999) and 0 or (level - win)
        local best, bestScore = nil, -1

        for i = 1, #list do
            local it = list[i]
            if it.req <= level and it.req >= lo and invSet[it.inv] then
                local ok = false
                if it.inv == 14 then
                    ok = (it.sub == 6)                       -- 盾
                elseif it.cat == 4 then
                    ok = freeSub or (it.sub == aSub)         -- 护甲
                elseif it.cat == 2 then
                    ok = wSet and wSet[it.sub] or false      -- 武器
                end

                if ok then
                    local routeOk = true
                    if isPhys and it.p1 == STAT_INT then routeOk = false end
                    if (not isPhys) and (it.p1 == STAT_STR or it.p1 == STAT_AGI) then
                        routeOk = false
                    end

                    if routeOk then
                        local score = isPhys and it.sp or it.sc
                        if score > bestScore then
                            best, bestScore = it, score
                        end
                    end
                end
            end
        end

        if best then return best end
    end
    return nil
end

--- 选一件装备
-- @return itemId, itemName, quality
function M.Pick(class, level, slotName)
    build()

    local cfg = CLASS_CFG[class]
    if not cfg or #items == 0 then return nil end
    if slotName == "shield" and not cfg.shield then return nil end

    local aSub = armorSubclass(class, level)

    -- 武器槽按职业偏好决定先试哪一组
    local groups = {}
    if slotName == "weapon" then
        local wSet = {}
        for _, v in ipairs(cfg.weapons) do wSet[v] = true end
        local a, b = INV_1H, INV_2H
        if wantTwoHand(cfg, level) then a, b = INV_2H, INV_1H end
        groups = { { invs = a, wset = wSet }, { invs = b, wset = wSet } }
    else
        local invs = INV[slotName]
        if not invs then return nil end
        local wSet = nil
        if slotName == "ranged" then
            wSet = {}
            for _, v in ipairs(cfg.ranged or {}) do wSet[v] = true end
            if next(wSet) == nil then return nil end
        end
        groups = { { invs = invs, wset = wSet } }
    end

    for _, g in ipairs(groups) do
        local invSet = {}
        for _, v in ipairs(g.invs) do invSet[v] = true end
        local it = pickFrom(items, cfg, level, slotName, aSub, invSet, g.wset)
        if it then return it.id, it.name, it.q end
    end

    -- 主池没有，退到白装兜底
    for _, g in ipairs(groups) do
        local invSet = {}
        for _, v in ipairs(g.invs) do invSet[v] = true end
        local it = pickFrom(whites, cfg, level, slotName, aSub, invSet, g.wset)
        if it then return it.id, it.name, it.q end
    end

    return nil
end

-- ---------- 补短板扫描 ----------

local metaCache = {}

local function itemMeta(item)
    local entry = item:GetEntry()
    if not entry then return nil end
    local m = metaCache[entry]
    if m then return m end
    local Q = WorldDBQuery("SELECT Quality,InventoryType FROM item_template WHERE entry=" .. entry)
    if Q then
        m = { q = Q:GetUInt32(0), inv = Q:GetUInt32(1) }
    else
        m = { q = 0, inv = 0 }
    end
    metaCache[entry] = m
    return m
end

--- 扫描玩家身上/背包/银行，返回每个槽位当前的最高品质
-- 0 = 空，1 白 2 绿 3 蓝 4 紫
function M.ScanHeld(player)
    local held = {}
    for _, name in ipairs(M.SLOTS) do held[name] = 0 end

    local function take(item)
        if not item then return end
        local m = itemMeta(item)
        if not m then return end
        local name = INV_TO_SLOT[m.inv]
        if name and m.q > (held[name] or 0) then
            held[name] = m.q
        end
    end

    -- 已装备
    for _, slots in pairs(M.EQUIP_SLOT) do
        for _, es in ipairs(slots) do
            take(player:GetEquippedItemBySlot(es))
        end
    end

    -- 主背包格
    for slot = 23, 38 do take(player:GetItemByPos(255, slot)) end
    -- 背包里的包（19~22 是包槽）
    for bag = 19, 22 do
        for slot = 0, 35 do take(player:GetItemByPos(bag, slot)) end
    end
    -- 银行格
    for slot = 39, 63 do take(player:GetItemByPos(255, slot)) end
    -- 银行里的包（64~69 是银行包槽）
    for bag = 64, 69 do
        for slot = 0, 35 do take(player:GetItemByPos(bag, slot)) end
    end

    return held
end

--- 按"最缺哪个部位"排序槽位（品质低的在前，同品质按职业顺序）
function M.PlanSlots(player)
    local class = player:GetClass()
    local order = SLOT_ORDER[class] or SLOT_ORDER.default
    local held = M.ScanHeld(player)

    local list = {}
    for idx, name in ipairs(order) do
        list[#list + 1] = { name = name, q = held[name] or 0, idx = idx }
    end
    table.sort(list, function(a, b)
        if a.q ~= b.q then return a.q < b.q end
        return a.idx < b.idx
    end)

    local names = {}
    for i, v in ipairs(list) do names[i] = v.name end
    return names, held
end

--- 生成物品链接
function M.Link(itemId, itemName, quality)
    local color = QUALITY_COLOR[quality] or "ffffff"
    return string.format("|cff%s|Hitem:%d:0:0:0|h[%s]|h|r", color, itemId, itemName)
end

function M.Count()
    build()
    return #items, #whites
end

_G.RewardPool = M
return M
