-- MHWildsSteamPresence.lua
-- Monster Hunter Wilds Steam Custom Presence (REFramework Script)
-- Standalone: requires only REFramework + reframework/plugins/MHWildsSteamPresence.dll
-- Reads live MHWilds game state (quests, targets, party size, weapon, Grand Hub, locales, field combat)
-- and communicates with MHWildsSteamPresence.dll to update Steam friends status.

local re = re
local sdk = sdk
local imgui = imgui
local json = json
local log = log
local ValueType = ValueType

local INI_PATHS = {
    "reframework/plugins/MHWildsSteamPresence.ini",
    "reframework/data/MHWildsSteamPresence/MHWildsSteamPresence.ini",
}
local DESIRED_JSON = "MHWildsSteamPresence/desired.json"
local STATUS_JSON = "MHWildsSteamPresence/status.json"

local STEAM_MAX_BYTES = 63
local SESSION_LOBBY = 1
local SESSION_QUEST = 2
local SESSION_LINK = 3

local DEFAULT_WEAPON_NAMES_ZH = {
    [0] = "大剑",
    [1] = "片手剑",
    [2] = "双剑",
    [3] = "太刀",
    [4] = "大锤",
    [5] = "狩猎笛",
    [6] = "长枪",
    [7] = "铳枪",
    [8] = "斩斧",
    [9] = "盾斧",
    [10] = "操虫棍",
    [11] = "弓",
    [12] = "重弩",
    [13] = "轻弩",
}

local DEFAULT_WEAPON_NAMES_EN = {
    [0] = "GS",
    [1] = "SnS",
    [2] = "DB",
    [3] = "LS",
    [4] = "Hammer",
    [5] = "HH",
    [6] = "Lance",
    [7] = "GL",
    [8] = "SA",
    [9] = "CB",
    [10] = "IG",
    [11] = "Bow",
    [12] = "HBG",
    [13] = "LBG",
}

local FACILITY_ACTIVITY_ZH = {
    TENT = "在帐篷整备中...",
    TEMPORARY_TENT = "在帐篷整备中...",
    SIMPLE_TENT = "在帐篷整备中...",
    TRAINING_COUNTER = "在锻炼区域练招中...",
    OUTDOOR_COOKING = "烤肉干饭中...",
    DINING_MENU = "干饭中...",
    BARREL_BOWLING = "滚木桶挑战中...",
    POOGIE_MENU = "撸猪中...",
}

-- ============================================================================
-- Safe SDK Helpers
-- ============================================================================

local function try(fn, ...)
    local ok, val = pcall(fn, ...)
    if ok then return val end
    return nil
end

local function find_method(type_name, sig)
    local td = sdk.find_type_definition(type_name)
    if not td then return nil end
    return td:get_method(sig)
end

local function safe_call(obj, name, ...)
    if obj == nil then return nil end
    local args = { ... }
    return try(function()
        return obj:call(name, table.unpack(args))
    end)
end

local function safe_field(obj, name)
    if obj == nil then return nil end
    return try(function()
        return obj:get_field(name)
    end)
end

local function each_item(list, fn)
    if list == nil then return end
    local n = try(function() return list:get_size() end)
    if type(n) ~= "number" then n = safe_call(list, "get_Count") end
    if type(n) ~= "number" or n <= 0 then return end
    for i = 0, n - 1 do
        local item = try(function() return list:get_element(i) end)
        if item == nil then item = safe_call(list, "get_Item", i) end
        if item ~= nil then
            if fn(item, i) == false then break end
        end
    end
end

local function build_enum_map(type_name)
    local out = {}
    local td = sdk.find_type_definition(type_name)
    if not td then return out end
    local fields = try(function() return td:get_fields() end)
    if not fields then return out end
    for _, f in ipairs(fields) do
        if try(function() return f:is_static() end) then
            local v = try(function() return f:get_data(nil) end)
            if type(v) == "number" then
                out[v] = f:get_name()
            end
        end
    end
    return out
end

local function find_enum_value(type_name, name)
    for k, v in pairs(build_enum_map(type_name)) do
        if v == name then return k end
    end
    return nil
end

