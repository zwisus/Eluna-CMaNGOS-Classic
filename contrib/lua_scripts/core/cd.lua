--
-- Cd —— 公共冷却工具
--
-- 用法：
--   if Cd.Check(player, "PetCast", 2) then return end   -- 2 秒内重复触发则返回 true
--   Cd.Clear(player)
--
-- 说明：
--   * 时间单位是「秒」，基于 GetGameTime()，精度为整秒
--   * Check 的语义是「不在冷却中 → 记为进入冷却并返回 false」
--   * 玩家登出自动清理，避免 guid 长期堆积
--

local M = {}

M.Data = {}          -- [guidLow] = { [key] = 到期时间(秒) }

--- 检查并占用一个冷却
-- @param player Player
-- @param key string 冷却标识
-- @param cd number 冷却时长（秒）
-- @return boolean true = 还在冷却中；false = 可以执行，并且已开始计时
function M.Check(player, key, cd)
    if not player or not key then
        return true
    end

    local guid = player:GetGUIDLow()
    if not guid then
        return true
    end

    local playerCd = M.Data[guid]
    if not playerCd then
        playerCd = {}
        M.Data[guid] = playerCd
    end

    local now = GetGameTime()
    local expire = playerCd[key]

    if expire and expire > now then
        return true
    end

    playerCd[key] = now + (tonumber(cd) or 0)
    return false
end

--- 清除某个玩家的全部冷却
function M.Clear(player)
    if player then
        M.Data[player:GetGUIDLow()] = nil
    end
end

--- 距离下次可用还剩多少秒（0 表示可用）
function M.Remain(player, key)
    if not player or not key then
        return 0
    end
    local playerCd = M.Data[player:GetGUIDLow()]
    if not playerCd or not playerCd[key] then
        return 0
    end
    local left = playerCd[key] - GetGameTime()
    if left < 0 then
        return 0
    end
    return left
end

-- 登出清理
local EV_LOGOUT = events and events.player and events.player.on_logout
if EV_LOGOUT then
    RegisterPlayerEvent(EV_LOGOUT, function(event, player)
        if player then
            M.Data[player:GetGUIDLow()] = nil
        end
    end)
end

_G.Cd = M
return M
