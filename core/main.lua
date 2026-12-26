--- @class StrikeAPose
--- @field version string
--- @field poses table<integer, SAPPose>
--- @field packs table<integer, SAPPack>
--- @field actions table<integer, integer>
--- @field visible_pose_ids integer[]
--- @field visible_pose_count integer
local StrikeAPose = {}
StrikeAPose.__index = StrikeAPose

StrikeAPose.version = '2.0'
StrikeAPose.poses = {}
StrikeAPose.packs = {}
StrikeAPose.actions = {}
StrikeAPose.visible_pose_ids = {}
StrikeAPose.visible_pose_count = 0

-- Пoses per page used by the pack-aware page table. Single source of truth;
-- the UI reads it via :get_poses_per_page().
StrikeAPose.POSES_PER_PAGE = 16

-- Pack-aware page table, built by :build_visible_pages().
-- Each entry: { pack_id, pack_name, pack_color, first_index, pose_ids[], pose_count }
StrikeAPose.visible_pages = {}
StrikeAPose.visible_page_count = 0

local last_pose_state = {}
local miku_anims_saved = {}
local NO_ANIMATION = 'SAP_NONE'

local JOIN_RADIUS = 200

-- =========================================================
-- Debug
-- =========================================================

--- Formats an optional value for debug output.
--- @param v any
--- @return string
local function sap_fmt_opt(v)
    if v == nil then return 'nil' end
    return tostring(v)
end

--- Formats a value for debug output, truncating long strings.
--- @param v any
--- @return string
local function sap_fmt_val(v)
    if v == nil then return 'nil' end
    local s = tostring(v)
    if #s > 48 then s = s:sub(1, 45) .. '...' end
    return s
end

--- Logs a debug message to the console if developer mode is enabled.
--- @param fmt string Format string, or plain message when no args are passed.
--- @param ... any Optional format arguments.
--- @return nil
local function sap_debug(fmt, ...)
    if _G.SAP_DevMode ~= true then return end
    if select('#', ...) == 0 then
        log_to_console('[SAP] ' .. fmt)
        return
    end
    local ok, msg = pcall(string.format, fmt, ...)
    if ok then
        log_to_console('[SAP] ' .. msg)
    else
        log_to_console('[SAP] (format error) ' .. tostring(fmt))
    end
end

-- =========================================================
-- Coop sync keys
-- =========================================================

local sync_keys = {}

--- Returns (and caches) the three global-sync key names for a given global player index.
--- @param gpi integer Global player index.
--- @return {L:string, M:string, S:string}
local function get_sync_keys(gpi)
    local k = sync_keys[gpi]
    if not k then
        k = { L = "SAP_coop_L_" .. gpi, M = "SAP_coop_M_" .. gpi, S = "SAP_coop_S_" .. gpi }
        sync_keys[gpi] = k
    end
    return k
end

--- Reads the pose ID that this GPI leads (if any).
--- @param gpi integer Global player index.
--- @return integer|nil
local function get_leader_pose(gpi)
    local v = gGlobalSyncTable[get_sync_keys(gpi).L]
    if type(v) == "number" and v > 0 then return v end
    return nil
end

--- Reads the leader GPI this player is attached to (if any).
--- @param gpi integer Global player index.
--- @return integer|nil
local function get_member_leader(gpi)
    local v = gGlobalSyncTable[get_sync_keys(gpi).M]
    if type(v) == "number" and v >= 0 then return v end
    return nil
end

--- Reads the slot index this player occupies within their leader's session.
--- @param gpi integer Global player index.
--- @return integer|nil
local function get_member_slot(gpi)
    local v = gGlobalSyncTable[get_sync_keys(gpi).S]
    if type(v) == "number" and v >= 0 then return v end
    return nil
end

--- Publishes the pose ID that this GPI leads (`0` = no session).
--- @param gpi integer Global player index.
--- @param pose_id integer|nil Pose ID to advertise, or nil to clear.
--- @return nil
local function set_leader(gpi, pose_id)
    gGlobalSyncTable[get_sync_keys(gpi).L] = pose_id or 0
end

--- Publishes membership info for a follower (`leader_gpi == nil` clears it).
--- @param gpi integer Global player index of the follower.
--- @param leader_gpi integer|nil Leader GPI to attach to.
--- @param slot integer|nil Slot index assigned within the session.
--- @return nil
local function set_member(gpi, leader_gpi, slot)
    local k = get_sync_keys(gpi)
    if leader_gpi == nil then
        gGlobalSyncTable[k.M] = -1
        gGlobalSyncTable[k.S] = -1
    else
        gGlobalSyncTable[k.M] = leader_gpi
        gGlobalSyncTable[k.S] = slot
    end
end

--- Returns the local player's global player index (0 if unavailable).
--- @return integer
local function local_gpi()
    if gNetworkPlayers and gNetworkPlayers[0] then
        return gNetworkPlayers[0].globalIndex
    end
    return 0
end

--- Maps a MarioState to its global player index.
--- @param m MarioState
--- @return integer|nil
local function gpi_of(m)
    if gNetworkPlayers and gNetworkPlayers[m.playerIndex] then
        return gNetworkPlayers[m.playerIndex].globalIndex
    end
    return nil
end

--- Finds the MarioState that corresponds to a global player index.
--- @param gpi integer
--- @return MarioState|nil
local function find_mario_by_gpi(gpi)
    for i = 0, MAX_PLAYERS - 1 do
        local m = gMarioStates[i]
        if m and gNetworkPlayers[i] and gNetworkPlayers[i].globalIndex == gpi then
            return m
        end
    end
    return nil
end

--- Returns every active global player index.
--- @return integer[]
local function iter_active_gpis()
    local list = {}
    for i = 0, MAX_PLAYERS - 1 do
        local p = gNetworkPlayers[i]
        if p then
            table.insert(list, p.globalIndex)
        end
    end
    return list
