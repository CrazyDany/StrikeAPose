local BCC = require('libs/better-commands-lib')

--- Returns true if the Strike-A-Pose runtime is loaded and ready to receive commands.
--- @return boolean
local function sap_available()
    return (_G.StrikeAPose ~= nil) and (_G.strike_a_pos_loaded == true)
end

--- Resolves a user-supplied pose identifier (numeric ID or name) to a pose ID.
--- @param arg string|nil Raw argument from the chat command.
--- @return integer|nil pose_id Resolved pose ID, or nil on failure.
--- @return string|nil err Human-readable error message when resolution fails.
local function resolve_pose(arg)
    if arg == nil or arg == "" then
        return nil, "Pose ID or name is required."
    end

    local num = tonumber(arg)
    if num ~= nil then
        local pose = _G.StrikeAPose:get_pose(num)
        if pose == nil then
            return nil, 'Pose with ID ' .. num .. ' does not exist.'
        end
        return num
    end

    for id, pose in ipairs(_G.StrikeAPose:list_poses()) do
        if pose.name == arg then
            return id
        end
    end

    return nil, 'Pose with name "' .. arg .. '" not found.'
end

--- Chat command `/sap-list` — prints registered poses, optionally filtered by pack.
BCC.hook_better_chat_command('sap-list',
    'Display a list of poses.',
    {
        { "pack",         BCC.CMD_ARG_STRING,  optional = true },
        { "showDisabled", BCC.CMD_ARG_BOOLEAN, optional = true, default = true },
    },
    --- Executor for `/sap-list`.
    --- @param args table Parsed command arguments (`pack`, `showDisabled`).
    function(args)
        if not sap_available() then
            BCC.chat_create_error('Strike-A-Pose system not found.')
            return
        end

        local filter_pack_id = nil
        if args.pack and args.pack ~= "" then
            filter_pack_id = _G.StrikeAPose:find_pack_by_name(args.pack)
            if not filter_pack_id then
                BCC.chat_create_error('Pack "' .. args.pack .. '" not found.')
                return
            end
        end

        local poses = _G.StrikeAPose:list_poses()
        if #poses == 0 then
            BCC.chat_create_warning('No poses registered yet.')
            return
        end

        local displayed = 0
        for id, pose in ipairs(poses) do
            local show = true

            if filter_pack_id and pose.pack_id ~= filter_pack_id then
                show = false
            end

            local is_disabled = _G.StrikeAPose:is_pose_disabled(id)
            if is_disabled and not args.showDisabled then
                show = false
            end

            if show then
                displayed = displayed + 1
                if is_disabled then
                    djui_chat_message_create('\\#888888\\[' .. id .. '] - ' .. pose.name .. ' [DISABLED]')
                else
                    djui_chat_message_create('[' .. id .. '] - ' .. pose.name)
                end
            end
        end

        if displayed == 0 then
            BCC.chat_create_warning('No poses match the given criteria.')
        end
    end
)

--- Chat command `/sap` — applies a pose by ID or name to the local player.
BCC.hook_better_chat_command('sap',
    'Play a pose by ID or name.',
    {
        { "pose", BCC.CMD_ARG_STRING_REST },
    },
    --- Executor for `/sap`.
    --- @param args table Parsed command arguments (`pose`).
    function(args)
        if not sap_available() then
            BCC.chat_create_error('Strike-A-Pose system not found.')
            return
        end

        local pose_id, err = resolve_pose(args.pose)
        if not pose_id then
            BCC.chat_create_error(err)
            return
        end

        _G.StrikeAPose:apply_pose(gMarioStates[0], pose_id)
    end
)

--- Chat command `/sap-slot` — binds a pose to a quick slot.
BCC.hook_better_chat_command('sap-slot',
    'Bind a pose to a quick slot.',
    {
        { "slot", BCC.CMD_ARG_INTEGER,    min = MIN_SLOT_IDX, max = MAX_SLOT_IDX },
        { "pose", BCC.CMD_ARG_STRING_REST },
    },
    --- Executor for `/sap-slot`.
    --- @param args table Parsed command arguments (`slot`, `pose`).
    function(args)
        if not sap_available() then
            BCC.chat_create_error('Strike-A-Pose system not found.')
            return
        end

        local pose_id, err = resolve_pose(args.pose)
        if not pose_id then
            BCC.chat_create_error(err)
            return
        end

        local success = SavePoseSlot(args.slot, pose_id)
        if success then
            BCC.chat_create_success('Pose slot ' .. args.slot ..
                ' set to pose ID ' .. pose_id .. '.')
        else
            BCC.chat_create_error('Failed to save pose slot ' ..
                args.slot .. '. Check console logs.')
        end
    end
)

