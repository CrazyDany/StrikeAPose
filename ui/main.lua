POSES_SLOTS = 10
local cur_pose_slot = 0
local current_page = 0
local selected_all_pose_idx = 1
local show_panel = false

local l_trigger_hold_counter = 0

local CELL_SIZE = 64
local PANEL_MARGIN = 16
local BOTTOM_MARGIN = 16
local GAP = 8

local ui_time = 0
local panel_alpha = 0
local panel_slide = 0
local page_slide_y = 0
local open_t = 0
local selection_anim = 0
local SELECTION_ANIM_MAX = 15
local last_selection_key = nil
local was_show_panel = false

local RIPPLE_DELAY_PER_CELL = 0.6
local RIPPLE_FADE_FRAMES = 5
local PAGE_SLIDE_AMOUNT = 40

local CIRCLE_HOP_HEIGHT = 12
local CIRCLE_HOP_FRAMES = 14

local COL_PANEL_BG = { 22, 24, 32, 210 }
local COL_PANEL_BORDER = { 120, 130, 160, 180 }
local COL_CELL_NORMAL = { 90, 100, 125, 245 }
local COL_CELL_SELECTED = { 255, 165, 30, 255 }
local COL_CELL_EMPTY = { 30, 30, 38, 180 }
local COL_CELL_BORDER = { 12, 12, 16, 160 }
local COL_TEXT_WHITE = { 255, 255, 255, 255 }
local COL_COOP_LABEL = { 100, 220, 255, 255 }

-- Per-pose text layout cache (measured widths and line metrics).
-- Computed once and reused; keyed by pose_id so identical names don't collide.
local text_layout_cache = {}

--- Returns (and caches) the measured text layout for a given pose ID.
--- @param pose_id integer
--- @param text string
--- @return table
local function get_text_layout(pose_id, text)
    local cache = text_layout_cache[pose_id]
    if cache and cache.text == text then
        return cache
    end

    local lines = {}
    for line in string.gmatch(text, "([^\n]+)") do
        table.insert(lines, line)
    end
    if #lines == 0 then lines = { "" } end

    local raw_widths = {}
    for i, line in ipairs(lines) do
        raw_widths[i] = djui_hud_measure_text(line)
    end

    cache = {
        text       = text,
        lines      = lines,
        raw_widths = raw_widths,
        raw_line_h = djui_hud_measure_text("o"),
        line_count = #lines,
    }
    text_layout_cache[pose_id] = cache
    return cache
end

-- =========================================================
-- Helpers
-- =========================================================

--- Sets the current HUD color from a color table, applying optional alpha/RGB multipliers.
--- @param c number[] RGBA triplet (0..255).
--- @param alpha_mul number|nil Alpha multiplier, default 1.
--- @param rgb_mul number|nil RGB multiplier, default 1.
--- @return nil
local function set_color(c, alpha_mul, rgb_mul)
    alpha_mul = alpha_mul or 1
    rgb_mul   = rgb_mul or 1
    local r   = math.min(255, math.floor(c[1] * rgb_mul))
    local g   = math.min(255, math.floor(c[2] * rgb_mul))
    local b   = math.min(255, math.floor(c[3] * rgb_mul))
    local a   = math.max(0, math.min(255, math.floor(c[4] * alpha_mul)))
    djui_hud_set_color(r, g, b, a)
end

--- Returns true if quick slot `i` has a bound pose.
--- @param i integer Slot index (0-based).
--- @return boolean
local function is_slot_set(i)
    local id = GetPoseSlot(i)
    return id ~= nil and id ~= 0
end

--- Finds the next set slot after `from`, wrapping around.
--- @param from integer Starting slot index.
--- @return integer|nil
local function find_next_set_slot(from)
    for step = 1, POSES_SLOTS do
        local i = (from + step) % POSES_SLOTS
        if is_slot_set(i) then return i end
    end
    return nil
end

--- Finds the previous set slot before `from`, wrapping around.
--- @param from integer Starting slot index.
--- @return integer|nil
local function find_prev_set_slot(from)
    for step = 1, POSES_SLOTS do
        local i = (from - step) % POSES_SLOTS
        if is_slot_set(i) then return i end
    end
    return nil
