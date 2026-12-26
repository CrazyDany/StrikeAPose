local BINARY_ANGLE_MAX = 65536
local ANGLE_TO_RAD = (2 * math.pi) / BINARY_ANGLE_MAX

--- Converts a binary (0..65535) angle to radians.
--- @param angle number
--- @return number
local function binary_to_rad(angle)
    return angle * ANGLE_TO_RAD
end

--- Converts radians to a binary (0..65535) angle.
--- @param rad number
--- @return number
local function rad_to_binary(rad)
    return (rad / ANGLE_TO_RAD) % BINARY_ANGLE_MAX
end

--- Returns the camera yaw for a MarioState (binary angle).
--- @param m MarioState
--- @return integer
function mario_get_camera_yaw(m)
    return m.area.camera.yaw + 0x8000
end

--- Computes the world-space stick direction relative to a camera yaw.
--- @param m MarioState
--- @param camYaw number Camera yaw (binary angle).
--- @param deadZone number|nil Stick magnitude below which output is zero.
--- @return {x:number, z:number, mag:number}
function mario_get_stick_world_direction(m, camYaw, deadZone)
    deadZone = deadZone or 0.1
    local sx, sy = -m.controller.stickX, m.controller.stickY
    local mag = math.sqrt(sx * sx + sy * sy)
    if mag < deadZone then
        return { x = 0, z = 0, mag = 0 }
    end
    local rad = binary_to_rad(camYaw)
    local x = sy * math.sin(rad) + sx * math.cos(rad)
    local z = sy * math.cos(rad) - sx * math.sin(rad)
    return { x = x, z = z, mag = mag }
end

--- Converts a world-space X/Z direction to a binary yaw.
--- @param dirX number
--- @param dirZ number
--- @return number Binary angle (0..65535).
function mario_direction_to_binary_yaw(dirX, dirZ)
    if dirX == 0 and dirZ == 0 then
        return 0
    end
    return rad_to_binary(math.atan2(dirX, dirZ))
end

--- Smoothly interpolates Mario's facing yaw toward a target.
--- @param m MarioState
--- @param targetYaw number Binary angle.
--- @param lerpFactor number Interpolation weight (0..1).
--- @return nil
function mario_smooth_face_rotate(m, targetYaw, lerpFactor)
    local cur = m.faceAngle.y
    local diff = ((targetYaw - cur) % BINARY_ANGLE_MAX + BINARY_ANGLE_MAX / 2) % BINARY_ANGLE_MAX - BINARY_ANGLE_MAX / 2
    m.faceAngle.y = (cur + diff * lerpFactor) % BINARY_ANGLE_MAX
end

--- Smoothly interpolates Mario's horizontal velocity toward a target.
--- @param m MarioState
--- @param targetVel {x:number, z:number}
--- @param lerpFactor number
--- @return nil
function mario_smooth_vel_approach(m, targetVel, lerpFactor)
    m.vel.x = m.vel.x + (targetVel.x - m.vel.x) * lerpFactor
    m.vel.z = m.vel.z + (targetVel.z - m.vel.z) * lerpFactor
    m.forwardVel = math.sqrt(m.vel.x * m.vel.x + m.vel.z * m.vel.z)
end

