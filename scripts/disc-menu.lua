-- =========================================================================
-- MPV Optical Disc, ISO & Menu Controller (NVIDIA Dark Glass Edition)
-- Supports: DVD-Video / Blu-ray .iso, VIDEO_TS / BDMV folders & Physical Drives
-- Features: Auto-Menu Boot, ISO Type Probe, Force Menu Mode & discnav HUD
-- Requires: mpv 0.42+ built with libdvdnav & libbluray (+ JRE for BD-J)
-- =========================================================================

local mp     = require("mp")
local utils  = require("mp.utils")
local mpopts = require("mp.options")

-- Shared modules: <config>/script-modules/ (resolved from this script's folder)
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local theme = require("dark-glass")
local glass = require("glass-card")
local util  = require("suite-util")

local options = {
    auto_menu        = true,             -- Boot ISO / Discs / Folders directly into disc menu
    bluray_region    = "auto",           -- auto | a | b | c
    notify_on_menu   = true,             -- Show Dark Glass toast when entering an interactive disc menu
    menu_notify_secs = 6.0,              -- Duration (seconds) for the disc menu shortcut notification
    ui_scale         = theme.ui_scale,
    font_face        = theme.font_face,
}

mpopts.read_options(options, "disc_menu")

local cfg = theme.derive({
    ui_scale  = options.ui_scale,
    font_face = options.font_face,
})

local overlay = mp.create_osd_overlay("ass-events")
local toast   = util.toast

local is_windows       = (package.config:sub(1, 1) == "\\")
local hud_visible      = false
local selected_idx     = 1
local is_scanning      = false
local is_picking       = false
local disc_menu_active = false
local force_menu_input = false
local discnav_bound    = false
local disc_enter_bound = false
local warned_legacy    = false

local drives           = {} -- { { device, loaded, label, caption, kind, override } }
local nav_rows         = {} -- Interactive rows built per frame

local REGIONS = {
    { id = "auto", label = "Auto (System Default)" },
    { id = "a",    label = "Region A (Americas / East Asia)" },
    { id = "b",    label = "Region B (Europe / Africa / Oceania)" },
    { id = "c",    label = "Region C (Central / South Asia)" },
}

local OVERRIDES = { "auto", "bd", "dvd" }

-- Forward declarations
local draw_hud
local hide_hud
local sync_discnav_bindings

-- =========================================================================
-- Capability & String Helpers
-- =========================================================================

local function has_disc_menu_support()
    return mp.get_property_native("options/disc-menu") ~= nil
end

local function has_bluray_region_support()
    return mp.get_property_native("options/bluray-region") ~= nil
end

local function is_audio_player_locked()
    return mp.get_property_native("user-data/audio-player-active") == true
end

local function sanitize_text(str)
    if not str then return "" end
    return tostring(str):gsub("[\r\n]+", " "):gsub("{", "("):gsub("}", ")"):match("^%s*(.-)%s*$") or ""
end

local function cycle_list(list, current, step)
    for i, v in ipairs(list) do
        if v == current then
            local next_i = ((i - 1 + step) % #list) + 1
            return list[next_i]
        end
    end
    return list[1]
end

-- =========================================================================
-- Path Normalization & Disc Structure Probing
-- =========================================================================

local function as_probe_dir(path)
    if not path or path == "" then return "" end
    if is_windows and path:match("^%a:$") then
        return path .. "\\"
    end
    return path
end

-- Strip trailing backslash on Windows drive roots ("E:\" -> "E:") for libdvdcss / libbluray
local function clean_device_path(path)
    if not path or path == "" then return "" end
    local p = path:match("^%s*(.-)%s*$")
    if is_windows then
        local drv = p:match("^(%a:)[/\\]*$")
        if drv then return drv end
    end
    if #p > 1 then
        p = p:gsub("[/\\]+$", "")
    end
    return p
end

local function path_exists(p)
    return utils.file_info(p) ~= nil
end

local function is_dir(p)
    local info = utils.file_info(as_probe_dir(p))
    return info ~= nil and info.is_dir == true
end

local function join_probe(base, child)
    local root = as_probe_dir(base)
    if root:sub(-1) == "\\" or root:sub(-1) == "/" then
        return root .. child
    end
    return utils.join_path(root, child)
end

local function resolve_disc_root(dir_path, subfolder_name)
    local clean = clean_device_path(dir_path)
    local tail = clean:match("([^/\\]+)$")
    if tail and tail:lower() == subfolder_name:lower() then
        local parent = clean:match("^(.*)[/\\][^/\\]+$")
        if parent and parent ~= "" then
            return clean_device_path(parent)
        end
    end
    return clean
end

local function detect_disc_dir(dir_path)
    if not dir_path or dir_path == "" or not is_dir(dir_path) then
        return nil, nil
    end

    local bdmv_candidates = {
        join_probe(join_probe(dir_path, "BDMV"), "index.bdmv"),
        join_probe(join_probe(dir_path, "BDMV"), "INDEX.BDM"),
        join_probe(join_probe(dir_path, "bdmv"), "index.bdmv"),
        join_probe(join_probe(dir_path, "BDMV"), "MovieObject.bdmv"),
        join_probe(dir_path, "index.bdmv"),
        join_probe(dir_path, "INDEX.BDM"),
    }
    for _, p in ipairs(bdmv_candidates) do
        if path_exists(p) then
            return "bd", resolve_disc_root(dir_path, "BDMV")
        end
    end

    local dvd_candidates = {
        join_probe(join_probe(dir_path, "VIDEO_TS"), "VIDEO_TS.IFO"),
        join_probe(join_probe(dir_path, "video_ts"), "video_ts.ifo"),
        join_probe(dir_path, "VIDEO_TS.IFO"),
        join_probe(dir_path, "video_ts.ifo"),
    }
    for _, p in ipairs(dvd_candidates) do
        if path_exists(p) then
            return "dvd", resolve_disc_root(dir_path, "VIDEO_TS")
        end
    end

    local dvda_candidates = {
        join_probe(join_probe(dir_path, "AUDIO_TS"), "AUDIO_TS.IFO"),
        join_probe(join_probe(dir_path, "audio_ts"), "audio_ts.ifo"),
        join_probe(dir_path, "AUDIO_TS.IFO"),
    }
    for _, p in ipairs(dvda_candidates) do
        if path_exists(p) then
            return "dvda", resolve_disc_root(dir_path, "AUDIO_TS")
        end
    end

    return nil, nil
end

local function detect_iso_kind(iso_path)
    local f = io.open(iso_path, "rb")
    if not f then return nil end
    local head = f:read(2097152) or ""
    f:close()
    if head == "" then return nil end

    local has_bd = head:find("BDMV", 1, true) ~= nil
                or head:find("B\0D\0M\0V", 1, true) ~= nil
    if has_bd then return "bd" end

    local has_dvd = head:find("VIDEO_TS", 1, true) ~= nil
                 or head:find("V\0I\0D\0E\0O\0_\0T\0S", 1, true) ~= nil
    if has_dvd then return "dvd" end

    return nil
end

-- =========================================================================
-- Disc Playback Launcher & Auto-Detection Hook
-- =========================================================================

local function apply_bluray_region_local()
    if options.bluray_region ~= "auto" and has_bluray_region_support() then
        mp.set_property("file-local-options/bluray-region", options.bluray_region)
    end
end

local function apply_dvd_local_options()
    mp.set_property("file-local-options/demuxer-readahead-secs", "0")
end

local function warn_if_legacy()
    if not has_disc_menu_support() and not warned_legacy then
        warned_legacy = true
        toast("DISC MENU", "Interactive menus require mpv 0.42+ (libdvdnav/libbluray)", "yellow", 4.5)
    end
end

local function launch_disc(kind, target_path)
    if not target_path or target_path == "" then return end

    local load_opts = {}
    if has_disc_menu_support() then
        load_opts["disc-menu"] = options.auto_menu and "yes" or "no"
    end

    if kind == "iso" then
        local iso_kind = detect_iso_kind(target_path)
        local iso_title = (iso_kind == "bd") and "BLU-RAY ISO"
                       or ((iso_kind == "dvd") and "DVD-VIDEO ISO" or "DISC LAUNCHER")
        if iso_kind == "dvd" then
            load_opts["demuxer-readahead-secs"] = "0"
        elseif options.bluray_region ~= "auto" and has_bluray_region_support() then
            load_opts["bluray-region"] = options.bluray_region
        end
        mp.command_native({ "loadfile", target_path, "replace", -1, load_opts })
        toast(iso_title, string.format("%s  •  Ctrl+m: Menu  •  Ctrl+d: Hub", util.truncate_string(target_path:match("([^/\\]+)$") or target_path, 28)), "green", 4.0)
    elseif kind == "bd" then
        local dev = clean_device_path(target_path)
        load_opts["bluray-device"] = dev
        if options.bluray_region ~= "auto" and has_bluray_region_support() then
            load_opts["bluray-region"] = options.bluray_region
        end
        local url = options.auto_menu and "bd://menu" or "bd://"
        mp.command_native({ "loadfile", url, "replace", -1, load_opts })
        toast("BLU-RAY", string.format("%s (%s)  •  Ctrl+m: Menu  •  Ctrl+d: Hub", dev, options.auto_menu and "Menu" or "Main Title"), "green", 4.0)
    elseif kind == "dvd" then
        local dev = clean_device_path(target_path)
        load_opts["dvd-device"] = dev
        load_opts["demuxer-readahead-secs"] = "0"
        local url = options.auto_menu and "dvd://menu" or "dvd://"
        mp.command_native({ "loadfile", url, "replace", -1, load_opts })
        toast("DVD-VIDEO", string.format("%s (%s)  •  Ctrl+m: Menu  •  Ctrl+d: Hub", dev, options.auto_menu and "Menu" or "Main Title"), "green", 4.0)
    elseif kind == "dvda" then
        local dev = clean_device_path(target_path)
        load_opts["dvda-device"] = dev
        mp.command_native({ "loadfile", "dvda://", "replace", -1, load_opts })
        toast("DVD-AUDIO", string.format("Opening %s  •  Ctrl+d: Hub", dev), "cyan", 4.0)
    end
end

mp.add_hook("on_load", 40, function()
    local path = mp.get_property("stream-open-filename") or ""
    if path == "" then return end

    local lower = path:lower()

    -- 1. Explicit optical disc protocols (dvd://, bd://, bluray://, dvda://)
    local proto = lower:match("^(%a+)://")
    if proto then
        if proto == "dvd" or proto == "dvdnav" or proto == "bd" or proto == "bluray" then
            if options.auto_menu then
                local rest = lower:sub(#proto + 4)
                local no_explicit_title = (rest == "" or rest:sub(1, 1) == "/" or rest:match("^menu"))
                if no_explicit_title then
                    if has_disc_menu_support() then
                        mp.set_property("file-local-options/disc-menu", "yes")
                    else
                        warn_if_legacy()
                    end
                end
            end
            if proto == "bd" or proto == "bluray" then
                apply_bluray_region_local()
            else
                apply_dvd_local_options()
            end
        end
        return
    end

    if lower:match("^[%a%d%+%-%.]+://") then return end

    -- 2. Direct .iso image
    if lower:match("%.iso$") then
        if options.auto_menu then
            if has_disc_menu_support() then
                mp.set_property("file-local-options/disc-menu", "yes")
            else
                warn_if_legacy()
            end
        end
        local iso_kind = detect_iso_kind(path)
        if iso_kind == "dvd" then
            apply_dvd_local_options()
        else
            apply_bluray_region_local()
        end
        return
    end

    -- 3. Direct Blu-ray index.bdmv / MovieObject.bdmv
    local base = lower:match("([^/\\]+)$") or ""
    if base == "index.bdmv" or base == "index.bdm" or base == "movieobject.bdmv" then
        local parent = path:match("^(.*)[/\\][^/\\]+$") or path
        local root = resolve_disc_root(parent, "BDMV")
        mp.set_property("file-local-options/bluray-device", root)
        if options.auto_menu and has_disc_menu_support() then
            mp.set_property("file-local-options/disc-menu", "yes")
        end
        apply_bluray_region_local()
        mp.set_property("stream-open-filename", options.auto_menu and "bd://menu" or "bd://")
        return
    end

    -- 4. Direct DVD VIDEO_TS.IFO
    if base == "video_ts.ifo" then
        local parent = path:match("^(.*)[/\\][^/\\]+$") or path
        local root = resolve_disc_root(parent, "VIDEO_TS")
        mp.set_property("file-local-options/dvd-device", root)
        if options.auto_menu and has_disc_menu_support() then
            mp.set_property("file-local-options/disc-menu", "yes")
        end
        apply_dvd_local_options()
        mp.set_property("stream-open-filename", options.auto_menu and "dvd://menu" or "dvd://")
        return
    end

    -- 5. Folder or Optical Drive root
    local kind, root = detect_disc_dir(path)
    if kind == "bd" then
        mp.set_property("file-local-options/bluray-device", root)
        if options.auto_menu and has_disc_menu_support() then
            mp.set_property("file-local-options/disc-menu", "yes")
        end
        apply_bluray_region_local()
        mp.set_property("stream-open-filename", options.auto_menu and "bd://menu" or "bd://")
    elseif kind == "dvd" then
        mp.set_property("file-local-options/dvd-device", root)
        if options.auto_menu and has_disc_menu_support() then
            mp.set_property("file-local-options/disc-menu", "yes")
        end
        apply_dvd_local_options()
        mp.set_property("stream-open-filename", options.auto_menu and "dvd://menu" or "dvd://")
    elseif kind == "dvda" then
        mp.set_property("file-local-options/dvda-device", root)
        mp.set_property("stream-open-filename", "dvda://")
    end
end)

-- =========================================================================
-- Asynchronous Optical Drive Scanner
-- =========================================================================

local function fallback_drive_scan()
    local found = {}
    if is_windows then
        for code = string.byte("D"), string.byte("Z") do
            local drv = string.char(code) .. ":"
            local kind = detect_disc_dir(drv)
            if kind then
                table.insert(found, {
                    device   = drv,
                    loaded   = true,
                    label    = "Disc Media",
                    caption  = "Drive " .. drv,
                    kind     = kind,
                    override = "auto",
                })
            end
        end
    else
        for _, dev in ipairs({ "/dev/sr0", "/dev/sr1", "/dev/dvd", "/dev/cdrom" }) do
            if path_exists(dev) then
                table.insert(found, {
                    device   = dev,
                    loaded   = true,
                    label    = "Optical Drive",
                    caption  = dev,
                    kind     = "unknown",
                    override = "auto",
                })
            end
        end
    end
    return found
end

local function scan_optical_drives()
    if is_scanning then return end
    is_scanning = true
    if hud_visible then draw_hud() end

    if is_windows then
        local ps_cmd = table.concat({
            "$drives = Get-CimInstance Win32_CDROMDrive -ErrorAction SilentlyContinue;",
            "foreach ($x in $drives) {",
            "  $d = if ($x.Drive) { $x.Drive.Trim() } else { '' };",
            "  $l = if ($x.MediaLoaded) { '1' } else { '0' };",
            "  $v = if ($x.VolumeName) { ($x.VolumeName -replace '\\|', ' ').Trim() } else { '' };",
            "  $c = if ($x.Caption) { ($x.Caption -replace '\\|', ' ').Trim() } else { 'Optical Drive' };",
            "  if ($d -ne '') { Write-Output \"$d|$l|$v|$c\" }",
            "}"
        }, " ")

        mp.command_native_async({
            name = "subprocess",
            args = { "powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-Command", ps_cmd },
            playback_only = false,
            capture_stdout = true,
            capture_stderr = true,
        }, function(success, res)
            is_scanning = false
            local parsed = {}

            if success and res and res.status == 0 and res.stdout then
                for line in res.stdout:gmatch("[^\r\n]+") do
                    local drv, loaded_s, vol, cap = line:match("^([^|]+)|([^|]+)|([^|]*)|(.*)$")
                    if drv and drv ~= "" then
                        drv = clean_device_path(drv)
                        local loaded = (loaded_s == "1")
                        local kind = nil
                        if loaded then
                            kind = detect_disc_dir(drv) or "unknown"
                        end
                        table.insert(parsed, {
                            device   = drv,
                            loaded   = loaded,
                            label    = sanitize_text(vol),
                            caption  = sanitize_text(cap),
                            kind     = kind,
                            override = "auto",
                        })
                    end
                end
            end

            if #parsed == 0 then
                parsed = fallback_drive_scan()
            end

            drives = parsed
            if hud_visible then draw_hud() end
        end)
    else
        is_scanning = false
        drives = fallback_drive_scan()
        if hud_visible then draw_hud() end
    end
end

-- =========================================================================
-- Native Non-Blocking Windows File / Folder Pickers
-- =========================================================================

local function pick_iso_file()
    if is_picking or is_audio_player_locked() then return end
    if not is_windows then
        toast("DISC LAUNCHER", "Drag & drop an .iso file onto MPV to open", "cyan", 2.5)
        return
    end

    is_picking = true
    toast("DISC LAUNCHER", "Opening ISO file selector...", "cyan", 1.8)

    local ps_cmd = table.concat({
        "Add-Type -AssemblyName System.Windows.Forms;",
        "$owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false };",
        "$dlg = New-Object System.Windows.Forms.OpenFileDialog;",
        "$dlg.Title = 'Select DVD or Blu-ray ISO Image';",
        "$dlg.Filter = 'Disc Images (*.iso)|*.iso|All Files (*.*)|*.*';",
        "$dlg.CheckFileExists = $true;",
        "if ($dlg.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { Write-Output $dlg.FileName };",
        "$owner.Dispose();"
    }, " ")

    mp.command_native_async({
        name = "subprocess",
        args = { "powershell", "-NoProfile", "-STA", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-Command", ps_cmd },
        playback_only = false,
        capture_stdout = true,
        capture_stderr = true,
    }, function(success, res)
        is_picking = false
        if success and res and res.status == 0 and res.stdout then
            local chosen = res.stdout:match("[^\r\n]+")
            if chosen and chosen ~= "" then
                hide_hud()
                launch_disc("iso", chosen)
            end
        end
    end)
end

local function pick_disc_folder()
    if is_picking or is_audio_player_locked() then return end
    if not is_windows then
        toast("DISC LAUNCHER", "Drag & drop a BDMV or VIDEO_TS folder onto MPV", "cyan", 2.5)
        return
    end

    is_picking = true
    toast("DISC LAUNCHER", "Opening Disc folder selector...", "cyan", 1.8)

    local ps_cmd = table.concat({
        "Add-Type -AssemblyName System.Windows.Forms;",
        "$owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false };",
        "$dlg = New-Object System.Windows.Forms.FolderBrowserDialog;",
        "$dlg.Description = 'Select a Blu-ray (BDMV) or DVD (VIDEO_TS) folder';",
        "$dlg.ShowNewFolderButton = $false;",
        "if ($dlg.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { Write-Output $dlg.SelectedPath };",
        "$owner.Dispose();"
    }, " ")

    mp.command_native_async({
        name = "subprocess",
        args = { "powershell", "-NoProfile", "-STA", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-Command", ps_cmd },
        playback_only = false,
        capture_stdout = true,
        capture_stderr = true,
    }, function(success, res)
        is_picking = false
        if success and res and res.status == 0 and res.stdout then
            local chosen = res.stdout:match("[^\r\n]+")
            if chosen and chosen ~= "" then
                local kind, root = detect_disc_dir(chosen)
                if kind then
                    hide_hud()
                    launch_disc(kind, root)
                else
                    toast("DISC LAUNCHER", "No BDMV or VIDEO_TS structure found in folder", "red", 2.8)
                end
            end
        end
    end)
end

-- =========================================================================
-- Active Disc Inspection & discnav Commands
-- =========================================================================

local function get_active_disc_kind()
    local path = mp.get_property("path") or ""
    local lower = path:lower()
    if lower:match("^bd://") or lower:match("^bluray://") then return "bd" end
    if lower:match("^dvd://") or lower:match("^dvdnav://") then return "dvd" end
    if lower:match("^dvda://") then return "dvda" end
    if lower:match("%.iso$") or mp.get_property_native("disc-menu-active") ~= nil then
        return "iso"
    end
    return nil
end

local function resolve_disc_media_type()
    local kind = get_active_disc_kind()
    if kind == "bd" or kind == "dvd" or kind == "dvda" then
        return kind
    end

    local path = mp.get_property("path") or ""
    if path:lower():match("%.iso$") then
        local iso_kind = detect_iso_kind(path)
        if iso_kind then return iso_kind end
    end

    local spath = (mp.get_property("stream-path") or ""):lower()
    local fmt   = (mp.get_property("file-format") or ""):lower()
    if spath:find("bd") or fmt:find("bluray") or mp.get_property("bluray-device") then
        return "bd"
    end
    if spath:find("dvd") or fmt:find("dvd") or mp.get_property("dvd-device") then
        return "dvd"
    end

    local vc = (mp.get_property("video-codec") or ""):lower()
    local vh = mp.get_property_number("height", 0)
    if vc:find("mpeg2") and vh > 0 and vh <= 576 then return "dvd" end
    if vh > 576 then return "bd" end

    return nil
end

local function build_menu_toast_content()
    local media = resolve_disc_media_type()
    if media == "bd" then
        return "BLU-RAY MENU", "Arrows/Click: Select • Ctrl+m: Menu • Ctrl+M: Popup • Ctrl+d: Hub"
    elseif media == "dvd" then
        return "DVD MENU", "Arrows/Click: Select • Ctrl+m: Menu • Ctrl+g: Force • Ctrl+d: Hub"
    elseif media == "dvda" then
        return "DVD-AUDIO MENU", "Arrows/Click: Select • Ctrl+m: Menu • Ctrl+d: Hub"
    end
    return "DISC MENU", "Arrows/Click: Select • Ctrl+m: Menu • Ctrl+g: Force • Ctrl+d: Hub"
end

local function send_discnav(action, label)
    if is_audio_player_locked() then return end
    if not get_active_disc_kind() and mp.get_property_native("disc-menu-active") == nil then
        toast("DISC NAV", "No DVD / Blu-ray disc currently active", "yellow", 2.0)
        return
    end
    local ok, err = pcall(mp.commandv, "discnav", action)
    if not ok then
        toast("DISC NAV", "Command unavailable: " .. tostring(err or action), "red", 2.2)
    elseif label then
        toast("DISC NAV", label, "cyan", 1.8)
    end
end

-- =========================================================================
-- Interactive Menu Bindings (Never binds ESC or MBTN_LEFT_DBL!)
-- =========================================================================

local NAV_KEYS = {
    { "UP",     "up" },
    { "DOWN",   "down" },
    { "LEFT",   "left" },
    { "RIGHT",  "right" },
    { "BS",     "prev" },
    { "Alt+1",  "red" },
    { "Alt+2",  "green" },
    { "Alt+3",  "yellow" },
    { "Alt+4",  "blue" },
}

sync_discnav_bindings = function()
    local locked = is_audio_player_locked()
    local active_disc = (get_active_disc_kind() ~= nil)
    local want_nav = (disc_menu_active or force_menu_input) and (not hud_visible) and (not locked)
    local want_enter = (want_nav or (active_disc and not hud_visible and not locked))

    if want_nav ~= discnav_bound then
        discnav_bound = want_nav
        if want_nav then
            for _, k in ipairs(NAV_KEYS) do
                local key, act = k[1], k[2]
                mp.add_forced_key_binding(key, "discnav_ov_" .. key, function()
                    if not hud_visible then
                        mp.commandv("discnav", act)
                    end
                end)
            end
            mp.add_forced_key_binding("MOUSE_MOVE", "discnav_ov_mousemove", function()
                mp.commandv("discnav", "mouse-move")
            end)
            mp.add_forced_key_binding("MBTN_LEFT", "discnav_ov_mbtnleft", function(e)
                if e.event == "down" or e.event == "press" then
                    mp.commandv("discnav", "mouse-click")
                end
            end, { complex = true })
        else
            for _, k in ipairs(NAV_KEYS) do
                mp.remove_key_binding("discnav_ov_" .. k[1])
            end
            mp.remove_key_binding("discnav_ov_mousemove")
            mp.remove_key_binding("discnav_ov_mbtnleft")
        end
    end

    if want_enter ~= disc_enter_bound then
        disc_enter_bound = want_enter
        if want_enter then
            local function on_disc_enter()
                if hud_visible then return end
                mp.commandv("discnav", "select")
            end
            mp.add_forced_key_binding("ENTER", "discnav_ov_ENTER", on_disc_enter)
            mp.add_forced_key_binding("KP_ENTER", "discnav_ov_KP_ENTER", on_disc_enter)
        else
            mp.remove_key_binding("discnav_ov_ENTER")
            mp.remove_key_binding("discnav_ov_KP_ENTER")
        end
    end
end

local function toggle_force_menu_input()
    if is_audio_player_locked() then return end
    if not get_active_disc_kind() then
        toast("DISC NAV", "No DVD / Blu-ray disc currently active", "yellow", 2.0)
        return
    end
    force_menu_input = not force_menu_input
    mp.set_property_native("user-data/disc-menu-force", force_menu_input)
    sync_discnav_bindings()
    toast(
        "MENU CONTROLS",
        force_menu_input and "FORCED ON (Arrows / Click -> Disc Menu)" or "AUTO (Based on disc-menu-active)",
        force_menu_input and "green" or "yellow",
        2.5
    )
    if hud_visible then draw_hud() end
end

-- =========================================================================
-- Dark Glass HUD Renderer ("DISC & ISO HUB")
-- =========================================================================

local function region_label(id)
    for _, r in ipairs(REGIONS) do
        if r.id == id then return r.label end
    end
    return "Auto (System Default)"
end

local function drive_badge(drv)
    if not drv.loaded then
        return "[EMPTY]", cfg.color_gray
    end
    local eff = (drv.override ~= "auto") and drv.override or drv.kind
    if eff == "bd" then
        return (drv.override == "bd") and "[BLU-RAY *]" or "[BLU-RAY]", cfg.color_green
    elseif eff == "dvd" then
        return (drv.override == "dvd") and "[DVD-VIDEO *]" or "[DVD-VIDEO]", cfg.color_cyan
    elseif eff == "dvda" then
        return "[DVD-AUDIO]", cfg.color_cyan
    end
    return "[DISC • AUTO]", cfg.color_yellow
end

local function build_hud_model()
    local rows = {}

    -- 1. Optical Drives Section
    local drive_items = {}
    if is_scanning and #drives == 0 then
        table.insert(drive_items, { "   Scanning optical drives...", "Please wait", cfg.color_cyan })
    elseif #drives == 0 then
        table.insert(drive_items, { "   No optical drives found", "Press [r] to Rescan", cfg.color_gray })
    else
        for _, drv in ipairs(drives) do
            local idx = #rows + 1
            local is_sel = (selected_idx == idx)
            local prefix = is_sel and "▶ " or "   "
            local desc = (drv.label ~= "" and drv.label) or (drv.caption ~= "" and drv.caption) or "Optical Drive"
            local badge, b_col = drive_badge(drv)
            local lbl = string.format("%s%s  %s", prefix, drv.device, util.truncate_string(desc, 22))
            table.insert(drive_items, { lbl, badge, is_sel and cfg.color_white or b_col })

            table.insert(rows, {
                activate = function()
                    if not drv.loaded then
                        toast("OPTICAL DRIVE", drv.device .. " has no disc inserted", "yellow", 2.0)
                        return
                    end
                    local target_kind = (drv.override ~= "auto") and drv.override or drv.kind
                    if target_kind == "unknown" then target_kind = "bd" end
                    hide_hud()
                    launch_disc(target_kind, drv.device)
                end,
                adjust = function(step)
                    if not drv.loaded then return end
                    drv.override = cycle_list(OVERRIDES, drv.override, step)
                    draw_hud()
                end,
            })
        end
    end

    -- 2. Image & Folder Launcher Section
    local launcher_items = {}

    do
        local idx = #rows + 1
        local is_sel = (selected_idx == idx)
        table.insert(launcher_items, {
            (is_sel and "▶ " or "   ") .. "[o] Browse .ISO Image",
            "DVD / Blu-ray ISO",
            is_sel and cfg.color_cyan or cfg.color_white
        })
        table.insert(rows, { activate = pick_iso_file })
    end

    do
        local idx = #rows + 1
        local is_sel = (selected_idx == idx)
        table.insert(launcher_items, {
            (is_sel and "▶ " or "   ") .. "[f] Browse Disc Folder",
            "BDMV / VIDEO_TS",
            is_sel and cfg.color_cyan or cfg.color_white
        })
        table.insert(rows, { activate = pick_disc_folder })
    end

    -- 3. Settings Section
    local setting_items = {}

    do
        local idx = #rows + 1
        local is_sel = (selected_idx == idx)
        table.insert(setting_items, {
            (is_sel and "▶ " or "   ") .. "Auto-Boot Disc Menu",
            options.auto_menu and "YES (Menu Mode)" or "NO (Main Title)",
            options.auto_menu and cfg.color_green or cfg.color_yellow
        })
        local function toggle_auto_menu()
            options.auto_menu = not options.auto_menu
            draw_hud()
        end
        table.insert(rows, { activate = toggle_auto_menu, adjust = toggle_auto_menu })
    end

    do
        local idx = #rows + 1
        local is_sel = (selected_idx == idx)
        table.insert(setting_items, {
            (is_sel and "▶ " or "   ") .. "Blu-ray Region",
            region_label(options.bluray_region),
            is_sel and cfg.color_cyan or cfg.color_white
        })
        local ids = {}
        for _, r in ipairs(REGIONS) do table.insert(ids, r.id) end
        local function step_region(step)
            options.bluray_region = cycle_list(ids, options.bluray_region, step or 1)
            if has_bluray_region_support() then
                pcall(mp.set_property, "bluray-region", options.bluray_region)
            end
            draw_hud()
        end
        table.insert(rows, { activate = function() step_region(1) end, adjust = step_region })
    end

    local sections = {
        { title = "OPTICAL DRIVES", title_color = cfg.color_green, items = drive_items },
        { title = "FILE LAUNCHER",  title_color = cfg.color_green, items = launcher_items },
        { title = "DISC SETTINGS",  title_color = cfg.color_green, items = setting_items },
    }

    -- 4. Active Disc Navigation Section (only shown when a DVD / BD / ISO is playing)
    local active_kind = get_active_disc_kind()
    if active_kind then
        local nav_items = {}
        local state_str = disc_menu_active and "Interactive Menu (Detected)"
                       or (force_menu_input and "Forced Menu Input" or "Title / BOV Playback")
        local state_col = (disc_menu_active or force_menu_input) and cfg.color_green or cfg.color_cyan
        table.insert(nav_items, { "   Disc State", state_str, state_col })

        do
            local idx = #rows + 1
            local is_sel = (selected_idx == idx)
            table.insert(nav_items, {
                (is_sel and "▶ " or "   ") .. "Force Menu Input [Ctrl+g]",
                force_menu_input and "ON (Arrows / Click Active)" or "OFF (Auto)",
                force_menu_input and cfg.color_green or (is_sel and cfg.color_cyan or cfg.color_yellow)
            })
            table.insert(rows, {
                activate = toggle_force_menu_input,
                adjust   = toggle_force_menu_input,
            })
        end

        local quick_cmds = {
            { "Root / Top Menu [Ctrl+m]",   "menu",       "Root Menu" },
            { "Popup / Chapter [Ctrl+M]",   "popup",      "Popup Menu" },
            { "Title Menu",                 "title-menu", "Title Menu" },
            { "Previous / Resume Playback", "prev",       "Previous / Resume" },
        }

        for _, qc in ipairs(quick_cmds) do
            local idx = #rows + 1
            local is_sel = (selected_idx == idx)
            table.insert(nav_items, {
                (is_sel and "▶ " or "   ") .. qc[1],
                "Execute",
                is_sel and cfg.color_green or cfg.color_white
            })
            table.insert(rows, {
                activate = function()
                    hide_hud()
                    send_discnav(qc[2], qc[3])
                end
            })
        end

        local editions = mp.get_property_number("editions", 0)
        if editions > 1 then
            local cur_ed = mp.get_property_number("current-edition", 0)
            local idx = #rows + 1
            local is_sel = (selected_idx == idx)
            table.insert(nav_items, {
                (is_sel and "▶ " or "   ") .. "Cycle Title / Edition",
                string.format("%d / %d", cur_ed + 1, editions),
                is_sel and cfg.color_cyan or cfg.color_yellow
            })
            table.insert(rows, {
                activate = function() mp.commandv("cycle", "edition"); draw_hud() end,
                adjust = function(step)
                    mp.commandv("cycle", "edition", (step < 0) and "down" or "up")
                    draw_hud()
                end
            })
        end

        table.insert(sections, { title = "ACTIVE DISC NAVIGATION", title_color = cfg.color_green, items = nav_items })
    end

    nav_rows = rows
    if #nav_rows > 0 then
        selected_idx = math.max(1, math.min(#nav_rows, selected_idx))
    else
        selected_idx = 1
    end

    return sections, active_kind
end

draw_hud = function()
    if not hud_visible then
        overlay:remove()
        return
    end

    local d, scale = glass.begin_frame(overlay, cfg)
    if not d then return end

    local sections, active_kind = build_hud_model()
    local subtitle = "ISO, Blu-ray (BDMV), DVD-Video & Optical Drives"
    if active_kind then
        local media = resolve_disc_media_type()
        local tag = (media and media:upper()) or active_kind:upper()
        local title = sanitize_text(mp.get_property("media-title") or mp.get_property("filename") or "Active Disc")
        subtitle = string.format("Playing [%s]: %s", tag, util.truncate_string(title, 34))
    elseif not has_disc_menu_support() then
        subtitle = "Warning: mpv 0.42+ required for interactive menus"
    end

    local total_rows = 0
    for _, sec in ipairs(sections) do
        total_rows = total_rows + #sec.items
    end

    local footer_fs  = math.floor(8.8 * scale)
    local footer_gap = math.floor(10 * scale)
    local footer_pad = math.floor(8 * scale)
    local footer_h   = footer_gap + 1 + footer_pad + footer_fs

    glass.draw(overlay, cfg, {
        d          = d,
        scale      = scale,
        title      = "DISC & ISO HUB",
        subtitle   = subtitle,
        sections   = {},
        width      = 470,
        anchor     = "top-center",
        bottom_pad = 16,
        block      = {
            height = function(g)
                local sec_h = (#sections * g.section_step)
                            + (math.max(0, #sections - 1) * g.section_gap)
                            + (total_rows * g.row_step)
                return sec_h + footer_h
            end,
            draw = function(ass, g, x1, x2, cur_y)
                cur_y = glass.sections(ass, cfg, g, x1, x2, cur_y, sections)

                local div_y = cur_y + footer_gap
                ass:new_event()
                ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HD8&}")
                ass:pos(0, 0)
                ass:draw_start()
                ass:rect_cw(x1 + g.pad_x, div_y, x2 - g.pad_x, div_y + 1)
                ass:draw_stop()

                local hint_y = div_y + 1 + footer_pad
                local cx = math.floor((x1 + x2) / 2)
                ass:new_event()
                ass:append(string.format("{\\an8\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}[▲/▼] Select   •   [◀/▶] Adjust   •   [ENTER] Launch   •   [r] Rescan   •   [ESC] Close",
                    cx, hint_y, cfg.font_face, footer_fs, cfg.color_gray))
            end,
        },
    })
end

-- =========================================================================
-- HUD Lifecycle & Forced Bindings (Safely suspends built-in {discnav} ESC)
-- =========================================================================

local HUD_KEY_NAMES = { "UP", "DOWN", "LEFT", "RIGHT", "ENTER", "KP_ENTER", "ESC", "r", "o", "f" }

hide_hud = function()
    if not hud_visible then return end
    hud_visible = false
    mp.set_property_native("user-data/disc-hud-active", false)
    for _, k in ipairs(HUD_KEY_NAMES) do
        mp.remove_key_binding("dischud_" .. k)
    end
    overlay:remove()
    if disc_menu_active then
        pcall(mp.commandv, "enable-section", "discnav", "allow-hide-cursor+allow-vo-dragging")
    end
    sync_discnav_bindings()
end

local function show_hud()
    if hud_visible or is_audio_player_locked() then return end
    hud_visible = true
    mp.set_property_native("user-data/disc-hud-active", true)
    sync_discnav_bindings()
    pcall(mp.commandv, "disable-section", "discnav")

    mp.add_forced_key_binding("ESC", "dischud_ESC", function() hide_hud() end)
    mp.add_forced_key_binding("UP", "dischud_UP", function()
        if #nav_rows > 0 then
            selected_idx = (selected_idx - 2) % #nav_rows + 1
            draw_hud()
        end
    end, { repeatable = true })
    mp.add_forced_key_binding("DOWN", "dischud_DOWN", function()
        if #nav_rows > 0 then
            selected_idx = (selected_idx % #nav_rows) + 1
            draw_hud()
        end
    end, { repeatable = true })
    mp.add_forced_key_binding("LEFT", "dischud_LEFT", function()
        local r = nav_rows[selected_idx]
        if r and r.adjust then r.adjust(-1) end
    end, { repeatable = true })
    mp.add_forced_key_binding("RIGHT", "dischud_RIGHT", function()
        local r = nav_rows[selected_idx]
        if r and r.adjust then r.adjust(1) end
    end, { repeatable = true })
    local function on_enter()
        local r = nav_rows[selected_idx]
        if r and r.activate then r.activate() end
    end
    mp.add_forced_key_binding("ENTER", "dischud_ENTER", on_enter)
    mp.add_forced_key_binding("KP_ENTER", "dischud_KP_ENTER", on_enter)
    mp.add_forced_key_binding("r", "dischud_r", scan_optical_drives)
    mp.add_forced_key_binding("o", "dischud_o", pick_iso_file)
    mp.add_forced_key_binding("f", "dischud_f", pick_disc_folder)

    draw_hud()
    scan_optical_drives()
end

local function toggle_hud()
    if is_audio_player_locked() then return end
    if hud_visible then
        hide_hud()
    else
        show_hud()
    end
end

-- =========================================================================
-- Observers, Script Messages & Default Keybindings
-- =========================================================================

local function refresh_disc_menu_state(_, val)
    if val == nil then val = mp.get_property_native("disc-menu-active") end
    local active = (val == true or val == "yes")
    if active ~= disc_menu_active then
        disc_menu_active = active
        sync_discnav_bindings()
        if active and options.notify_on_menu and not hud_visible and not is_audio_player_locked() then
            local n_title, n_msg = build_menu_toast_content()
            toast(n_title, n_msg, "cyan", options.menu_notify_secs)
        end
        if hud_visible then draw_hud() end
    else
        sync_discnav_bindings()
    end
end

mp.observe_property("disc-menu-active", "native", refresh_disc_menu_state)

mp.register_event("file-loaded", function()
    local fmt = (mp.get_property("file-format") or ""):lower()
    if fmt:find("dvd") or mp.get_property("dvd-device") then
        mp.set_property("demuxer-readahead-secs", "0")
    end
    refresh_disc_menu_state()
end)

mp.observe_property("user-data/audio-player-active", "bool", function(_, active)
    if active then
        hide_hud()
        sync_discnav_bindings()
    end
end)

mp.observe_property("osd-dimensions", "native", function()
    if hud_visible then draw_hud() end
end)

mp.register_event("end-file", function()
    disc_menu_active = false
    force_menu_input = false
    mp.set_property_native("user-data/disc-menu-force", false)
    sync_discnav_bindings()
    if hud_visible then draw_hud() end
end)

mp.register_script_message("toggle-disc-hud", toggle_hud)
mp.register_script_message("set-disc-hud", function(val)
    local state = util.parse_switch(val)
    if state == nil then
        toggle_hud()
    elseif state then
        show_hud()
    else
        hide_hud()
    end
end)
mp.register_script_message("disc-root-menu", function() send_discnav("menu", "Root / Top Menu") end)
mp.register_script_message("disc-popup-menu", function() send_discnav("popup", "Popup / Chapter Menu") end)
mp.register_script_message("disc-title-menu", function() send_discnav("title-menu", "Title Menu") end)
mp.register_script_message("disc-prev-menu", function() send_discnav("prev", "Previous / Resume") end)
mp.register_script_message("disc-force-menu", toggle_force_menu_input)
mp.register_script_message("disc-open-iso", pick_iso_file)
mp.register_script_message("disc-open-folder", pick_disc_folder)

mp.add_key_binding("Ctrl+d", "toggle-disc-hud-key", toggle_hud)
mp.add_key_binding("Ctrl+g", "disc-force-menu-key", toggle_force_menu_input)
mp.add_key_binding("Ctrl+m", "disc-root-menu-key", function() send_discnav("menu", "Root / Top Menu") end)
mp.add_key_binding("Ctrl+M", "disc-popup-menu-key", function() send_discnav("popup", "Popup / Chapter Menu") end)