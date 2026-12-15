--==============================================================================
--  HearthStone.lua  ·  炉石传送菜单
--  运行环境：CMaNGOS Classic (1.12) + Eluna
--
--  功能
--    · 右键炉石不再读条，直接弹出传送菜单
--    · 旅馆 / 主城 / 初级·中级·高级副本 / 团队副本 / 野外 BOSS
--    · 战斗状态下一键脱战
--
--  设计
--    · 所有坐标集中在 DATA 表里，改坐标只改一处
--    · 菜单 id 手工指定，目标 id 由 newTarget() 自动递增分配，永不冲突
--    · 新增传送点：在 DATA 对应数组里加一行 { "名称", map, x, y, z } 即可
--==============================================================================

local CFG = {
    itemEntry      = 6948,      -- 炉石物品 id
    menuText       = 384,       -- npc_text 标题（"Greetings $N"）
    cancelHearth   = true,      -- 阻止右键炉石真的读条
    resetCooldown  = true,      -- 传送到主城时重置技能冷却
    msgPrefix      = "|cffffcc00[炉石]|r ",
}

-- gossip 图标（1.12 取值）
local ICON = {
    CHAT     = 0,
    TAXI     = 2,
    INTERACT = 4,
    TALK     = 7,
    BATTLE   = 9,
}

--==============================================================================
--  坐标数据
--==============================================================================
local DATA = {
    -- 主城（resetCd 由 CFG.resetCooldown 统一控制）
    citiesAlliance = {
        { "暴风城",   0,  -8928.0,   540.0,    95.0 },
        { "铁炉堡",   0,  -4981.0,  -881.0,   502.0 },
        { "达纳苏斯", 1,   9951.0,  2280.0,  1341.5 },
        { "销金窟",   1,  16222.1, 16252.1,    12.6 },
    },
    citiesHorde = {
        { "奥格瑞玛", 1,   1502.0, -4415.0,    22.0 },
        { "雷霆崖",   1,  -1283.0,   158.0,   130.0 },
        { "幽暗城",   0,   1559.0,   223.0,   -43.0 },
        { "销金窟",   1,  16222.1, 16252.1,    12.6 },
    },

    dungeonLow = {
        { "死亡矿井",     0, -11209.0,  1664.0,    25.0 },
        { "哀嚎洞穴",     1,   -737.0, -2219.0,    17.0 },
        { "影牙城堡",     0,   -241.0,  1545.0,    77.0 },
        { "黑暗深渊",     1,   4247.0,   745.0,   -24.0 },
        { "诺莫瑞根",     0,  -5164.0,   918.0,   258.0 },
        { "剃刀沼泽",     1,  -4473.0, -1690.0,    82.0 },
    },

    dungeonMid = {
        { "剃刀高地",     1,  -4661.0, -2511.0,    81.0 },
        { "血色修道院",   0,   2841.0,  -692.0,   140.0 },
        { "祖尔法拉克",   1,  -6821.0, -2890.0,     9.0 },
        { "奥达曼",       0,  -6068.0, -2955.0,   209.7 },
        { "阿塔哈卡神庙", 0, -10182.0, -3993.0,  -109.0 },
        { "玛拉顿",       1,  -1458.0,  2606.0,    76.0 },
    },

    dungeonHigh = {
        { "黑石深渊",     0,  -7187.0,  -914.0,   166.0 },
        { "厄运之槌",     1,  -3524.0,  1124.0,   162.0 },
        { "通灵学院",     0,   1272.3, -2572.0,    92.7 },
        { "斯坦索姆",     0,   3345.0, -3380.0,   145.0 },
        { "黑石塔",       0,  -7532.0, -1221.0,   286.0 },
    },

    raids = {
        { "祖尔格拉布",   0, -11916.0, -1204.0,    93.0 },
        { "安其拉废墟",   1,  -8415.7,  1502.4,    30.7 },
        { "安其拉神殿",   1,  -8239.0,  1993.3,   129.1 },
        { "熔火之心",     0,  -7511.0, -1042.0,   181.0 },
        { "奥妮克希亚",   1,  -4709.0, -3729.0,    55.0 },
        { "黑翼之巢",     0,  -7659.0, -1220.0,   287.7 },
        { "纳克萨玛斯",   0,   3138.0, -3719.0,   138.6 },
    },

    worldBoss = {
        { "诅咒之地",     0, -11829.0, -2778.0,    15.6 },
        { "艾萨拉",       1,   2622.0, -5977.0,   100.8 },
        { "灰谷",         1,   3088.0, -3685.0,   120.1 },
        { "辛特兰",       0,    583.0, -4019.0,   130.9 },
        { "暮色森林",     0, -10598.0,  -450.0,    76.2 },
        { "菲拉斯",       1,  -2933.0,  1976.0,    28.2 },
    },
}

--==============================================================================
--  菜单 / 目标 id
--==============================================================================
local MENU = {
    CITIES_A  = 1,
    CITIES_H  = 2,
    DUNGEON_L = 3,
    DUNGEON_M = 4,
    DUNGEON_H = 5,
    RAID      = 6,
    WORLDBOSS = 7,
    STEALTH   = 83,
    INN       = 90,
    COMBAT    = 98,
    BACK      = 99,
}

local MENUS   = {}          -- [menuId] = { items = { {label, targetId}, ... } }
local TARGETS = {}          -- [targetId] = { name, map, x, y, z, resetCd }
local nextTargetId = 100