end

--- Returns the first empty quick-slot index, or nil if all are used.
--- @return integer|nil
local function find_first_free_slot()
    for i = 0, POSES_SLOTS - 1 do
        if not is_slot_set(i) then return i end
    end
    return nil
end

--- Returns the coop label string for a given `max_slots` (nil for single-slot poses).
--- @param max_slots integer|nil
--- @return string|nil
local function get_coop_label(max_slots)
    if max_slots == 1 or max_slots == nil then return nil end
    if max_slots == 2 then return "[ DUO ]" end
    if max_slots == 3 then return "[ TRIO ]" end
    if max_slots == 4 then return "[ QUAD ]" end
    if max_slots == 5 then return "[ FIVER ]" end
    if max_slots == -1 then return "[ GROUP ]" end
    return string.format("[ %d MEMBERS ]", max_slots)
end

-- =========================================================
-- Text
-- =========================================================

--- Draws text at a position with the given color and alpha multiplier.
--- @param text string
--- @param x number
--- @param y number
--- @param scale number
--- @param c number[]|nil RGBA color, defaults to white.
--- @param alpha_mul number|nil
--- @return nil
local function draw_text(text, x, y, scale, c, alpha_mul)
    set_color(c or COL_TEXT_WHITE, alpha_mul)
    djui_hud_print_text(text, x, y, scale)
end

--- Draws text horizontally centered on `center_x`.
--- @param text string
--- @param center_x number
--- @param y number
--- @param scale number
--- @param c number[]|nil
--- @param alpha_mul number|nil
--- @return nil
local function draw_text_centered(text, center_x, y, scale, c, alpha_mul)
    local w = djui_hud_measure_text(text) * scale
    draw_text(text, center_x - w / 2, y, scale, c or COL_TEXT_WHITE, alpha_mul)
end

--- Draws multi-line centered text inside a cell.
--- @param x number
--- @param y number
--- @param cell_size number
--- @param pose_id integer
--- @param text string
--- @param scale number
--- @param c number[]|nil
--- @param alpha_mul number|nil
--- @return nil
local function draw_cell_text(x, y, cell_size, pose_id, text, scale, c, alpha_mul)
    local layout       = get_text_layout(pose_id, text)
    local line_height  = layout.raw_line_h * scale
    local total_height = layout.line_count * line_height
    local center_x     = x + cell_size / 2
    local center_y     = y + cell_size / 2

    set_color(c or COL_TEXT_WHITE, alpha_mul)
    for i, line in ipairs(layout.lines) do
        local lx = center_x - (layout.raw_widths[i] * scale) / 2
        local ly = center_y - total_height / 2 + (i - 1) * line_height
        djui_hud_print_text(line, lx, ly, scale)
    end
end

-- =========================================================
-- Cell rendering
-- =========================================================