--- Higher-level velocity updater driven by stick, camera, facing, or a world vector.
--- @param m MarioState
--- @param opts table {
---   direction?  : "stick"|"forward"|"camera"|{x:number, z:number},
---   speed?      : number,
---   lerp?       : number,
---   accelLerp?  : number,
---   brakeLerp?  : number,
---   brake?      : boolean,
---   maxSpeed?   : number,
---   deadZone?   : number,
--- }
--- @return nil
function mario_update_velocity(m, opts)
    opts = opts or {}
    local dir = opts.direction or "stick"
    local speed = opts.speed or 0
    local lerp = opts.lerp or 0.2
    local accelLerp = opts.accelLerp or lerp
    local brakeLerp = opts.brakeLerp or lerp
    local brake = (opts.brake ~= false)
    local maxSpeed = opts.maxSpeed
    local deadZone = opts.deadZone or 0.1

    local targetX, targetZ

    if type(dir) == "table" then
        targetX, targetZ = dir.x or 0, dir.z or 0
    elseif dir == "stick" then
        local sx, sy = -m.controller.stickX, m.controller.stickY
        local stickMag = math.sqrt(sx * sx + sy * sy)
        if stickMag > deadZone then
            local rad = binary_to_rad(m.intendedYaw)
            targetX = math.sin(rad) * speed
            targetZ = math.cos(rad) * speed
        elseif brake then
            targetX, targetZ = 0, 0
        else
            return
        end
    elseif dir == "forward" then
        local rad = binary_to_rad(m.faceAngle.y)
        targetX = math.sin(rad) * speed
        targetZ = math.cos(rad) * speed
    elseif dir == "camera" then
        local camYaw = mario_get_camera_yaw(m)
        local rad = binary_to_rad(camYaw)
        targetX = math.sin(rad) * speed
        targetZ = math.cos(rad) * speed
    else
        return
    end

    if targetX == nil or targetZ == nil then
        return
    end

    local currentSpeed = m.forwardVel
    local targetSpeed = math.sqrt(targetX * targetX + targetZ * targetZ)
    local lerpFactor = (targetSpeed >= currentSpeed) and accelLerp or brakeLerp

    mario_smooth_vel_approach(m, { x = targetX, z = targetZ }, lerpFactor)

    if maxSpeed then
        local vx, vz = m.vel.x, m.vel.z
        local spd = math.sqrt(vx * vx + vz * vz)
        if spd > maxSpeed then
            m.vel.x = vx / spd * maxSpeed
            m.vel.z = vz / spd * maxSpeed
            m.forwardVel = maxSpeed
        end
    end
end

--- Smoothly rotates Mario's facing toward a configurable target (stick/camera/yaw).
--- @param m MarioState
--- @param opts table {
---   target?    : "stick"|"camera"|"none"|number,
---   lerp?      : number,
---   deadZone?  : number,
--- }
--- @return nil
function mario_update_face(m, opts)
    opts = opts or {}
    local target = opts.target or "stick"
    local lerp = opts.lerp or 0.2
    local deadZone = opts.deadZone or 0.1

    local targetYaw
    if target == "stick" then
        local sx, sy = -m.controller.stickX, m.controller.stickY
        local stickMag = math.sqrt(sx * sx + sy * sy)
        if stickMag < deadZone then
            return
        end
        targetYaw = m.intendedYaw
    elseif target == "camera" then
        targetYaw = mario_get_camera_yaw(m)
    elseif target == "none" then
        return
    elseif type(target) == "number" then
        targetYaw = target
    else
        return
    end

    mario_smooth_face_rotate(m, targetYaw, lerp)
end

--- Performs a ground step; transitions to freefall if Mario leaves the floor.
--- @param m MarioState
--- @return boolean True if Mario stayed grounded.
function mario_handle_ground_step(m)
    local stepResult = perform_ground_step(m)
    if stepResult == GROUND_STEP_LEFT_GROUND then
        set_mario_action(m, ACT_FREEFALL, 0)
        return false
    end
    return true
end

--- Launches Mario into a jump with the given vertical velocity.
--- @param m MarioState
--- @param jumpVel number
--- @return boolean Always returns true.
function mario_do_jump(m, jumpVel)
    m.vel.y = jumpVel
    set_mario_action(m, ACT_JUMP, 0)
    return true
end

--- Returns true if Mario is on the ground.
--- @param m MarioState
--- @return boolean
function mario_is_grounded(m)
    return not ((m.action & ACT_FLAG_AIR) ~= 0)
end

--- Returns true if Mario is airborne.
--- @param m MarioState
--- @return boolean
function mario_is_airborne(m)
    return (m.action & ACT_FLAG_AIR) ~= 0
end

--- Returns the binary yaw of Mario's current velocity (falls back to facing).
--- @param m MarioState
--- @return number
function mario_get_velocity_yaw(m)
    if m.forwardVel < 0.1 then
        return m.faceAngle.y
    end
    return mario_direction_to_binary_yaw(m.vel.x, m.vel.z)
end