end

--- Builds a snapshot of a coop session led by `leader_gpi`, or nil if no active session.
--- @param leader_gpi integer
--- @return {pose_id:integer, max_slots:integer, slots:table<integer,integer>, count:integer}|nil
local function get_session(leader_gpi)
    local pose_id = get_leader_pose(leader_gpi)
    if not pose_id then return nil end

    local pose = _G.StrikeAPose:get_pose(pose_id)
    if not pose then return nil end

    local leader_m = find_mario_by_gpi(leader_gpi)
    if not leader_m then return nil end

    local slots = { [leader_gpi] = 0 }
    local count = 1

    for _, gpi in ipairs(iter_active_gpis()) do
        if gpi ~= leader_gpi and get_member_leader(gpi) == leader_gpi then
            local slot = get_member_slot(gpi)
            if slot and slot >= 0 then
                slots[gpi] = slot
                count = count + 1
            end
        end
    end

    return {
        pose_id = pose_id,
        max_slots = pose.max_slots,
        slots = slots,
        count = count,
    }
end

--- Finds the lowest unoccupied slot index for a session.
--- @param session table Session snapshot from `get_session`.
--- @return integer|nil
local function find_free_slot(session)
    local occupied = {}
    for _, s in pairs(session.slots) do occupied[s] = true end

    if session.max_slots == -1 then
        local i = 1
        while occupied[i] do i = i + 1 end
        return i
    end
    for i = 1, session.max_slots - 1 do
        if not occupied[i] then return i end
    end
    return nil
end

-- =========================================================
-- Session key-value storage
-- =========================================================
--
-- Layout (fixed slot count, O(SLOTS) cleanup):
--   SAP_coop_K_<leader_gpi>_<slot>  -- key   ("" = free)
--   SAP_coop_D_<leader_gpi>_<slot>  -- value (number|string)
--
-- Leader-only writers; all members may read.

local SESSION_DATA_SLOTS       = 8
local SESSION_DATA_KEY_PREFIX  = "SAP_coop_K_"
local SESSION_DATA_VAL_PREFIX  = "SAP_coop_D_"
local SESSION_DATA_EMPTY_KEY   = ""
local SESSION_KEY_MAX_LEN      = 64

StrikeAPose.SESSION_DATA_SLOTS = SESSION_DATA_SLOTS

--- Builds the global-sync key name for a session's key slot.
--- @param gpi integer Session leader's GPI.
--- @param idx integer Slot index.
--- @return string
local function session_key_slot_name(gpi, idx)
    return SESSION_DATA_KEY_PREFIX .. gpi .. "_" .. idx
end

--- Builds the global-sync key name for a session's value slot.
--- @param gpi integer Session leader's GPI.
--- @param idx integer Slot index.
--- @return string
local function session_val_slot_name(gpi, idx)
    return SESSION_DATA_VAL_PREFIX .. gpi .. "_" .. idx
end

--- Finds the slot holding a given key, or nil.
--- @param session_id integer
--- @param key string
--- @return integer|nil
local function find_session_slot(session_id, key)
    for idx = 0, SESSION_DATA_SLOTS - 1 do
        if gGlobalSyncTable[session_key_slot_name(session_id, idx)] == key then
            return idx
        end
    end
    return nil
end

--- Finds the first empty slot index, or nil if all are occupied.
--- @param session_id integer
--- @return integer|nil
local function find_free_session_slot(session_id)
    for idx = 0, SESSION_DATA_SLOTS - 1 do
        local stored = gGlobalSyncTable[session_key_slot_name(session_id, idx)]
        if stored == nil or stored == SESSION_DATA_EMPTY_KEY then
            return idx
        end
    end
    return nil
end

--- Wipes all key/value slots belonging to a session.
--- @param session_id integer
--- @return nil
function StrikeAPose:session_clear(session_id)
    if not gGlobalSyncTable then return end
    if type(session_id) ~= "number" then return end
    local had_data = false
    for idx = 0, SESSION_DATA_SLOTS - 1 do
        local k = gGlobalSyncTable[session_key_slot_name(session_id, idx)]
        if k ~= nil and k ~= SESSION_DATA_EMPTY_KEY then
            had_data = true
        end
        gGlobalSyncTable[session_key_slot_name(session_id, idx)] = SESSION_DATA_EMPTY_KEY
        gGlobalSyncTable[session_val_slot_name(session_id, idx)] = 0
    end
    if had_data then
        sap_debug('session clear: gpi=%d', session_id)
    end
end

--- Reads a session key value.
--- @param session_id integer
--- @param key string
--- @return number|string|nil
function StrikeAPose:session_get(session_id, key)
    if not gGlobalSyncTable then return nil end
    if type(session_id) ~= "number" or type(key) ~= "string" or key == "" then
        return nil
    end
    local idx = find_session_slot(session_id, key)
    if not idx then return nil end
    return gGlobalSyncTable[session_val_slot_name(session_id, idx)]
end

--- Returns true if the given session key exists.
--- @param session_id integer
--- @param key string
--- @return boolean
function StrikeAPose:session_has(session_id, key)
    if not gGlobalSyncTable then return false end
    if type(session_id) ~= "number" or type(key) ~= "string" or key == "" then
        return false
    end
    return find_session_slot(session_id, key) ~= nil
end

--- Removes a session key. Returns true on success.
--- @param session_id integer
--- @param key string
--- @return boolean
function StrikeAPose:session_unset(session_id, key)
    if not gGlobalSyncTable then return false end
    if type(session_id) ~= "number" or type(key) ~= "string" or key == "" then
        return false
    end
    local idx = find_session_slot(session_id, key)
    if not idx then return false end
    gGlobalSyncTable[session_key_slot_name(session_id, idx)] = SESSION_DATA_EMPTY_KEY
    gGlobalSyncTable[session_val_slot_name(session_id, idx)] = 0
    sap_debug('session unset: gpi=%d key="%s"', session_id, key)
    return true