--- Draws a single pose cell (background, border, pack strip, and text).
--- @param x number
--- @param y number
--- @param size number
--- @param state "normal"|"selected"|"empty"
--- @param pose_id integer|nil
--- @param display_text string
--- @param text_scale number
--- @param alpha_mul number|nil
--- @param sel_pop number|nil Selection pop animation phase (0..1).
--- @param pack_color number[]|nil RGB triplet.
--- @return nil
local function draw_cell(x, y, size, state, pose_id, display_text, text_scale, alpha_mul, sel_pop, pack_color)
    alpha_mul = alpha_mul or 1
    sel_pop   = sel_pop or 0

    if state == "selected" then
        local pulse = 0.5 + 0.5 * math.sin(ui_time * 0.12)

        if sel_pop > 0.01 then
            local expand = 4 + sel_pop * 22
            local a = math.floor(160 * sel_pop * alpha_mul)
            djui_hud_set_color(255, 200, 80, a)
            djui_hud_render_rect(x - expand, y - expand,
                size + expand * 2, size + expand * 2)
        end

        local brightness = 0.90 + pulse * 0.14 + sel_pop * 0.15
        set_color(COL_CELL_SELECTED, alpha_mul, brightness)
        djui_hud_render_rect(x, y, size, size)

        local border_a = math.floor((0.75 + pulse * 0.25) * 255 * alpha_mul)
        djui_hud_set_color(255, 255, 255, border_a)
        djui_hud_render_rect(x, y, size, 2)
        djui_hud_render_rect(x, y + size - 2, size, 2)
        djui_hud_render_rect(x, y, 2, size)
        djui_hud_render_rect(x + size - 2, y, 2, size)
    elseif state == "empty" then
        set_color(COL_CELL_EMPTY, alpha_mul)
        djui_hud_render_rect(x, y, size, size)

        set_color(COL_CELL_BORDER, alpha_mul)
        djui_hud_render_rect(x, y, size, 1)
        djui_hud_render_rect(x, y + size - 1, size, 1)
        djui_hud_render_rect(x, y, 1, size)
        djui_hud_render_rect(x + size - 1, y, 1, size)
    else
        set_color(COL_CELL_NORMAL, alpha_mul)
        djui_hud_render_rect(x, y, size, size)

        set_color(COL_CELL_BORDER, alpha_mul)
        djui_hud_render_rect(x, y, size, 1)
        djui_hud_render_rect(x, y + size - 1, size, 1)
        djui_hud_render_rect(x, y, 1, size)
        djui_hud_render_rect(x + size - 1, y, 1, size)
    end

    if state == "empty" then return end

    if pack_color then
        local inset   = 4
        local strip_h = 3
        local sx      = x + inset
        local sy      = y + size - strip_h - inset
        local sw      = size - inset * 2

        djui_hud_set_color(0, 0, 0, math.floor(180 * alpha_mul))
        djui_hud_render_rect(sx - 1, sy - 1, sw + 2, strip_h + 2)

        djui_hud_set_color(pack_color[1], pack_color[2], pack_color[3],
            math.floor(255 * alpha_mul))
        djui_hud_render_rect(sx, sy, sw, strip_h)
    end

    if display_text == nil or display_text == "" then return end
    if not pose_id then return end

    local pose = _G.StrikeAPose and _G.StrikeAPose:get_pose(pose_id)
    local coop_label = pose and get_coop_label(pose.max_slots)

    if coop_label then
        local layout       = get_text_layout(pose_id, display_text)
        local line_height  = layout.raw_line_h * text_scale
        local text_height  = layout.line_count * line_height

        local label_scale  = text_scale * 0.8
        local label_height = layout.raw_line_h * label_scale
        local gap          = 4

        local total_height = text_height + gap + label_height
        local bottom_limit = size - 12
        local top_limit    = 4
        local start_y      = (size - total_height) / 2

        if start_y + total_height > bottom_limit then
            start_y = bottom_limit - total_height
        end
        if start_y < top_limit then
            start_y = top_limit
        end

        local center_x = x + size / 2
        local text_y   = y + start_y

        set_color(COL_TEXT_WHITE, alpha_mul)
        for i, line in ipairs(layout.lines) do
            local lx = center_x - (layout.raw_widths[i] * text_scale) / 2
            local ly = text_y + (i - 1) * line_height
            djui_hud_print_text(line, lx, ly, text_scale)
        end

        local label_y = text_y + text_height + gap
        draw_text_centered(coop_label, center_x, label_y, label_scale, COL_COOP_LABEL, alpha_mul)
    else
        draw_cell_text(x, y, size, pose_id, display_text, text_scale, COL_TEXT_WHITE, alpha_mul)
    end
end

--- Returns the display name for a pose (or "?" when unknown).
--- @param pose_idx integer
--- @return string
local function cell_display_name(pose_idx)
    local p = _G.StrikeAPose and _G.StrikeAPose:get_pose(pose_idx)
    return (p and p.name) or "?"
end