--- Behavior ID for the pose-mesh object used by the pose builder.
local id_bhvPoseMesh = hook_behavior(nil, OBJ_LIST_GENACTOR, true,
    --- Pose-mesh init callback.
    --- @param o Object
    --- @return nil
    function(o)
        o.oFlags = OBJ_FLAG_UPDATE_GFX_POS_AND_ANGLE
        o.oIntangibleTimer = -1
        o.oOpacity = 255
    end,
    --- Pose-mesh update callback; decrements lifetime and deletes at zero.
    --- @param o Object
    --- @return nil
    function(o)
        local life = (o.oDamageOrCoinValue or 1) - 1
        if life <= 0 then
            obj_mark_for_deletion(o)
        else
            o.oDamageOrCoinValue = life
        end
    end,
    "PoseMesh")

--- Converts a world position to an offset relative to Mario's facing.
--- @param m MarioState
--- @param wx number
--- @param wy number
--- @param wz number
--- @return {x:number, y:number, z:number}
local function world_to_local_offset(m, wx, wy, wz)
    local dx, dy, dz = wx - m.pos.x, wy - m.pos.y, wz - m.pos.z
    local cosA, sinA = coss(m.faceAngle.y), sins(m.faceAngle.y)
    return {
        x = dx * cosA + dz * sinA,
        y = dy,
        z = -dx * sinA + dz * cosA
    }
end

local HAND_LEFT, HAND_RIGHT = 0, 1
local FOOT_LEFT, FOOT_RIGHT = 2, 3

--- @type table<string, {pos?: table, pos_fn?: fun(m: MarioState): table, rot_fn?: fun(m: MarioState): table}>
local BODY_ANCHORS = {
    root = {
        pos = { x = 0, y = 0, z = 0 }
    },

    --- Torso offset relative to Mario.
    --- @param m MarioState
    --- @return {x:number, y:number, z:number}
    torso = {
        pos_fn = function(m)
            local tp = m.marioBodyState.torsoPos
            return world_to_local_offset(m, tp.x, tp.y, tp.z)
        end
    },

    --- Head offset relative to Mario.
    --- @param m MarioState
    --- @return {x:number, y:number, z:number}
    head = {
        pos_fn = function(m)
            local hp = m.marioBodyState.headPos
            return world_to_local_offset(m, hp.x, hp.y, hp.z)
        end
    },

    --- Left-hand offset relative to Mario.
    --- @param m MarioState
    --- @return {x:number, y:number, z:number}
    left_hand = {
        pos_fn = function(m)
            return world_to_local_offset(m, get_hand_foot_pos_x(m, HAND_LEFT), get_hand_foot_pos_y(m, HAND_LEFT),
                get_hand_foot_pos_z(m, HAND_LEFT))
        end
    },

    --- Right-hand offset relative to Mario.
    --- @param m MarioState
    --- @return {x:number, y:number, z:number}
    right_hand = {
        pos_fn = function(m)
            return world_to_local_offset(m, get_hand_foot_pos_x(m, HAND_RIGHT), get_hand_foot_pos_y(m, HAND_RIGHT),
                get_hand_foot_pos_z(m, HAND_RIGHT))
        end
    },

    --- Midpoint between both hands relative to Mario.
    --- @param m MarioState
    --- @return {x:number, y:number, z:number}
    both_hands = {
        pos_fn = function(m)
            local lx = (get_hand_foot_pos_x(m, 0) + get_hand_foot_pos_x(m, 1)) * 0.5
            local ly = (get_hand_foot_pos_y(m, 0) + get_hand_foot_pos_y(m, 1)) * 0.5
            local lz = (get_hand_foot_pos_z(m, 0) + get_hand_foot_pos_z(m, 1)) * 0.5
            return world_to_local_offset(m, lx, ly, lz)
        end
    },

    --- Left-foot offset relative to Mario.
    --- @param m MarioState
    --- @return {x:number, y:number, z:number}
    left_foot = {
        pos_fn = function(m)
            return world_to_local_offset(m, get_hand_foot_pos_x(m, FOOT_LEFT), get_hand_foot_pos_y(m, FOOT_LEFT),
                get_hand_foot_pos_z(m, FOOT_LEFT))
        end
    },

    --- Right-foot offset relative to Mario.
    --- @param m MarioState
    --- @return {x:number, y:number, z:number}
    right_foot = {
        pos_fn = function(m)
            return world_to_local_offset(m, get_hand_foot_pos_x(m, FOOT_RIGHT), get_hand_foot_pos_y(m, FOOT_RIGHT),
                get_hand_foot_pos_z(m, FOOT_RIGHT))
        end
    },

    front = {
        pos = { x = 0, y = 60, z = 40 }
    },
    back = {
        pos = { x = 0, y = 60, z = -40 },
        yaw = 0x8000
    }
}

