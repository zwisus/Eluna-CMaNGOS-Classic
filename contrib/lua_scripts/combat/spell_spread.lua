--
-- SpellSpread —— 单体伤害技能 40 码群体化
--
-- 规则：
--   * 玩家对敌对目标成功施放「单体伤害技能」时，对 40 码内、玩家视野内
--     （LOS，无视角度）、且已经在战斗中的其他敌对生物被动施放同一个法术。
--   * 伤害形式不限：直接伤害、DoT、混合伤害都收录。
--   * 引导式法术、AoE、链式、多重目标技能不收录。
--   * 次要目标必须满足：存活、敌对且可攻击、在战斗中、40 码内、有 LOS、
--     不是原目标。
--   * 延迟 50ms 再补施放，让主目标先完成施法结算，避免连击点/能量/圣印等
--     被提前消耗导致主目标伤害异常。
--   * 审判（20271）单独处理：主目标先消耗圣印，再按施放瞬间的圣印对次要
--     目标补施放对应审判；只有正义圣印/命令圣印（伤害型审判）会扩散。
--
-- 法术表来源：classicmangos.spell_template 自动筛选（非被动、非引导、非自动
-- 重复、非链式、MaxAffectedTargets<=1、单体敌对目标 6、伤害/周期伤害效果），
-- 并额外要求「瞬发或带蓝耗」，保证被动施放时必定瞬发（timer=0），不会出现
-- 延迟读条以 skipCheck=false 再次回调造成递归。手工补充：
--   5308/20658/20660/20661/20662  斩杀（dummy + trigger 26651）
--   9005/9823/9827                突袭（trigger 流血）
--   20473/20929/20930             神圣震击（dummy 脚本按目标敌我造成伤害/治疗）
--   19386/24132/24133             翼龙钉刺（沉睡结束后触发 DoT）
--   75/5019                       自动射击（猎人）、射击（魔杖）——远程自动普攻
-- 审判 20271 见 JUDGEMENT_BY_SEAL。
--
-- 关于普通攻击：
--   * 远程自动普攻（自动射击 75、魔杖射击 5019、投掷 2764）本质是自动重复
--     施放的法术，会触发 on_spell_cast（skipCheck=false），因此可以扩散。
--     次要目标走真实施法结算（命中/暴击/偏斜等），猎人每次额外目标会多消耗
--     1 支箭/子弹（引擎 TakeAmmo 所致）；魔杖不耗弹药。
--   * 近战白字普攻不是法术施放，CMaNGOS 的 Eluna 没有玩家近战挥砍/伤害事件，
--     不改 C++ 无法捕获，故不在本脚本能力范围内。
--
-- 新增/移除法术：直接改 SPREAD_SPELLS 表即可。
--

local CFG = {
    range             = 40,    -- 扩散半径（码）
    delay             = 50,    -- 延迟补施放（毫秒）
    hostileCheckRange = 60,    -- 判定原目标是否敌对/可攻击的扫描半径
    debug             = false, -- 调试日志开关
}

local JUDGEMENT_CAST = 20271

-- 伤害型审判：圣印 id -> 对应审判法术 id（取自 spell_template.EffectBasePoints3 + 1）
-- 光明/智慧/公正/十字军审判不造成伤害，不扩散。
local JUDGEMENT_BY_SEAL = {
    -- 正义圣印
    [20154] = 20187,
    [21084] = 20187,
    [20287] = 20280,
    [20288] = 20281,
    [20289] = 20282,
    [20290] = 20283,
    [20291] = 20284,
    [20292] = 20285,
    [20293] = 20286,
    -- 命令圣印
    [20375] = 20425,
    [20915] = 20962,
    [20918] = 20961,
    [20919] = 20967,
    [20920] = 20968,
}

-- 审判伤害法术集合（由 JUDGEMENT_BY_SEAL 派生）。
-- 核心脚本 spell_judgement 用 TRIGGERED_IGNORE_GCD|IGNORE_CURRENT_CASTED_SPELL|
-- IGNORE_HIT_CALCULATION（不含 TRIGGERED_OLD_TRIGGERED）对主目标施放这些法术，
-- 因此它们会再次触发 on_spell_cast(skipCheck=false)。若再按普通法术扩散，会与
-- 20271 分支安排的扩散重复，导致额外目标吃两次审判伤害。这里统一忽略直接回调，
-- 只允许通过 20271 分支扩散。
local JUDGEMENT_DAMAGE = {}
for _, judgeId in pairs(JUDGEMENT_BY_SEAL) do
    JUDGEMENT_DAMAGE[judgeId] = true
end