--- Returns the pack color (RGB) for a pose, or nil.
--- @param pose_idx integer
--- @return number[]|nil
local function get_pose_pack_color(pose_idx)
    if not _G.StrikeAPose then return nil end
    local pose = _G.StrikeAPose:get_pose(pose_idx)
    if not pose or not pose.pack_id then return nil end
    local pack = _G.StrikeAPose:get_pack(pose.pack_id)
    if not pack or not pack.color then return nil end
    return pack.color
end

-- Reference to the core StrikeAPose object, resolved at runtime (hooks run
-- after the core has been loaded and the global assigned).
local function sap() return _G.StrikeAPose end

--- Returns the pack-aware page table built by the core.
--- @return table[] pages (1-based)
local function visible_pages()
    local s = sap()
    return (s and s:get_visible_pages()) or {}
end

--- Returns the total number of visible pages.
--- @return integer
local function visible_page_count()
    local s = sap()
    return (s and s:get_visible_page_count()) or 0
end

--- Returns the global (flat) index bounds for a 1-based page, based on the
-- pack-aware page table (not on a linear 16-chunk split).
--- @param page integer 1-based page.
--- @return integer start_i, integer end_i  (empty range when page is invalid)
local function page_global_bounds(page)
    local p = visible_pages()[page]
    if not p then return 1, 0 end
    local first = p.first_index or 1
    return first, first + p.pose_count - 1
end

--- Returns the number of poses on a 1-based page.
--- @param page integer
--- @return integer
local function page_pose_count(page)
    local p = visible_pages()[page]
    return (p and p.pose_count) or 0
end

--- Returns a stable identifier for the current selection.
--- @return string
local function selection_key()
    if current_page == 0 then
        return "0:" .. cur_pose_slot
    end
    return current_page .. ":" .. selected_all_pose_idx
end

--- Returns the ripple fade alpha for cell `i` since the panel opened.
--- @param i integer
--- @return number 0..1
local function ripple_alpha(i)
    local a = (open_t - i * RIPPLE_DELAY_PER_CELL) / RIPPLE_FADE_FRAMES
    if a < 0 then a = 0 elseif a > 1 then a = 1 end
    return a
end

--- Returns the circular hop offset (pixels) for cell `i`.
--- @param i integer
--- @return number
local function circle_hop(i)
    local t = (open_t - i * RIPPLE_DELAY_PER_CELL) / CIRCLE_HOP_FRAMES
    if t <= 0 or t >= 1 then return 0 end
    return math.sin(t * math.pi) * CIRCLE_HOP_HEIGHT
end

-- Actions in which the pose panel cannot be opened.
-- Just list the action constants here; no `= true` needed.
local BLOCKED_ACTIONS = {
    ACT_IN_CANNON,
    ACT_IN_QUICKSAND,
    ACT_SHOCKWAVE_BOUNCE,
    ACT_BURNING_GROUND,
    ACT_HARD_BACKWARD_GROUND_KB,
    ACT_HARD_FORWARD_GROUND_KB,
    ACT_BACKWARD_GROUND_KB,
    ACT_FORWARD_GROUND_KB,
    ACT_SOFT_BACKWARD_GROUND_KB,
    ACT_SOFT_FORWARD_GROUND_KB,
    ACT_GROUND_BONK,
    ACT_DEATH_EXIT_LAND,
    ACT_QUICKSAND_JUMP_LAND,
    ACT_HOLD_QUICKSAND_JUMP_LAND,
    ACT_CRAZY_BOX_BOUNCE,
    ACT_BACKWARD_AIR_KB,
    ACT_FORWARD_AIR_KB,
    ACT_HARD_FORWARD_AIR_KB,
    ACT_HARD_BACKWARD_AIR_KB,
    ACT_BURNING_JUMP,
    ACT_BURNING_FALL,
    ACT_SOFT_BONK,
    ACT_LAVA_BOOST,
    ACT_GETTING_BLOWN,
    ACT_THROWN_FORWARD,
    ACT_THROWN_BACKWARD,
    ACT_DROWNING,
    ACT_BACKWARD_WATER_KB,
    ACT_FORWARD_WATER_KB,
    ACT_WATER_DEATH,
    ACT_WATER_SHOCKED,

    ACT_ELECTROCUTION,
    ACT_STANDING_DEATH,
    ACT_QUICKSAND_DEATH,
    ACT_SUFFOCATION,
    ACT_DEATH_ON_STOMACH,
    ACT_DEATH_ON_BACK,
    ACT_EATEN_BY_BUBBA,
    ACT_BUBBLED,
    ACT_GRABBED,
    ACT_BUTT_STUCK_IN_GROUND,
    ACT_FEET_STUCK_IN_GROUND,
    ACT_HEAD_STUCK_IN_GROUND
}