local function newTarget(name, map, x, y, z, resetCd)
    nextTargetId = nextTargetId + 1
    TARGETS[nextTargetId] = {
        name = name, map = map, x = x, y = y, z = z, resetCd = resetCd,
    }
    return nextTargetId
end

-- 把 DATA 里的一个数组挂成一个菜单，同时生成对应的传送目标
local function buildMenu(menuId, list, resetCd, icon)
    local items = {}
    for i = 1, #list do
        local e = list[i]
        items[i] = { e[1], newTarget(e[1], e[2], e[3], e[4], e[5], resetCd) }
    end
    MENUS[menuId] = { items = items, icon = icon }
end

buildMenu(MENU.CITIES_A,  DATA.citiesAlliance, CFG.resetCooldown, ICON.TAXI)
buildMenu(MENU.CITIES_H,  DATA.citiesHorde,    CFG.resetCooldown, ICON.TAXI)
buildMenu(MENU.DUNGEON_L, DATA.dungeonLow,     false,             ICON.BATTLE)
buildMenu(MENU.DUNGEON_M, DATA.dungeonMid,     false,             ICON.BATTLE)
buildMenu(MENU.DUNGEON_H, DATA.dungeonHigh,    false,             ICON.BATTLE)
buildMenu(MENU.RAID,      DATA.raids,          false,             ICON.BATTLE)
buildMenu(MENU.WORLDBOSS, DATA.worldBoss,      false,             ICON.BATTLE)

--==============================================================================
--  界面
--==============================================================================
local function msg(player, text)
    player:SendBroadcastMessage(CFG.msgPrefix .. text)
end

local function showMain(player, object)
    player:GossipClearMenu()        -- 不清会累积条目，来回点「返回」菜单会越变越长
    if player:IsInCombat() then
        player:GossipMenuAddItem(ICON.BATTLE, "解除战斗状态", 0, MENU.COMBAT)
    else
        player:GossipMenuAddItem(ICON.TALK,   "旅馆传送",       0, MENU.INN)
        player:GossipMenuAddItem(ICON.TAXI,   "主城传送",       0,
            player:IsHorde() and MENU.CITIES_H or MENU.CITIES_A)
        player:GossipMenuAddItem(ICON.BATTLE, "初级副本传送",   0, MENU.DUNGEON_L)
        player:GossipMenuAddItem(ICON.BATTLE, "中级副本传送",   0, MENU.DUNGEON_M)
        player:GossipMenuAddItem(ICON.BATTLE, "高级副本传送",   0, MENU.DUNGEON_H)
        player:GossipMenuAddItem(ICON.BATTLE, "团队副本传送",   0, MENU.RAID)
        player:GossipMenuAddItem(ICON.BATTLE, "野外 BOSS 传送", 0, MENU.WORLDBOSS)

        -- 潜行：本来就是战斗外用的，放这里正合适
        if Service then
            player:GossipMenuAddItem(ICON.INTERACT, "潜行（玩家 + 宠物）", 0, MENU.STEALTH)
        end
    end

    player:GossipSendMenu(CFG.menuText, object)
end

local function showSubMenu(player, object, menuId)
    local menu = MENUS[menuId]
    if not menu then
        showMain(player, object)
        return
    end
    player:GossipClearMenu()
    for i = 1, #menu.items do
        player:GossipMenuAddItem(menu.icon, menu.items[i][1], 0, menu.items[i][2])
    end
    player:GossipMenuAddItem(ICON.CHAT, "返回", 0, MENU.BACK)
    player:GossipSendMenu(CFG.menuText, object)
end

--==============================================================================
--  动作
--==============================================================================
local function doTeleport(player, t)
    player:GossipComplete()
    player:Teleport(t.map, t.x, t.y, t.z, 0)

    if t.resetCd and CFG.resetCooldown then
        player:ResetAllCooldowns()
        msg(player, "已传送至 |cffffffff" .. t.name .. "|r，技能冷却已重置。")
    else
        msg(player, "已传送至 |cffffffff" .. t.name .. "|r。")
    end
end

-- 右键炉石会同时开菜单并开始读条，100ms 后把读条掐掉
local function cancelCurrentCast(_, _, _, player)
    if not player then return end
    local spell = player:GetCurrentSpell(1)     -- CURRENT_GENERIC_SPELL
    if spell then spell:Cancel() end
end

--==============================================================================
--  事件
--==============================================================================
local function OnGossipHello(event, player, object)
    if CFG.cancelHearth then
        player:RegisterEvent(cancelCurrentCast, 100, 1)
    end
    showMain(player, object)
end

local function OnGossipSelect(event, player, object, sender, intid, code, menuId)
    if intid == MENU.BACK then
        showMain(player, object)
        return
    end

    if intid == MENU.COMBAT then
        player:ClearInCombat()
        msg(player, "已解除战斗状态。")
        showMain(player, object)        -- 直接刷新成完整菜单，不用再点一次炉石
        return
    end

    if intid == MENU.INN then
        player:GossipComplete()
        player:CastSpell(player, 556, true)     -- 星界传送，回绑定点
        msg(player, "正在返回绑定的旅馆……")
        return
    end

    -- 潜行
    if intid == MENU.STEALTH then
        player:GossipComplete()
        if Service then
            Service.Stealth(player)
        end
        return
    end

    if MENUS[intid] then
        showSubMenu(player, object, intid)
        return
    end

    local t = TARGETS[intid]
    if t then doTeleport(player, t) end
end

RegisterItemGossipEvent(CFG.itemEntry, 1, OnGossipHello)
RegisterItemGossipEvent(CFG.itemEntry, 2, OnGossipSelect)
