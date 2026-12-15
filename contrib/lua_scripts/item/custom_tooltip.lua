--
-- CustomTooltip —— 不改 C++ / 不改数据库 / 不改 DBC，用纯 Lua 定制物品在客户端显示的数据
--
-- ============================ 原理 ============================
-- 客户端把鼠标移到物品上时，会发 CMSG_ITEM_QUERY_SINGLE (0x056) 询问服务端；
-- 服务端 C++ 的 WorldSession::HandleItemQuerySingleOpcode 读 item_template（ItemPrototype）
-- 拼出 SMSG_ITEM_QUERY_SINGLE_RESPONSE (0x058) 发回，客户端拿这个包渲染名称/品质颜色/
-- 图标模型/属性文字/描述/需求等级等。
--
-- Eluna 提供：
--   1) RegisterPacketEvent(opcode, PACKET_EVENT_ON_PACKET_RECEIVE=5, fn)
--      钩子拿到的是包的「副本」（ElunaObjectValueImpl<WorldPacket>），读取不会消耗原包的读指针；
--      回调 return false 可以阻止 C++ 默认处理器继续执行。
--   2) CreatePacket(opcode, size) + player:SendPacket(pkt) 可以主动发任意包。
--
-- 所以本脚本拦截 0x056：
--   - 物品不在 CFG.items 里：直接返回（不读包、不拦截），完全走 C++ 默认逻辑；
--   - 物品在 CFG.items 里：用 item_template 原行做底，套用配置里的覆盖字段，
--     自己拼一个 0x058 发回去，并 return false 阻止 C++ 再发一遍。
-- 全程不需要改 item_template、不需要改 SpellItemEnchantment.dbc / ItemRandomProperties.dbc，
-- 也不需要重新打包 MPQ。只需 .reload eluna（改完配置客户端要重新登录，客户端有物品缓存）。
--
-- 注意：这是「显示层」覆盖。服务端实际行为（装备加什么属性、使用效果、价格、掉落等）
-- 仍然按 item_template 里的原始行计算；客户端角色面板上的属性来自服务端 update 字段，
-- 也不会变。要改真实行为还是得动 item_template 或 C++。
--
-- ============================ 配置 ============================
-- CFG.items 的键 = 物品 entry（item_template.entry），值 = 想覆盖的字段。
-- 字段名与 item_template 列名一致（小写），没写的字段自动沿用原行：
--
-- CFG.items = {
--     [19019] = {
--         name        = "霜之哀伤",             -- 名称不要写颜色码，品质颜色由 quality 决定
--         quality     = 5,                      -- 0灰 1白 2绿 3蓝 4紫 5橙
--         itemlevel   = 80,
--         requiredlevel = 60,
--         displayid   = 30606,                  -- 客户端 ItemDisplayInfo.dbc 里的模型/图标 ID
--         description = "被诅咒的符文剑，低语着亡者的名字。",
--         stat_type1  = 7,                      -- 属性类型（7 = 力量，见 item_template stat_type 枚举）
--         stat_value1 = 30,
--         stat_type2  = 5,
--         stat_value2 = 20,
--         dmg_min1    = 60.0,
--         dmg_max1    = 90.0,
--         dmg_type1   = 0,
--         delay       = 2600,
--         bonding     = 1,
--         maxdurability = 125,
--     },
-- }
--
-- 可覆盖字段就是下面 COLS 表里除 entry 外的任意列（含 stat_typeN/stat_valueN、
-- dmg_minN/dmg_maxN/dmg_typeN、spellid_N/spelltrigger_N/spellcharges_N/
-- spellcooldown_N/spellcategory_N/spellcategorycooldown_N 等）。
--

local CFG = {
    enabled = true,
    debug   = true,   -- 加载时打印每个配置条目的回包字节数，便于核对
    items   = {
        -- 示例（默认注释掉，按需取消注释并改字段）：
        -- [19019] = {
        --     name        = "被改名的雷霆之怒",
        --     quality     = 5,
        --     description = "Lua 包覆盖测试：这句描述来自 custom_tooltip.lua",
        --     stat_type1  = 7,
        --     stat_value1 = 99,
        -- },
    },
}