end

--- Stores a session key value (number or string). Passing nil unsets it.
--- @param session_id integer
--- @param key string
--- @param value number|string|nil
--- @return boolean
function StrikeAPose:session_set(session_id, key, value)
    if not gGlobalSyncTable then return false end
    if type(session_id) ~= "number" then return false end
    if type(key) ~= "string" or key == "" then return false end
    if #key > SESSION_KEY_MAX_LEN then
        log_to_console("SAP: session key too long (max "
            .. SESSION_KEY_MAX_LEN .. " chars): " .. key,
            CONSOLE_MESSAGE_WARNING)
        return false
    end

    if value == nil then
        return self:session_unset(session_id, key)
    end

    local vtype = type(value)
    if vtype ~= "number" and vtype ~= "string" then
        log_to_console("SAP: session_set only accepts number/string, got "
            .. vtype, CONSOLE_MESSAGE_WARNING)
        return false
    end

    local idx = find_session_slot(session_id, key)
    local created = false
    if not idx then
        idx = find_free_session_slot(session_id)
        if not idx then
            log_to_console("SAP: session data full for leader "
                .. session_id .. " (max " .. SESSION_DATA_SLOTS .. " keys)",
                CONSOLE_MESSAGE_WARNING)
            return false
        end
        gGlobalSyncTable[session_key_slot_name(session_id, idx)] = key
        created = true
    end

    local prev_val = gGlobalSyncTable[session_val_slot_name(session_id, idx)]
    gGlobalSyncTable[session_val_slot_name(session_id, idx)] = value

    if created or prev_val ~= value then
        sap_debug('session set: gpi=%d key="%s" old=%s new=%s',
            session_id, key, sap_fmt_val(prev_val), sap_fmt_val(value))
    end
    return true
end

--- Prints the contents of a session to the console (dev mode required).
--- @param session_id integer
--- @return nil
function StrikeAPose:dump_session(session_id)
    if _G.SAP_DevMode ~= true then
        log_to_console('[SAP] (dump_session) dev mode is off; enable with /sap-devmode on')
        return
    end
    log_to_console('[SAP] === session dump: gpi=' .. tostring(session_id) .. ' ===')

    local pose_id = get_leader_pose(session_id)
    if pose_id then
        local pose = _G.StrikeAPose:get_pose(pose_id)
        log_to_console(string.format('[SAP] leader pose=%d name="%s"',
            pose_id, pose and pose.name or '?'))
    else
        log_to_console('[SAP] (no active session for this gpi)')
    end

    local session = get_session(session_id)
    if session then
        log_to_console(string.format('[SAP] members=%d max_slots=%d',
            session.count, session.max_slots))
        for member_gpi, slot in pairs(session.slots) do
            log_to_console(string.format('[SAP]   member gpi=%d slot=%d', member_gpi, slot))
        end
    end

    local any = false
    for idx = 0, SESSION_DATA_SLOTS - 1 do
        local k = gGlobalSyncTable[session_key_slot_name(session_id, idx)]
        if k ~= nil and k ~= SESSION_DATA_EMPTY_KEY then
            any = true
            local v = gGlobalSyncTable[session_val_slot_name(session_id, idx)]
            log_to_console(string.format('[SAP]   data[%d] "%s" = %s',
                idx, k, sap_fmt_val(v)))
        end
    end
    if not any then
        log_to_console('[SAP] (no session data)')
    end
    log_to_console('[SAP] === end session dump ===')
end

-- =========================================================
-- Coop context
-- =========================================================

local CoopCtxMT = {}
CoopCtxMT.__index = CoopCtxMT

--- Reads a session-scoped value via the coop context.
--- @param key string
--- @return number|string|nil
function CoopCtxMT:get(key)
    return StrikeAPose:session_get(self.session_id, key)
end

--- Returns true if the session has the given key.
--- @param key string
--- @return boolean
function CoopCtxMT:has(key)
    return StrikeAPose:session_has(self.session_id, key)
end

--- Writes a session-scoped value (leader only).
--- @param key string
--- @param value number|string|nil
--- @return boolean
function CoopCtxMT:set(key, value)
    if not self.is_leader then
        return false
    end
    return StrikeAPose:session_set(self.session_id, key, value)
end

--- Removes a session-scoped value (leader only).
--- @param key string
--- @return boolean
function CoopCtxMT:unset(key)
    if not self.is_leader then
        return false
    end
    return StrikeAPose:session_unset(self.session_id, key)
end

--- Returns the coop context for a MarioState, or nil if not in a session.
--- @param m MarioState
--- @return table|nil
function StrikeAPose:get_coop_ctx(m)
    if not gGlobalSyncTable then return nil end

    local gpi = gpi_of(m)
    if not gpi then return nil end

    local my_pose = get_leader_pose(gpi)
    if my_pose then
        local session = get_session(gpi)
        if session then
            return setmetatable({
                is_coop = true,
                is_leader = true,
                slot_index = 0,
                session_id = gpi,
                session = session,
                count = session.count,
                max_slots = session.max_slots,
                pose_id = session.pose_id,
            }, CoopCtxMT)
        end
    end

    local leader_gpi = get_member_leader(gpi)
    if leader_gpi then
        local session = get_session(leader_gpi)
        if session then
            local my_slot = session.slots[gpi]
            if my_slot then
                return setmetatable({
                    is_coop = true,
                    is_leader = false,
                    slot_index = my_slot,
                    session_id = leader_gpi,
                    session = session,
                    count = session.count,
                    max_slots = session.max_slots,
                    pose_id = session.pose_id,
                }, CoopCtxMT)
            end
        end
    end

    return nil
