<div align="center">

# 🎛️ MPV-RTX
### *NVIDIA Dark Glass Edition*

<p align="center">
  <b>A videophile-grade media playback suite engineered for Direct3D 11, RTX AI acceleration, and pure glassmorphism.</b>
</p>

<!-- Tier 1: Core Engine & Hardware -->
<p align="center">
  <a href="https://mpv.io/"><img src="https://img.shields.io/badge/Player-mpv%20v0.42%2B%20%7C%20gpu--next-00E5FF?style=for-the-badge&logo=mpv&logoColor=white" alt="mpv gpu-next"></a>
  <img src="https://img.shields.io/badge/Hardware-NVIDIA%20RTX%20AI-76B900?style=for-the-badge&logo=nvidia&logoColor=white" alt="NVIDIA RTX">
  <img src="https://img.shields.io/badge/Backend-Direct3D%2011%20Flip-0078D4?style=for-the-badge&logo=windows&logoColor=white" alt="Direct3D 11">
  <img src="https://img.shields.io/badge/Decoding-Zero--Copy%20D3D11VA-00E676?style=for-the-badge" alt="D3D11VA">
</p>

<!-- Tier 2: Neural Scalers & Color Science -->
<p align="center">
  <img src="https://img.shields.io/badge/RTX%20VSR-Tensor%20Super%20Resolution-00E676?style=flat-square&logo=nvidia&logoColor=white" alt="RTX VSR">
  <img src="https://img.shields.io/badge/RTX%20HDR-SDR%20to%20HDR10%20PQ-00E676?style=flat-square&logo=nvidia&logoColor=white" alt="RTX True HDR">
  <img src="https://img.shields.io/badge/AMD-FSR%201.0%20(EASU%2B%20RCAS)-ED1C24?style=flat-square&logo=amd&logoColor=white" alt="AMD FSR">
  <img src="https://img.shields.io/badge/Qualcomm-Snapdragon%20SGSR-3253DC?style=flat-square&logo=qualcomm&logoColor=white" alt="Snapdragon GSR">
  <img src="https://img.shields.io/badge/Downscaler-Hardware%20Step--Down-00E5FF?style=flat-square" alt="Step-Down Scaler">
  <img src="https://img.shields.io/badge/Display-Display--Resample%20(Judder--Free)-00E5FF?style=flat-square" alt="Pacing">
</p>

<!-- Tier 3: Suite Features & Architecture -->
<p align="center">
  <img src="https://img.shields.io/badge/Audio%20Player-Live%20FFT%20%2B%20Lyrics-00E676?style=flat-square&logo=waveform&logoColor=white" alt="Audio Player">
  <img src="https://img.shields.io/badge/Retro%20Lab-CRT%20%7C%20LCD%20%7C%20VHS%20%7C%20Dither-FFB300?style=flat-square" alt="Retro Lab">
  <img src="https://img.shields.io/badge/UI-Vector%20ASS%20Dark%20Glass-1C1C1C?style=flat-square" alt="Dark Glass">
  <img src="https://img.shields.io/badge/Scripts-Pure%20Lua-2C2D72?style=flat-square&logo=lua&logoColor=white" alt="Lua">
  <a href="#-credits--license"><img src="https://img.shields.io/badge/License-MIT-white?style=flat-square" alt="License"></a>
  <a href="https://ko-fi.com/askasys"><img src="https://img.shields.io/badge/Ko--fi-Support%20Project-FF5E5B?style=flat-square&logo=ko-fi&logoColor=white" alt="Ko-fi"></a>
</p>

</div>

---

