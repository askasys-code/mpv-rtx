-- =========================================================================
-- MPV-RTX Dynamic Keybindings HUD (keybinds-hud.lua)
-- Real-Time Dynamic input.conf & Active Mode Inspector
-- Zero-Maintenance: Auto-updates on input.conf edits with auto-fit layout
-- =========================================================================

local mp = require("mp")

-- Shared modules: <config>/script-modules/
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local theme = require("dark-glass")
local glass = require("glass-card")

local is_visible = false
local cfg = theme.derive({})
local overlay = mp.create_osd_overlay("ass-events")

local col1_sections = {}
local col2_sections = {}

-- =========================================================================
-- Helpers: Sanitize ASS & Format Key Labels Cleanly
-- =========================================================================

local function sanitize_ass(str)
    if not str then return "" end
    str = tostring(str)
    str = str:gsub("[\r\n]+", " ")
    str = str:gsub("{", "("):gsub("}", ")")
    str = str:gsub("\\", "/")
    return str:match("^%s*(.-)%s*$") or ""
end

local function format_key(k)
    local parts = {}
    for part in k:gmatch("[^+]+") do
        local up = part:upper()
        local p = part
        if up == "CTRL"             then p = "Ctrl"
        elseif up == "ALT"          then p = "Alt"
        elseif up == "SHIFT"        then p = "Shift"
        elseif up == "MBTN_RIGHT"   then p = "R-Click"
        elseif up == "MBTN_LEFT"    then p = "L-Click"
        elseif up == "MBTN_MID"     then p = "Mid-Click"
        elseif up == "SPACE"        then p = "Space"
        elseif up == "BS"           then p = "BS"
        elseif up == "WHEEL_UP"     then p = "Wheel-Up"
        elseif up == "WHEEL_DOWN"   then p = "Wheel-Dn"
        elseif up == "PGUP"         then p = "PgUp"
        elseif up == "PGDWN"        then p = "PgDn"
        elseif up == "LEFT"         then p = "Left"
        elseif up == "RIGHT"        then p = "Right"
        elseif up == "UP"           then p = "Up"
        elseif up == "DOWN"         then p = "Down"
        end
        table.insert(parts, p)
    end
    return "[" .. table.concat(parts, "+") .. "]"
end

-- =========================================================================
-- Dynamic input.conf Resolution & Parser
-- =========================================================================

local function get_input_conf_path()
    local p = mp.find_config_file("input.conf")
    if p and p ~= "" then return p end

    p = mp.command_native({ "expand-path", "~~/input.conf" })
    if p and p ~= "" then
        local f = io.open(p, "r")
        if f then f:close(); return p end
    end

    local home = os.getenv("USERPROFILE") or os.getenv("HOME") or ""
    if home ~= "" then
        local win_p = home .. "\\AppData\\Roaming\\mpv\\input.conf"
        local f = io.open(win_p, "r")
        if f then f:close(); return win_p end
    end

    return nil
end