local function clean_text(s)
    if type(s) ~= "string" then return nil end
    s = s:gsub("<[^>]*>", ""):gsub("[\r\n\t]+", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" then return nil end
    return s
end

local function trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function truncate_utf8_bytes(s, max_bytes)
    if type(s) ~= "string" then return "" end
    if #s <= max_bytes then return s end
    local cut = max_bytes
    while cut > 0 and (s:byte(cut + 1) & 0xC0) == 0x80 do
        cut = cut - 1
    end
    return s:sub(1, cut)
end

-- ============================================================================
-- Cached SDK Methods & Enum Tables
-- ============================================================================

local m_msg_get = find_method("via.gui.message", "get(System.Guid)")
local m_weapon_name = find_method("app.WeaponUtil", "getWeaponTypeName(app.WeaponDef.TYPE)")
local m_hunter_rank = find_method("app.BasicParamUtil", "getHunterRank()")
local m_enemy_name = find_method("app.EnemyDef", "EnemyName(app.EnemyDef.ID)")
local m_enemy_of_key = find_method("app.TargetAccessKeyUtil", "getEnemyCharacter(app.TARGET_ACCESS_KEY, System.Boolean)")
local m_quest_boss_list = find_method("app.QuestUtil", "getActiveQuestTargetBossList()")
local m_create_message = find_method("app.MessageUtil", "createMessage(ace.cGUIMessageInfo)")
local m_stage_full_name = find_method("app.GUIUtilApp.MapUtil", "getStageFullName(app.FieldDef.STAGE, System.Guid)")
local t_guid = sdk.find_type_definition("System.Guid")

local MISSION_TYPES = build_enum_map("app.MissionTypeList.TYPE")
local STAGE_TYPES = build_enum_map("app.FieldDef.STAGE")
local AREA_TYPES = build_enum_map("app.mcHunterLifeArea.AREA_TYPE")
local FACILITY_TYPES = build_enum_map("app.FacilityMenu.TYPE")
local CAMP_MENU_ID = find_enum_value("app.GUIID.ID", "UI090001")

local cache_weapon_names = {}
local cache_enemy_names = {}
local cache_stage_names = {}

local function get_guid_text(guid)
    if guid == nil or not m_msg_get then return nil end
    return clean_text(try(function() return m_msg_get:call(nil, guid) end))
end

local function get_localized_weapon_name(wp_type)
    if type(wp_type) ~= "number" or wp_type < 0 then return nil end
    if cache_weapon_names[wp_type] == nil then
        local name = nil
        if m_weapon_name then
            local guid = try(function() return m_weapon_name:call(nil, wp_type) end)
            name = get_guid_text(guid)
        end
        cache_weapon_names[wp_type] = name or DEFAULT_WEAPON_NAMES_ZH[wp_type] or DEFAULT_WEAPON_NAMES_EN[wp_type] or false
    end
    return cache_weapon_names[wp_type] or nil
end

local function get_localized_enemy_name(em_id)
    if type(em_id) ~= "number" or em_id < 0 then return nil end
    if cache_enemy_names[em_id] == nil then
        local name = nil
        if m_enemy_name then
            local guid = try(function() return m_enemy_name:call(nil, em_id) end)
            name = get_guid_text(guid)
        end
        cache_enemy_names[em_id] = name or false
    end
    return cache_enemy_names[em_id] or nil
end

local function get_localized_stage_name(stage_id)
    if type(stage_id) ~= "number" or stage_id < 0 then return nil end
    if cache_stage_names[stage_id] == nil then
        local name = nil
        if m_stage_full_name and t_guid and ValueType ~= nil then
            local guid = try(function() return ValueType.new(t_guid) end)
            if guid ~= nil then
                local ok = try(function() return m_stage_full_name:call(nil, stage_id, guid:address()) end)
                if ok then
                    name = get_guid_text(guid)
                end
            end
        end
        cache_stage_names[stage_id] = name or false
    end
    return cache_stage_names[stage_id] or nil
end

-- ============================================================================
-- Configuration & INI Parser / Hot-Reload
-- ============================================================================

local function default_config()
    return {
        Enabled = true,
        PollMs = 500,
        ClearRichPresence = true,
        InQuestFormat = "MH荒野 - {quest}（{players}/{maxPlayers}）",
        ReplaceQuestWithTarget = false,
        ShowQuestType = false,
        ShowFieldCombat = true,
        FieldCombatFormat = "MH荒野 - 野外讨伐{targets}中（{players}/{maxPlayers}）",
        ShowLocation = true,
        ShowActivity = true,
        LocationFormat = "MH荒野 - {location}",
        ShowWeapon = true,
        IdleText = "Monster Hunter Wilds",
        LocationAlias = {
            ["大集会所"] = "在大集会所闲逛中...",
            ["锻炼区域"] = "在锻炼区域练招中...",
            ["训练场"] = "在锻炼区域练招中...",
            ["帐篷"] = "在帐篷整备中...",
            ["ST503"] = "在大集会所闲逛中...",
            ["ST502"] = "在锻炼区域练招中...",
        },
        WeaponAlias = {
            ["大剑"] = "大剑",
            ["片手剑"] = "片手剑",
            ["单手剑"] = "片手剑",
            ["双剑"] = "双剑",
            ["太刀"] = "太刀",
            ["大锤"] = "大锤",
            ["狩猎笛"] = "笛子",
            ["长枪"] = "长枪",
            ["铳枪"] = "铳枪",
            ["斩斧"] = "斩斧",
            ["斩击斧"] = "斩斧",
            ["盾斧"] = "盾斧",
            ["充能斧"] = "盾斧",
            ["操虫棍"] = "虫棍",
            ["弓"] = "弓",
            ["重弩炮"] = "重弩",
            ["重弩"] = "重弩",
            ["轻弩炮"] = "轻弩",
            ["轻弩"] = "轻弩",
        },
        QuestTypeAlias = {
            ["主线任务"] = "主线",
            ["自由任务"] = "自由",
            ["调查任务"] = "调查",
            ["实地调查"] = "实地调查",
            ["活动任务"] = "活动",
            ["斗技大会"] = "斗技",
            ["挑战任务"] = "挑战",
            ["支线任务"] = "支线",
            ["任务"] = "任务",
        },
        MonsterAlias = {},
        QuestAlias = {},
    }
end

local cfg = default_config()
local active_ini_path = INI_PATHS[1]
local last_ini_raw = nil

local function parse_bool(val, fallback)
    local v = trim(tostring(val or "")):lower()
    if v == "1" or v == "true" or v == "yes" or v == "on" then return true end
    if v == "0" or v == "false" or v == "no" or v == "off" then return false end
    return fallback
end

local function parse_ini_content(raw)
    local next_cfg = default_config()
    if raw:sub(1, 3) == "\xEF\xBB\xBF" then
        raw = raw:sub(4)
    end
    local section = ""
    for line in (raw .. "\n"):gmatch("([^\r\n]*)\r?\n") do
        local s = trim(line)
        if s ~= "" and s:sub(1, 1) ~= ";" and s:sub(1, 1) ~= "#" then
            local sec = s:match("^%[([^%]]+)%]$")
            if sec then
                section = trim(sec)
            else
                local eq = s:find("=", 1, true)
                if eq then
                    local k = trim(s:sub(1, eq - 1))
                    local v = trim(s:sub(eq + 1))
                    if k ~= "" then
                        if section == "General" then
                            if k == "Enabled" then next_cfg.Enabled = parse_bool(v, next_cfg.Enabled)
                            elseif k == "PollMs" then
                                local n = tonumber(v)
                                if n then next_cfg.PollMs = math.max(200, math.min(10000, math.floor(n))) end
                            elseif k == "ClearRichPresence" then next_cfg.ClearRichPresence = parse_bool(v, next_cfg.ClearRichPresence)
                            elseif k == "InQuestFormat" and v ~= "" then next_cfg.InQuestFormat = v
                            elseif k == "ReplaceQuestWithTarget" then next_cfg.ReplaceQuestWithTarget = parse_bool(v, next_cfg.ReplaceQuestWithTarget)
                            elseif k == "ShowQuestType" then next_cfg.ShowQuestType = parse_bool(v, next_cfg.ShowQuestType)
                            elseif k == "ShowFieldCombat" then next_cfg.ShowFieldCombat = parse_bool(v, next_cfg.ShowFieldCombat)
                            elseif k == "FieldCombatFormat" and v ~= "" then next_cfg.FieldCombatFormat = v
                            elseif k == "ShowLocation" then next_cfg.ShowLocation = parse_bool(v, next_cfg.ShowLocation)
                            elseif k == "ShowActivity" then next_cfg.ShowActivity = parse_bool(v, next_cfg.ShowActivity)
                            elseif k == "LocationFormat" and v ~= "" then next_cfg.LocationFormat = v
                            elseif k == "ShowWeapon" then next_cfg.ShowWeapon = parse_bool(v, next_cfg.ShowWeapon)
                            elseif k == "IdleText" then next_cfg.IdleText = v
                            end
                        elseif section == "LocationAlias" then
                            next_cfg.LocationAlias[k] = v
                        elseif section == "WeaponAlias" then
                            next_cfg.WeaponAlias[k] = v
                        elseif section == "QuestTypeAlias" then
                            next_cfg.QuestTypeAlias[k] = v
                        elseif section == "MonsterAlias" then
                            next_cfg.MonsterAlias[k] = v
                        elseif section == "QuestAlias" then
                            next_cfg.QuestAlias[k] = v
                        end
                    end
                end
            end
        end
    end
    return next_cfg
end

local function read_file_raw(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

local function load_ini_if_changed(force)
    for _, path in ipairs(INI_PATHS) do
        local raw = read_file_raw(path)
        if raw then
            active_ini_path = path
            if force or raw ~= last_ini_raw then
                last_ini_raw = raw
                cfg = parse_ini_content(raw)
                log.info("[MHWildsSteamPresence] Loaded INI config from " .. path)
                return true
            end
            return false
        end
    end
    return false
end

local function save_general_to_ini()
    local raw = read_file_raw(active_ini_path)
    local general_vals = {
        Enabled = cfg.Enabled and "1" or "0",
        PollMs = tostring(math.floor(cfg.PollMs)),
        ClearRichPresence = cfg.ClearRichPresence and "1" or "0",
        InQuestFormat = cfg.InQuestFormat,
        ReplaceQuestWithTarget = cfg.ReplaceQuestWithTarget and "1" or "0",
        ShowQuestType = cfg.ShowQuestType and "1" or "0",
        ShowFieldCombat = cfg.ShowFieldCombat and "1" or "0",
        FieldCombatFormat = cfg.FieldCombatFormat,
        ShowLocation = cfg.ShowLocation and "1" or "0",
        ShowActivity = cfg.ShowActivity and "1" or "0",
        LocationFormat = cfg.LocationFormat,
        ShowWeapon = cfg.ShowWeapon and "1" or "0",
        IdleText = cfg.IdleText,
    }

    local out_lines = {}
    local seen = {}
    if raw then
        local in_general = false
        for line in (raw .. "\n"):gmatch("([^\r\n]*)\r?\n") do
            local s = trim(line)
            local sec = s:match("^%[([^%]]+)%]$")
            if sec then
                if in_general then
                    for k, v in pairs(general_vals) do
                        if not seen[k] then
                            out_lines[#out_lines + 1] = k .. "=" .. v
                            seen[k] = true
                        end
                    end
                end
                in_general = (trim(sec) == "General")
                out_lines[#out_lines + 1] = line
            elseif in_general and s ~= "" and s:sub(1, 1) ~= ";" and s:sub(1, 1) ~= "#" then
                local eq = s:find("=", 1, true)
                if eq then
                    local k = trim(s:sub(1, eq - 1))
                    if general_vals[k] ~= nil then
                        out_lines[#out_lines + 1] = k .. "=" .. general_vals[k]
                        seen[k] = true
                    else
                        out_lines[#out_lines + 1] = line
                    end
                else
                    out_lines[#out_lines + 1] = line
                end
            else
                out_lines[#out_lines + 1] = line
            end
        end
        if in_general then
            for k, v in pairs(general_vals) do
                if not seen[k] then
                    out_lines[#out_lines + 1] = k .. "=" .. v
                    seen[k] = true
                end
            end
        end
        while #out_lines > 0 and out_lines[#out_lines] == "" do
            table.remove(out_lines)
        end
    else
        out_lines[#out_lines + 1] = "[General]"
        for _, k in ipairs({
            "Enabled", "PollMs", "ClearRichPresence", "InQuestFormat",
            "ReplaceQuestWithTarget", "ShowQuestType", "ShowFieldCombat",
            "FieldCombatFormat", "ShowLocation", "ShowActivity",
            "LocationFormat", "ShowWeapon", "IdleText",
        }) do
            out_lines[#out_lines + 1] = k .. "=" .. general_vals[k]
        end
    end

    local content = table.concat(out_lines, "\r\n") .. "\r\n"
    local f = io.open(active_ini_path, "wb")
    if f then
        f:write(content)
        f:close()
        last_ini_raw = content
        return true
    end
    return false
end

-- ============================================================================
-- Game State Readers
-- ============================================================================

local function get_master_character()
    local pm = sdk.get_managed_singleton("app.PlayerManager")
    if not pm then return nil end
    local mp = safe_call(pm, "getMasterPlayer")
    if not mp then return nil end
    return safe_call(mp, "get_Character")
end

local function get_weapon_info(char)
    if not char then return nil, nil end
    local wp_type = safe_call(char, "get_WeaponType")
    if type(wp_type) ~= "number" then
        local wp = safe_call(char, "get_Weapon")
        wp_type = safe_field(wp, "_WpType")
    end
    local sub_wp_type = nil
    local sub_wp = safe_call(char, "get_ReserveWeapon")
    if sub_wp then
        sub_wp_type = safe_field(sub_wp, "_WpType")
    end

    local function resolve_wp(t)
        local raw_name = get_localized_weapon_name(t)
        if not raw_name then return "" end
        return cfg.WeaponAlias[raw_name] or raw_name
    end

    return resolve_wp(wp_type), resolve_wp(sub_wp_type)
end

local function get_hunter_rank()
    if not m_hunter_rank then return 0 end
    local hr = try(function() return m_hunter_rank:call(nil) end)
    if type(hr) == "number" and hr > 0 then
        return math.floor(hr)
    end
    return 0
end

local function get_session_member_count(session_type)
    local nm = sdk.get_managed_singleton("app.NetworkManager")
    if not nm then return 0 end
    local uim = safe_call(nm, "get_UserInfoManager")
    if not uim then return 0 end
    local n = safe_call(uim, "getMemberNum", session_type)
    if type(n) == "number" and n >= 0 then
        return math.floor(n)
    end
    return 0
end

local function map_mission_type(type_enum_name, is_arena)
    local raw_label = "任务"
    if is_arena then
        raw_label = "斗技大会"
    else
        local upper = tostring(type_enum_name or ""):upper()
        if upper:find("EVENT") then
            raw_label = "活动任务"
        elseif upper:find("CHALLENGE") then
            raw_label = "挑战任务"
        elseif upper:find("MAIN") or upper:find("STORY") then
            raw_label = "主线任务"
        elseif upper:find("SIDE") then
            raw_label = "支线任务"
        elseif upper:find("KEEP") or upper:find("INVEST") then
            raw_label = "调查任务"
        elseif upper:find("FIELD") or upper:find("LOCAL") then
            raw_label = "实地调查"
        elseif upper:find("FREE") or upper:find("OPTIONAL") then
            raw_label = "自由任务"
        end
    end
    return cfg.QuestTypeAlias[raw_label] or raw_label, raw_label
end

local function resolve_monster_name_from_ctx(ctx)
    if not ctx then return nil end
    local em_id = safe_call(ctx, "get_EmID")
    local name = get_localized_enemy_name(em_id)
    if not name then return nil end
    return cfg.MonsterAlias[name] or name
end

local function collect_quest_targets(director)
    local targets = {}
    local seen = {}

    local function add_enemy(enemy)
        if not enemy then return end
        local ctx_holder = safe_field(enemy, "_Context")
        local ctx = safe_field(ctx_holder, "_Em")
        local name = resolve_monster_name_from_ctx(ctx)
        if name and not seen[name] then
            seen[name] = true
            targets[#targets + 1] = name
        end
    end

    local param = safe_field(director, "<Param>k__BackingField")
    local keys = safe_field(param, "TargetEmAccessKeys")
    if keys and m_enemy_of_key then
        each_item(keys, function(key)
            local enemy = try(function() return m_enemy_of_key:call(nil, key, true) end)
            add_enemy(enemy)
        end)
    end

    if #targets == 0 and m_quest_boss_list and m_enemy_of_key then
        local boss_keys = try(function() return m_quest_boss_list:call(nil) end)
        each_item(boss_keys, function(key)
            local enemy = try(function() return m_enemy_of_key:call(nil, key, true) end)
            add_enemy(enemy)
        end)
    end

    return targets
end

local function collect_field_combat_monsters(char)
    local targets = {}
    local seen = {}
    if not char then return targets end
    if safe_call(char, "get_IsCombatBoss") ~= true then
        return targets
    end
    local combat_list = safe_call(char, "get_CombatEnemyList")
    if combat_list and m_enemy_of_key then
        each_item(combat_list, function(key)
            local enemy = try(function() return m_enemy_of_key:call(nil, key, true) end)
            if enemy then
                local ctx = safe_field(safe_field(enemy, "_Context"), "_Em")
                local is_boss = safe_call(ctx, "get_IsBoss")
                if is_boss == nil or is_boss == true then
                    local name = resolve_monster_name_from_ctx(ctx)
                    if name and not seen[name] then
                        seen[name] = true
                        targets[#targets + 1] = name
                    end
                end
            end
        end)
    end
    return targets
end

local function read_active_quest()
    local mm = sdk.get_managed_singleton("app.MissionManager")
    if not mm or safe_call(mm, "get_IsActiveQuest") ~= true then
        return nil
    end
    local director = safe_call(mm, "get_QuestDirector")
    if not director then return nil end
    local data = safe_call(director, "get_QuestData")

    local is_arena = safe_call(data, "isArenaQuest") == true
    local mission_type_id = safe_call(data, "get_MissionType")
    local mission_type_enum = MISSION_TYPES[mission_type_id]
    local quest_type_short, quest_type_raw = map_mission_type(mission_type_enum, is_arena)

    local title_obj = safe_call(data, "get_TitleText")
    local raw_title = nil
    if title_obj ~= nil and m_create_message then
        raw_title = clean_text(try(function() return m_create_message:call(nil, title_obj) end))
    end
    local aliased_title = raw_title and (cfg.QuestAlias[raw_title] or raw_title) or ""

    local targets = collect_quest_targets(director)

    local q_members = get_session_member_count(SESSION_QUEST)
    local players = math.max(1, q_members)

    local max_players = is_arena and 2 or 4
    local probed_max = safe_call(data, "get_MaxMemberNum")
        or safe_call(data, "get_MaxPlayerNum")
        or safe_call(data, "get_MemberNum")
    if type(probed_max) == "number" and probed_max >= 1 and probed_max <= 16 then
        max_players = math.floor(probed_max)
    end
    if players > max_players then
        max_players = players
    end

    return {
        is_playing = safe_call(mm, "get_IsPlayingQuest") == true,
        is_arena = is_arena,
        mission_type_enum = tostring(mission_type_enum or mission_type_id or ""),
        quest_type = quest_type_short,
        quest_type_raw = quest_type_raw,
        title = aliased_title,
        raw_title = raw_title or "",
        targets = targets,
        players = players,
        max_players = max_players,
    }
end

local function is_in_training_area(char)
    if not char then return false end
    local ctrl = safe_call(char, "get_ASkillController")
    if ctrl and safe_call(ctrl, "get_IsInTrainingArea") == true then
        return true
    end
    return false
end

local function is_fishing(char)
    if not char then return false end
    local ext = safe_call(char, "get_HunterExtend")
    local fish = safe_call(ext, "get_Fishing")
    return fish ~= nil and safe_call(fish, "get_IsUpdate") == true and safe_field(fish, "_IsRodSetup") == true
end

local function read_facility_activity(char)
    if not cfg.ShowActivity then return nil end

    if CAMP_MENU_ID ~= nil then
        local gm = sdk.get_managed_singleton("app.GUIManager")
        local gui = safe_call(gm, "getGUI(app.GUIID.ID)", CAMP_MENU_ID)
        if gui and (safe_call(gui, "get_IsVisible") == true or safe_call(gui, "get_IsOpen") == true) then
            local menu_val = safe_field(gui, "_CurrentMenu")
            local menu_name = FACILITY_TYPES[menu_val]
            if menu_name and FACILITY_ACTIVITY_ZH[menu_name] then
                return FACILITY_ACTIVITY_ZH[menu_name]
            end
        end
    end

    if safe_call(char, "get_IsInTent") == true or safe_call(char, "get_IsInTempTent") == true then
        return cfg.LocationAlias["帐篷"] or "在帐篷整备中..."
    end

    if is_fishing(char) then
        return "钓鱼中..."
    end

    return nil
end

local function read_location_info(char)
    local mfm = sdk.get_managed_singleton("app.MasterFieldManager")
    local stage_id = safe_call(mfm, "get_CurrentStage")
    local stage_enum = (type(stage_id) == "number" and STAGE_TYPES[stage_id]) or ""
    local stage_full = get_localized_stage_name(stage_id) or ""

    local area_id = safe_call(safe_call(char, "get_LifeArea"), "get_NowArea")
    local area_enum = (type(area_id) == "number" and AREA_TYPES[area_id]) or ""
    local in_camp = (area_enum == "BASE_CAMP") or (safe_call(char, "get_IsInBaseCamp") == true)
    local in_village = (area_enum == "VILLAGE")
    local in_training = is_in_training_area(char)

    local info = {
        stage_id = stage_id or -1,
        stage_enum = stage_enum,
        stage_name = stage_full,
        area_enum = area_enum,
        in_camp = in_camp,
        in_village = in_village,
        in_training = in_training,
        location_text = "",
    }

    if in_training or stage_enum == "ST502" or stage_full:find("训练") or stage_full:find("锻炼") or stage_full:lower():find("training") then
        info.location_text = cfg.LocationAlias["锻炼区域"]
            or cfg.LocationAlias["训练场"]
            or cfg.LocationAlias[stage_enum]
            or "在锻炼区域练招中..."
        return info
    end

    local act = read_facility_activity(char)
    if act then
        info.location_text = act
        return info
    end

    if stage_enum == "ST503" or stage_full:find("大集会") or stage_full:find("集会") or stage_full:lower():find("grand hub") then
        info.location_text = cfg.LocationAlias["大集会所"]
            or cfg.LocationAlias[stage_full]
            or cfg.LocationAlias[stage_enum]
            or "在大集会所闲逛中..."
        return info
    end

    if stage_full ~= "" then
        if in_camp then
            local camp_key = stage_full .. "·大本营"
            info.location_text = cfg.LocationAlias[camp_key]
                or cfg.LocationAlias["大本营"]
                or (stage_full .. "大本营")
            return info
        end
        if in_village then
            local vil_key = stage_full .. "·聚落"
            info.location_text = cfg.LocationAlias[vil_key]
                or cfg.LocationAlias[stage_full]
                or cfg.LocationAlias[stage_enum]
                or ("在" .. stage_full .. "闲逛中")
            return info
        end
        info.location_text = cfg.LocationAlias[stage_full]
            or cfg.LocationAlias[stage_enum]
            or ("在" .. stage_full .. "调查中")
        return info
    end

    if stage_enum ~= "" and cfg.LocationAlias[stage_enum] then
        info.location_text = cfg.LocationAlias[stage_enum]
        return info
    end

    if in_camp then
        info.location_text = cfg.LocationAlias["大本营"] or "在大本营整备中"
    elseif in_village then
        info.location_text = "在聚落闲逛中"
    else
        info.location_text = "实地调查中"
    end
    return info
end

-- ============================================================================
-- Template Formatting
-- ============================================================================

local function apply_template(tpl, vars)
    local out = tpl:gsub("{([%w_]+)}", function(key)
        local v = vars[key]
        if v == nil then return "" end
        return tostring(v)
    end)
    out = out:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return out
end

local function append_weapon_if_needed(text, tpl, weapon)
    if not cfg.ShowWeapon or not weapon or weapon == "" then
        return text
    end
    if tpl:find("{weapon}", 1, true) then
        return text
    end
    return text .. " · " .. weapon
end

local last_snapshot = {
    mode = "idle",
    raw_title = "",
    truncated_title = "",
    byte_len = 0,
    weapon = "",
    sub_weapon = "",
    hr = 0,
    players = 1,
    max_players = 4,
    lobby_players = 0,
    quest = nil,
    location = nil,
    field_targets = {},
}

local function build_presence_snapshot()
    local char = get_master_character()
    local snap = {
        mode = "idle",
        raw_title = cfg.IdleText,
        truncated_title = "",
        byte_len = 0,
        weapon = "",
        sub_weapon = "",
        hr = get_hunter_rank(),
        players = 1,
        max_players = 4,
        lobby_players = get_session_member_count(SESSION_LOBBY),
        quest = nil,
        location = nil,
        field_targets = {},
    }

    if not char then
        snap.mode = "idle"
        snap.raw_title = cfg.IdleText
        snap.truncated_title = truncate_utf8_bytes(snap.raw_title, STEAM_MAX_BYTES)
        snap.byte_len = #snap.truncated_title
        return snap
    end

    local weapon, sub_weapon = get_weapon_info(char)
    snap.weapon = weapon or ""
    snap.sub_weapon = sub_weapon or ""

    local loc = read_location_info(char)
    snap.location = loc

    local q = read_active_quest()
    snap.quest = q

    local link_members = get_session_member_count(SESSION_LINK)
    local out_players = math.max(1, link_members)

    if q then
        snap.mode = "quest"
        snap.players = q.players
        snap.max_players = q.max_players

        local targets_str = table.concat(q.targets, "、")
        local hunt_str = (#q.targets > 0) and ("狩猎" .. targets_str .. "中") or ""

        local quest_display = ""
        if cfg.ReplaceQuestWithTarget and hunt_str ~= "" then
            quest_display = hunt_str
        elseif q.title ~= "" then
            quest_display = q.title
        elseif hunt_str ~= "" then
            quest_display = hunt_str
        else
            quest_display = q.quest_type_raw
        end

        if cfg.ShowQuestType and not cfg.InQuestFormat:find("{questType}", 1, true) and q.quest_type ~= "" then
            if not quest_display:find(q.quest_type, 1, true) then
                quest_display = q.quest_type .. "·" .. quest_display
            end
        end

        local vars = {
            quest = quest_display,
            title = q.title,
            questType = q.quest_type,
            targets = targets_str,
            hunt = hunt_str,
            players = q.players,
            maxPlayers = q.max_players,
            location = loc.location_text,
            stage = loc.stage_name,
            weapon = snap.weapon,
            subWeapon = snap.sub_weapon,
            hr = snap.hr,
            lobbyPlayers = snap.lobby_players,
        }

        local rendered = apply_template(cfg.InQuestFormat, vars)
        rendered = append_weapon_if_needed(rendered, cfg.InQuestFormat, snap.weapon)
        snap.raw_title = rendered
    else
        snap.players = out_players
        snap.max_players = 4

        local field_targets = cfg.ShowFieldCombat and collect_field_combat_monsters(char) or {}
        snap.field_targets = field_targets

        if #field_targets > 0 then
            snap.mode = "field_combat"
            local targets_str = table.concat(field_targets, "、")
            local hunt_str = "狩猎" .. targets_str .. "中"
            local vars = {
                quest = hunt_str,
                title = "",
                questType = "实地调查",
                targets = targets_str,
                hunt = hunt_str,
                players = snap.players,
                maxPlayers = snap.max_players,
                location = loc.location_text,
                stage = loc.stage_name,
                weapon = snap.weapon,
                subWeapon = snap.sub_weapon,
                hr = snap.hr,
                lobbyPlayers = snap.lobby_players,
            }
            local rendered = apply_template(cfg.FieldCombatFormat, vars)
            rendered = append_weapon_if_needed(rendered, cfg.FieldCombatFormat, snap.weapon)
            snap.raw_title = rendered
        elseif cfg.ShowLocation then
            snap.mode = "location"
            local vars = {
                quest = "",
                title = "",
                questType = "",
                targets = "",
                hunt = "",
                players = snap.players,
                maxPlayers = snap.max_players,
                location = loc.location_text,
                stage = loc.stage_name,
                weapon = snap.weapon,
                subWeapon = snap.sub_weapon,
                hr = snap.hr,
                lobbyPlayers = snap.lobby_players,
            }
            local rendered = apply_template(cfg.LocationFormat, vars)
            rendered = append_weapon_if_needed(rendered, cfg.LocationFormat, snap.weapon)
            snap.raw_title = rendered
        else
            snap.mode = "idle"
            snap.raw_title = cfg.IdleText
        end
    end

    if snap.raw_title == "" then
        snap.raw_title = cfg.IdleText
    end
    snap.truncated_title = truncate_utf8_bytes(snap.raw_title, STEAM_MAX_BYTES)
    snap.byte_len = #snap.truncated_title
    return snap
end

-- ============================================================================
-- IPC Sync Loop (Lua -> desired.json -> C++ Plugin -> Steam)
-- ============================================================================

local last_poll_clock = 0
local last_ini_clock = 0
local last_sent_key = nil
local last_send_clock = 0
local seq_counter = 0

local function push_desired_to_plugin(force)
    local payload = {
        enabled = cfg.Enabled,
        title = last_snapshot.truncated_title,
        default_title = "Monster Hunter Wilds",
        clear_rich_presence = cfg.ClearRichPresence,
        poll_ms = cfg.PollMs,
    }
    local key = tostring(payload.enabled) .. "|" .. tostring(payload.clear_rich_presence) .. "|" .. tostring(payload.title)
    local now = os.clock()
    if force or key ~= last_sent_key or (now - last_send_clock) >= 30.0 then
        seq_counter = seq_counter + 1
        payload.seq = seq_counter
        if pcall(json.dump_file, DESIRED_JSON, payload) then
            last_sent_key = key
            last_send_clock = now
        end
    end
end

load_ini_if_changed(true)

re.on_frame(function()
    local now = os.clock()

    if now - last_ini_clock >= 1.5 then
        last_ini_clock = now
        if load_ini_if_changed(false) then
            last_sent_key = nil
        end
    end

    local poll_sec = math.max(0.2, (cfg.PollMs or 500) / 1000.0)
    if now - last_poll_clock < poll_sec then
        return
    end
    last_poll_clock = now

    local snap = try(build_presence_snapshot)
    if snap then
        last_snapshot = snap
        push_desired_to_plugin(false)
    end
end)

-- ============================================================================
-- Optional CJK Font Helper & REFramework ImGui Menu
-- ============================================================================

local cjk_font = nil
local cjk_font_checked = false
local has_cjk_font = false

local GLYPH_RANGES = {
    0x0020, 0x00FF,
    0x2000, 0x206F,
    0x3000, 0x30FF,
    0xFF00, 0xFFEF,
    0x4E00, 0x9FFF,
    0,
}

local function try_push_cjk_font()
    if not cjk_font_checked then
        cjk_font_checked = true
        local ok, sz = pcall(imgui.get_default_font_size)
        local font_size = (ok and type(sz) == "number" and sz >= 12) and sz or 18
        for _, font_name in ipairs({ "NotoSansCJKsc-Regular.otf", "msyh.ttc", "msyh.ttf", "simhei.ttf" }) do
            local load_ok, f = pcall(imgui.load_font, font_name, font_size, GLYPH_RANGES)
            if load_ok and f ~= nil then
                cjk_font = f
                has_cjk_font = true
                break
            end
        end
    end
    if cjk_font ~= nil then
        imgui.push_font(cjk_font)
        return true
    end
    return false
end

local plugin_status_cache = nil
local plugin_status_clock = 0

local function read_plugin_status()
    local now = os.clock()
    if now - plugin_status_clock >= 1.5 then
        plugin_status_clock = now
        local st = try(function() return json.load_file(STATUS_JSON) end)
        if type(st) == "table" then
            plugin_status_cache = st
        end
    end
    return plugin_status_cache
end

local function L(zh, en)
    return has_cjk_font and zh or en
end

re.on_draw_ui(function()
    local pushed = try_push_cjk_font()
    local header = L("Steam 状态显示 (MHWilds Steam Presence)", "MHWilds Steam Presence")

    if imgui.tree_node(header) then
        local st = read_plugin_status()

        if not st then
            imgui.text_colored(
                L("插件未运行：请确认 MHWildsSteamPresence.dll 已放入 reframework/plugins/",
                  "Plugin not detected: ensure MHWildsSteamPresence.dll is in reframework/plugins/"),
                0xFF4444FF
            )
        elseif st.ready then
            imgui.text_colored(
                L("Steam IPC: 已连接 (AppID 2246340)", "Steam IPC: Connected (AppID 2246340)"),
                0xFF44FF88
            )
            if st.confirmed_title and st.confirmed_title ~= "" then
                imgui.text(L("Steam 已确认显示: ", "Steam Confirmed: ") .. tostring(st.confirmed_title))
            end
            if (st.repair_count or 0) > 0 then
                imgui.text(L("自动修复次数: ", "Auto-Repairs: ") .. tostring(st.repair_count))
            end
        else
            imgui.text_colored(
                L("Steam IPC: 未就绪 - ", "Steam IPC: Not ready - ") .. tostring(st.last_error or "initializing"),
                0xFF44AAFF
            )
        end

        imgui.separator()
        imgui.text(L("当前预览: ", "Preview: ") .. tostring(last_snapshot.truncated_title))
        local byte_color = (last_snapshot.byte_len >= STEAM_MAX_BYTES) and 0xFF44CCFF or 0xFFCCCCCC
        imgui.text_colored(
            string.format(L("UTF-8 字节数: %d / %d", "UTF-8 Bytes: %d / %d"), last_snapshot.byte_len, STEAM_MAX_BYTES),
            byte_color
        )

        imgui.separator()
        local changed = false
        local c, v

        c, v = imgui.checkbox(L("启用 Steam 自定义状态", "Enable Steam Custom Presence"), cfg.Enabled)
        if c then cfg.Enabled = v; changed = true end

        c, v = imgui.checkbox(L("任务中用目标怪物替换任务名 (狩猎xxx中)", "Replace quest title with target monster"), cfg.ReplaceQuestWithTarget)
        if c then cfg.ReplaceQuestWithTarget = v; changed = true end

        c, v = imgui.checkbox(L("自动附加任务类型前缀 (自由/调查/主线等)", "Auto-prefix quest type (Optional/Investigation/etc.)"), cfg.ShowQuestType)
        if c then cfg.ShowQuestType = v; changed = true end

        c, v = imgui.checkbox(L("野外遭遇大型怪物时显示讨伐目标", "Show target monster during open-world combat"), cfg.ShowFieldCombat)
        if c then cfg.ShowFieldCombat = v; changed = true end

        c, v = imgui.checkbox(L("非任务时显示位置 (大集会所/地图调查/大本营)", "Show location outside quests (Grand Hub/Locale/Camp)"), cfg.ShowLocation)
        if c then cfg.ShowLocation = v; changed = true end

        c, v = imgui.checkbox(L("显示特殊活动 (帐篷/钓鱼/滚木桶/干饭)", "Show activities (Tent/Fishing/Bowling/Dining)"), cfg.ShowActivity)
        if c then cfg.ShowActivity = v; changed = true end

        c, v = imgui.checkbox(L("在末尾自动追加当前武器", "Append equipped weapon"), cfg.ShowWeapon)
        if c then cfg.ShowWeapon = v; changed = true end

        c, v = imgui.checkbox(L("清空游戏默认 Rich Presence 防冲突", "Clear default game Rich Presence"), cfg.ClearRichPresence)
        if c then cfg.ClearRichPresence = v; changed = true end

        c, v = imgui.slider_int(L("刷新间隔 (ms)", "Poll Interval (ms)"), cfg.PollMs, 200, 5000)
        if c then cfg.PollMs = v; changed = true end

        if imgui.tree_node(L("格式模板设置 (Format Templates)", "Format Templates")) then
            c, v = imgui.input_text(L("任务中格式", "InQuestFormat"), cfg.InQuestFormat)
            if c then cfg.InQuestFormat = v; changed = true end

            c, v = imgui.input_text(L("野外交战格式", "FieldCombatFormat"), cfg.FieldCombatFormat)
            if c then cfg.FieldCombatFormat = v; changed = true end

            c, v = imgui.input_text(L("位置格式", "LocationFormat"), cfg.LocationFormat)
            if c then cfg.LocationFormat = v; changed = true end

            c, v = imgui.input_text(L("空闲/标题文字", "IdleText"), cfg.IdleText)
            if c then cfg.IdleText = v; changed = true end

            if imgui.button(L("应用紧凑中文预设", "Compact ZH Preset")) then
                cfg.InQuestFormat = "MH荒野 - {quest}（{players}/{maxPlayers}）"
                cfg.FieldCombatFormat = "MH荒野 - 野外讨伐{targets}中（{players}/{maxPlayers}）"
                cfg.LocationFormat = "MH荒野 - {location}"
                changed = true
            end
            imgui.same_line()
            if imgui.button(L("应用完整英文前缀预设", "Full EN Prefix Preset")) then
                cfg.InQuestFormat = "Monster Hunter Wilds - {quest}({players}/{maxPlayers})"
                cfg.FieldCombatFormat = "Monster Hunter Wilds - {targets}({players}/{maxPlayers})"
                cfg.LocationFormat = "Monster Hunter Wilds - {location}"
                changed = true
            end
            imgui.tree_pop()
        end

        if imgui.button(L("重新加载 INI", "Reload INI")) then
            load_ini_if_changed(true)
            last_sent_key = nil
            push_desired_to_plugin(true)
        end
        imgui.same_line()
        if imgui.button(L("保存到 INI", "Save to INI")) then
            save_general_to_ini()
        end

        if changed then
            save_general_to_ini()
            local snap = try(build_presence_snapshot)
            if snap then last_snapshot = snap end
            push_desired_to_plugin(true)
        end

        if imgui.tree_node(L("实时调试信息 (Debug Inspector)", "Debug Inspector")) then
            imgui.text("Mode: " .. tostring(last_snapshot.mode))
            imgui.text("Weapon: " .. tostring(last_snapshot.weapon) .. " / Sub: " .. tostring(last_snapshot.sub_weapon))
            imgui.text("HR: " .. tostring(last_snapshot.hr) .. " | Party: " .. tostring(last_snapshot.players) .. "/" .. tostring(last_snapshot.max_players) .. " | Lobby: " .. tostring(last_snapshot.lobby_players))
            if last_snapshot.location then
                local loc = last_snapshot.location
                imgui.text(string.format("Stage: id=%s enum=%s name=%s area=%s camp=%s training=%s",
                    tostring(loc.stage_id), tostring(loc.stage_enum), tostring(loc.stage_name),
                    tostring(loc.area_enum), tostring(loc.in_camp), tostring(loc.in_training)))
                imgui.text("Resolved Location: " .. tostring(loc.location_text))
            end
            if last_snapshot.quest then
                local q = last_snapshot.quest
                imgui.text(string.format("Quest: type=%s (%s) arena=%s playing=%s",
                    tostring(q.quest_type), tostring(q.mission_type_enum), tostring(q.is_arena), tostring(q.is_playing)))
                imgui.text("Quest Title: " .. tostring(q.raw_title))
                imgui.text("Targets: " .. table.concat(q.targets, ", "))
            elseif #last_snapshot.field_targets > 0 then
                imgui.text("Field Combat Targets: " .. table.concat(last_snapshot.field_targets, ", "))
            end
            imgui.text("INI Path: " .. tostring(active_ini_path))
            imgui.tree_pop()
        end

        imgui.tree_pop()
    end

    if pushed then
        imgui.pop_font()
    end
end)