-- 可扩散的单体伤害法术（共 1539 个）
local SPREAD_SPELLS = {
    [53]=true, [60]=true, [61]=true, [68]=true, [72]=true, [76]=true, [78]=true, [87]=true,
    [96]=true, [101]=true, [116]=true, [133]=true, [142]=true, [143]=true, [145]=true, [172]=true,
    [205]=true, [271]=true, [278]=true, [279]=true, [284]=true, [285]=true, [315]=true, [339]=true,
    [348]=true, [403]=true, [529]=true, [545]=true, [548]=true, [585]=true, [589]=true, [591]=true,
    [594]=true, [598]=true, [603]=true, [678]=true, [679]=true, [680]=true, [686]=true, [690]=true,
    [694]=true, [695]=true, [701]=true, [703]=true, [705]=true, [707]=true, [744]=true, [748]=true,
    [749]=true, [751]=true, [752]=true, [753]=true, [761]=true, [762]=true, [772]=true, [801]=true,
    [837]=true, [879]=true, [899]=true, [911]=true, [915]=true, [923]=true, [937]=true, [943]=true,
    [951]=true, [957]=true, [970]=true, [980]=true, [984]=true, [992]=true, [1004]=true, [1014]=true,
    [1062]=true, [1079]=true, [1082]=true, [1084]=true, [1088]=true, [1092]=true, [1094]=true, [1096]=true,
    [1106]=true, [1110]=true, [1464]=true, [1495]=true, [1608]=true, [1628]=true, [1629]=true, [1671]=true,
    [1672]=true, [1708]=true, [1709]=true, [1715]=true, [1752]=true, [1757]=true, [1758]=true, [1759]=true,
    [1760]=true, [1766]=true, [1767]=true, [1768]=true, [1769]=true, [1770]=true, [1776]=true, [1777]=true,
    [1794]=true, [1795]=true, [1796]=true, [1797]=true, [1798]=true, [1822]=true, [1823]=true, [1824]=true,
    [1866]=true, [1906]=true, [1918]=true, [1920]=true, [1921]=true, [1922]=true, [1943]=true, [1960]=true,
    [1971]=true, [1972]=true, [1973]=true, [1978]=true, [2098]=true, [2111]=true, [2112]=true, [2113]=true,
    [2128]=true, [2129]=true, [2130]=true, [2131]=true, [2136]=true, [2137]=true, [2138]=true, [2431]=true,
    [2495]=true, [2537]=true, [2589]=true, [2590]=true, [2591]=true, [2606]=true, [2607]=true, [2608]=true,
    [2609]=true, [2610]=true, [2626]=true, [2627]=true, [2628]=true, [2629]=true, [2630]=true, [2653]=true,
    [2677]=true, [2679]=true, [2680]=true, [2681]=true, [2682]=true, [2691]=true, [2697]=true, [2699]=true,
    [2700]=true, [2701]=true, [2702]=true, [2707]=true, [2709]=true, [2710]=true, [2711]=true, [2712]=true,
    [2717]=true, [2719]=true, [2720]=true, [2721]=true, [2722]=true, [2727]=true, [2728]=true, [2729]=true,
    [2730]=true, [2731]=true, [2764]=true, [2767]=true, [2816]=true, [2818]=true, [2819]=true, [2912]=true,
    [2922]=true, [2941]=true, [2943]=true, [2944]=true, [2948]=true, [2973]=true, [2974]=true, [3009]=true,
    [3010]=true, [3011]=true, [3029]=true, [3035]=true, [3036]=true, [3037]=true, [3038]=true, [3044]=true,
    [3108]=true, [3110]=true, [3121]=true, [3130]=true, [3140]=true, [3147]=true, [3205]=true, [3206]=true,
    [3207]=true, [3234]=true, [3242]=true, [3261]=true, [3358]=true, [3388]=true, [3393]=true, [3446]=true,
    [3466]=true, [3551]=true, [3597]=true, [3602]=true, [3668]=true, [3674]=true, [3743]=true, [4102]=true,
    [4159]=true, [4160]=true, [4240]=true, [4244]=true, [4280]=true, [4282]=true, [4285]=true, [4504]=true,
    [4505]=true, [4940]=true, [5105]=true, [5154]=true, [5156]=true, [5158]=true, [5176]=true, [5177]=true,
    [5178]=true, [5179]=true, [5180]=true, [5195]=true, [5196]=true, [5201]=true, [5221]=true, [5263]=true,
    [5276]=true, [5308]=true, [5372]=true, [5374]=true, [5376]=true, [5416]=true, [5422]=true, [5569]=true,
    [5570]=true, [5597]=true, [5598]=true, [5614]=true, [5615]=true, [5676]=true, [5679]=true, [5918]=true,
    [6041]=true, [6060]=true, [6061]=true, [6174]=true, [6175]=true, [6186]=true, [6207]=true, [6208]=true,
    [6209]=true, [6217]=true, [6222]=true, [6223]=true, [6304]=true, [6347]=true, [6353]=true, [6409]=true,
    [6435]=true, [6465]=true, [6466]=true, [6531]=true, [6546]=true, [6547]=true, [6548]=true, [6552]=true,
    [6554]=true, [6555]=true, [6560]=true, [6564]=true, [6566]=true, [6568]=true, [6572]=true, [6574]=true,
    [6595]=true, [6647]=true, [6660]=true, [6685]=true, [6748]=true, [6751]=true, [6760]=true, [6761]=true,
    [6762]=true, [6772]=true, [6780]=true, [6785]=true, [6787]=true, [6789]=true, [6800]=true, [6807]=true,
    [6808]=true, [6809]=true, [6927]=true, [6949]=true, [6958]=true, [6979]=true, [6980]=true, [6984]=true,
    [6985]=true, [6996]=true, [7027]=true, [7028]=true, [7029]=true, [7092]=true, [7101]=true, [7122]=true,
    [7159]=true, [7160]=true, [7268]=true, [7269]=true, [7270]=true, [7288]=true, [7322]=true, [7357]=true,
    [7365]=true, [7367]=true, [7372]=true, [7373]=true, [7379]=true, [7384]=true, [7400]=true, [7402]=true,
    [7482]=true, [7588]=true, [7641]=true, [7648]=true, [7712]=true, [7714]=true, [7715]=true, [7716]=true,
    [7717]=true, [7718]=true, [7719]=true, [7799]=true, [7800]=true, [7801]=true, [7802]=true, [7814]=true,
    [7815]=true, [7816]=true, [7887]=true, [7891]=true, [7938]=true, [7947]=true, [8034]=true, [8037]=true,
    [8042]=true, [8044]=true, [8045]=true, [8046]=true, [8050]=true, [8052]=true, [8053]=true, [8056]=true,
    [8058]=true, [8060]=true, [8092]=true, [8102]=true, [8103]=true, [8104]=true, [8105]=true, [8106]=true,
    [8129]=true, [8131]=true, [8151]=true, [8242]=true, [8246]=true, [8257]=true, [8295]=true, [8313]=true,
    [8355]=true, [8382]=true, [8391]=true, [8400]=true, [8401]=true, [8402]=true, [8406]=true, [8407]=true,
    [8408]=true, [8412]=true, [8413]=true, [8418]=true, [8419]=true, [8444]=true, [8445]=true, [8446]=true,
    [8555]=true, [8598]=true, [8621]=true, [8623]=true, [8624]=true, [8627]=true, [8629]=true, [8631]=true,
    [8632]=true, [8633]=true, [8639]=true, [8640]=true, [8646]=true, [8676]=true, [8680]=true, [8685]=true,
    [8689]=true, [8716]=true, [8721]=true, [8724]=true, [8725]=true, [8818]=true, [8820]=true, [8823]=true,
    [8824]=true, [8905]=true, [8921]=true, [8924]=true, [8925]=true, [8926]=true, [8927]=true, [8928]=true,
    [8929]=true, [8949]=true, [8950]=true, [8951]=true, [8972]=true, [8992]=true, [9005]=true, [9007]=true,
    [9034]=true, [9053]=true, [9057]=true, [9080]=true, [9162]=true, [9275]=true, [9481]=true, [9487]=true,
    [9488]=true, [9492]=true, [9493]=true, [9532]=true, [9552]=true, [9591]=true, [9613]=true, [9672]=true,
    [9734]=true, [9739]=true, [9745]=true, [9752]=true, [9771]=true, [9796]=true, [9823]=true, [9824]=true,
    [9826]=true, [9827]=true, [9829]=true, [9830]=true, [9833]=true, [9834]=true, [9835]=true, [9849]=true,
    [9850]=true, [9852]=true, [9853]=true, [9866]=true, [9867]=true, [9875]=true, [9876]=true, [9880]=true,
    [9881]=true, [9894]=true, [9896]=true, [9904]=true, [9912]=true, [10073]=true, [10101]=true, [10136]=true,
    [10148]=true, [10149]=true, [10150]=true, [10151]=true, [10179]=true, [10180]=true, [10181]=true, [10197]=true,
    [10199]=true, [10205]=true, [10206]=true, [10207]=true, [10273]=true, [10274]=true, [10277]=true, [10312]=true,
    [10313]=true, [10314]=true, [10332]=true, [10333]=true, [10336]=true, [10337]=true, [10373]=true, [10374]=true,
    [10391]=true, [10392]=true, [10412]=true, [10413]=true, [10414]=true, [10419]=true, [10420]=true, [10444]=true,
    [10447]=true, [10448]=true, [10458]=true, [10472]=true, [10473]=true, [10578]=true, [10591]=true, [10592]=true,
    [10833]=true, [10874]=true, [10875]=true, [10876]=true, [10892]=true, [10893]=true, [10894]=true, [10933]=true,
    [10934]=true, [10945]=true, [10946]=true, [10947]=true, [10966]=true, [11021]=true, [11084]=true, [11267]=true,
    [11268]=true, [11269]=true, [11273]=true, [11274]=true, [11275]=true, [11279]=true, [11280]=true, [11281]=true,
    [11285]=true, [11286]=true, [11289]=true, [11290]=true, [11293]=true, [11294]=true, [11299]=true, [11300]=true,
    [11335]=true, [11336]=true, [11337]=true, [11353]=true, [11354]=true, [11366]=true, [11428]=true, [11430]=true,
    [11442]=true, [11469]=true, [11470]=true, [11471]=true, [11539]=true, [11564]=true, [11565]=true, [11566]=true,
    [11567]=true, [11572]=true, [11573]=true, [11574]=true, [11584]=true, [11585]=true, [11600]=true, [11601]=true,
    [11604]=true, [11605]=true, [11639]=true, [11658]=true, [11659]=true, [11660]=true, [11661]=true, [11665]=true,
    [11667]=true, [11668]=true, [11671]=true, [11672]=true, [11711]=true, [11712]=true, [11713]=true, [11762]=true,
    [11763]=true, [11778]=true, [11779]=true, [11780]=true, [11821]=true, [11824]=true, [11825]=true, [11839]=true,
    [11918]=true, [11921]=true, [11962]=true, [11972]=true, [11976]=true, [11977]=true, [11978]=true, [11981]=true,
    [11998]=true, [12054]=true, [12057]=true, [12161]=true, [12166]=true, [12167]=true, [12170]=true, [12251]=true,
    [12294]=true, [12461]=true, [12466]=true, [12471]=true, [12505]=true, [12522]=true, [12523]=true, [12524]=true,
    [12525]=true, [12526]=true, [12527]=true, [12538]=true, [12540]=true, [12545]=true, [12548]=true, [12551]=true,
    [12553]=true, [12555]=true, [12559]=true, [12654]=true, [12675]=true, [12693]=true, [12721]=true, [12723]=true,
    [12739]=true, [12742]=true, [12871]=true, [13140]=true, [13279]=true, [13281]=true, [13298]=true, [13318]=true,
    [13319]=true, [13322]=true, [13339]=true, [13340]=true, [13341]=true, [13342]=true, [13374]=true, [13375]=true,
    [13398]=true, [13438]=true, [13439]=true, [13440]=true, [13441]=true, [13442]=true, [13443]=true, [13445]=true,
    [13446]=true, [13480]=true, [13482]=true, [13486]=true, [13491]=true, [13518]=true, [13519]=true, [13526]=true,
    [13527]=true, [13549]=true, [13550]=true, [13551]=true, [13552]=true, [13553]=true, [13554]=true, [13555]=true,
    [13579]=true, [13584]=true, [13728]=true, [13729]=true, [13737]=true, [13738]=true, [13748]=true, [13797]=true,
    [13860]=true, [13878]=true, [13880]=true, [13884]=true, [13897]=true, [13901]=true, [13907]=true, [13953]=true,
    [14032]=true, [14033]=true, [14034]=true, [14087]=true, [14099]=true, [14102]=true, [14103]=true, [14105]=true,
    [14106]=true, [14109]=true, [14110]=true, [14118]=true, [14119]=true, [14122]=true, [14126]=true, [14145]=true,
    [14251]=true, [14260]=true, [14261]=true, [14262]=true, [14263]=true, [14264]=true, [14265]=true, [14266]=true,
    [14267]=true, [14268]=true, [14269]=true, [14270]=true, [14271]=true, [14278]=true, [14281]=true, [14282]=true,
    [14283]=true, [14284]=true, [14285]=true, [14286]=true, [14287]=true, [14296]=true, [14298]=true, [14299]=true,
    [14300]=true, [14301]=true, [14331]=true, [14516]=true, [14517]=true, [14518]=true, [14792]=true, [14795]=true,
    [14868]=true, [14873]=true, [14874]=true, [14875]=true, [14895]=true, [14903]=true, [14914]=true, [15039]=true,
    [15040]=true, [15043]=true, [15089]=true, [15095]=true, [15096]=true, [15124]=true, [15207]=true, [15208]=true,
    [15228]=true, [15230]=true, [15232]=true, [15234]=true, [15236]=true, [15238]=true, [15241]=true, [15242]=true,
    [15248]=true, [15254]=true, [15261]=true, [15262]=true, [15263]=true, [15264]=true, [15265]=true, [15266]=true,
    [15267]=true, [15306]=true, [15451]=true, [15472]=true, [15497]=true, [15498]=true, [15499]=true, [15500]=true,
    [15501]=true, [15505]=true, [15530]=true, [15537]=true, [15547]=true, [15570]=true, [15574]=true, [15580]=true,
    [15581]=true, [15582]=true, [15583]=true, [15587]=true, [15592]=true, [15598]=true, [15605]=true, [15607]=true,
    [15608]=true, [15610]=true, [15614]=true, [15615]=true, [15616]=true, [15617]=true, [15618]=true, [15619]=true,
    [15620]=true, [15621]=true, [15643]=true, [15652]=true, [15653]=true, [15654]=true, [15655]=true, [15656]=true,
    [15657]=true, [15661]=true, [15662]=true, [15665]=true, [15667]=true, [15691]=true, [15692]=true, [15695]=true,
    [15708]=true, [15732]=true, [15736]=true, [15749]=true, [15785]=true, [15791]=true, [15793]=true, [15795]=true,
    [15798]=true, [15801]=true, [15860]=true, [15968]=true, [15969]=true, [15976]=true, [16000]=true, [16001]=true,
    [16034]=true, [16067]=true, [16095]=true, [16100]=true, [16128]=true, [16143]=true, [16144]=true, [16186]=true,
    [16243]=true, [16249]=true, [16352]=true, [16353]=true, [16368]=true, [16375]=true, [16393]=true, [16400]=true,
    [16401]=true, [16403]=true, [16405]=true, [16406]=true, [16407]=true, [16408]=true, [16409]=true, [16410]=true,
    [16411]=true, [16412]=true, [16413]=true, [16414]=true, [16415]=true, [16427]=true, [16433]=true, [16454]=true,
    [16495]=true, [16496]=true, [16509]=true, [16511]=true, [16536]=true, [16549]=true, [16553]=true, [16570]=true,
    [16573]=true, [16583]=true, [16608]=true, [16614]=true, [16636]=true, [16782]=true, [16793]=true, [16799]=true,
    [16804]=true, [16805]=true, [16827]=true, [16828]=true, [16829]=true, [16830]=true, [16831]=true, [16832]=true,
    [16837]=true, [16844]=true, [16856]=true, [16898]=true, [17140]=true, [17141]=true, [17142]=true, [17143]=true,
    [17144]=true, [17146]=true, [17147]=true, [17148]=true, [17149]=true, [17153]=true, [17156]=true, [17170]=true,
    [17183]=true, [17194]=true, [17195]=true, [17198]=true, [17234]=true, [17253]=true, [17255]=true, [17256]=true,
    [17257]=true, [17258]=true, [17259]=true, [17260]=true, [17261]=true, [17273]=true, [17274]=true, [17276]=true,
    [17281]=true, [17284]=true, [17287]=true, [17289]=true, [17290]=true, [17292]=true, [17307]=true, [17330]=true,
    [17347]=true, [17348]=true, [17353]=true, [17364]=true, [17393]=true, [17407]=true, [17434]=true, [17435]=true,
    [17439]=true, [17445]=true, [17470]=true, [17483]=true, [17484]=true, [17492]=true, [17503]=true, [17504]=true,
    [17509]=true, [17511]=true, [17547]=true, [17615]=true, [17630]=true, [17692]=true, [17809]=true, [17877]=true,
    [17883]=true, [17919]=true, [17920]=true, [17921]=true, [17922]=true, [17923]=true, [17924]=true, [17925]=true,
    [17926]=true, [17933]=true, [17934]=true, [17935]=true, [17962]=true, [18072]=true, [18075]=true, [18077]=true,
    [18078]=true, [18081]=true, [18082]=true, [18083]=true, [18084]=true, [18085]=true, [18086]=true, [18089]=true,
    [18090]=true, [18091]=true, [18092]=true, [18104]=true, [18105]=true, [18106]=true, [18107]=true, [18108]=true,
    [18111]=true, [18112]=true, [18138]=true, [18152]=true, [18164]=true, [18165]=true, [18187]=true, [18197]=true,
    [18199]=true, [18200]=true, [18202]=true, [18203]=true, [18204]=true, [18205]=true, [18206]=true, [18208]=true,
    [18211]=true, [18214]=true, [18217]=true, [18265]=true, [18266]=true, [18270]=true, [18276]=true, [18277]=true,
    [18279]=true, [18289]=true, [18368]=true, [18389]=true, [18390]=true, [18394]=true, [18398]=true, [18543]=true,
    [18561]=true, [18633]=true, [18652]=true, [18663]=true, [18670]=true, [18763]=true, [18796]=true, [18798]=true,
    [18802]=true, [18809]=true, [18812]=true, [18813]=true, [18817]=true, [18833]=true, [18867]=true, [18868]=true,
    [18869]=true, [18870]=true, [18871]=true, [18879]=true, [18880]=true, [18881]=true, [18930]=true, [18931]=true,
    [18932]=true, [18945]=true, [18958]=true, [18980]=true, [19130]=true, [19131]=true, [19132]=true, [19133]=true,
    [19136]=true, [19249]=true, [19251]=true, [19252]=true, [19253]=true, [19254]=true, [19260]=true, [19267]=true,
    [19268]=true, [19269]=true, [19270]=true, [19276]=true, [19277]=true, [19278]=true, [19279]=true, [19280]=true,
    [19306]=true, [19386]=true, [19393]=true, [19434]=true, [19448]=true, [19450]=true, [19460]=true, [19463]=true,
    [19469]=true, [19471]=true, [19472]=true, [19501]=true, [19503]=true, [19633]=true, [19637]=true, [19643]=true,
    [19644]=true, [19730]=true, [19767]=true, [19771]=true, [19776]=true, [19777]=true, [19785]=true, [19816]=true,
    [19820]=true, [19874]=true, [19901]=true, [20004]=true, [20019]=true, [20187]=true, [20228]=true, [20240]=true,
    [20243]=true, [20253]=true, [20280]=true, [20281]=true, [20282]=true, [20283]=true, [20284]=true, [20285]=true,
    [20286]=true, [20294]=true, [20295]=true, [20297]=true, [20298]=true, [20424]=true, [20463]=true, [20467]=true,
    [20473]=true, [20539]=true, [20559]=true, [20560]=true, [20564]=true, [20586]=true, [20614]=true, [20615]=true,
    [20623]=true, [20647]=true, [20657]=true, [20658]=true, [20660]=true, [20661]=true, [20662]=true, [20678]=true,
    [20679]=true, [20690]=true, [20695]=true, [20696]=true, [20698]=true, [20726]=true, [20751]=true, [20787]=true,
    [20791]=true, [20792]=true, [20793]=true, [20795]=true, [20797]=true, [20800]=true, [20801]=true, [20802]=true,
    [20805]=true, [20806]=true, [20807]=true, [20808]=true, [20811]=true, [20815]=true, [20816]=true, [20819]=true,
    [20820]=true, [20821]=true, [20822]=true, [20823]=true, [20824]=true, [20825]=true, [20826]=true, [20829]=true,
    [20830]=true, [20832]=true, [20869]=true, [20883]=true, [20893]=true, [20900]=true, [20901]=true, [20902]=true,
    [20903]=true, [20904]=true, [20907]=true, [20908]=true, [20909]=true, [20910]=true, [20929]=true, [20930]=true,
    [20963]=true, [20964]=true, [20965]=true, [20966]=true, [21008]=true, [21030]=true, [21072]=true, [21140]=true,
    [21141]=true, [21151]=true, [21159]=true, [21162]=true, [21170]=true, [21401]=true, [21551]=true, [21552]=true,
    [21553]=true, [21668]=true, [21669]=true, [21807]=true, [21889]=true, [21949]=true, [21952]=true, [21961]=true,
    [21987]=true, [22120]=true, [22121]=true, [22189]=true, [22273]=true, [22284]=true, [22290]=true, [22312]=true,
    [22335]=true, [22357]=true, [22411]=true, [22412]=true, [22414]=true, [22416]=true, [22423]=true, [22427]=true,
    [22433]=true, [22482]=true, [22568]=true, [22570]=true, [22572]=true, [22574]=true, [22575]=true, [22582]=true,
    [22591]=true, [22639]=true, [22677]=true, [22682]=true, [22689]=true, [22709]=true, [22713]=true, [22745]=true,
    [22800]=true, [22827]=true, [22828]=true, [22829]=true, [22851]=true, [22853]=true, [22858]=true, [22859]=true,
    [22861]=true, [22862]=true, [22885]=true, [22886]=true, [22887]=true, [22893]=true, [22907]=true, [22911]=true,
    [22916]=true, [22920]=true, [22965]=true, [22994]=true, [23038]=true, [23073]=true, [23104]=true, [23114]=true,
    [23115]=true, [23155]=true, [23169]=true, [23267]=true, [23268]=true, [23275]=true, [23337]=true, [23379]=true,
    [23380]=true, [23417]=true, [23580]=true, [23590]=true, [23592]=true, [23618]=true, [23687]=true, [23774]=true,
    [23848]=true, [23850]=true, [23860]=true, [23865]=true, [23881]=true, [23892]=true, [23893]=true, [23894]=true,
    [23922]=true, [23923]=true, [23924]=true, [23925]=true, [23952]=true, [23959]=true, [23960]=true, [23967]=true,
    [23970]=true, [24016]=true, [24020]=true, [24023]=true, [24042]=true, [24049]=true, [24097]=true, [24111]=true,
    [24118]=true, [24119]=true, [24120]=true, [24132]=true, [24133]=true, [24152]=true, [24170]=true, [24187]=true,
    [24193]=true, [24212]=true, [24213]=true, [24234]=true, [24238]=true, [24239]=true, [24241]=true, [24257]=true,
    [24274]=true, [24275]=true, [24306]=true, [24316]=true, [24331]=true, [24332]=true, [24333]=true, [24336]=true,
    [24337]=true, [24339]=true, [24374]=true, [24388]=true, [24393]=true, [24407]=true, [24408]=true, [24423]=true,
    [24458]=true, [24530]=true, [24573]=true, [24577]=true, [24578]=true, [24579]=true, [24583]=true, [24585]=true,
    [24586]=true, [24587]=true, [24611]=true, [24640]=true, [24648]=true, [24668]=true, [24671]=true, [24685]=true,
    [24779]=true, [24857]=true, [24942]=true, [24957]=true, [24974]=true, [24975]=true, [24976]=true, [24977]=true,
    [25025]=true, [25028]=true, [25052]=true, [25054]=true, [25055]=true, [25187]=true, [25190]=true, [25191]=true,
    [25200]=true, [25286]=true, [25288]=true, [25295]=true, [25298]=true, [25300]=true, [25304]=true, [25306]=true,
    [25307]=true, [25309]=true, [25311]=true, [25346]=true, [25348]=true, [25349]=true, [25373]=true, [25383]=true,
    [25497]=true, [25595]=true, [25598]=true, [25605]=true, [25645]=true, [25651]=true, [25668]=true, [25710]=true,
    [25712]=true, [25713]=true, [25735]=true, [25736]=true, [25737]=true, [25738]=true, [25739]=true, [25740]=true,
    [25741]=true, [25742]=true, [25778]=true, [25779]=true, [25788]=true, [25811]=true, [25821]=true, [25902]=true,
    [25911]=true, [25912]=true, [25997]=true, [26006]=true, [26007]=true, [26050]=true, [26078]=true, [26081]=true,
    [26082]=true, [26098]=true, [26100]=true, [26141]=true, [26194]=true, [26211]=true, [26226]=true, [26233]=true,
    [26282]=true, [26339]=true, [26363]=true, [26364]=true, [26365]=true, [26366]=true, [26367]=true, [26369]=true,
    [26370]=true, [26386]=true, [26415]=true, [26548]=true, [26561]=true, [26601]=true, [26613]=true, [26652]=true,
    [26653]=true, [26654]=true, [26667]=true, [26693]=true, [27254]=true, [27255]=true, [27258]=true, [27261]=true,
    [27553]=true, [27555]=true, [27556]=true, [27557]=true, [27580]=true, [27584]=true, [27605]=true, [27611]=true,
    [27613]=true, [27620]=true, [27632]=true, [27633]=true, [27635]=true, [27638]=true, [27655]=true, [27768]=true,
    [27769]=true, [27770]=true, [27806]=true, [27814]=true, [27919]=true, [28301]=true, [28308]=true, [28317]=true,
    [28329]=true, [28336]=true, [28377]=true, [28378]=true, [28379]=true, [28380]=true, [28381]=true, [28382]=true,
    [28412]=true, [28428]=true, [28467]=true, [28470]=true, [28478]=true, [28608]=true, [28836]=true, [28858]=true,
    [28873]=true, [28882]=true, [28911]=true, [28913]=true, [28969]=true, [29151]=true, [29155]=true, [29163]=true,
    [29228]=true, [29317]=true, [29469]=true, [29470]=true, [29502]=true, [29515]=true, [29607]=true, [29638]=true,
    [29639]=true, [29640]=true, [29641]=true, [29644]=true, [29646]=true, [29647]=true, [29653]=true, [29655]=true,
    [29879]=true, [29915]=true, [30112]=true, [30121]=true, [30285]=true, [31016]=true, [31018]=true, [31378]=true,
    [50000]=true,
    -- 远程自动普攻（自动重复法术，手工收录）
    [75]=true,   -- Auto Shot（猎人自动射击）
    [5019]=true, -- Shoot（魔杖射击）
}

