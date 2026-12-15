--
-- 保底装备奖励（单机用）
--
-- 触发：击杀有经验的目标（灰名怪不触发，因为 GiveXP 在 xp<1 时直接 return）
-- 节奏：每 KILLS 只给 1 件
-- 选部位：扫描玩家身上 + 背包 + 银行，哪个部位最差就补哪个
-- 池子：见 reward_pool.lua
--
-- 状态存在内存里，按角色 GUID 索引。重登会重置进度。
--

local RewardCfg = {
    kills = 20,        -- 每多少只有经验的击杀给一件
    announceEvery = 1, -- 每 N 杀播报一次进度（0 = 不播报）
    enabled = true,
}

-- 不在这里检查 RewardPool：Eluna 扫目录没有排序，reward_pool.lua 可能还没加载。
-- 改成在回调里延迟检查，那时所有脚本都已经就位了。

local state = {}       -- guid -> { kills = n, delivered = n }

local function getState(guid)
    local s = state[guid]
    if not s then
        s = { kills = 0, delivered = 0 }
        state[guid] = s
    end
    return s
end

local QUALITY_CN = { [0] = "空着", [1] = "白装", [2] = "绿装", [3] = "蓝装", [4] = "紫装" }

--- 拼一行进度：5 / 20 · 下一件优先补「头部」（空着）
local function progressLine(player, s)
    local base = string.format("%d / %d", s.kills, RewardCfg.kills)
    if not RewardPool then return base end

    local ok, order, held = pcall(RewardPool.PlanSlots, player)
    if not ok or not order or not order[1] then return base end

    local slotName = order[1]
    local cn = RewardPool.SLOT_CN[slotName] or slotName
    local q = (held and held[slotName]) or 0
    return string.format("%s · 下一件优先补「%s」（%s）",
        base, cn, QUALITY_CN[q] or ("品质" .. q))
end

local function tryDeliver(player, s)
    if not RewardPool then return false end
    local order, held = RewardPool.PlanSlots(player)
    local class, level = player:GetClass(), player:GetLevel()

    for _, slotName in ipairs(order) do
        local itemId, itemName, quality = RewardPool.Pick(class, level, slotName)
        if itemId then
            local obj = player:AddItem(itemId, 1)
            if not obj then
                -- 背包满：每 10 次才提醒一次，免得每次击杀都刷
                s.fullWarn = (s.fullWarn or 0) + 1
                if s.fullWarn % 10 == 1 then
                    player:SendBroadcastMessage(
                        "|cffff0000[保底]|r 背包已满，装备顺延到下次击杀（先清一下背包）")
                end
                return false
            end

            s.delivered = (s.delivered or 0) + 1
            s.fullWarn = 0

            local wasQ = held and held[slotName] or 0
            local tag
            if wasQ == 0 then
                tag = "原本空着"
            elseif wasQ == 1 then
                tag = "替换白装"
            else
                tag = "升级"
            end

            local cn = RewardPool.SLOT_CN[slotName] or slotName
            local link = RewardPool.Link(itemId, itemName, quality)

            player:SendBroadcastMessage(string.format(
                "|cff00ff00[保底装备]|r 第 %d 件 · %s（%s）→ %s",
                s.delivered, cn, tag, link))

            print(string.format("[Reward] %s 获得 %s(%d/q%d) 部位=%s %s 累计%d件",
                player:GetName(), itemName, itemId, quality, slotName, tag, s.delivered))

            return true
        end
    end

    return false
end

local EV_GIVE_XP = events and events.player and events.player.on_give_xp
if not EV_GIVE_XP then
    print("[Reward] 取不到 events.player.on_give_xp")
    return
end

RegisterPlayerEvent(EV_GIVE_XP, function(event, player, amount, victim)
    if not RewardCfg.enabled then return end
    if not RewardPool then return end                    -- 池子没加载就不发
    if not player or not amount or amount <= 0 then return end
    if not victim then return end                       -- 任务/探索经验
    if player:GetLevel() >= 60 then return end

    local guid = player:GetGUIDLow()
    local s = getState(guid)
    s.kills = s.kills + 1

    if s.kills < RewardCfg.kills then
        if RewardCfg.announceEvery > 0 and s.kills % RewardCfg.announceEvery == 0 then
            -- 每 5 杀给详细信息，其余只给个简短数字
            local msg
            if s.kills % 5 == 0 then
                msg = progressLine(player, s)
            else
                msg = string.format("%d / %d", s.kills, RewardCfg.kills)
            end
            player:SendBroadcastMessage("|cffaaaaaa[保底]|r " .. msg)
        end
        return
    end

    if tryDeliver(player, s) then
        s.kills = 0
    end
end)

local EV_LOGOUT = events and events.player and events.player.on_logout
if EV_LOGOUT then
    RegisterPlayerEvent(EV_LOGOUT, function(event, player)
        if player then
            state[player:GetGUIDLow()] = nil
        end
    end)
end

-- 启动日志延迟到第一次 world update 打，那时 reward_pool.lua 一定已加载
local EV_UPDATE = events and events.server and events.server.on_world_update
if EV_UPDATE then
    local reported = false
    RegisterServerEvent(EV_UPDATE, function()
        if reported then return end
        reported = true
        if RewardPool then
            print(string.format("[Reward] 保底奖励已启用，每 %d 只有效击杀给 1 件，按最弱部位补",
                RewardCfg.kills))
        else
            print("[Reward] RewardPool 未加载，检查 reward_pool.lua")
        end
    end)
end

-- ---------- 调试入口 ----------

_G.RewardPeek = function(class, level, slotIdx)
    if not RewardPool then return nil end
    local slotName = RewardPool.SLOTS[slotIdx]
    if not slotName then return nil end
    return RewardPool.Pick(class, level, slotName)
end

_G.RewardForce = function(player)
    if not player or not RewardPool then return nil end
    return tryDeliver(player, getState(player:GetGUIDLow()))
end

--- 只看进度文本（调试用，不发给玩家）
_G.RewardProgress = function(player)
    if not player or not RewardPool then return nil end
    return progressLine(player, getState(player:GetGUIDLow()))
end

--- 查看某玩家各部位持有品质与推荐顺序
_G.RewardInspect = function(player)
    if not player or not RewardPool then return nil end
    local order, held = RewardPool.PlanSlots(player)
    local parts = {}
    for _, name in ipairs(order) do
        parts[#parts + 1] = string.format("%s:%d", name, held[name] or 0)
    end
    return table.concat(parts, " ")
end
