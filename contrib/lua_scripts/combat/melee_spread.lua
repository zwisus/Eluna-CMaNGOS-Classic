--
-- MeleeSpread —— 近战白字普攻 40 码群体化（独立于 spell_spread.lua）
--
-- 原理：
--   近战白字挥砍不是法术，不走 on_spell_cast。每次近战白字（主手/副手，含未命中）
--   由 Unit::AttackerStateUpdate -> Unit::SendAttackStateUpdate 广播
--   SMSG_ATTACKERSTATEUPDATE(0x14A)。本脚本通过 Eluna 出站包钩子
--   RegisterPacketEvent(0x14A, PACKET_EVENT_ON_PACKET_SEND, ...) 监听该包：
--     * 包内 attacker 是玩家本人、target 是生物、且本次命中实际造成伤害时，
--       延迟 50ms 后对 40 码内、有 LOS（无视角度）、已在战斗中的其他敌对生物
--       补一次等额白字伤害（player:DealDamage，school=7 表示不再二次护甲减免）。
--     * 未命中/闪避/招架/完全格挡（totalDamage == 0）不扩散。
--     * 与技能扩散 spell_spread.lua 完全独立：技能不走这个包，不会重复。
--
-- 依赖核心改动（已打）：
--   WorldSession::SendPacket 末尾调用 Eluna::OnPacketSend；
--   原版 CMaNGOS-Classic 只接了入站包 OnPacketReceive，出站包钩子未接线。
--
-- 注意：
--   * 该包通过 SendMessageToSet 广播给附近所有玩家，每个接收者会话都会触发钩子，
--     所以必须校验 attacker GUID == 当前接收玩家 GUID。
--   * player:DealDamage 自身也会发 SMSG_ATTACKERSTATEUPDATE，用 busy 表防重入。
--   * 次要目标吃的是原目标这次白字的最终伤害等额值，不单独掷命中/暴击/护甲。
--

local CFG = {
    range = 40,    -- 扩散半径（码）
    delay = 50,    -- 延迟补伤害（毫秒）
    debug = false, -- 调试日志开关
}

local OPCODE_SMSG_ATTACKERSTATEUPDATE = 0x14A  -- 330
local HIGHGUID_UNIT = 0xF130                   -- 生物 GUID 高位
local HITINFO_MISS = 0x00000010
local HITINFO_NOACTION = 0x00010000

local busy = {}  -- [player guid] = true，防重入

local function debugPrint(fmt, ...)
    if CFG.debug then
        print("[MeleeSpread] " .. string.format(fmt, ...))
    end
end

local function hasFlag(value, flag)
    return value % (flag * 2) >= flag
end

-- 读取 packed GUID，返回 low32（counter）与 high16（HighGuid 类型）
local function readPackedGuid(packet)
    local mask = packet:ReadUByte()
    local b = { 0, 0, 0, 0, 0, 0, 0, 0 }
    for i = 0, 7 do
        local bit = 2 ^ i
        if math.floor(mask / bit) % 2 == 1 then
            b[i + 1] = packet:ReadUByte()
        end
    end
    local low = b[1] + b[2] * 256 + b[3] * 65536 + b[4] * 16777216
    local high16 = b[7] + b[8] * 256
    return low, high16
end

-- 解析 SMSG_ATTACKERSTATEUPDATE：
-- u32 HitInfo, packed attacker, packed target, u32 totalDamage, u8 lines,
-- lines × (u32 school, float damage, u32 damage, u32 absorb, i32 resist),
-- u32 TargetState, u32 unknown, u32 spellId, u32 blocked
local function parseAttackState(packet)
    local hitInfo = packet:ReadULong()
    local attackerLow, attackerHigh = readPackedGuid(packet)
    local targetLow, targetHigh = readPackedGuid(packet)
    local totalDamage = packet:ReadULong()
    local lines = packet:ReadUByte()

    local school = 0
    for i = 1, lines do
        local lineSchool = packet:ReadULong()
        packet:ReadFloat()  -- float damage
        packet:ReadULong()  -- u32 damage
        packet:ReadULong()  -- absorb
        packet:ReadLong()   -- resist
        if i == 1 then
            school = lineSchool
        end
    end

    packet:ReadULong()  -- TargetState
    packet:ReadULong()  -- unknown
    packet:ReadULong()  -- spellId
    packet:ReadULong()  -- blocked

    return hitInfo, attackerLow, attackerHigh, targetLow, targetHigh, totalDamage, school