-- Build a lookup set for O(1) checks.
local _blocked_actions_set = {}
for _, action in ipairs(BLOCKED_ACTIONS) do
    _blocked_actions_set[action] = true
end

-- =========================================================
-- Input handling
-- =========================================================

hook_event(HOOK_UPDATE, function()
    ui_time = ui_time + 1

    --- @type MarioState
    local m = gMarioStates[0]
    if not m then return end
    if m.area.camera == nil then return end
    if m.area.camera.cutscene ~= 0 then return end
    if m.heldObj ~= nil then return end
    if m.heldByObj ~= nil then return end
    if _blocked_actions_set[m.action] then return end

    local visible_pose_ids = (_G.StrikeAPose and _G.StrikeAPose.visible_pose_ids) or {}
    local total_poses      = (_G.StrikeAPose and _G.StrikeAPose.visible_pose_count) or 0

    local real_page_count  = visible_page_count()
    local num_all_pages    = real_page_count
    if num_all_pages == 0 then num_all_pages = 1 end

    if current_page > real_page_count then current_page = real_page_count end
    if current_page < 0 then current_page = 0 end

    if current_page == 0 and not is_slot_set(cur_pose_slot) then
        local found = find_next_set_slot(cur_pose_slot)
        if found then cur_pose_slot = found end
    end

    if current_page > 0 then
        if selected_all_pose_idx > total_poses then
            selected_all_pose_idx = math.max(1, total_poses)
        end
        if selected_all_pose_idx < 1 then selected_all_pose_idx = 1 end
    end

    local l_trig_pressed  = (m.controller.buttonDown & L_TRIG) ~= 0
    local l_trig_released = (m.controller.buttonReleased & L_TRIG) ~= 0

    if l_trig_pressed then
        l_trigger_hold_counter = math.min(l_trigger_hold_counter + 1, 4)
    else
        l_trigger_hold_counter = 0
    end

    local is_held_long = l_trigger_hold_counter >= 4
    show_panel = is_held_long

    if show_panel then
        panel_alpha = math.min(1, panel_alpha + 0.18)
    else
        panel_alpha = math.max(0, panel_alpha - 0.18)
    end
    panel_slide = (1 - panel_alpha) * 24

    if show_panel and not was_show_panel then
        open_t = 0
        selection_anim = SELECTION_ANIM_MAX
    end
    if show_panel then
        open_t = open_t + 1
    end
    was_show_panel = show_panel

    if math.abs(page_slide_y) < 0.5 then
        page_slide_y = 0
    else
        page_slide_y = page_slide_y * 0.78
    end

    local page_before = current_page

    if is_held_long then
        -- Total pages in the cycle: quick-slot page 0 + all pack-aware pose pages.
        local total_pages = real_page_count + 1

        if (m.controller.buttonPressed & U_JPAD) ~= 0 then
            current_page = (current_page + 1) % total_pages
            if current_page > 0 then
                local ps = page_global_bounds(current_page)
                selected_all_pose_idx = ps
            end
        end

        if (m.controller.buttonPressed & D_JPAD) ~= 0 then
            current_page = (current_page - 1) % total_pages
            if current_page > 0 then
                local ps = page_global_bounds(current_page)
                selected_all_pose_idx = ps
            end
        end

        if (m.controller.buttonPressed & R_JPAD) ~= 0 then
            if current_page == 0 then
                local nxt = find_next_set_slot(cur_pose_slot)
                if nxt then cur_pose_slot = nxt end
            else
                local ps, pe = page_global_bounds(current_page)
                local len = pe - ps + 1
                if len > 0 then
                    local local_idx = selected_all_pose_idx - ps
                    if local_idx < 0 or local_idx >= len then local_idx = 0 end
                    local_idx = (local_idx + 1) % len
                    selected_all_pose_idx = ps + local_idx
                end
            end
        end

        if (m.controller.buttonPressed & L_JPAD) ~= 0 then
            if current_page == 0 then
                local prv = find_prev_set_slot(cur_pose_slot)
                if prv then cur_pose_slot = prv end
            else
                local ps, pe = page_global_bounds(current_page)
                local len = pe - ps + 1
                if len > 0 then
                    local local_idx = selected_all_pose_idx - ps
                    if local_idx < 0 or local_idx >= len then local_idx = 0 end
                    local_idx = (local_idx - 1 + len) % len
                    selected_all_pose_idx = ps + local_idx
                end
            end
        end

        if (m.controller.buttonPressed & Y_BUTTON) ~= 0 then
            local pose_id = 0
            if current_page == 0 then
                pose_id = GetPoseSlot(cur_pose_slot) or 0
            else
                if selected_all_pose_idx >= 1 and selected_all_pose_idx <= total_poses then
                    pose_id = visible_pose_ids[selected_all_pose_idx]
                end
            end

            if pose_id == 0 or _G.StrikeAPose == nil or _G.StrikeAPose:get_pose(pose_id) == nil then
                djui_chat_message_create('\\#ffa0a0\\No pose selected.')
            else
                local slot = find_first_free_slot()
                if slot == nil then
                    djui_chat_message_create('\\#ffa0a0\\All quick slots are full.')
                else
                    local pose_name = _G.StrikeAPose:get_pose(pose_id).name
                    if SavePoseSlot(slot, pose_id) then
                        djui_chat_message_create(
                            '\\#a0ffa0\\Saved "' .. pose_name ..
                            '" to slot ' .. (slot + 1) .. '.')
                    else
                        djui_chat_message_create('\\#ffa0a0\\Failed to save slot.')
                    end
                end
            end
        end
    end

    if current_page ~= page_before then
        if current_page > page_before then
            page_slide_y = PAGE_SLIDE_AMOUNT
        else
            page_slide_y = -PAGE_SLIDE_AMOUNT
        end
    end

    local sk = selection_key()
    if sk ~= last_selection_key then
        last_selection_key = sk
        selection_anim = SELECTION_ANIM_MAX
    end
    if selection_anim > 0 then
        selection_anim = selection_anim - 1
    end

    if l_trig_released then
        if (m.action & ACT_FLAG_AIR == 0) and (m.action & ACT_FLAG_WATER_OR_TEXT == 0) then
            local pose_id = 0
            if current_page == 0 then
                pose_id = GetPoseSlot(cur_pose_slot) or 0
            else
                if selected_all_pose_idx >= 1 and selected_all_pose_idx <= total_poses then
                    pose_id = visible_pose_ids[selected_all_pose_idx]
                end
            end
            if pose_id ~= 0 and _G.StrikeAPose then
                _G.StrikeAPose:apply_pose(m, pose_id)
            end
        end
        l_trigger_hold_counter = 0
    end
end)

