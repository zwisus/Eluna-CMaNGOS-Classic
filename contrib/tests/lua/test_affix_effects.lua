-- mock test for affix.lua multi-affix mask + effects lifecycle (world state + map state multistate)
local mods = {}     -- guid:idx:modType -> 累计固定值
local pcts = {}     -- guid:idx:pctType -> 累计乘数（初始 1）
local auras = {}    -- guid:spellId -> 光环实例数

local function applyMod(player, idx, modType, value, apply)
    local k = tostring(player.guid) .. ":" .. tostring(idx) .. ":" .. tostring(modType)
    mods[k] = (mods[k] or 0) + (apply and value or -value)
end
local function totalMod(idx, modType)
    local s = 0
    for k, v in pairs(mods) do
        local a, b, c = string.match(k, "^(%d+):(%d+):(%d+)$")
        if tonumber(b) == idx and tonumber(c) == modType then s = s + v end
    end
    return s
end
local function pctVal(idx, pctType)
    local v = 1
    for k, p in pairs(pcts) do
        local a, b, c = string.match(k, "^(%d+):(%d+):(%d+)$")
        if tonumber(b) == idx and tonumber(c) == pctType then v = v * p end
    end
    return v
end
local function near(a, b) return math.abs(a - b) < 1e-6 end

local Player = {}
Player.__index = Player
function Player.new(guid, name)
    return setmetatable({ guid = guid, name = name, equipped = {}, items = {}, sent = {}, auras = {} }, Player)
end
function Player:GetName() return self.name end
function Player:GetGUIDLow() return self.guid end
function Player:GetEquippedItemBySlot(slot) return self.equipped[slot] end
function Player:GetItemByPos(bag, slot)
    return self.items["b" .. bag .. ":" .. slot]
end
function Player:AddFlatStatModifier(idx, modType, value, apply)
    applyMod(self, idx, modType, value, apply)
end
function Player:AddPctStatModifier(idx, pctType, value)
    local k = tostring(self.guid) .. ":" .. tostring(idx) .. ":" .. tostring(pctType)
    pcts[k] = (pcts[k] or 1) * ((100 + value) / 100)
end
function Player:HasAura(spellId)
    return (self.auras[spellId] or 0) > 0
end
function Player:AddAura(spellId, target)
    assert(target == self, "AddAura target should be self")
    self.auras[spellId] = (self.auras[spellId] or 0) + 1
    return true
end
function Player:RemoveAura(spellId)
    self.auras[spellId] = 0