end

local function castOnOthers(player, damage, originalGuid)
    if not player:IsInWorld() or not player:IsAlive() then
        return
    end

    local guid = player:GetGUIDLow()
    busy[guid] = true

    local ok, err = pcall(function()
        -- 已内置：存活、可攻击、40 码内、有 LOS（无视角度）
        local units = player:GetUnfriendlyUnitsInRange(CFG.range)
        if not units then
            return
        end

        for i = 1, #units do
            local unit = units[i]
            if unit then
                local creature = unit:ToCreature()
                if creature and creature:IsAlive()
                    and creature:IsInCombat()
                    and creature:GetGUIDLow() ~= originalGuid
                    and player:IsWithinLoS(creature) then
                    local ok2, err2 = pcall(function()
                        -- school=7(MAX_SPELL_SCHOOL)：等额白字伤害，不再按目标护甲二次减免，
                        -- 也不额外扣装备耐久；引擎会同时发送白字受击包给客户端。
                        player:DealDamage(creature, damage, false, 7)
                    end)
                    if ok2 then
                        debugPrint("白字 %d -> %s", damage, tostring(creature:GetName()))
                    else
                        debugPrint("白字 %d -> %s 失败: %s", damage, tostring(creature:GetName()), tostring(err2))
                    end
                end
            end
        end
    end)

    busy[guid] = nil
    if not ok then
        print("[MeleeSpread] 扩散处理出错: " .. tostring(err))
    end
end

local function scheduleSpread(player, damage, originalGuid)
    player:RegisterEvent(function(_, _, _, p)
        castOnOthers(p or player, damage, originalGuid)
    end, CFG.delay, 1)
end

local EV_SEND = (events and events.packet and events.packet.on_send) or 7

RegisterPacketEvent(OPCODE_SMSG_ATTACKERSTATEUPDATE, EV_SEND, function(event, packet, player)
    if not packet or not player then
        return
    end

    local ok, err = pcall(function()
        local guid = player:GetGUIDLow()
        if busy[guid] then
            return
        end

        local hitInfo, attackerLow, attackerHigh, targetLow, targetHigh, totalDamage = parseAttackState(packet)

        -- 只处理玩家自己的白字（HIGHGUID_PLAYER 高位为 0）
        if attackerHigh ~= 0 or attackerLow ~= guid then
            return
        end

        -- 只处理打到生物的白字（排除 PvP/宠物等）
        if targetHigh ~= HIGHGUID_UNIT then
            return
        end

        -- 未命中/闪避/招架/完全吸收或格挡，不扩散
        if totalDamage == 0 or hasFlag(hitInfo, HITINFO_MISS) or hasFlag(hitInfo, HITINFO_NOACTION) then
            return
        end

        -- 生物 GUID 的 raw low32 中高 8 位是 entry 低位（entry << 24），
        -- 而 Lua 侧 creature:GetGUIDLow() 返回的是 GetCounter()（24 位 counter）。
        -- 这里必须取模 2^24 转成 counter，否则排除原目标会失效，原目标会被多打一次。
        local targetCounter = targetLow % 16777216

        scheduleSpread(player, totalDamage, targetCounter)
        debugPrint("白字命中 guid=%d 目标=%d 伤害=%d", guid, targetCounter, totalDamage)
    end)

    if not ok then
        print("[MeleeSpread] 数据包处理出错: " .. tostring(err))
    end
end)