end

--- Finds the MarioState occupying a specific slot within a session.
--- @param session_id integer Session leader's GPI.
--- @param slot integer Slot index (0 = leader).
--- @return MarioState|nil
function StrikeAPose:get_session_mario(session_id, slot)
    if slot == 0 then
        return find_mario_by_gpi(session_id)
    end
    for _, gpi in ipairs(iter_active_gpis()) do
        if get_member_leader(gpi) == session_id and get_member_slot(gpi) == slot then
            return find_mario_by_gpi(gpi)
        end
    end
    return nil
end

--- Starts or restarts a coop session led by `m` for `pose_id`.
--- @param m MarioState Leader.
--- @param pose_id integer
--- @return boolean
function StrikeAPose:start_coop_session(m, pose_id)
    if not gGlobalSyncTable then return false end
    local pose = self:get_pose(pose_id)
    if not pose then return false end
    local gpi = gpi_of(m)
    if not gpi then return false end

    local prev_pose_id = get_leader_pose(gpi)
    set_leader(gpi, pose_id)
    if prev_pose_id ~= pose_id then
        sap_debug('session start: gpi=%d pose_id=%d prev=%s',
            gpi, pose_id, sap_fmt_opt(prev_pose_id))
        self:session_clear(gpi)
    else
        sap_debug('session restart (same pose): gpi=%d pose_id=%d', gpi, pose_id)
    end
    return true
end

--- Attaches `m` to the session led by `leader_gpi`. Returns true on success.
--- @param leader_gpi integer
--- @param m MarioState The joining player.
--- @return boolean
function StrikeAPose:join_coop_session(leader_gpi, m)
    if not gGlobalSyncTable then
        sap_debug('join fail: no sync table')
        return false
    end

    local session = get_session(leader_gpi)
    if not session then
        sap_debug('join fail: no session for leader_gpi=%d', leader_gpi)
        return false
    end

    local pose = self:get_pose(session.pose_id)
    if not pose then
        sap_debug('join fail: pose %d missing', session.pose_id)
        return false
    end

    local leader_m = find_mario_by_gpi(leader_gpi)
    if not leader_m or not leader_m.area or not m.area
        or leader_m.area.index ~= m.area.index then
        sap_debug('join fail: area mismatch (leader=%s mine=%s)',
            leader_m and leader_m.area and tostring(leader_m.area.index) or 'nil',
            m.area and tostring(m.area.index) or 'nil')
        return false
    end

    local gpi = gpi_of(m)
    if not gpi then
        sap_debug('join fail: no gpi')
        return false
    end

    if session.slots[gpi] ~= nil then
        sap_debug('join fail: already member gpi=%d', gpi)
        return false
    end

    local slot = find_free_slot(session)
    if slot == nil then
        sap_debug('join fail: no free slot (count=%d max=%d)',
            session.count, session.max_slots)
        return false
    end

    set_member(gpi, leader_gpi, slot)
    set_mario_action(m, pose.action, session.pose_id)
    m.actionTimer = 0
    sap_debug('join success: gpi=%d leader_gpi=%d slot=%d', gpi, leader_gpi, slot)
    return true
end

--- Detaches `m` from any session it currently leads or follows.
--- @param m MarioState
--- @return nil
function StrikeAPose:leave_coop_session(m)
    local gpi = gpi_of(m)
    if not gpi then return end

    if get_member_leader(gpi) then
        sap_debug('leave: gpi=%d (was member)', gpi)
        set_member(gpi, nil, nil)
    end
    if get_leader_pose(gpi) then
        sap_debug('leave: gpi=%d (was leader)', gpi)
        set_leader(gpi, 0)
        self:session_clear(gpi)
    end
end

--- Drops any stale session state for the local player.
--- @return nil
local function cleanup_local()
    if not gGlobalSyncTable then return end

    local my_gpi = local_gpi()
    local m = gMarioStates[0]
    if not m then return end

    local l_pose_id = get_leader_pose(my_gpi)
    if l_pose_id then
        local pose = _G.StrikeAPose:get_pose(l_pose_id)
        if not pose or m.action ~= pose.action then
            sap_debug('cleanup: leader exit gpi=%d pose_id=%d action=%s',
                my_gpi, l_pose_id, tostring(m.action))
            set_leader(my_gpi, 0)
            _G.StrikeAPose:session_clear(my_gpi)
        end
    end

    local leader_gpi = get_member_leader(my_gpi)
    if leader_gpi then
        local leader_m = find_mario_by_gpi(leader_gpi)
        local leader_pose = get_leader_pose(leader_gpi)
        local still_valid = false

        if leader_m and leader_pose then
            local pose = _G.StrikeAPose:get_pose(leader_pose)
            if pose and m.action == pose.action and m.actionArg == leader_pose then
                still_valid = true
            end
        end

        if not still_valid then
            sap_debug('cleanup: member exit gpi=%d leader_gpi=%d', my_gpi, leader_gpi)
            set_member(my_gpi, nil, nil)

            local my_pose_id = _G.StrikeAPose.actions[m.action]
            if my_pose_id then
                local p = _G.StrikeAPose:get_pose(my_pose_id)
                if p and p.is_coop then
                    set_mario_action(m, ACT_FREEFALL, 0)
                end
            end
        end
    end
end

--- @class SAPPack
--- @field name string
--- @field description string
--- @field color table
--- @field pose_ids integer[]

local DEFAULT_PACK_COLORS = {
    { 255, 165, 30 },
    { 100, 180, 255 },
    { 130, 220, 140 },
    { 220, 130, 220 },
    { 255, 210, 100 },
    { 220, 130, 130 },
}