-- 1.12 协议 SMSG_ITEM_QUERY_SINGLE_RESPONSE 的字段顺序与类型，
-- 与 src/game/Entities/ItemHandler.cpp::HandleItemQuerySingleOpcode 一一对应。
-- kind: u = uint32, i = int32, f = float, s = cstring
local COLS = {
    { "entry", "u" }, { "class", "u" }, { "subclass", "u" }, { "name", "s" },
    { "displayid", "u" }, { "quality", "u" }, { "flags", "u" },
    { "buyprice", "u" }, { "sellprice", "u" }, { "inventorytype", "u" },
    { "allowableclass", "i" }, { "allowablerace", "i" },
    { "itemlevel", "u" }, { "requiredlevel", "u" },
    { "requiredskill", "u" }, { "requiredskillrank", "u" },
    { "requiredspell", "u" }, { "requiredhonorrank", "u" },
    { "requiredcityrank", "u" }, { "requiredreputationfaction", "u" },
    { "requiredreputationrank", "u" },
    { "maxcount", "u" }, { "stackable", "u" }, { "containerslots", "u" },
}

for i = 1, 10 do
    COLS[#COLS + 1] = { "stat_type" .. i, "u" }
    COLS[#COLS + 1] = { "stat_value" .. i, "i" }
end

for i = 1, 5 do
    COLS[#COLS + 1] = { "dmg_min" .. i, "f" }
    COLS[#COLS + 1] = { "dmg_max" .. i, "f" }
    COLS[#COLS + 1] = { "dmg_type" .. i, "u" }
end

for _, c in ipairs({
    "armor", "holy_res", "fire_res", "nature_res", "frost_res", "shadow_res", "arcane_res",
    "delay", "ammo_type",
}) do
    COLS[#COLS + 1] = { c, "u" }
end
COLS[#COLS + 1] = { "rangedmodrange", "f" }

for i = 1, 5 do
    COLS[#COLS + 1] = { "spellid_" .. i, "u" }
    COLS[#COLS + 1] = { "spelltrigger_" .. i, "u" }
    COLS[#COLS + 1] = { "spellcharges_" .. i, "i" }
    COLS[#COLS + 1] = { "spellcooldown_" .. i, "i" }
    COLS[#COLS + 1] = { "spellcategory_" .. i, "u" }
    COLS[#COLS + 1] = { "spellcategorycooldown_" .. i, "i" }
end

for _, c in ipairs({
    "bonding", "description", "pagetext", "languageid", "pagematerial",
    "startquest", "lockid", "material", "sheath", "randomproperty", "block",
    "itemset", "maxdurability", "area", "map", "bagfamily",
}) do
    COLS[#COLS + 1] = { c, c == "description" and "s" or "u" }
end

local COLS_SQL = {}
for i, col in ipairs(COLS) do
    COLS_SQL[i] = col[1]
end
COLS_SQL = table.concat(COLS_SQL, ",")

local OPCODE_CMSG_ITEM_QUERY_SINGLE = 0x056
local OPCODE_SMSG_ITEM_QUERY_SINGLE_RESPONSE = 0x058
local PACKET_EVENT_ON_PACKET_RECEIVE = 5
local ITEM_CLASS_CONSUMABLE = 4

local function log(msg)
    print("[custom_tooltip] " .. tostring(msg))
end

local function u32(v)
    v = math.floor(tonumber(v) or 0)
    if v < 0 then
        v = v + 4294967296
    end
    return v
end

-- 读取 item_template 原始行（只读查询，不修改任何数据）
local function load_row(entry)
    if not WorldDBQuery then
        return nil
    end
    entry = math.floor(tonumber(entry) or 0)
    if entry <= 0 then
        return nil
    end

    local Q = WorldDBQuery("SELECT " .. COLS_SQL .. " FROM item_template WHERE entry = " .. entry)
    if not Q or Q:GetRowCount() <= 0 then
        return nil
    end

    local row = {}
    for i, col in ipairs(COLS) do
        local idx = i - 1
        local name, kind = col[1], col[2]
        if kind == "s" then
            row[name] = Q:GetString(idx)
        elseif kind == "f" then
            row[name] = Q:GetFloat(idx)
        elseif kind == "i" then
            row[name] = Q:GetInt32(idx)
        else
            row[name] = Q:GetUInt32(idx)
        end
    end
    return row
end

local cache = {}

-- 合并：item_template 原行 + CFG.items 覆盖
local function build_data(entry)
    local ov = CFG.items[entry]
    if not ov then
        return nil
    end

    local base = cache[entry]
    if not base then
        base = load_row(entry)
        if not base then
            return nil
        end
        cache[entry] = base
    end

    local d = {}
    for k, v in pairs(base) do
        d[k] = v
    end
    for k, v in pairs(ov) do
        d[k] = v
    end
    d.entry = entry
    return d
end

-- 拼 1.12 的 SMSG_ITEM_QUERY_SINGLE_RESPONSE
local function write_response(pkt, d)
    local bytes = 0
    local function wl(v) pkt:WriteULong(u32(v)); bytes = bytes + 4 end
    local function wi(v) pkt:WriteLong(tonumber(v) or 0); bytes = bytes + 4 end
    local function wf(v) pkt:WriteFloat(tonumber(v) or 0); bytes = bytes + 4 end
    local function wb(v) pkt:WriteUByte(v); bytes = bytes + 1 end
    local function ws(v) v = v or ""; pkt:WriteString(v); bytes = bytes + #v + 1 end

    wl(d.entry)
    wl(u32(d.class))
    wl(d.class == ITEM_CLASS_CONSUMABLE and 0 or u32(d.subclass))

    ws(d.name or "")
    wb(0)
    wb(0)
    wb(0)

    wl(u32(d.displayid))
    wl(u32(d.quality))
    wl(u32(d.flags))
    wl(u32(d.buyprice))
    wl(u32(d.sellprice))
    wl(u32(d.inventorytype))

    wi(tonumber(d.allowableclass) or -1)
    wi(tonumber(d.allowablerace) or -1)

    wl(u32(d.itemlevel))
    wl(u32(d.requiredlevel))
    wl(u32(d.requiredskill))
    wl(u32(d.requiredskillrank))
    wl(u32(d.requiredspell))
    wl(u32(d.requiredhonorrank))
    wl(u32(d.requiredcityrank))
    wl(u32(d.requiredreputationfaction))
    wl(u32(d.requiredreputationfaction) > 0 and u32(d.requiredreputationrank) or 0)
    wl(u32(d.maxcount))
    wl(u32(d.stackable))
    wl(u32(d.containerslots))

    for i = 1, 10 do
        wl(u32(d["stat_type" .. i]))
        wi(tonumber(d["stat_value" .. i]) or 0)
    end

    for i = 1, 5 do
        wf(tonumber(d["dmg_min" .. i]) or 0)
        wf(tonumber(d["dmg_max" .. i]) or 0)
        wl(u32(d["dmg_type" .. i]))
    end

    wl(u32(d.armor))
    wl(u32(d.holy_res))
    wl(u32(d.fire_res))
    wl(u32(d.nature_res))
    wl(u32(d.frost_res))
    wl(u32(d.shadow_res))
    wl(u32(d.arcane_res))

    wl(u32(d.delay))
    wl(u32(d.ammo_type))
    wf(tonumber(d.rangedmodrange) or 0)

    for i = 1, 5 do
        local sid = u32(d["spellid_" .. i])
        if sid > 0 then
            wl(sid)
            wl(u32(d["spelltrigger_" .. i]))
            wi(tonumber(d["spellcharges_" .. i]) or 0)

            local cd = tonumber(d["spellcooldown_" .. i]) or -1
            local catcd = tonumber(d["spellcategorycooldown_" .. i]) or -1
            if cd >= 0 or catcd >= 0 then
                -- 与 C++ 一致：item_template 里配了冷却就用 item_template 的值
                wl(u32(cd))
                wl(u32(d["spellcategory_" .. i]))
                wl(u32(catcd))
            else
                -- C++ 这里会回退到 Spell.dbc 的 RecoveryTime/Category/CategoryRecoveryTime，
                -- Eluna 在 CMangos 分支读不到 Spell.dbc 冷却，只能发 0（仅影响 tooltip 冷却显示）
                wl(0)
                wl(0)
                wl(0)
            end
        else
            -- 与 C++ 一致：Spell.dbc 查不到该法术时的空槽
            wl(0)
            wl(0)
            wl(0)
            wl(u32(-1))
            wl(0)
            wl(u32(-1))
        end
    end

    wl(u32(d.bonding))
    ws(d.description or "")
    wl(u32(d.pagetext))
    wl(u32(d.languageid))
    wl(u32(d.pagematerial))
    wl(u32(d.startquest))
    wl(u32(d.lockid))
    wl(u32(d.material))
    wl(u32(d.sheath))
    wl(u32(d.randomproperty))
    wl(u32(d.block))
    wl(u32(d.itemset))
    wl(u32(d.maxdurability))
    wl(u32(d.area))
    wl(u32(d.map))
    wl(u32(d.bagfamily))
    return bytes
end

local function make_packet(d)
    local pkt = CreatePacket(OPCODE_SMSG_ITEM_QUERY_SINGLE_RESPONSE, 600)
    local size = write_response(pkt, d)
    return pkt, size
end

-- 收到客户端物品查询：只处理配置过的 entry
local function on_item_query(event, packet, player)
    if not player then
        return
    end

    local ok, entry = pcall(function()
        return packet:ReadULong()
    end)
    if not ok or not entry then
        return
    end

    if not CFG.items[entry] then
        return -- 不拦截：C++ 默认处理器照常回包（钩子里的包是副本，原包读指针没动）
    end

    local data = build_data(entry)
    if not data then
        log("entry " .. tostring(entry) .. " 在 item_template 中不存在，放行给默认处理器")
        return
    end

    local built, pkt = pcall(make_packet, data)
    if not built or not pkt then
        log("构造回包失败 entry=" .. tostring(entry) .. "：" .. tostring(pkt))
        return -- 失败就放行，避免客户端卡在「正在获取物品信息」
    end

    player:SendPacket(pkt)
    return false -- 阻止 C++ 默认处理器再发一份
end

-- 只在 world 状态（map = -1）注册：OnPacketReceive 走的是 sWorld.GetEluna()，
-- 而且 WorldDBQuery 在 map 状态不存在
local isWorld = pcall(GetPlayersInWorld)
if isWorld and CFG.enabled then
    RegisterPacketEvent(OPCODE_CMSG_ITEM_QUERY_SINGLE, PACKET_EVENT_ON_PACKET_RECEIVE, on_item_query)

    local n = 0
    for entry, _ in pairs(CFG.items) do
        n = n + 1
        local data = build_data(entry)
        if not data then
            log("配置了 entry=" .. tostring(entry) .. " 但 item_template 查无此行，已忽略")
        elseif CFG.debug then
            local ok, pkt, size = pcall(make_packet, data)
            if ok and pkt then
                log(string.format("entry=%d 已启用覆盖：name=%q 回包=%d 字节",
                    entry, tostring(data.name), size))
            else
                log("entry=" .. tostring(entry) .. " 回包构造失败：" .. tostring(pkt))
            end
        end
    end
    log(string.format("已注册物品查询拦截，配置条目数=%d", n))
end