local busy = {}  -- [player guid] = true，防重入

local function debugPrint(fmt, ...)
    if CFG.debug then
        print("[SpellSpread] " .. string.format(fmt, ...))
    end
end

--- 判断目标是否是玩家可攻击的敌对单位（同时要求存活、在扫描距离内、有 LOS）
local function isHostileUnit(player, unit)
    if not unit or not unit:IsAlive() then
        return false
    end
    local guid = unit:GetGUIDLow()
    local list = player:GetUnfriendlyUnitsInRange(CFG.hostileCheckRange)
    if not list then
        return false
    end
    for i = 1, #list do
        local u = list[i]
        if u and u:GetGUIDLow() == guid then
            return true
        end
    end
    return false
end

--- 施放审判瞬间，根据当前圣印返回应扩散的伤害型审判法术 id；没有则返回 nil
local function resolveJudgementSpell(player)
    for sealId, judgeId in pairs(JUDGEMENT_BY_SEAL) do
        if player:HasAura(sealId) then
            return judgeId
        end
    end
    return nil
end

--- 延迟回调：对 40 码内满足条件的其他敌对生物被动施放同一法术
local function castOnOthers(player, spellId, originalGuid)
    if not player or not player:IsInWorld() or not player:IsAlive() then
        return
    end

    local guid = player:GetGUIDLow()
    if busy[guid] then
        return
    end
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
                    local castOk, castErr = pcall(function()
                        player:CastSpell(creature, spellId, true)  -- 被动施放：无消耗/无冷却/不打断
                    end)
                    if castOk then
                        debugPrint("%d -> %s", spellId, tostring(creature:GetName()))
                    else
                        debugPrint("%d -> %s 失败: %s", spellId, tostring(creature:GetName()), tostring(castErr))
                    end
                end
            end
        end
    end)

    busy[guid] = nil
    if not ok then
        print("[SpellSpread] 扩散处理出错: " .. tostring(err))
    end