A videophile-grade **mpv** suite for **Direct3D 11** and **NVIDIA RTX**, built on `vo=gpu-next`: zero-copy hardware decoding, judder-free pacing, a hardware step-down resolution scaler, RTX AI upscaling & True HDR, instant A/B comparison, a 2-column Live Effects studio dashboard, a manual film grain controller, a 3-tier CRT effect, handheld LCD, aged VHS and retro Bayer dither shaders, a pixel art mode, a full-window Audio Player with live FFT spectrum, permanent 50/50 folder Playlist & Lyrics, a cursor-centric Image Viewer with EXIF inspector, an Optical Disc / ISO hub, diagnostic HUDs, lossless PNG screenshots, and a proportional glassmorphism UI — all drawn as vector ASS overlays.

### 📑 Contents

[Aesthetic](#-the-nvidia-dark-glass-aesthetic) · [Engine](#-core-engine) · [Upscaling, Downscaling & A/B](#-upscaling-downscaling--hdr) · [Live Effects](#-live-effects-e) · [Film Grain](#-film-grain-controller) · [CRT](#-crt-effect-f6---f8) · [Pixel Art](#%EF%B8%8F-pixel-art-mode-f9) · [Retro & LCD](#-retro--handheld-effects-f10---f12) · [Audio Player & Playlist](#-studio-audio-player-playlist--lyrics-a-c-p-l-l) · [Image Viewer](#%EF%B8%8F-image-viewer--exif-inspector-x) · [Disc & ISO Hub](#-optical-disc--iso-hub-ctrld) · [HUDs](#-diagnostic-huds) · [OSC](#-bottom-bar-osc) · [Clip Maker](#-clip-maker-e) · [Shortcuts](#%EF%B8%8F-shortcuts) · [Install](#-installation) · [Structure](#-file-structure) · [Credits](#-credits--license)

---

## 💎 The NVIDIA Dark Glass Aesthetic

- **Obsidian glass cards** (`#0A0A0A` / `#121212`): crisp and readable over any video, artwork, or photo.
- **NVIDIA green** (`#00E676`) accents and **RivaTuner cyan** (`#00E5FF`) readouts, paired with **IBM Plex Sans JP** typography (`~~/fonts`).
- **OLED pure black letterboxing** (`#000000`).
- **Anti-collision docking**: toasts automatically reposition around active HUDs (bottom-center over the compact Sound Monitor, left-column below the Speaker Matrix in Full Audio Player mode).
- **Proportional DPI & window scaling**: scales smoothly from compact windows (`0.62x` floor) up to 1080p, 1440p, 4K, and ultra-wide (`glass-card.lua`, `custom-osc.lua`, `sound-monitor.lua`).

---

## ⚡ Core Engine

- **Direct3D 11 flip presentation** with automatic color space detection, Windows HDR passthrough, and `force-window=yes` so audio-only files without cover art always initialize a VO window immediately for the Audio Player visualizer.
- **Zero-copy decoding** (`hwdec=d3d11va`): AV1 10-bit, HEVC, H.264, VP9.
- **Judder-free pacing**: `display-resample` + `oversample` + `interpolation`, 60 Hz to 240 Hz+.
- **Lossless PNG screenshots** (`screenshot-format=png`) for artifact-free comparisons across scalers and shaders.
- **Dedicated media profiles** (`configs/mpv_file_extensions.conf`):
  - **`[VIDEO]`**: Lanczos with clamp & anti-ringing.
  - **`[AUDIO]`**: lightweight `hwdec=no`, `interpolation=no`, `video-sync=audio`, `correct-downscaling=no`, `sigmoid-upscaling=no`, `linear-downscaling=no`, `spline36` / `mitchell`, `dither=fruit`, and pure black canvas to eliminate unnecessary video-processing overhead during music playback.
  - **`[IMAGE]`**: fast `spline36` / `mitchell`, `hwdec=no`, `interpolation=no`, and `icc-profile-auto=yes` for high-resolution still images.

---

## 🚀 Upscaling, Downscaling & HDR

| Key | Engine | Notes |
| --- | --- | --- |
| `F1` | **NVIDIA RTX VSR** | Tensor-core AI upscaling up to 4x (`Alt+F1` re-scales after a resize; reads pre-filter dimensions and active `@downscale` size) |
| `F2` | **NVIDIA NIS** | Adaptive sharpening and upscaling shader (`LUMA` + `RGB` passes) |
| `F3` | **AMD FSR 1.0** | EASU + RCAS (`LUMA` + `RGB` passes, NaN-safe limits) |
| `F4` | **Qualcomm SGSR** | Direction-aware spatial shader (`LUMA` + `RGB` passes) |
| `d` | **Step-Down Scaler** | Zero-copy `d3d11vpp` downscaling (`1440p` → `1080p` → `720p` → `480p` → `360p`, short-side aware for vertical video, `lavfi` Lanczos fallback for non-RTX formats). `Alt+d` resets to Native |
| `u` | **A/B Compare** | Instant toggle between active upscalers / RTX True HDR (`A`) and native Lanczos bypass (`B`) while keeping `@downscale` and `@filmgrain` locked (`ab-compare.lua`) |
| `h` | **RTX True HDR** | SDR → HDR10 (PQ), with native-HDR protection and zero-copy `d3d11` detection |
| `Alt+v` | **Horizontal Mirror** | Rotation-aware GPU flip (`HFlip.glsl`), compatible with HW decode, VSR, True HDR & alpha PNGs |
| `Backspace` | **Master Reset** | Clears shaders, `@downscale`, VSR/HDR, grain, audio filters, and geometry |

- **Downscale-then-upscale workflow**: `downscale.lua` applies updates in a single atomic `vf` commit and stays locked when toggling **VSR** (`F1`), **NIS** (`F2`), **FSR** (`F3`), **SGSR** (`F4`), or **A/B Compare** (`u`), letting you test and compare upscalers from lower resolutions cleanly. It clears automatically on file change, Master Reset (`BS`), or Audio Player mode.
- **Deterministic filter pipeline**: `@filmgrain` → `@downscale` → `@vsr_fmt / @vsr` → `@truehdr_fmt / @truehdr`.
- **RTX True HDR compatibility**: `NVScaler.glsl`, `FSR.glsl`, and `SGSR.glsl` include dedicated `RGB` hook passes alongside their fast `LUMA` path, so all spatial upscalers continue to work when RTX True HDR outputs 10-bit `x2bgr10` RGB frames. Switching from VSR to NIS/FSR/SGSR also removes any leftover `@vsr_fmt`.

---

## 🎛️ Live Effects (`e`)

A wide 2-column Dark Glass studio dashboard (`effects-hud.lua`) with automatic vertical fit scaling:

- **Left Column — `COMBINED PRESETS` & `QUICK TOGGLES`**:
  - 1-click profiles: `Reference Clean`, `Anime Clean` (`FSR 1.0 + Deband ON`), `Cinema 35mm` (`Organic Light Grain`), `Retro 240p CRT` (`Consumer TV + Slot Mask`), `Handheld GBA / LCD` (`TFT Grid + Nearest`), and `4K HDR Showcase` (`RTX VSR + True HDR`).
  - Live `[ON]` / `[OFF]` toggles for **NVIDIA RTX VSR**, **NVIDIA NIS**, **AMD FSR 1.0**, **Qualcomm SGSR**, **NVIDIA RTX True HDR**, **Deband Filter**, and **Horizontal Mirror**.
- **Right Column — `LIVE SHADER PARAMETERS`**:
  - Real-time visual sliders for **FilmGrain** (`Grain Strength`, `Grain Size`, `Color Dye`), **CRT Tube** (`Scanlines`, `Mask Strength`, `Curvature`, `Glass Bloom`, `Brightness`), **LCD** (`Grid`, `DMG Mode`), **VHS** (`TapeWear`, `Chroma`), and **RetroDither** (`Levels`: `4/8/16/32`).
  - **Controls**: `Up`/`Down` (or `Wheel`) selects, `Left`/`Right` adjusts slider values, `ENTER` toggles the parameter's shader ON/OFF, `r` resets a parameter to its default, and `e` or `ESC` closes. Syncs live with external hotkeys (`F1`–`F12`, `D`, `h`).

---

## 🎞️ Film Grain Controller

Fully manual dual-engine grain pipeline: dedicated hardware control for AV1 bitstreams and a custom GLSL shader for universal playback.

| Key | Action |
| --- | --- |
| `g` | Toggle native AV1 hardware FGS on/off (`@filmgrain:format=film-grain=no`, prepended before `@downscale` / `@vsr` / `@truehdr`) |
| `F5` | Cycle GLSL film grain on any codec: `Off` → `Light` → `Medium` → `Heavy` |

- **Realistic GLSL grain (`FilmGrain.glsl`)**: multi-scale, clumpy noise (fine crystals, mid clumps, and soft dye clouds) instead of digital static, with a subtle colored component and optional exposure flicker.
- **Resolution-independent**: grain size is tied to frame height, so it looks the same at any source resolution or after upscaling.
- **Per-frame organic response**: fresh pattern on every frame, strongest in mid-tones and shadows, softer in highlights, and OLED-safe true blacks.
- **Deferred AV1 detection**: parses the Sequence Header (MKV, MP4, or in-band) using a deferred `0.25s` 512 KB head scan (reading 256 KB tail only when needed) so opening large AV1 files or skipping rapidly never stalls.
- **Independent from debanding**: does not hijack or reset your deband (`D`) settings. Tune `GrainStrength`, `GrainSize`, `GrainColorRatio`, and `Flicker` live in **LIVE EFFECTS** (`e`) or in `FilmGrain.glsl`.

---

## 📺 CRT Effect (`F6` – `F8`)

A 3-tier physically-tuned CRT suite (`crt.lua` + `CRT.glsl`) toggled independently of scalers and grain:

| Key | Preset | Profile |
| --- | --- | --- |
| `F6` | **CRT High-Res (PVM)** | 480p progressive Sony PVM / Trinitron style, fine aperture grille, clean RGB bandwidth |
| `F7` | **CRT Medium-Res** | 360-line 90s dot shadow mask, S-Video bandwidth, subtle interlace shimmer |
| `F8` | **CRT Low-Res (TV)** | 240p consumer TV, slot mask, composite/RF chroma bleed and analog ringing |

- **Physical tube modeling**: brightness-dependent beam (`BeamMin` / `BeamMax`), `MaskType` (`0` aperture grille / `1` slot mask / `2` dot shadow mask), `MaskBloom`, `ChromaBlur`, analog `Ringing`, `Interlace`, radial `Convergence`, dual-lobe Vogel-disk `Bloom`, SDF `Corner` & `EdgeShadow`, inner `BezelReflection`, `CRTGamma`, `soft_clip` highlight roll-off, and OLED-safe `GlassTint`.
- Pressing another CRT key switches preset directly; pressing the active key turns CRT off. Fades out scanlines/mask automatically when there are too few display pixels per source line.

---

## 🕹️ Pixel Art Mode (`F9`)

Cycles `Off` → `Nearest + Integer scale` → `Nearest + Fit window` → `Off`.

Integer scale uses the largest whole-number zoom that fits the window for perfectly even pixels, honors active `@downscale` dimensions, and re-snaps when you resize or change downscale step. Smoothing upscalers (VSR, NIS, FSR, SGSR) are disabled while the mode is active, while aesthetic effects (`CRT`, `LCD`, `RetroDither`) stack cleanly. Master Reset ends it.

---

## 🧩 Retro & Handheld Effects (`F10` – `F12`)

Independent aesthetic hardware shaders toggled cleanly via `custom-notify-effect` (stackable with each other, `CRT`, and `Pixel Art`, and tunable live in `LIVE EFFECTS`):

| Key | Shader | Description |
| --- | --- | --- |
| `F10` | **Handheld LCD (`LCD.glsl`)** | Physical dot-matrix TFT (`OUTPUT` hook): black-matrix rounded RGB subpixel triads, `SubpixelHighlight` bleed, row-polarity `InversionShimmer`, 3×3 handheld TFT color matrix, protective `LensSheen`, recessed SDF bezel AO/reflection, `soft_clip`, and optional Game Boy DMG olive mode with 2-layer parallax drop-shadow (`DmgMode`). |
| `F11` | **Analog VHS (`VHS.glsl`)** | Aged magnetic tape (`MAIN` hook): NTSC YIQ asymmetric bandwidth (~240 TVL luma / ~40 TVL chroma + Y/C lag & 1H droop), VCR EQ overshoot, RF ghost echo, low-frequency YIQ chroma noise + RF snow, thin 1-line oxide dropout specks, and worn borders on all 4 sides (top tension flagging/fraying, bottom head-switching tear, sync-locked ragged left/right edges). |
| `F12` | **Retro Dither (`RetroDither.glsl`)** | Hardware color quantization & exact recursive 8×8 ordered Bayer dither (`MAIN` hook): supports RGB555 (15-bit), RGB444 (12-bit), RGB333 (9-bit), and RGB222 (6-bit) levels with adaptive virtual grid height (`MaxGridHeight`) and OLED-safe true blacks. |

---

## 🎵 Studio Audio Player, Playlist & Lyrics (`a`, `c`, `P`, `l`, `L`)

Unified audio experience in `sound-monitor.lua` that adapts automatically to the loaded media:

- **Full-Window Audio Player**: opens automatically on pure audio and album-art files, docked seamlessly above the pinned bottom bar (`custom-osc.lua`) with cover art (or vinyl placeholder), 7.1 speaker matrix, signal/stream telemetry, crisp `\bord0\shad0` typography, and self-contained video key/filter protection (including `d`/`D`/`Alt+d`/`u`/`e`).
- **Permanent 50/50 `PLAYLIST` | `LYRICS` Split Row**:
  - **Left `PLAYLIST` Card**: always visible, displays strictly files from the current folder (clean filenames, scrollbar, extension & `PLAYING` badges), supports direct **mouse click** (double-click fullscreen safely guarded), **mouse wheel** scrolling, and persistent **keyboard focus** via `P` (`Shift+p` — stays focused across `ENTER` track changes until `P` or `ESC`), plus live `[l] Loop Track` / `[L] Loop Folder` status labels.
  - **Right `LYRICS` Card**: always visible even when no lyrics are embedded (`No lyrics available`), keeping layout proportions steady across every track.
- **Zero-Blink Track Transitions**: keeps the Audio Player UI, pinned bottom bar, and playlist focus completely solid across track switches (`end_grace_timer` + transient track-gap guard).
- **Video Folder Playlist HUD (`P`)**: in Video and Image modes, pressing `P` opens an opaque Dark Glass floating folder playlist card (`playlist-hud.lua`); stock mpv `g-p` (`select-playlist`) is disabled.
- **Mutually Exclusive Loop Modes (`l` / `L`)**: `l` toggles **Single Track Loop** (`loop-file`), `L` (`Shift+l`) toggles **Folder Playlist Loop** (`loop-playlist`), automatically clearing the other mode.
- **Live FFT Spectrum Analyzer (`c`)**: zero-stutter single-init `lavfi-complex` `showfreqs` bar analyzer in NVIDIA Green — works reliably **both with and without embedded cover art**, locked strictly inside the `SPECTRUM ANALYZER` card (`keepaspect=true` + `video-aspect-override` + `video-margin-ratio-*`). Pressing `c` toggles visualizer on/off; pressing `a` switches between the Full Player HUD and Ambient Blurred Fullscreen Artwork.
- **Zero-Dependency Lyrics Engine + Sync Offset (`[` / `]` / `Alt+[`)**: parses embedded tags (`LYRICS`, `SYNCEDLYRICS`, `SYLT`, `USLT`), fast header-seeking binary MP3 ID3v2 `SYLT` frames (skips multi-MB `APIC` cover art frames), and sidecar `.lrc` files — including Enhanced LRC word-by-word karaoke sweep (`<mm:ss.xx>`) at 20 FPS — with live **`±0.5s` sync offset** adjustment (`[` / `]` / `Alt+[`).
- **Unified Audiophile DSP (`A`, `b`, `B`)**: single-graph `af` pipeline with 85ms skip-debounce for Headphone DSP presets (`A`: 7.1 Spatial Expander, BS2B Crossfeed, Stereo Widener, Night Mode), zero-clipping Bass Boost (`b`: +4/+7/+10 dB with headroom attenuation), and native-aware Channel Soloing (`B`, `Ctrl+1-5,0`).
- **Compact Video HUD (`a`)**: when playing video, pressing `a` toggles the compact top-center Audio Monitor card.

---

## 🖼️ Image Viewer & EXIF Inspector (`x`)

Dedicated photo & artwork workflow in `image-viewer.lua`:

- **Cursor-Centric Zoom & Smart Pan**: `Wheel` / `Ctrl+Wheel` / `Ctrl++/-` zoom toward the cursor (`0.10x` – `32.0x`) with automatic pan bounds clamping. Left-click dragging pans smoothly when zoomed past the window, or drags the window when fit.
- **Dedicated Gallery Bottom Bar**: replaces the video OSC on still images with `|◀` / `▶|` gallery controls, index counter, `1:1 / FIT` (`1`), `ROT -90°/+90°`, `FLIP` (`Alt+v`), `OLED / GRID` (`t`), `EXIF` (`x`), and live format, resolution, zoom, scaler & HDR badges.
- **Transparency Checkerboard (`t`)**: toggles between Pure OLED Black (`#000000`) and a Dark Checkerboard alpha grid for transparent PNG, WebP, GIF, AVIF, and JPEG XL files.
- **Zero-Dependency EXIF Inspector (`x`)**: pure-Lua binary parser for JPEG (`APP1`), PNG (`IHDR` + `eXIf`), WebP (`RIFF EXIF`), and TIFF showing camera model, lens, focal length, aperture, shutter speed, ISO, date taken, color space, bit depth, and megapixels.
- **Clean Gallery Transitions**: resets rotation and horizontal mirror (`0` resets everything) when browsing between photos with `Left` / `Right`.

---

## 💿 Optical Disc & ISO Hub (`Ctrl+d`)

Full DVD-Video, Blu-ray & DVD-Audio support in `disc-menu.lua` (requires **mpv 0.42+** built with `libdvdnav` & `libbluray` for interactive menus):

- **Dark Glass Disc Hub (`Ctrl+d`)**: asynchronous Windows optical drive scanner, native `.iso` file and `BDMV` / `VIDEO_TS` folder pickers, Blu-ray Region selector (`Auto` / `A` / `B` / `C`), Auto-Boot Disc Menu toggle, drive type override, and active disc navigation controls.
- **Auto-Detection**: dropping an `.iso` image (with binary `BDMV` / `VIDEO_TS` probing), `index.bdmv`, `VIDEO_TS.IFO`, disc folder, or `dvd://` / `bd://` / `dvda://` stream automatically configures menu boot, region, and DVD zero-readahead responsiveness.
- **Interactive Menu Controls**: `Ctrl+m` (Root/Top Menu), `Ctrl+M` (Blu-ray Popup / DVD Chapter Menu), and `Ctrl+g` (Force Menu Input) route arrow keys, `Enter`, and mouse clicks directly to `discnav` while hiding the bottom bar.

---

## 📊 Diagnostic HUDs

- **NVIDIA Monitor (`n`)**: clocks, GPU/NVDEC load, temperature, fan, power, VRAM, refresh rate, dropped frames, render latency, VRR detection.
- **Video Monitor (`i`)**: container, cache, codec, decoder, native AV1 grain / GLSL grain state (`AV1 FGS`, `Stripped / OFF`, `GLSL <preset>` or `N/A`), aspect ratio, pre-filter source / downscaled / effective upscaled resolution (e.g., `3840x2160 -> 1280x720 (33%)` or `1280x720 -> 3840x2160 (DS 33%)`), bit depth, gamut, and gamma.
- **Audio Monitor (`a`)**: full-window Audio Player on audio files, or compact 7.1 speaker matrix & DSP telemetry card over videos.
- **Image & EXIF Inspector (`x`)**: image format, megapixels, bit depth/alpha, viewport zoom/orientation, and embedded camera EXIF tags.
- **Keybindings Cheatsheet (`?`)**: parses `input.conf` live on every open with dynamic Downscale, Live Effects, A/B Compare, Loop, Delay, Image Viewer & Optical Disc sections, auto-fit scaling, and built-in resilient fallbacks. `ESC` closes it without quitting mpv.
- **Master view (`TAB`)**: opens or closes the Video and NVIDIA monitors together.

---

## 🎮 Bottom Bar (OSC — V4.0)

Standalone controller (`custom-osc.lua`) with a reactive property cache (zero per-frame IPC stalls in `draw_bar()` and `MOUSE_MOVE`), instant first-frame open, whole-second `time-pos` throttling, coalesced badge/track-label rebuilds, ASS brace sanitization (`{`/`}`), proportional down-scaling below 1080p, canvas window dragging, and double-click fullscreen protection over controls and the embedded Audio Player playlist.

- **Right-docked badges**: live resolution scaling (accurate for both RTX VSR and GLSL upscalers with `1080p`/`1440p`/`2160p` normalization, updated on resize), `[DS XX%]`, `[ROT X°]`, `[FLIP]`, `HW` / `SW`, grain tag (`[GPU GRAIN LIGHT/MEDIUM/HEAVY]` or `[AV1 FGS OFF]`, guarded by active shader state), scaler, and dynamic range (`SDR`, `HDR10 (PQ)`, `HLG`, `RTX TRUE HDR`).
- **Interactive controls**: `|◀`, `▶ / ❚❚`, `▶|`, seekbar with chapter ticks & hover tooltips, clickable `-90°` / `+90°` / `FLIP` transform pills, clickable audio and subtitle track menus, and volume slider with wheel support.
- **Context-aware**: stays pinned across audio track transitions in Audio Player mode (forwarding clicks/hover cleanly to the embedded `PLAYLIST` card), yields to the Image Gallery Bar on photos, and hides during Clip Maker or interactive disc menus.

---

## 🎬 Clip Maker (`E`)

NVENC encoding (`avc`, `hevc`, `av1`) with CPU fallbacks (`x264`, `x265`, `vp9`, `gif`). Stability fixes: zero B-frames on NVENC MP4, automatic `yuv420p` for 10-bit/HDR sources, even-dimension clamping. Interactive crop selector with in-player A-B preview; auto-detects a portable `mpv.exe`. Triggered exclusively via `E` as configured in `input.conf`.

---

## ⌨️ Shortcuts

| Key | Action |
| --- | --- |
| `F1` – `F4` | RTX VSR · NIS · FSR 1.0 · SGSR |
| `u` | A/B Scaler & True HDR Compare (Bypass vs Processed) |
| `e` · `E` | **Live Effects** studio dashboard · **Clip Maker** (NVENC) |
| `d` · `Alt+d` · `D` | Step-down scaler · Reset downscale · Toggle deband |
| `F5` · `g` | Cycle GLSL film grain presets · Toggle native AV1 FGS |
| `F6` – `F8` | CRT High-Res (PVM) · CRT Medium-Res · CRT Low-Res (TV) |
| `F9` · `F10` – `F12` | Pixel art mode · Handheld LCD · Analog VHS · Retro Bayer Dither |
| `h` · `Alt+v` | RTX True HDR · Horizontal Mirror (`HFlip.glsl`) |
| `p` · `SPACE` · `R-Click` | Play / Pause |
| `P` | Playlist Focus (Audio Player) / Folder Playlist HUD (Video) |
| `l` · `L` | Loop Single Track · Loop Folder Playlist |
| `z` / `Z` · `Alt+z` | Subtitle delay `-0.1s` / `+0.1s` · Reset (`0.0s`) |
| `Ctrl+,` / `Ctrl+.` · `Ctrl+/` | Audio delay `-0.05s` / `+0.05s` · Reset (`0.0s`) |
| `[` / `]` · `Alt+[` | Lyrics sync offset `-0.5s` / `+0.5s` · Reset (`0.0s`) |
| `f` · `Backspace` | Toggle fullscreen · Master reset |
| `n` · `i` · `a` · `TAB` | NVIDIA / Video / Audio HUDs · Both video monitors |
| `c` | Toggle Audio FFT Spectrum Analyzer (Audio Player mode) |
| `1` · `0` · `t` · `x` | Image Viewer: 1:1 / Fit · Full Reset · OLED / Grid BG · EXIF HUD |
| `Ctrl+d` · `Ctrl+m` · `Ctrl+M` · `Ctrl+g` | Disc & ISO Hub · Root Menu · Popup Menu · Force Menu Input |
| `m` · `M` | Toggle frame pacing (`m`) · Mute audio (`M` / `Shift+M`) |
| `A` · `b` · `B` | Headphone DSP · Bass boost · Channel solo (`Ctrl+1-5,0`) |
| `Mid-click` · `Ctrl+BS` | Reset zoom and pan |
| `?` | Keybindings cheatsheet |

---

## 📦 Installation

**Requirements**: Windows with D3D11, an NVIDIA RTX GPU (for VSR / True HDR), and a recent mpv build with `gpu-next` (`mpv 0.42+` with `libdvdnav` / `libbluray` recommended for interactive optical disc menus).

1. Download or clone this repository.
2. Copy its contents into your portable mpv config folder (`portable_config` or `mpv` alongside `mpv.exe`).
3. Launch mpv. Press `?` to see every shortcut.

---

## 📂 File Structure

```text
mpv/
├── mpv.conf · input.conf · fonts.conf
├── configs/         # file-extension profiles ([VIDEO], [AUDIO], [IMAGE])
├── fonts/           # bundled UI & subtitle fonts (IBM Plex Sans JP)
├── scalers/         # NVScaler, FSR, SGSR (scalers) · FilmGrain, CRT, LCD, VHS, RetroDither, HFlip (effects) (.glsl)
├── scripts/         # custom-osc, custom-notify, monitors (nvidia/video/sound), effects-hud, playlist-hud, ab-compare, downscale, image-viewer, disc-menu, film-grain, crt, pixel-art, clip-maker, keybinds-hud, auto-hdr, auto-vsr
└── script-modules/  # dark-glass (theme), glass-card (rendering), suite-util (shared helpers)
```

## 📜 Credits & License

- **Core player**: mpv, copyright mpv developers.
- **Shaders & Inspiration**: NVIDIA NIS (NVIDIA), FidelityFX FSR (AMD), Snapdragon GSR (Qualcomm); GLSL ports by agyild; spectrum visualizer architecture inspired by `mfcc64/mpv-scripts`.
- **Suite & Custom Shaders**: built and maintained by `askasys-code`.
- **License**: MIT.

### Support the Project

If `mpv-rtx` has improved your media viewing experience and you'd like to support ongoing development, maintenance, and feature updates, consider buying me a coffee on Ko-fi!

[![Buy Me a Coffee at ko-fi.com](https://img.shields.io/badge/Ko--fi-Buy%20me%20a%20coffee-ff5f5f?style=flat&logo=ko-fi&logoColor=white)](https://ko-fi.com/askasys)