local function parse_keybindings()
    local path = get_input_conf_path()
    local lines = {}

    if path then
        local f = io.open(path, "r")
        if f then
            for line in f:lines() do
                table.insert(lines, line)
            end
            f:close()
        end
    end

    if #lines == 0 then
        local raw = mp.get_property_native("input-bindings") or {}
        for _, b in ipairs(raw) do
            if b.key and b.cmd and b.cmd ~= "ignore" then
                table.insert(lines, b.key .. " " .. b.cmd)
            end
        end
    end

    local categories = {
        scalers   = { title = "SCALERS & NEURAL AI",  items = {}, map = {} },
        grain     = { title = "FILM GRAIN SUITE",     items = {}, map = {} },
        audio     = { title = "AUDIO DSP & CHANNELS", items = {}, map = {} },
        telemetry = { title = "TELEMETRY & MONITORS", items = {}, map = {} },
        geometry  = { title = "VIEWPORT & GEOMETRY",  items = {}, map = {} },
        playback  = { title = "PLAYBACK & TOOLS",     items = {}, map = {} },
        disc      = { title = "OPTICAL DISC & ISO",   items = {}, map = {} },
        image     = { title = "IMAGE VIEWER (ACTIVE)",items = {}, map = {} },
        custom    = { title = "CUSTOM SHORTCUTS",     items = {}, map = {} }
    }

    local function add_item(cat_name, item_id, key_str, desc, col)
        local cat = categories[cat_name]
        if not cat then return end
        local k_clean = sanitize_ass(key_str)
        local d_clean = sanitize_ass(desc)
        if not cat.map[item_id] then
            local entry = { key_str = k_clean, desc = d_clean, col = tostring(col or cfg.color_white) }
            cat.map[item_id] = entry
            table.insert(cat.items, entry)
        else
            local existing = cat.map[item_id]
            if not existing.key_str:find(k_clean, 1, true) and #existing.key_str < 16 then
                existing.key_str = existing.key_str .. " / " .. k_clean
            end
        end
    end

    for _, raw_line in ipairs(lines) do
        local line = raw_line:match("^%s*(.-)%s*$")
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local key, rest = line:match("^(%S+)%s+(.+)$")
            if key and rest then
                local cmd, comment = rest:match("^(.-)%s*#%s*(.+)$")
                cmd = (cmd or rest):match("^%s*(.-)%s*$")

                if cmd ~= "ignore" and not cmd:find("toggle%-keybinds%-hud") then
                    local matched = false

                    -- =========================================================
                    -- 1. SCALERS & NEURAL AI
                    -- =========================================================
                    if cmd:find("autovsr%-toggle") then
                        add_item("scalers", "vsr", format_key(key), comment or "RTX Video Super Resolution (VSR)", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("autovsr%-update") then
                        add_item("scalers", "vsr_up", format_key(key), comment or "Force VSR Rescale", cfg.color_white)
                        matched = true
                    elseif cmd:find("cycle%-downscale") then
                        add_item("scalers", "ds_cycle", format_key(key), comment or "Step Downscale Resolution", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("downscale%-reset") then
                        add_item("scalers", "ds_reset", format_key(key), comment or "Reset Downscale (Native)", cfg.color_yellow)
                        matched = true
                    elseif cmd:find("custom%-notify%-scaler") then
                        local scaler_name = cmd:match("custom%-notify%-scaler%s+\"([^\"]+)\"") or "Shader"
                        add_item("scalers", "scaler_" .. scaler_name, format_key(key), comment or (scaler_name .. " Scaler"), cfg.color_cyan)
                        matched = true
                    elseif cmd:find("custom%-notify%-effect") then
                        local fx_name = cmd:match("custom%-notify%-effect%s+\"([^\"]+)\"") or "Shader Effect"
                        add_item("scalers", "fx_" .. fx_name, format_key(key), comment or fx_name, cfg.color_green)
                        matched = true
                    elseif cmd:find("crt%-toggle") then
                        local variant = cmd:match("crt%-toggle%s+\"?(%w+)")
                        local crt_label = (variant == "low") and "CRT Low-Res (240 lines, chunky pixels)"
                                       or (variant == "med") and "CRT Medium-Res (360 lines, shadow mask)"
                                       or "CRT High-Res (480 lines)"
                        add_item("scalers", "crt_" .. tostring(variant), format_key(key), comment or crt_label, cfg.color_green)
                        matched = true
                    elseif cmd:find("pixelart%-toggle") then
                        add_item("scalers", "pixelart", format_key(key), comment or "Pixel Art Mode (Nearest + Integer)", cfg.color_yellow)
                        matched = true
                    elseif cmd:find("autohdr%-toggle") then
                        add_item("scalers", "hdr", format_key(key), comment or "RTX Video True HDR", cfg.color_green)
                        matched = true
                    elseif cmd:find("cycle%-values%s+scale") then
                        add_item("scalers", "scale_base", format_key(key), comment or "Cycle Scaler (Lanczos/Nearest)", cfg.color_yellow)
                        matched = true
                    elseif cmd:find("MASTER RESET") or cmd:find("set scale \"lanczos\"") then
                        add_item("scalers", "reset", format_key(key), comment or "Master Reset (Reference State)", cfg.color_yellow)
                        matched = true

                    -- =========================================================
                    -- 2. FILM GRAIN SUITE
                    -- =========================================================
                    elseif cmd:find("toggle%-av1%-grain") then
                        add_item("grain", "grain_av1", format_key(key), comment or "Toggle AV1 Native Grain", cfg.color_green)
                        matched = true
                    elseif cmd:find("cycle%-synthetic%-grain") then
                        add_item("grain", "grain_glsl", format_key(key), comment or "Cycle GLSL Grain Presets", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("toggle%-film%-grain") then
                        add_item("grain", "grain_tgl", format_key(key), comment or "Toggle Film Grain", cfg.color_green)
                        matched = true

                    -- =========================================================
                    -- 3. AUDIO DSP & CHANNELS
                    -- =========================================================
                    elseif cmd:find("cycle%-audio%-dsp") then
                        add_item("audio", "dsp", format_key(key), comment or "Cycle Headphone DSP Presets", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("cycle%-bass%-boost") then
                        add_item("audio", "bass", format_key(key), comment or "Bass Boost", cfg.color_yellow)
                        matched = true
                    elseif cmd:find("cycle%-channel%-solo") then
                        add_item("audio", "solo_cyc", format_key(key), comment or "Cycle Channel Solo Modes", cfg.color_yellow)
                        matched = true
                    elseif cmd:find("set%-channel%-solo%s+all") then
                        add_item("audio", "solo_all", format_key(key), comment or "Reset Solo (All Channels)", cfg.color_green)
                        matched = true
                    elseif cmd:find("set%-channel%-solo") then
                        add_item("audio", "solo_grp", "[Ctrl+1..5]", comment or "Solo (Front/C/Surr/Rear/LFE)", cfg.color_white)
                        matched = true
                    elseif cmd:find("custom%-notify%-volume") then
                        add_item("audio", "vol", "[Up] / [Down]", comment or "Volume Up / Down", cfg.color_white)
                        matched = true
                    elseif cmd:find("cycle%s+mute") then
                        add_item("audio", "mute", format_key(key), comment or "Mute / Unmute Audio", cfg.color_red)
                        matched = true
                    elseif cmd:find("cycle%s+audio") then
                        add_item("audio", "aud_track", format_key(key), comment or "Cycle Audio Track", cfg.color_cyan)
                        matched = true

                    -- =========================================================
                    -- 4. TELEMETRY & MONITORS
                    -- =========================================================
                    elseif cmd:find("toggle%-both%-monitors") then
                        add_item("telemetry", "sync_hud", format_key(key), comment or "Video + GPU HUD", cfg.color_green)
                        matched = true
                    elseif cmd:find("toggle%-media%-monitor") then
                        add_item("telemetry", "vid_mon", format_key(key), comment or "Video Diagnostics Monitor", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("toggle%-gpu%-monitor") then
                        add_item("telemetry", "gpu_mon", format_key(key), comment or "NVIDIA Hardware Monitor", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("toggle%-audio%-hud") then
                        add_item("telemetry", "aud_mon", format_key(key), comment or "Studio Audio Monitor", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("video%-sync") then
                        add_item("telemetry", "pacing", format_key(key), comment or "Toggle Frame Pacing (Sync)", cfg.color_yellow)
                        matched = true

                    -- =========================================================
                    -- 5. VIEWPORT & GEOMETRY
                    -- =========================================================
                    elseif cmd:find("custom%-notify%-zoom") then
                        add_item("geometry", "zoom", "[Wheel] / [Ctrl + / -]", comment or "Smooth Zoom In / Out", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("custom%-notify%-reset%-geo") then
                        add_item("geometry", "geo_rst", "[Mid-Click] / [Ctrl+BS]", comment or "Reset Geometry (100% Center)", cfg.color_yellow)
                        matched = true
                    elseif cmd:find("video%-pan") then
                        add_item("geometry", "pan", "[Alt + Arrows]", comment or "Pan Viewport (X / Y)", cfg.color_white)
                        matched = true
                    elseif cmd:find("video%-rotate") then
                        add_item("geometry", "rot", format_key(key), comment or "Rotate Video (90° / 270°)", cfg.color_white)
                        matched = true
                    elseif cmd:find("video%-hflip") or cmd:find("toggle%-hflip") then
                        add_item("geometry", "hflip", format_key(key), comment or "Horizontal Mirror (Flip)", cfg.color_cyan)
                        matched = true

                    -- =========================================================
                    -- 6. OPTICAL DISC & ISO
                    -- =========================================================
                    elseif cmd:find("toggle%-disc%-hud") then
                        add_item("disc", "disc_hud", format_key(key), comment or "Open Disc & ISO Launcher Hub", cfg.color_green)
                        matched = true
                    elseif cmd:find("disc%-root%-menu") then
                        add_item("disc", "disc_root", format_key(key), comment or "Jump to DVD / Blu-ray Root Menu", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("disc%-popup%-menu") then
                        add_item("disc", "disc_popup", format_key(key), comment or "Toggle Blu-ray Popup / Chapter Menu", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("disc%-force%-menu") then
                        add_item("disc", "disc_force", format_key(key), comment or "Force Disc Menu Controls", cfg.color_yellow)
                        matched = true

                    -- =========================================================
                    -- 7. IMAGE VIEWER (Explicit input.conf bindings, if any)
                    -- =========================================================
                    elseif cmd:find("toggle%-image%-hud") then
                        add_item("image", "img_hud", format_key(key), comment or "Image & EXIF Inspector", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("image%-toggle%-1to1") then
                        add_item("image", "img_1to1", format_key(key), comment or "Toggle 1:1 Native / Fit", cfg.color_green)
                        matched = true
                    elseif cmd:find("image%-toggle%-bg") then
                        add_item("image", "img_bg", format_key(key), comment or "Toggle OLED / Checkerboard BG", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("image%-reset") then
                        add_item("image", "img_rst", format_key(key), comment or "Full Image Reset", cfg.color_yellow)
                        matched = true

                    -- =========================================================
                    -- 8. PLAYBACK & TOOLS
                    -- =========================================================
                    elseif cmd:find("cycle%s+pause") then
                        add_item("playback", "pause", format_key(key), comment or "Play / Pause", cfg.color_green)
                        matched = true
                    elseif cmd:find("seek%s+%-?5") then
                        add_item("playback", "seek5", "[Left] / [Right]", comment or "Seek ±5s (Exact)", cfg.color_white)
                        matched = true
                    elseif cmd:find("seek%s+%-?1") then
                        add_item("playback", "seek1", "[Shift + Left/Right]", comment or "Seek ±1s (Exact)", cfg.color_white)
                        matched = true
                    elseif cmd:find("frame%-back%-step") or cmd:find("frame%-step") then
                        add_item("playback", "fstep", "[.] / [,]", comment or "Frame Step (Forward / Back)", cfg.color_white)
                        matched = true
                    elseif cmd:find("playlist%-prev") or cmd:find("playlist%-next") then
                        add_item("playback", "plist", "[PgUp/Dn] / [Ctrl+Arrows]", comment or "Previous / Next File", cfg.color_white)
                        matched = true
                    elseif cmd:find("display%-clip%-maker") then
                        add_item("playback", "clip", format_key(key), comment or "Hardware Clip Maker (NVENC)", cfg.color_green)
                        matched = true
                    elseif cmd:find("screenshot%s+video") then
                        add_item("playback", "scr_vid", format_key(key), comment or "Clean Screenshot (No Subs)", cfg.color_white)
                        matched = true
                    elseif cmd:find("screenshot") then
                        add_item("playback", "scr_norm", format_key(key), comment or "Screenshot (To Desktop)", cfg.color_white)
                        matched = true
                    elseif cmd:find("cycle%s+sub%-visibility") then
                        add_item("playback", "sub_vis", format_key(key), comment or "Toggle Subtitles On / Off", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("cycle%s+sub") then
                        add_item("playback", "sub_trk", format_key(key), comment or "Cycle Subtitle Track", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("loop%-file") or cmd:find("cycle%s+deband") then
                        add_item("playback", "loop_deb", format_key(key), comment or (cmd:find("deband") and "Toggle Deband Filter" or "Toggle File Loop Mode"), cfg.color_white)
                        matched = true
                    elseif cmd:find("cycle%s+fullscreen") then
                        add_item("playback", "fs", format_key(key), comment or "Toggle Fullscreen", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("ab%-toggle") then
                        add_item("scalers", "ab_cmp", format_key(key), comment or "A/B Scaler & HDR Compare", cfg.color_yellow)
                        matched = true
                    elseif cmd:find("toggle%-effects%-hud") then
                        add_item("telemetry", "fx_hud", format_key(key), comment or "Live Effects HUD", cfg.color_green)
                        matched = true
                    elseif cmd:find("toggle%-playlist%-hud") then
                        add_item("playback", "pl_hud", format_key(key), comment or "Interactive Playlist HUD", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("sub%-delay") then
                        add_item("playback", "sub_dly", "[z/Z] / [Alt+z]", "Sub Delay -0.1 / +0.1 / Reset", cfg.color_white)
                        matched = true
                    elseif cmd:find("audio%-delay") then
                        add_item("audio", "aud_dly", "[Ctrl+,/.] / [Ctrl+/]", "Audio Delay -0.05 / +0.05 / Reset", cfg.color_white)
                        matched = true
                    elseif cmd:find("lyrics%-offset") then
                        add_item("audio", "lyr_off", "[[ / ]] / [Alt+[]", "Lyrics Sync Offset \194\1770.5s / Reset", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("toggle%-loop%-track") then
                        add_item("playback", "loop_trk", format_key(key), comment or "Loop Single Track ON/OFF", cfg.color_green)
                        matched = true
                    elseif cmd:find("toggle%-loop%-playlist") then
                        add_item("playback", "loop_pl", format_key(key), comment or "Loop Folder Playlist ON/OFF", cfg.color_cyan)
                        matched = true
                    elseif cmd:find("^quit$") then
                        add_item("playback", "quit", format_key(key), comment or "Quit Player", cfg.color_red)
                        matched = true
                    end

                    -- Custom / Unrecognized key fallback
                    if not matched then
                        local custom_desc = comment or cmd:match("^%S+") or cmd
                        add_item("custom", "c_" .. key, format_key(key), custom_desc, cfg.color_white)
                    end
                end
            end
        end
    end

    -- Dynamically include active Image Viewer bindings when viewing still images
    if mp.get_property_native("user-data/image-viewer-active") == true then
        add_item("image", "img_pan_drag", "[L-Click Drag]", "Pan Image (when zoomed)", cfg.color_white)
        add_item("image", "img_zoom_cur", "[Wheel]", "Zoom Toward Cursor", cfg.color_cyan)
        add_item("image", "img_1to1", "[1]", "Toggle 1:1 Native / Fit", cfg.color_green)
        add_item("image", "img_rst", "[0]", "Full Reset (Fit / 0° / Unflip)", cfg.color_yellow)
        add_item("image", "img_nav", "[Left] / [Right]", "Prev / Next Image in Folder", cfg.color_white)
        add_item("image", "img_bg", "[t]", "Toggle OLED / Checkerboard BG", cfg.color_cyan)
        add_item("image", "img_hud", "[x]", "Image & EXIF Inspector HUD", cfg.color_cyan)
    end

    -- =========================================================================
    -- Balanced Two-Column Distribution
    -- =========================================================================
    col1_sections = {}
    col2_sections = {}

    local function push_sec(dest_col, cat_id)
        local cat = categories[cat_id]
        if cat and #cat.items > 0 then
            local clean = {}
            for _, it in ipairs(cat.items) do
                table.insert(clean, { it.key_str, it.desc, it.col })
            end
            table.insert(dest_col, {
                title = cat.title,
                title_color = cfg.color_green,
                items = clean
            })
        end
    end

    -- Left Column
    push_sec(col1_sections, "scalers")
    push_sec(col1_sections, "grain")
    push_sec(col1_sections, "audio")
    push_sec(col1_sections, "image")

    -- Right Column
    push_sec(col2_sections, "telemetry")
    push_sec(col2_sections, "geometry")
    push_sec(col2_sections, "playback")
    push_sec(col2_sections, "disc")
    push_sec(col2_sections, "custom")
end

-- =========================================================================
-- Render Column Engine
-- =========================================================================

local function get_column_height(g, sections)
    local total_rows = 0
    for _, sec in ipairs(sections) do
        total_rows = total_rows + #sec.items
    end
    if #sections == 0 then return 0 end
    return (#sections * g.section_step) + (math.max(0, #sections - 1) * g.section_gap) + (total_rows * g.row_step)
end

local function draw_column(ass, cfg_theme, g, col_x1, col_x2, start_y, sections)
    local cur_y = start_y
    for s_idx, sec in ipairs(sections) do
        glass.section_header(ass, cfg_theme, g, col_x1, cur_y, sec.title, sec.title_color or cfg_theme.color_green)
        cur_y = cur_y + g.section_step

        for _, item in ipairs(sec.items) do
            local key_lbl  = tostring(item[1] or "")
            local desc_lbl = tostring(item[2] or "")
            local key_col  = tostring(item[3] or cfg_theme.color_white)

            ass:new_event()
            ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
                col_x1 + g.indent_x, cur_y, cfg_theme.font_face, g.row_size, key_col, key_lbl))

            ass:new_event()
            ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
                col_x2, cur_y, cfg_theme.font_face, g.row_size, cfg_theme.color_white, desc_lbl))

            cur_y = cur_y + g.row_step
        end

        if s_idx < #sections then
            cur_y = cur_y + g.section_gap
        end
    end
end

-- =========================================================================
-- Render HUD (With Automatic Vertical Fit Protection)
-- =========================================================================

local function draw_hud()
    if not is_visible then
        overlay:remove()
        return
    end

    local draw_cfg = cfg
    local d, scale = glass.begin_frame(overlay, draw_cfg)
    if not d then return end

    local spacing = { header_gap = 12, bottom_pad = 22, pad_x = 22 }
    local g = glass.metrics(scale, spacing)
    local h1 = get_column_height(g, col1_sections)
    local h2 = get_column_height(g, col2_sections)
    local max_block_h = math.max(h1, h2)

    local header_h = g.title_size + g.subtitle_size + math.floor(8 * scale)
    local est_box_h = g.top_pad + header_h + g.header_gap + max_block_h + g.bottom_pad
    local max_avail_h = d.h - math.floor(40 * scale)

    if est_box_h > max_avail_h and est_box_h > 0 and max_avail_h > 0 then
        local fit_ratio = max_avail_h / est_box_h
        draw_cfg = theme.derive({ ui_scale = cfg.ui_scale * fit_ratio })
        d, scale = glass.begin_frame(overlay, draw_cfg)
        if not d then return end
        g = glass.metrics(scale, spacing)
        h1 = get_column_height(g, col1_sections)
        h2 = get_column_height(g, col2_sections)
        max_block_h = math.max(h1, h2)
    end

    glass.draw(overlay, draw_cfg, {
        d = d, scale = scale,
        title = "KEYBINDINGS CHEATSHEET",
        subtitle = "NVIDIA Dark Glass Suite • Press [?] or [ESC] to Close",
        sections = {},
        width = 880,
        anchor = "top-center",
        header_gap = spacing.header_gap,
        bottom_pad = spacing.bottom_pad,
        pad_x = spacing.pad_x,
        block = {
            height = function() return max_block_h end,
            draw = function(ass, _, x1, x2, cur_y)
                local avail_w = (x2 - g.pad_x) - (x1 + g.pad_x)
                local col_gap = math.floor(30 * scale)
                local col_w = math.floor((avail_w - col_gap) / 2)

                local c1_x1 = x1 + g.pad_x
                local c1_x2 = c1_x1 + col_w
                local c2_x1 = c1_x2 + col_gap
                local c2_x2 = c2_x1 + col_w

                draw_column(ass, draw_cfg, g, c1_x1, c1_x2, cur_y, col1_sections)
                draw_column(ass, draw_cfg, g, c2_x1, c2_x2, cur_y, col2_sections)
            end
        }
    })
end

-- =========================================================================
-- Toggle & Key Interception Lifecycle
-- =========================================================================

local function hide_hud()
    if not is_visible then return end
    is_visible = false
    mp.remove_key_binding("keybinds_esc_close")
    mp.set_property_native("user-data/keybinds-active", false)
    overlay:remove()
end

local function show_hud()
    if is_visible then return end
    is_visible = true
    mp.set_property_native("user-data/keybinds-active", true)

    mp.add_forced_key_binding("ESC", "keybinds_esc_close", hide_hud)

    parse_keybindings()
    draw_hud()
end

local function toggle_hud()
    if is_visible then
        hide_hud()
    else
        show_hud()
    end
end

-- Script Messages and Direct Bindings
mp.register_script_message("toggle-keybinds-hud", toggle_hud)
mp.register_script_message("show-keybinds-hud", show_hud)
mp.register_script_message("hide-keybinds-hud", hide_hud)

mp.add_forced_key_binding("?", "toggle-keybinds-question", toggle_hud)

mp.observe_property("osd-dimensions", "native", function()
    if is_visible then draw_hud() end
end)

mp.observe_property("user-data/image-viewer-active", "bool", function()
    if is_visible then
        parse_keybindings()
        draw_hud()
    end
end)