end

--- 延迟到下一次地图更新再补施放，保证主目标先完成本次施法
local function scheduleSpread(player, spellId, originalGuid)
    player:RegisterEvent(function(_, _, _, p)
        castOnOthers(p or player, spellId, originalGuid)
    end, CFG.delay, 1)
end

-- 只在玩家真正按键施放时触发（skipCheck=false）；被动施放 skipCheck=true，直接忽略
local EV_CAST = events and events.player and events.player.on_spell_cast

if EV_CAST then
    RegisterPlayerEvent(EV_CAST, function(event, player, spell, skipCheck)
        if skipCheck or not player or not spell then
            return
        end

        local guid = player:GetGUIDLow()
        if busy[guid] then
            return
        end

        local ok, err = pcall(function()
            local spellId = spell:GetEntry()
            if not spellId then
                return
            end

            -- 确定实际要扩散的法术
            local spreadSpellId
            if spellId == JUDGEMENT_CAST then
                spreadSpellId = resolveJudgementSpell(player)
                if not spreadSpellId then
                    debugPrint("当前圣印没有伤害型审判，跳过")
                    return
                end
            elseif JUDGEMENT_DAMAGE[spellId] then
                -- 审判脚本对主目标施放审判伤害法术时的二次回调，忽略，避免重复扩散
                return
            elseif SPREAD_SPELLS[spellId] then
                spreadSpellId = spellId
            else
                return
            end

            -- 原目标：优先 Spell 自己的目标，取不到退回当前选择
            local target = spell:GetTarget()
            if target then
                target = target:ToUnit()
            end
            if not target then
                local selection = player:GetSelection()
                if selection then
                    target = selection:ToUnit()
                end
            end
            if not target then
                return
            end
            if target:GetGUIDLow() == guid then
                return
            end
            if not target:IsAlive() then
                return
            end

            -- 原目标必须是敌对可攻击单位（防止神圣震击治疗友方时误扩散）
            if not isHostileUnit(player, target) then
                return
            end

            -- 所有目标都必须在战斗中，避免把未进战的怪拉进来
            if not target:IsInCombat() then
                return
            end

            scheduleSpread(player, spreadSpellId, target:GetGUIDLow())
            debugPrint("安排扩散: 原法术 %d -> 扩散法术 %d, 原目标 guid=%d",
                spellId, spreadSpellId, target:GetGUIDLow())
        end)

        if not ok then
            print("[SpellSpread] 施法处理出错: " .. tostring(err))
        end
    end)
else
    print("[SpellSpread] 警告：取不到 events.player.on_spell_cast，技能扩散不会生效")
end