--- Chat command `/sap-clear-slot` — clears one quick slot (`1..N`) or all of them (`-1`).
BCC.hook_better_chat_command('sap-clear-slot',
    'Clear a quick slot. -1 = all, 1..10 = specific slot.',
    {
        { "slot", BCC.CMD_ARG_INTEGER, min = -1, max = POSES_SLOTS },
    },
    --- Executor for `/sap-clear-slot`.
    --- @param args table Parsed command arguments (`slot`).
    function(args)
        if not sap_available() then
            BCC.chat_create_error('Strike-A-Pose system not found.')
            return
        end

        local slot = args.slot

        if slot == -1 then
            local cleared = 0
            for i = 0, POSES_SLOTS - 1 do
                if SavePoseSlot(i, 0) then
                    cleared = cleared + 1
                end
            end
            if cleared > 0 then
                BCC.chat_create_success('All quick slots cleared.')
            else
                BCC.chat_create_warning('No slots to clear.')
            end
        else
            local internal_slot = slot - 1

            if internal_slot < 0 then
                BCC.chat_create_error('Invalid slot number. Use -1 for all, or 1-' .. POSES_SLOTS .. '.')
                return
            end

            if SavePoseSlot(internal_slot, 0) then
                BCC.chat_create_success('Slot ' .. slot .. ' cleared.')
            else
                BCC.chat_create_error('Failed to clear slot ' .. slot .. '.')
            end
        end
    end
)

--- Chat command `/sap-hidecurrent` — toggles the "Current Pose" HUD text.
BCC.hook_better_chat_command('sap-hidecurrent',
    'Toggle "Current Pose" text on HUD.',
    {},
    --- Executor for `/sap-hidecurrent`.
    function()
        SAP_HideCurrentText = not (SAP_HideCurrentText or false)
        mod_storage_save_bool("sap_hide_current_text", SAP_HideCurrentText)
        BCC.chat_create_success("Current pose text " ..
            (SAP_HideCurrentText and "hidden" or "shown"))
    end
)

--- Chat command `/sap-toggle-pose` — enables/disables a single pose.
BCC.hook_better_chat_command('sap-toggle-pose',
    'Enable/disable a specific pose by ID or name.',
    {
        { "pose", BCC.CMD_ARG_STRING_REST },
    },
    --- Executor for `/sap-toggle-pose`.
    --- @param args table Parsed command arguments (`pose`).
    function(args)
        if not sap_available() then
            BCC.chat_create_error('Strike-A-Pose system not found.')
            return
        end

        local pose_id, err = resolve_pose(args.pose)
        if not pose_id then
            BCC.chat_create_error(err)
            return
        end

        local pose = _G.StrikeAPose:get_pose(pose_id)
        local key = pose.name .. "_disabled"
        local is_disabled = mod_storage_load_bool(key) == true

        mod_storage_save_bool(key, not is_disabled)

        _G.StrikeAPose:rebuild_visible_poses()

        local state = is_disabled and "enabled" or "disabled"
        BCC.chat_create_success('Pose "' .. pose.name .. '" is now ' .. state .. '.')
    end
)

--- Chat command `/sap-toggle-pack` — enables/disables an entire pose pack.
BCC.hook_better_chat_command('sap-toggle-pack',
    'Enable/disable an entire pose pack by name.',
    {
        { "pack", BCC.CMD_ARG_STRING_REST },
    },
    --- Executor for `/sap-toggle-pack`.
    --- @param args table Parsed command arguments (`pack`).
    function(args)
        if not sap_available() then
            BCC.chat_create_error('Strike-A-Pose system not found.')
            return
        end

        local pack_id = _G.StrikeAPose:find_pack_by_name(args.pack)
        if not pack_id then
            BCC.chat_create_error('Pack "' .. args.pack .. '" not found.')
            return
        end

        local pack = _G.StrikeAPose:get_pack(pack_id)
        local key = pack.name .. "_disabled"
        local is_disabled = mod_storage_load_bool(key) == true

        mod_storage_save_bool(key, not is_disabled)

        _G.StrikeAPose:rebuild_visible_poses()

        local state = is_disabled and "enabled" or "disabled"
        BCC.chat_create_success('Pack "' .. pack.name .. '" is now ' .. state .. '.')
    end
)