--- Creates a new pose pack and returns its ID.
--- @param name string|nil
--- @param description string|nil
--- @param color table|nil RGB triplet; auto-assigned when nil.
--- @return integer pack_id
function StrikeAPose:create_pack(name, description, color)
    name = name or ('pack_' .. (#self.packs + 1))
    description = description or ''

    if color == nil then
        color = DEFAULT_PACK_COLORS[(#self.packs % #DEFAULT_PACK_COLORS) + 1]
    end

    local pack = {
        name = name,
        description = description,
        color = { color[1], color[2], color[3] },
        pose_ids = {},
    }

    table.insert(self.packs, pack)
    local pack_id = #self.packs
    log_to_console('SAP: pack "' .. name .. '" created (id ' .. pack_id .. ')')
    return pack_id
end

--- Returns a pack by ID, or nil.
--- @param pack_id integer
--- @return SAPPack|nil
function StrikeAPose:get_pack(pack_id)
    return self.packs[pack_id]
end

--- Returns the raw packs table.
--- @return table<integer, SAPPack>
function StrikeAPose:list_packs()
    return self.packs
end

--- Looks up a pack ID by (case-sensitive) name.
--- @param name string
--- @return integer|nil
function StrikeAPose:find_pack_by_name(name)
    for id, pack in ipairs(self.packs) do
        if pack.name == name then return id end
    end
    return nil
end

--- Returns the list of poses belonging to a pack.
--- @param pack_id integer
--- @return SAPPose[]
function StrikeAPose:get_poses_in_pack(pack_id)
    local pack = self.packs[pack_id]
    if not pack then return {} end
    local result = {}
    for _, pose_id in ipairs(pack.pose_ids) do
        local pose = self.poses[pose_id]
        if pose then table.insert(result, pose) end
    end
    return result
end

--- Internal: assigns a pose to a pack if the pose is not already in one.
--- @param pose SAPPose
--- @param pose_id integer
--- @param pack_id integer
--- @return boolean
function StrikeAPose:_try_assign_pack(pose, pose_id, pack_id)
    local pack = self.packs[pack_id]
    if not pack then
        log_to_console('SAP: pack ID ' .. tostring(pack_id) ..
            ' not found; pose "' .. pose.name .. '" will not be assigned.')
        return false
    end

    if pose.pack_id ~= nil then
        if pose.pack_id == pack_id then
            return true
        end
        log_to_console('SAP: pose "' .. pose.name .. '" already belongs to pack ' ..
            tostring(pose.pack_id) .. '; cannot add to pack ' .. tostring(pack_id) .. '.')
        return false
    end

    pose.pack_id = pack_id
    table.insert(pack.pose_ids, pose_id)
    return true
end

--- Assigns an existing pose to a pack and rebuilds the visible list.
--- @param pose_id integer
--- @param pack_id integer
--- @return boolean
function StrikeAPose:assign_pose_to_pack(pose_id, pack_id)
    local pose = self.poses[pose_id]
    if not pose then
        log_to_console('SAP: pose ID ' .. tostring(pose_id) .. ' not found.')
        return false
    end
    local success = self:_try_assign_pack(pose, pose_id, pack_id)
    self:rebuild_visible_poses()
    return success
end

--- Registers a brand-new pose and returns its ID.
--- @param pose SAPPose
--- @param pack_id integer|nil
--- @return integer pose_id
function StrikeAPose:register_new_pose(pose, pack_id)
    table.insert(self.poses, pose)
    local pose_id = #self.poses
    self.actions[pose.action] = pose_id

    pose.pack_id = nil
    if pack_id ~= nil then
        self:_try_assign_pack(pose, pose_id, pack_id)
    end

    log_to_console('SAP: ' .. pose.name .. ' loaded')
    self:rebuild_visible_poses()
    return pose_id
end

--- Returns a pose by ID, or nil.
--- @param id integer
--- @return SAPPose|nil
function StrikeAPose:get_pose(id)
    return self.poses[id]
end

--- Returns the raw poses table.
--- @return table<integer, SAPPose>
function StrikeAPose:list_poses()
    return self.poses
end

-- =========================================================
-- Disable/Enable logic
-- =========================================================

--- Returns true if the given pack is disabled (either by itself or its parent flag).
--- @param pack_id integer
--- @return boolean
function StrikeAPose:is_pack_disabled(pack_id)
    local pack = self.packs[pack_id]
    if not pack then return false end
    return mod_storage_load_bool(pack.name .. "_disabled") == true
end

--- Returns true if a pose is individually disabled or its pack is disabled.
--- @param pose_id integer
--- @return boolean
function StrikeAPose:is_pose_disabled(pose_id)
    local pose = self.poses[pose_id]
    if not pose then return false end

    if mod_storage_load_bool(pose.name .. "_disabled") == true then
        return true
    end

    if pose.pack_id and self:is_pack_disabled(pose.pack_id) then
        return true
    end

    return false
end

--- Recomputes the list of poses that are currently enabled and rebuilds the
-- pack-aware page table from it. Called after every pose/pack registration or
-- enable/disable change so the UI always renders from a fresh page table.
--- @return nil
function StrikeAPose:rebuild_visible_poses()
    self:build_visible_pages()
end

--- Builds the pack-aware page table from the currently visible poses.
---
-- Layout rules:
--   * Every real pack is its own group; poses keep their registration order
--     inside the group. All unpacked poses share a single virtual group placed
--     after the real packs.
--   * Each group starts on a fresh page. Its poses fill consecutive pages
--     until the group is exhausted (a 20-pose pack at 16/page -> page 1: 16,
--     page 2: 4). The group's last page may be partially filled and is NOT
--     shared with the next group, so a new pack always begins on a new page.
-- @param page_size integer|nil Poses per page (default POSES_PER_PAGE).
--- @return nil
function StrikeAPose:build_visible_pages(page_size)
    page_size = page_size or self.POSES_PER_PAGE
    if page_size < 1 then page_size = 1 end

    self.visible_pages = {}
    local flat = {}
    local flat_cursor = 0 -- poses already written into `flat`

    --- Ordered groups. Each pack is its own dedicated group.
    local groups = {}

    -- Real packs in creation order (pack ID ascending).
    for pack_id = 1, #self.packs do
        local pack = self.packs[pack_id]
        local ids = {}
        for _, pid in ipairs(pack.pose_ids) do
            if not self:is_pose_disabled(pid) then
                table.insert(ids, pid)
            end
        end
        if #ids > 0 then
            table.insert(groups, {
                pack_id = pack_id,
                pack_name = pack.name,
                pack_color = pack.color,
                pose_ids = ids,
            })
        end
    end

    -- Unpacked poses (no pack) as one virtual group, registration order.
    local unpacked = {}
    for id = 1, #self.poses do
        local pose = self.poses[id]
        if pose and not pose.pack_id and not self:is_pose_disabled(id) then
            table.insert(unpacked, id)
        end
    end
    if #unpacked > 0 then
        table.insert(groups, {
            pack_id = nil,
            pack_name = nil,
            pack_color = nil,
            pose_ids = unpacked,
        })
    end

    -- Paginate: every group starts on a fresh page.
    for _, group in ipairs(groups) do
        local gsize = #group.pose_ids
        local pos = 1
        while pos <= gsize do
            local take = math.min(page_size, gsize - pos + 1)
            local page_ids = {}
            local first_index = flat_cursor + 1
            for j = 0, take - 1 do
                local pid = group.pose_ids[pos + j]
                table.insert(page_ids, pid)
                table.insert(flat, pid)
            end
            flat_cursor = flat_cursor + take
            table.insert(self.visible_pages, {
                pack_id = group.pack_id,
                pack_name = group.pack_name,
                pack_color = group.pack_color,
                first_index = first_index,
                pose_ids = page_ids,
                pose_count = take,
            })
            pos = pos + take
        end
    end

    self.visible_pose_ids = flat
    self.visible_pose_count = #flat
    self.visible_page_count = #self.visible_pages
end

--- Returns the pack-aware page table.
--- @return table[] pages (1-based)
function StrikeAPose:get_visible_pages()
    return self.visible_pages
end

--- Returns the total number of visible pages.
--- @return integer
function StrikeAPose:get_visible_page_count()
    return self.visible_page_count
end

--- Returns the configured number of poses per page.
--- @return integer
function StrikeAPose:get_poses_per_page()
    return self.POSES_PER_PAGE
end

-- =========================================================
-- Animation & State
-- =========================================================

--- Returns true when the given animation name marks "no animation".
--- @param name string|nil
--- @return boolean
local function is_no_animation(name)
    return name == nil or name == '' or name == NO_ANIMATION
end

--- Applies an animation to Mario and jumps it to a specific frame.
--- @param m MarioState
--- @param anim_name string
--- @param frame number|nil Frame to freeze at (default 0).
--- @return nil
function StrikeAPose:set_playing_animation(m, anim_name, frame)
    smlua_anim_util_set_animation(m.marioObj, anim_name)
    local ai = m.marioObj.header.gfx.animInfo
    local f = frame or 0
    ai.animFrame = f
    ai.animFrameAccelAssist = f * 0x10000
    ai.animAccel = 0x10000
end

--- Applies the pose's custom animation (if any), caching whether it exists.
--- @param m MarioState
--- @param pose SAPPose
--- @return nil
local function enter_pose_animation(m, pose)
    local anim_name = pose.animation_name
    if is_no_animation(anim_name) then return end
    if pose._anim_status == false then return end

    StrikeAPose:set_playing_animation(m, anim_name, 0)

    if pose._anim_status == nil then
        local applied = smlua_anim_util_get_current_animation_name(m.marioObj)
        if applied == anim_name then
            pose._anim_status = true
        else
            pose._anim_status = false
            log_to_console('SAP: animation "' .. tostring(anim_name) ..
                '" for pose "' .. tostring(pose.name) .. '" not found; skipping.')
        end
    end
end

--- Applies a pose to a MarioState, starting/replacing the action and coop session.
--- @param m MarioState
--- @param pose_id integer
--- @return boolean
function StrikeAPose:apply_pose(m, pose_id)
    local pose = self:get_pose(pose_id)
    if pose == nil then return false end

    local pi = m.playerIndex

    if pi == 0 and gPlayerSyncTable[pi] then
        if miku_anims_saved[pi] == nil then
            miku_anims_saved[pi] = gPlayerSyncTable[pi].mikuAnimsOff
            if miku_anims_saved[pi] == nil then
                miku_anims_saved[pi] = false
            end
        end
        gPlayerSyncTable[pi].mikuAnimsOff = true
    end

    if pose.is_coop then
        self:start_coop_session(m, pose_id)
    end

    if m.action == pose.action then
        m.actionTimer = 0
        m.actionState = 0
        m.actionArg   = pose_id

        if not is_no_animation(pose.animation_name) then
            self:set_playing_animation(m, pose.animation_name, 0)
        end

        last_pose_state[pi] = nil
    else
        set_mario_action(m, pose.action, pose_id)
        m.actionTimer = 0
    end

    return true
end

--- @class SAPPose
--- @field name string
--- @field animation_name string
--- @field action integer
--- @field max_slots integer
--- @field is_coop boolean
--- @field pack_id integer|nil
--- @field _anim_status boolean|nil
--- @field hook_every_tick fun(m: MarioState, is_owner: boolean, ctx: table|nil)
--- @field hook_start fun(m: MarioState, is_owner: boolean, ctx: table|nil)
--- @field hook_end fun(m: MarioState, is_owner: boolean, ctx: table|nil)
SAPPose = {}
SAPPose.__index = SAPPose

--- Creates a new pose and allocates its custom Mario action.
--- @param name string|nil
--- @param animation_name string|nil
--- @param pose_action_flags integer Action flags (without ACT_FLAG_CUSTOM_ACTION).
--- @param max_slots integer|nil Number of coop slots (1 = single player).
--- @return SAPPose
function SAPPose.new(name, animation_name, pose_action_flags, max_slots)
    name = name or ('pose_' .. tostring(#(_G.StrikeAPose and _G.StrikeAPose.poses or {}) + 1))
    animation_name = animation_name or NO_ANIMATION
    max_slots = max_slots or 1

    local self = setmetatable({}, SAPPose)
    self.name = name
    self.animation_name = animation_name
    self.max_slots = max_slots
    self.is_coop = (max_slots ~= 1)
    self.pack_id = nil
    self._anim_status = nil

    local pose_action = allocate_mario_action(pose_action_flags | ACT_FLAG_CUSTOM_ACTION)

    --- Per-frame handler for the pose action.
    --- @param m MarioState
    --- @return nil
    function action_every_frame(m)
        local pose_id = m.actionArg
        local pose = _G.StrikeAPose:get_pose(pose_id)
        if pose == nil then return end

        local is_owner = (m.playerIndex == 0)

        if is_owner and gPlayerSyncTable[m.playerIndex] and miku_anims_saved[m.playerIndex] ~= nil then
            if not gPlayerSyncTable[m.playerIndex].mikuAnimsOff then
                gPlayerSyncTable[m.playerIndex].mikuAnimsOff = true
            end
        end

        if pose.animation_name and pose.animation_name ~= 'SAP_NONE' and m.actionTimer > 0 then
            if smlua_anim_util_get_current_animation_name(m.marioObj) ~= pose.animation_name then
                _G.StrikeAPose:set_playing_animation(m, pose.animation_name, m.marioObj.header.gfx.animInfo.animFrame)
            end
        end

        if is_owner and (m.controller.buttonPressed & A_BUTTON) ~= 0 then
            set_mario_action(m, ACT_FREEFALL, 0)
            return
        end

        m.actionTimer = m.actionTimer + 1

        local ctx = nil
        if pose.is_coop then
            ctx = _G.StrikeAPose:get_coop_ctx(m)
        end

        if pose.hook_every_tick ~= nil then
            pose.hook_every_tick(m, is_owner, ctx)
        end
    end

    hook_mario_action(pose_action, { every_frame = action_every_frame, gravity = nil })

    self.action = pose_action
    return self
end

--- Returns the pack this pose belongs to, or nil.
--- @return SAPPack|nil
function SAPPose:get_pack()
    if self.pack_id == nil then return nil end
    return _G.StrikeAPose:get_pack(self.pack_id)
end

_G.strike_a_pos_loaded = true
_G.StrikeAPose = StrikeAPose
_G.SAPPose = SAPPose

log_to_console('Strike-A-Pose ' .. _G.StrikeAPose.version .. ' loaded', CONSOLE_MESSAGE_INFO)

hook_event(HOOK_ON_MODS_LOADED, function()
    djui_popup_create(
        'Strike-A-Pose ' .. _G.StrikeAPose.version .. ' loaded\nwith ' ..
        #StrikeAPose.poses .. ' poses and ' .. #StrikeAPose.packs .. ' packs!',
        4
    )
    log_to_console('[SAP] dev mode: ' .. (_G.SAP_DevMode == true and 'ON' or 'OFF'))
end)

--- @param m MarioState
--- @return nil
hook_event(HOOK_MARIO_UPDATE, function(m)
    if m == nil then return end
    if _G.StrikeAPose == nil then return end

    local pi = m.playerIndex
    local current_pose_id = _G.StrikeAPose.actions[m.action]
    local last_id = last_pose_state[pi]

    if current_pose_id == last_id then return end

    local is_owner = (pi == 0)
    local ctx = _G.StrikeAPose:get_coop_ctx(m)

    if last_id ~= nil then
        local old_pose = _G.StrikeAPose:get_pose(last_id)
        if old_pose then
            sap_debug('pose end: id=%d name="%s" pi=%d owner=%s ctx=%s',
                last_id, tostring(old_pose.name), pi,
                tostring(is_owner), ctx and 'yes' or 'nil')
            if old_pose.hook_end ~= nil then
                old_pose.hook_end(m, is_owner, ctx)
            end
        else
            sap_debug('pose end: id=%d (pose not found) pi=%d', last_id, pi)
        end
    end

    if current_pose_id ~= nil then
        local new_pose = _G.StrikeAPose:get_pose(current_pose_id)
        if new_pose then
            sap_debug('pose start: id=%d name="%s" pi=%d owner=%s ctx=%s',
                current_pose_id, tostring(new_pose.name), pi,
                tostring(is_owner), ctx and 'yes' or 'nil')
            enter_pose_animation(m, new_pose)
            if new_pose.hook_start ~= nil then
                new_pose.hook_start(m, is_owner, ctx)
            end
        else
            sap_debug('pose start: id=%d (pose not found) pi=%d', current_pose_id, pi)
        end
    else
        if is_owner then
            sap_debug('pose exit: pi=%d action=%s', pi, tostring(m.action))
            if miku_anims_saved[pi] ~= nil then
                if gPlayerSyncTable[pi] then
                    gPlayerSyncTable[pi].mikuAnimsOff = miku_anims_saved[pi]
                end
                miku_anims_saved[pi] = nil
            end
        else
            sap_debug('pose exit (remote): pi=%d action=%s', pi, tostring(m.action))
        end
    end

    last_pose_state[pi] = current_pose_id
end)

--- Finds the nearest joinable coop session in the same area, or nil.
--- @param local_m MarioState
--- @return {session:table, leader_m:MarioState, leader_gpi:integer}|nil
local function find_joinable_session(local_m)
    if _G.StrikeAPose.actions[local_m.action] ~= nil then return nil end

    local my_gpi = local_gpi()
    local my_area = local_m.area and local_m.area.index

    local best, best_dist = nil, JOIN_RADIUS

    for _, leader_gpi in ipairs(iter_active_gpis()) do
        if leader_gpi ~= my_gpi then
            local session = get_session(leader_gpi)
            if session and session.slots[my_gpi] == nil then
                local pose = _G.StrikeAPose:get_pose(session.pose_id)
                if pose and pose.is_coop and find_free_slot(session) ~= nil then
                    local leader_m = find_mario_by_gpi(leader_gpi)
                    if leader_m and leader_m.area and leader_m.area.index == my_area then
                        local d = vec3f_dist(local_m.pos, leader_m.pos)
                        if d < best_dist then
                            best_dist = d
                            best = {
                                session = session,
                                leader_m = leader_m,
                                leader_gpi = leader_gpi,
                            }
                        end
                    end
                end
            end
        end
    end
    return best
end

local cached_join = nil

hook_event(HOOK_UPDATE, function()
    if _G.StrikeAPose == nil then return end
    if not gGlobalSyncTable then return end

    cleanup_local()

    local local_m = gMarioStates[0]
    if not local_m then
        cached_join = nil
        return
    end

    cached_join = find_joinable_session(local_m)

    if cached_join and (local_m.controller.buttonPressed & B_BUTTON) ~= 0 then
        if _G.StrikeAPose:join_coop_session(cached_join.leader_gpi, local_m) then
            djui_chat_message_create('Joined coop pose!')
            cached_join = nil
        end
    end
end)

hook_event(HOOK_ON_HUD_RENDER_BEHIND, function()
    if not cached_join then return end

    djui_hud_set_resolution(RESOLUTION_N64)
    djui_hud_set_font(FONT_ALIASED)

    local leader_m = cached_join.leader_m
    local session = cached_join.session

    local yaw = leader_m.faceAngle.y
    local fwdX = sins(yaw)
    local fwdZ = coss(yaw)
    local FORWARD_OFFSET = 55
    local HEAD_OFFSET = 10

    local world = {
        x = leader_m.pos.x + fwdX * FORWARD_OFFSET,
        y = leader_m.marioBodyState.headPos.y + HEAD_OFFSET,
        z = leader_m.pos.z + fwdZ * FORWARD_OFFSET,
    }
    local screen = { x = 0, y = 0, z = 0 }
    djui_hud_world_pos_to_screen_pos(world, screen)

    local scale = 0.35

    local text1 = "Coop Pose"
    local b_str = "[B]"
    local join_str = " Join"
    local count_str = ""
    if session.max_slots ~= -1 then
        count_str = " " .. session.count .. "/" .. session.max_slots
    end

    local w1 = select(1, djui_hud_measure_text(text1)) * scale
    local _, th = djui_hud_measure_text("X")
    local line_h = th * scale

    local w_b = select(1, djui_hud_measure_text(b_str)) * scale
    local w_join = select(1, djui_hud_measure_text(join_str)) * scale
    local w_count = (count_str ~= "") and (select(1, djui_hud_measure_text(count_str)) * scale) or 0
    local w2 = w_b + w_join + w_count

    local max_w = math.max(w1, w2)
    local pad_x = 6
    local pad_y = 3
    local line_gap = 1

    local box_w = max_w + pad_x * 2
    local box_h = line_h * 2 + line_gap + pad_y * 2

    local bx = screen.x - box_w / 2
    local by = screen.y - box_h / 2

    djui_hud_set_color(15, 15, 22, 165)
    djui_hud_render_rect(bx, by, box_w, box_h)

    djui_hud_set_color(200, 200, 220, 80)
    djui_hud_render_rect(bx, by, box_w, 1)
    djui_hud_render_rect(bx, by + box_h - 1, box_w, 1)
    djui_hud_render_rect(bx, by, 1, box_h)
    djui_hud_render_rect(bx + box_w - 1, by, 1, box_h)

    djui_hud_set_color(255, 220, 120, 235)
    djui_hud_print_text(text1, screen.x - w1 / 2, by + pad_y, scale)

    local cx = screen.x - w2 / 2
    local cy = by + pad_y + line_h + line_gap

    djui_hud_set_color(255, 200, 60, 245)
    djui_hud_print_text(b_str, cx, cy, scale)
    cx = cx + w_b

    djui_hud_set_color(230, 230, 240, 220)
    djui_hud_print_text(join_str, cx, cy, scale)
    cx = cx + w_join

    if count_str ~= "" then
        djui_hud_set_color(230, 230, 240, 220)
        djui_hud_print_text(count_str, cx, cy, scale)
    end
end)

-- my fucking favourite part of sm64coopdx modding ::heart::

local should_rebuild_visible_poses = true

hook_event(HOOK_UPDATE, function()
    if should_rebuild_visible_poses then
        should_rebuild_visible_poses = false
        _G.StrikeAPose:rebuild_visible_poses()
    end
end)

local should_show_message = true

hook_event(HOOK_UPDATE, function()
    if should_show_message then
        djui_chat_message_create(
            '\\#99BBEE\\Strike-A-Pose!\\#FFFFFF\\ loaded!\n\nNow you can Hold \\#FFC401\\L-Trig + D-Pad Left/Right\\#FFFFFF\\ to select and strike a pose, or just press \\#FFC401\\L-Trig\\#FFFFFF\\ to strike the current pose.\n\nType \\#FFFF33\\/help\\#FFFFFF\\ for more info on settings and controls.')
        should_show_message = false
    end
end)