local ZERO_OFFSET = { x = 0, y = 0, z = 0 }

--- Resolves a named anchor to a local offset (and its extra yaw).
--- @param m MarioState
--- @param name string|nil
--- @return {x:number, y:number, z:number} pos
--- @return number yaw
local function resolve_anchor(m, name)
    if name == nil then
        return ZERO_OFFSET, 0
    end
    local a = BODY_ANCHORS[name]
    if a == nil then
        return ZERO_OFFSET, 0
    end

    local p
    if a.pos_fn ~= nil then
        p = a.pos_fn(m)
    elseif a.pos ~= nil then
        p = a.pos
    else
        p = ZERO_OFFSET
    end
    return p, a.yaw or 0
end

--- Attaches `m` to `target` at a named anchor + offset.
--- @param m MarioState The follower.
--- @param target MarioState The anchor target.
--- @param opts table {
---   anchor?      : string,
---   offset?      : {x,y,z},
---   face_target? : boolean,  -- copy target's faceAngle.y (default true)
---   yaw?         : number,   -- absolute yaw (0..65535), overrides face_target
---   yaw_offset?  : number,   -- offset relative to target yaw (0..65535)
---   pitch?       : number,
---   roll?        : number,
--- }
--- @return nil
function mario_attach_to(m, target, opts)
    opts = opts or {}
    local face_target = (opts.face_target ~= false)
    local offset = opts.offset or { x = 0, y = 0, z = 0 }

    local anchor_off = ZERO_OFFSET
    if opts.anchor then
        local a = BODY_ANCHORS[opts.anchor]
        if a then
            if a.pos_fn then
                anchor_off = a.pos_fn(target)
            elseif a.pos then
                anchor_off = a.pos
            end
        end
    end

    local lx = anchor_off.x + (offset.x or 0)
    local ly = anchor_off.y + (offset.y or 0)
    local lz = anchor_off.z + (offset.z or 0)

    local cosA, sinA = coss(target.faceAngle.y), sins(target.faceAngle.y)
    local wx = lx * cosA - lz * sinA
    local wz = lx * sinA + lz * cosA

    m.pos.x = target.pos.x + wx
    m.pos.y = target.pos.y + ly
    m.pos.z = target.pos.z + wz

    m.vel.x, m.vel.y, m.vel.z = 0, 0, 0
    m.forwardVel = 0

    local yaw
    if opts.yaw ~= nil then
        yaw = opts.yaw % BINARY_ANGLE_MAX
    elseif opts.yaw_offset ~= nil then
        yaw = (target.faceAngle.y + opts.yaw_offset) % BINARY_ANGLE_MAX
    elseif face_target then
        yaw = target.faceAngle.y
    end

    if yaw ~= nil then
        m.faceAngle.y = yaw
    end

    local gfx = m.marioObj.header.gfx
    gfx.pos.x = m.pos.x
    gfx.pos.y = m.pos.y
    gfx.pos.z = m.pos.z

    if yaw ~= nil then
        gfx.angle.y = yaw
    end
    if opts.pitch ~= nil then
        gfx.angle.x = opts.pitch
    end
    if opts.roll ~= nil then
        gfx.angle.z = opts.roll
    end
end