-- =========================================================
-- Rendering
-- =========================================================

hook_event(HOOK_ON_HUD_RENDER_BEHIND, function()
    djui_hud_set_resolution(RESOLUTION_DJUI)
    djui_hud_set_font(FONT_MENU)

    local screen_width     = djui_hud_get_screen_width()
    local screen_height    = djui_hud_get_screen_height()

    local visible_pose_ids = (_G.StrikeAPose and _G.StrikeAPose.visible_pose_ids) or {}
    local total_poses      = (_G.StrikeAPose and _G.StrikeAPose.visible_pose_count) or 0
    local pages            = visible_pages()
    local num_all_pages    = #pages
    if num_all_pages == 0 then num_all_pages = 1 end

    local current_pose_name = "Unknown"
    if current_page == 0 then
        local pose_idx = GetPoseSlot(cur_pose_slot) or 0
        local pose = _G.StrikeAPose and _G.StrikeAPose:get_pose(pose_idx)
        if pose then current_pose_name = pose.name:gsub("\n", "") end
    else
        local real_id = visible_pose_ids[selected_all_pose_idx]
        if real_id then
            local pose = _G.StrikeAPose and _G.StrikeAPose:get_pose(real_id)
            if pose then current_pose_name = pose.name:gsub("\n", "") end
        end
    end

    local page_size
    if current_page == 0 then
        page_size = POSES_SLOTS
    else
        page_size = page_pose_count(current_page)
    end

    if not SAP_HideCurrentText then
        local text_scale = 0.5
        local text = "Current Pose: " .. current_pose_name
        local text_y = screen_height - BOTTOM_MARGIN - 32
        draw_text_centered(text, screen_width / 2, text_y, text_scale, COL_TEXT_WHITE, 1)
    end

    if panel_alpha <= 0.01 then return end

    local sel_pop = 0
    if selection_anim > 0 then
        sel_pop = math.sin((1 - selection_anim / SELECTION_ANIM_MAX) * math.pi)
    end

    do
        local ind_text
        if current_page == 0 then
            ind_text = string.format("Slot %d / %d", cur_pose_slot + 1, POSES_SLOTS)
        else
            local ps, pe = page_global_bounds(current_page)
            local local_idx = selected_all_pose_idx - ps + 1
            local len = pe - ps + 1
            if len < 0 then len = 0 end
            ind_text = string.format("Pose %d/%d  |  Page %d/%d",
                local_idx, len, current_page, num_all_pages)
        end
        local ind_scale = 0.4
        local ind_w = djui_hud_measure_text(ind_text) * ind_scale
        draw_text(ind_text, screen_width - ind_w - 16, 16, ind_scale,
            COL_TEXT_WHITE, panel_alpha)
    end

    local center_x = screen_width / 2
    local center_y = screen_height / 2 + page_slide_y

    if page_size > 0 then
        local radius = math.min(screen_width, screen_height) / 3.2
        local panel_size = 2 * radius + CELL_SIZE + 2 * PANEL_MARGIN
        local panel_x = center_x - panel_size / 2
        local panel_y = center_y - panel_size / 2

        local pose_circle = get_texture_info("pose_circle")
        set_color(COL_PANEL_BG, panel_alpha)
        djui_hud_render_texture(pose_circle,
            panel_x, panel_y,
            0.7144 * panel_size / 731.625,
            0.7144 * panel_size / 731.625)

        for i = 0, page_size - 1 do
            local angle        = (i / page_size) * 2 * math.pi - math.pi / 2
            local cell_x       = center_x + radius * math.cos(angle) - CELL_SIZE / 2
            local cell_y       = center_y + radius * math.sin(angle) - CELL_SIZE / 2

            local hop          = circle_hop(i)
            cell_y             = cell_y - hop

            local state        = "normal"
            local pose_id      = nil
            local display_text = ""
            local pack_color   = nil

            if current_page == 0 then
                local slot_pose_id = GetPoseSlot(i) or 0
                if slot_pose_id == 0 then
                    state = "empty"
                else
                    if i == cur_pose_slot then state = "selected" end
                    pose_id      = slot_pose_id
                    display_text = cell_display_name(slot_pose_id)
                    pack_color   = get_pose_pack_color(slot_pose_id)
                end
            else
                local p = pages[current_page]
                local real_id = p and p.pose_ids[i + 1]
                if real_id then
                    local global_idx = (p.first_index or 1) + i
                    if global_idx == selected_all_pose_idx then state = "selected" end
                    pose_id      = real_id
                    display_text = cell_display_name(real_id)
                    pack_color   = get_pose_pack_color(real_id)
                end
            end

            local cell_alpha = panel_alpha * ripple_alpha(i)
            if cell_alpha > 0.01 then
                draw_cell(cell_x, cell_y, CELL_SIZE, state, pose_id, display_text,
                    0.4, cell_alpha, sel_pop, pack_color)
            end
        end
    end
end)