end
function Player:SendAddonMessage(prefix, text, ch, target) self.sent[#self.sent + 1] = text end
function Player:IsGM() return true end

local Item = {}
Item.__index = Item
function Item.new(guid, entry, owner)
    return setmetatable({ guid = guid, entry = entry, owner = owner, data = 0, equipped = false, slot = nil }, Item)
end
function Item:GetCustomData() return self.data end
function Item:SetCustomData(v) self.data = v end
function Item:GetItemId() return self.entry end
function Item:GetGUIDLow() return self.guid end
function Item:GetOwner() return self.owner end
function Item:IsEquipped() return self.equipped end
function Item:GetSlot() return self.slot or 0 end

local player = Player.new(3, "Tisd")
local item = Item.new(84, 38, player)
item.equipped = true
item.slot = 3
player.equipped[3] = item

local world = { packet = {}, player = {}, item = {} }
local map = { packet = {}, player = {}, item = {} }

local function makeEnv(isWorld)
    local store = isWorld and world or map
    local env = {}
    for k, v in pairs(_G) do env[k] = v end
    env.print = function() end
    env.RegisterPacketEvent = function(opcode, ev, fn) store.packet[opcode] = fn end
    env.RegisterPlayerEvent = function(ev, fn) store.player[ev] = fn end
    env.RegisterItemEvent = function(entry, ev, fn) store.item[entry .. ":" .. ev] = fn end
    env.GetPlayerByName = function(name) if name == "Tisd" then return player end end
    if isWorld then
        env.GetPlayersInWorld = function() return { player } end
    else
        env.GetPlayersInWorld = nil
        env.GetPlayersOnMap = function() return { player } end
    end
    return env
end

local function loadInto(env)
    local f = assert(loadfile("affix.lua"))
    setfenv(f, env)
    f()
end
local worldEnv = makeEnv(true)
local mapEnv = makeEnv(false)
loadInto(worldEnv)
loadInto(mapEnv)

local ItemAffix = worldEnv.ItemAffix
assert(ItemAffix, "world ItemAffix API missing")
assert(mapEnv.ItemAffix, "map ItemAffix API missing")
assert(world.player[3], "world login handler missing")
assert(map.player[29], "map equip handler missing")
assert(map.player[28], "map map_change handler missing")
assert(map.player[36], "map resurrect handler missing")

local function fireLogin(p) world.player[3](3, p) end
local function fireMapEnter(p) map.player[28](28, p) end
local function fireEquip(p, it, slot) map.player[29](29, p, it, 255, slot) end
local function fireResurrect(p) map.player[36](36, p) end
local function fireUnequip(p, it, slot)
    local h = map.item[it.entry .. ":8"]
    assert(h, "map unequip hook not registered for entry " .. tostring(it.entry))
    h(8, p, it, slot)
end

local function sendSay(msg)
    local packet = { _msg = "#IAF#" .. msg, _calls = 0 }
    function packet:ReadULong()
        self._calls = self._calls + 1
        if self._calls == 1 then return 0 end
        return 1
    end
    function packet:ReadString() return self._msg end
    world.packet[0x095](5, packet, player)
end
local function sentHas(pattern)
    for _, t in ipairs(player.sent) do
        if string.find(t, pattern, 1, true) then return true end
    end
    return false
end

-- 0. definitions: 32 affixes, unique bits
local defCount = 0
local bits = {}
for id, def in pairs(ItemAffix.Defs) do
    defCount = defCount + 1
    assert(def.bit and def.bit >= 0 and def.bit <= 31, "bad bit for " .. tostring(id))
    assert(not bits[def.bit], "duplicate bit " .. tostring(def.bit))
    bits[def.bit] = id
end
assert(defCount == 32, "expected 32 affixes, got " .. defCount)
assert(ItemAffix.IdToMask(1024) == 2 ^ 23, "1024 should be bit 23")
assert(ItemAffix.IdToMask(1032) == 2 ^ 31, "1032 should be bit 31")

-- 1. login applies equipped mask 1 (1001 = +100 health idx 5)
item.data = 1
fireLogin(player)
assert(totalMod(5, 0) == 100, "login should apply +100 health, got " .. totalMod(5, 0))

-- 2. map enter registers unequip hooks, must NOT apply again
fireMapEnter(player)
assert(totalMod(5, 0) == 100, "map enter must not re-apply, got " .. totalMod(5, 0))
assert(map.item["38:8"], "map enter should register unequip hook for entry 38")

-- 3. unequip -> remove
item.equipped = false
player.equipped[3] = nil
fireUnequip(player, item, 3)
assert(totalMod(5, 0) == 0, "unequip should remove health mod, got " .. totalMod(5, 0))

-- 4. equip -> apply
item.equipped = true
item.slot = 3
player.equipped[3] = item
fireEquip(player, item, 3)
assert(totalMod(5, 0) == 100, "equip should apply +100 health, got " .. totalMod(5, 0))

-- 5. multi-affix: ADDE 1002 on equipped item (client slot 4 -> server slot 3)
--    mask 1 -> 3; health stays +100 (not removed/readded), str +15 added
sendSay("ADDE;1;4;1002")
assert(item.data == 3, "ADDE should set mask 3, got " .. item.data)
assert(totalMod(5, 0) == 100, "health should stay 100, got " .. totalMod(5, 0))
assert(totalMod(0, 0) == 15, "str should be +15, got " .. totalMod(0, 0))

-- 6. query equipped item: both affix lines with per-affix [ID:xxx]
player.sent = {}
sendSay("Q;2;E;4")
assert(sentHas("A;2;3;1;2;"), "expected header A;2;3;1;2; in " .. table.concat(player.sent, " | "))
assert(sentHas("装备： 生命值提高 100 点。  [ID:1001]"), "missing 1001 line with tag")
assert(sentHas("装备： 力量提高 15 点。  [ID:1002]"), "missing 1002 line with tag")

-- 7. link query Q;I;3 (suffixFactor = mask) returns both affixes too
player.sent = {}
sendSay("Q;3;I;3")
assert(sentHas("A;3;3;2;2;"), "link query should return 2 lines for mask 3")

-- 8. REME 1001 -> mask 2; health removed, str stays
sendSay("REME;4;4;1001")
assert(item.data == 2, "REME should set mask 2, got " .. item.data)
assert(totalMod(5, 0) == 0, "health should be removed, got " .. totalMod(5, 0))
assert(totalMod(0, 0) == 15, "str should stay 15, got " .. totalMod(0, 0))

-- 9. SETE 1003 replaces mask 2 with 4: str removed; sta +10, armor +50, mana +100 added
sendSay("SETE;5;4;1003")
assert(item.data == 4, "SETE should set mask 4, got " .. item.data)
assert(totalMod(0, 0) == 0, "str should be removed, got " .. totalMod(0, 0))
assert(totalMod(2, 0) == 10, "sta should be 10, got " .. totalMod(2, 0))
assert(totalMod(11, 0) == 50, "armor should be 50, got " .. totalMod(11, 0))
assert(totalMod(6, 0) == 100, "mana should be 100, got " .. totalMod(6, 0))

-- 10. unequip removes all affixes of mask 4
item.equipped = false
player.equipped[3] = nil
fireUnequip(player, item, 3)
assert(totalMod(2, 0) == 0 and totalMod(11, 0) == 0 and totalMod(6, 0) == 0, "unequip should remove all mask 4 effects")

-- 11. re-equip mask 4, then CLRE clears all
item.equipped = true
item.slot = 3
player.equipped[3] = item
fireEquip(player, item, 3)
assert(totalMod(2, 0) == 10, "re-equip should apply sta 10")
sendSay("CLRE;6;4")
assert(item.data == 0, "CLRE should clear mask")
assert(totalMod(2, 0) == 0 and totalMod(11, 0) == 0 and totalMod(6, 0) == 0, "CLRE should remove all effects")
item.equipped = false
player.equipped[3] = nil
fireUnequip(player, item, 3)
assert(totalMod(2, 0) == 0 and totalMod(11, 0) == 0 and totalMod(6, 0) == 0, "unequip after clear must not go negative")

-- 12. bag mapping + ADD on bag item: client bag 0 slot 1 -> server (255, 23)
local bagItem = Item.new(94, 117, player)
player.items["b255:23"] = bagItem
sendSay("ADD;7;0;1;1001")
sendSay("ADD;8;0;1;1002")
assert(bagItem.data == 3, "bag ADD 1001+1002 should produce mask 3, got " .. bagItem.data)
assert(totalMod(5, 0) == 0 and totalMod(0, 0) == 0, "bag item must not apply effects while in bag")
player.sent = {}
sendSay("Q;9;S;0;1")
assert(sentHas("A;9;3;1;2;"), "bag query should return mask 3 with 2 lines")

-- 13. two equipped items with same affix stack; each unequip removes one
local item2 = Item.new(85, 38, player)
item2.data = 1
item2.equipped = true
item2.slot = 3
player.equipped[3] = item2
fireEquip(player, item2, 3)
assert(totalMod(5, 0) == 100, "item2 equip should add +100 health, got " .. totalMod(5, 0))
item2.equipped = false
player.equipped[3] = nil
fireUnequip(player, item2, 3)
assert(totalMod(5, 0) == 0, "item2 unequip should remove +100 health, got " .. totalMod(5, 0))

-- 14. API Add/Remove/Set/Clear on bag item
local apiItem = Item.new(95, 117, player)
assert(ItemAffix.Add(apiItem, 1001) == 0, "Add should return old mask 0")
assert(apiItem.data == 1, "Add 1001 -> mask 1, got " .. apiItem.data)
assert(ItemAffix.Add(apiItem, 1002) == 1, "Add 1002 should return old mask 1")
assert(apiItem.data == 3, "Add 1002 -> mask 3, got " .. apiItem.data)
assert(ItemAffix.Remove(apiItem, 1001) == 3, "Remove 1001 should return old mask 3")
assert(apiItem.data == 2, "Remove 1001 -> mask 2, got " .. apiItem.data)
assert(ItemAffix.Clear(apiItem) == 2, "Clear should return old mask 2")
assert(apiItem.data == 0, "Clear -> mask 0")

-- 15. percent effect (1017 = health +10%, mod=3 -> TOTAL_PCT idx 5, pctType 1)
item.equipped = true
item.slot = 3
player.equipped[3] = item
item.data = 0
fireEquip(player, item, 3)
sendSay("SETE;10;4;1017")
assert(item.data == 2 ^ 16, "SETE 1017 should set bit16, got " .. item.data)
assert(near(pctVal(5, 1), 1.10), "health TOTAL_PCT should be 1.10, got " .. pctVal(5, 1))
sendSay("REME;11;4;1017")
assert(item.data == 0, "REME 1017 should clear bit16")
assert(near(pctVal(5, 1), 1.0), "health TOTAL_PCT should return to 1.0, got " .. pctVal(5, 1))

-- 16. AP flat uses TOTAL_VALUE (mod=1) so it is not overwritten by UpdateAttackPowerAndDamage
sendSay("SETE;12;4;1011")
assert(item.data == 2 ^ 10, "SETE 1011 should set bit10")
assert(totalMod(18, 1) == 30, "ap TOTAL_VALUE should be 30, got " .. totalMod(18, 1))
assert(totalMod(18, 0) == 0, "ap BASE_VALUE must stay 0")
-- 1013 weapon damage +5 on all three damage mods (TOTAL_VALUE)
sendSay("SETE;13;4;1013")
assert(totalMod(20, 1) == 5 and totalMod(21, 1) == 5 and totalMod(22, 1) == 5, "weapon dmg +5 should apply to main/off/ranged")
assert(totalMod(18, 1) == 0, "replacing 1011 should remove ap +30")

-- 17. aura affix 1024 (+1% crit via spell 28118): equip one item -> 1 instance
sendSay("SETE;14;4;1024")
assert(player.auras[28118] == 1, "1024 should add 1 aura 28118, got " .. tostring(player.auras[28118]))
-- second equipped item with same aura affix -> 2 instances
local item3 = Item.new(86, 39, player)
item3.data = 2 ^ 23
item3.equipped = true
item3.slot = 4
player.equipped[4] = item3
fireEquip(player, item3, 4)
assert(player.auras[28118] == 2, "two items with 1024 should stack to 2 auras, got " .. tostring(player.auras[28118]))
-- unequip one -> back to 1
item3.equipped = false
player.equipped[4] = nil
fireUnequip(player, item3, 4)
assert(player.auras[28118] == 1, "unequip one should leave 1 aura, got " .. tostring(player.auras[28118]))
-- unequip last -> 0
item.equipped = false
player.equipped[3] = nil
fireUnequip(player, item, 3)
assert((player.auras[28118] or 0) == 0, "unequip last should leave 0 auras, got " .. tostring(player.auras[28118]))

-- 18. resurrect re-syncs auras (death clears them)
item.equipped = true
item.slot = 3
player.equipped[3] = item
item.data = 2 ^ 23 + 2 ^ 24   -- 1024 crit +1% + 1025 hit +4%
fireEquip(player, item, 3)
assert(player.auras[28118] == 1 and player.auras[15467] == 1, "equip should add both aura affixes")
player.auras = {}             -- simulate death removing non-persistent auras
fireResurrect(player)
assert(player.auras[28118] == 1 and player.auras[15467] == 1, "resurrect should re-add aura affixes")

-- 19. CLRE on equipped item removes aura affixes too
sendSay("CLRE;15;4")
assert(item.data == 0, "CLRE should clear mask")
assert((player.auras[28118] or 0) == 0 and (player.auras[15467] or 0) == 0, "CLRE should remove auras")
item.equipped = false
player.equipped[3] = nil
fireUnequip(player, item, 3)

print("ALL_MOCK_TESTS_PASSED")