--- Spawns a pose-mesh object at the given options.
--- @param opts table {
---   model:integer, pos?:{x,y,z}, yaw?:number, pitch?:number, roll?:number,
---   scale?:number|{x,y,z}, animID?:integer, curAnim?:integer,
---   animYTrans?:number, animFrame?:number, opacity?:integer, lifetime?:integer,
--- }
--- @return Object|nil
local function spawn_pose_mesh(opts)
    if not opts or opts.model == nil then
        return nil
    end
    local pos = opts.pos or { x = 0, y = 0, z = 0 }

    return spawn_non_sync_object(id_bhvPoseMesh, opts.model, pos.x, pos.y, pos.z, function(o)
        o.oFaceAnglePitch = opts.pitch or 0
        o.oFaceAngleYaw = opts.yaw or 0
        o.oFaceAngleRoll = opts.roll or 0

        local s = opts.scale or 1
        if type(s) == "number" then
            o.header.gfx.scale.x = s
            o.header.gfx.scale.y = s
            o.header.gfx.scale.z = s
        else
            o.header.gfx.scale.x = s.x or 1
            o.header.gfx.scale.y = s.y or 1
            o.header.gfx.scale.z = s.z or 1
        end

        local ai = o.header.gfx.animInfo
        if opts.animID ~= nil then
            ai.animID = opts.animID
        end
        if opts.curAnim ~= nil then
            ai.curAnim = opts.curAnim
        end
        if opts.animYTrans ~= nil then
            ai.animYTrans = opts.animYTrans
        end
        local frame = opts.animFrame or 0
        ai.animFrame = frame
        ai.animFrameAccelAssist = frame * 0x10000
        ai.animAccel = 0
        ai.animTimer = 0

        o.oOpacity = opts.opacity or 255
        o.oDamageOrCoinValue = opts.lifetime or 1
    end)
end

--- Captures a MarioState's visual state as a spawnable snapshot.
--- @param m MarioState
--- @return table
local function mario_capture_snapshot(m)
    local gfx = m.marioObj.header.gfx
    local ai = gfx.animInfo
    return {
        model = obj_get_model_id_extended(m.marioObj),
        pos = { x = m.pos.x, y = m.pos.y, z = m.pos.z },
        yaw = gfx.angle.y,
        pitch = gfx.angle.x,
        roll = gfx.angle.z,
        scale = {
            x = gfx.scale.x,
            y = gfx.scale.y,
            z = gfx.scale.z
        },
        animID = ai.animID,
        curAnim = ai.curAnim,
        animYTrans = m.unkB0 or 0,
        animFrame = ai.animFrame,
        opacity = 255,
        lifetime = 1
    }
end

--- Spawns a pose-mesh object reconstructed from a snapshot, with optional field overrides.
--- @param snap table|nil Snapshot returned by `mario_capture_snapshot`.
--- @param overrides table|nil Fields to override on the snapshot.
--- @return Object|nil
local function spawn_snapshot_mesh(snap, overrides)
    if not snap then
        return nil
    end
    overrides = overrides or {}

    --- Returns the override for a field or falls back to the snapshot value.
    --- @param field string
    --- @return any
    local function pick(field)
        local v = overrides[field]
        if v == nil then
            v = snap[field]
        end
        return v
    end

    return spawn_pose_mesh({
        model = pick("model"),
        pos = pick("pos"),
        yaw = pick("yaw"),
        pitch = pick("pitch"),
        roll = pick("roll"),
        scale = pick("scale"),
        animID = pick("animID"),
        curAnim = pick("curAnim"),
        animYTrans = pick("animYTrans"),
        animFrame = pick("animFrame"),
        opacity = overrides.opacity or snap.opacity or 255,
        lifetime = overrides.lifetime or snap.lifetime or 1
    })
end

--- Spawns a pose-mesh object at an anchor + offset relative to Mario.
--- @param m MarioState
--- @param opts table
--- @return Object|nil
local function spawn_mesh_at_offset(m, opts)
    opts = opts or {}
    local off = opts.offset or { x = 0, y = 0, z = 0 }
    local anchor_off, anchor_yaw = resolve_anchor(m, opts.anchor)

    local lx = anchor_off.x + off.x
    local ly = anchor_off.y + off.y
    local lz = anchor_off.z + off.z

    local cosA, sinA = coss(m.faceAngle.y), sins(m.faceAngle.y)
    local wx = lx * cosA - lz * sinA
    local wz = lx * sinA + lz * cosA

    opts.pos = {
        x = m.pos.x + wx,
        y = m.pos.y + ly,
        z = m.pos.z + wz
    }
    if opts.yaw == nil then
        opts.yaw = (m.faceAngle.y + anchor_yaw) % BINARY_ANGLE_MAX
    end
    return spawn_pose_mesh(opts)