--- Chat command `/sap-music` — toggles pose music globally.
BCC.hook_better_chat_command('sap-music',
    'Toggle pose music on/off.',
    {},
    --- Executor for `/sap-music`.
    function()
        if not sap_available() then
            BCC.chat_create_error('Strike-A-Pose system not found.')
            return
        end

        _G.SAP_PosesMusic = not (_G.SAP_PosesMusic ~= false)
        mod_storage_save_bool("sap_poses_music", _G.SAP_PosesMusic)

        if not _G.SAP_PosesMusic
            and _G.sp_pose_builder
            and _G.sp_pose_builder.pose_music_stop_all then
            _G.sp_pose_builder.pose_music_stop_all()
        end

        BCC.chat_create_success("Pose music " ..
            (_G.SAP_PosesMusic and "enabled" or "disabled"))
    end
)

--- Chat command `/sap-packs` — lists all pose packs and their enabled state.
BCC.hook_better_chat_command('sap-packs',
    'List all pose packs and their status.',
    {},
    --- Executor for `/sap-packs`.
    function()
        if not sap_available() then
            BCC.chat_create_error('Strike-A-Pose system not found.')
            return
        end

        local packs = _G.StrikeAPose:list_packs()
        if #packs == 0 then
            BCC.chat_create_warning('No pose packs registered yet.')
            return
        end

        djui_chat_message_create('\\#5e758c\\===== Pose Packs =====')
        for id, pack in ipairs(packs) do
            local is_disabled = _G.StrikeAPose:is_pack_disabled(id)
            if is_disabled then
                djui_chat_message_create('\\#888888\\[' .. id .. '] - ' .. pack.name .. ' [DISABLED]')
            else
                djui_chat_message_create('[' .. id .. '] - ' .. pack.name .. ' (Enabled)')
            end
        end
    end
)

--- Chat command `/sap-devmode` — toggles or explicitly sets developer mode.
BCC.hook_better_chat_command('sap-devmode',
    'Toggle or set developer mode. No arg = toggle. Logs go to console only.',
    {
        {
            "state",
            BCC.CMD_ARG_STRING,
            optional = true,
            choices = { "on", "off", "true", "false", "1", "0" }
        },
    },
    --- Executor for `/sap-devmode`.
    --- @param args table Parsed command arguments (`state`).
    function(args)
        local val = args.state
        local new_state
        if val == nil then
            new_state = not (_G.SAP_DevMode == true)
        else
            new_state = (val == "on" or val == "true" or val == "1")
        end

        _G.SAP_DevMode = new_state
        mod_storage_save_bool("sap_dev_mode", new_state)

        BCC.chat_create_success("Developer mode " ..
            (new_state and "enabled" or "disabled"))
    end
)

--- Chat command `/sap-debug-dump` — dumps coop session data to console (dev-only).
BCC.hook_better_chat_command('sap-debug-dump',
    'Dump current coop session data to console (dev mode only).',
    {},
    --- Executor for `/sap-debug-dump`.
    function()
        if not sap_available() then
            BCC.chat_create_error('Strike-A-Pose system not found.')
            return
        end
        if _G.SAP_DevMode ~= true then
            BCC.chat_create_error('Enable dev mode first: /sap-devmode on')
            return
        end

        local m = gMarioStates[0]
        if not m then
            BCC.chat_create_error('No local player.')
            return
        end

        local ctx = _G.StrikeAPose:get_coop_ctx(m)
        if not ctx then
            BCC.chat_create_warning('Not in a coop session.')
            return
        end

        _G.StrikeAPose:dump_session(ctx.session_id)
        BCC.chat_create_success(
            'Session data dumped to console (leader gpi=' .. ctx.session_id .. ').')
    end
)