end

local POSE_MUSIC_FADE_DEFAULT = 7500.0

local _pose_music_cache = {}
local _pose_music = {}

--- Preloads an audio stream by filename (call at load time).
--- @param filename string
--- @return userdata|nil
function pose_music_register(filename)
    local s = audio_stream_load(filename)
    if s then
        _pose_music_cache[filename] = s
    else
        log_to_console('PoseBuilder: failed to load audio "' .. tostring(filename) .. '"', CONSOLE_MESSAGE_ERROR)
    end
    return s
end

--- Stops every currently-playing pose music stream.
--- @return nil
function pose_music_stop_all()
    for key, entry in pairs(_pose_music) do
        audio_stream_set_volume(entry.stream, 0)
        audio_stream_stop(entry.stream)
        _pose_music[key] = nil
    end
end

--- Update hook: stops music streams that haven't been re-triggered in two frames.
--- @return nil
hook_event(HOOK_UPDATE, function()
    for key, entry in pairs(_pose_music) do
        if entry.frames_since_call >= 2 then
            audio_stream_set_volume(entry.stream, 0)
            audio_stream_stop(entry.stream)
            _pose_music[key] = nil
        else
            entry.frames_since_call = entry.frames_since_call + 1
            audio_stream_set_volume(entry.stream, entry.volume)
        end
    end
end)

-- =========================================================
-- Background music muting when pose music is playing
-- =========================================================

local _sap_bgm_muted = false

--- Returns true if any pose music stream is currently active (playing with
-- nonzero volume). An entry in `_pose_music` exists only while its volume is
-- above the silence threshold, so any remaining entry counts.
--- @return boolean
local function sap_pose_music_active()
    for _, entry in pairs(_pose_music) do
        if entry.frames_since_call < 2 then
            return true
        end
    end
    return false
end

--- Mutes the background music when pose music is playing and unmutes it when
-- all pose music has stopped. Runs every frame.
--- @return nil
local function sap_update_bgm_muting()
    local active = sap_pose_music_active()
    if active and not _sap_bgm_muted then
        -- Completely mute all sequence players (background music) while pose
        -- music is playing.
        set_audio_muted(1)
        _sap_bgm_muted = true
    elseif not active and _sap_bgm_muted then
        set_audio_muted(0)
        _sap_bgm_muted = false
    end
end

hook_event(HOOK_UPDATE, function()
    sap_update_bgm_muting()
end)

--- Plays pose music from a leader/source position with distance-based fade.
--- @param ctx table|nil Pose context (its leader is the default source).
--- @param music string|userdata Registered filename or preloaded stream.
--- @param volume number|nil Base volume, default 1.0.
--- @param opts table|nil Options: `sourcePlayerIndex`, `fadeDistance`.
--- @return nil
function play_pose_music(ctx, music, volume, opts)
    if not _G.SAP_PosesMusic then return end

    opts = opts or {}
    local baseVol = volume or 1.0

    local fade = opts.fadeDistance or POSE_MUSIC_FADE_DEFAULT

    local localM = gMarioStates[0]
    if not localM then
        return
    end

    local sourceM
    if opts.sourcePlayerIndex ~= nil then
        sourceM = gMarioStates[opts.sourcePlayerIndex]
    elseif ctx then
        sourceM = _G.StrikeAPose:get_session_mario(ctx.session_id, 0)
    end
    if not sourceM then
        return
    end

    local stream
    if type(music) == "userdata" then
        stream = music
    else
        stream = _pose_music_cache[music]
        if type(stream) ~= "userdata" then
            local warn_key = "warn_" .. tostring(music)
            if not _pose_music_cache[warn_key] then
                _pose_music_cache[warn_key] = true
                log_to_console('PoseBuilder: audio "' .. tostring(music) ..
                    '" not registered. Call pose_music_register() at load time.', CONSOLE_MESSAGE_ERROR)
            end
            return
        end
    end

    local dist = vec3f_dist(sourceM.pos, localM.pos)
    local factor = (dist >= fade) and 0 or (1 - dist / fade)
    local targetVol = baseVol * factor

    if targetVol <= 0.01 then
        return
    end

    local entry = _pose_music[music]
    if not entry then
        audio_stream_play(stream, false, 0)
        audio_stream_set_looping(stream, true)
        entry = {
            stream = stream,
            volume = targetVol,
            frames_since_call = 0
        }
        _pose_music[music] = entry
    end

    entry.volume = targetVol
    entry.frames_since_call = 0
end

-- =========================================================
-- Pose Animation Helpers
-- =========================================================

--- Ensures a specific custom animation is currently applied to Mario.
--- @param m MarioState
--- @param anim_name string
--- @return nil
function mario_ensure_anim(m, anim_name)
    if smlua_anim_util_get_current_animation_name(m.marioObj) ~= anim_name then
        smlua_anim_util_set_animation(m.marioObj, anim_name)
    end
end

--- Applies an animation and freezes it at a specific frame.
--- @param m MarioState
--- @param anim_name string
--- @param frame number
--- @return nil
function mario_set_anim_frame(m, anim_name, frame)
    smlua_anim_util_set_animation(m.marioObj, anim_name)
    local ai                = m.marioObj.header.gfx.animInfo
    ai.animFrame            = frame
    ai.animFrameAccelAssist = frame * 0x10000
    ai.animAccel            = 0
end

--- Copies animation progress from a leader to a follower (for coop sync).
--- @param follower MarioState
--- @param leader MarioState
--- @return nil
function mario_sync_anim(follower, leader)
    local la = leader.marioObj.header.gfx.animInfo
    local fa = follower.marioObj.header.gfx.animInfo
    if not la or not fa then return end
    fa.animFrame            = la.animFrame
    fa.animFrameAccelAssist = la.animFrameAccelAssist
    fa.animAccel            = la.animAccel
    fa.animYTrans           = la.animYTrans
end

--- Teleports Mario to a position and yaw, zeroing velocity.
--- @param m MarioState
--- @param px number
--- @param py number
--- @param pz number
--- @param yaw integer|number
--- @return nil
function mario_apply_transform(m, px, py, pz, yaw)
    m.pos.x, m.pos.y, m.pos.z = px, py, pz
    m.forwardVel = 0
    m.faceAngle.y = yaw

    local gfx = m.marioObj.header.gfx
    gfx.pos.x, gfx.pos.y, gfx.pos.z = px, py, pz
    gfx.angle.y = yaw
end

_G.sp_pose_builder = {
    mario_get_camera_yaw = mario_get_camera_yaw,
    mario_get_stick_world_direction = mario_get_stick_world_direction,
    mario_direction_to_binary_yaw = mario_direction_to_binary_yaw,
    mario_smooth_face_rotate = mario_smooth_face_rotate,
    mario_smooth_vel_approach = mario_smooth_vel_approach,
    mario_update_velocity = mario_update_velocity,
    mario_update_face = mario_update_face,
    mario_handle_ground_step = mario_handle_ground_step,
    mario_do_jump = mario_do_jump,
    mario_is_grounded = mario_is_grounded,
    mario_is_airborne = mario_is_airborne,
    mario_get_velocity_yaw = mario_get_velocity_yaw,
    world_to_local_offset = world_to_local_offset,
    mario_attach_to = mario_attach_to,
    spawn_pose_mesh = spawn_pose_mesh,
    mario_capture_snapshot = mario_capture_snapshot,
    spawn_snapshot_mesh = spawn_snapshot_mesh,
    spawn_mesh_at_offset = spawn_mesh_at_offset,
    body_anchors = BODY_ANCHORS,
    pose_music_register = pose_music_register,
    pose_music_stop_all = pose_music_stop_all,
    play_pose_music = play_pose_music,
    mario_ensure_anim = mario_ensure_anim,
    mario_set_anim_frame = mario_set_anim_frame,
    mario_sync_anim = mario_sync_anim,
    mario_apply_transform = mario_apply_transform,
}
