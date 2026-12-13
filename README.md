# 🎛️ MPV-RTX (NVIDIA Dark Glass Edition)

<p align="center">
  <a href="https://mpv.io"><img src="https://img.shields.io/badge/MPV-gpu--next-00E676?style=for-the-badge&logo=mpv&logoColor=white" alt="Engine"></a>
  <a href="https://nvidia.com"><img src="https://img.shields.io/badge/RTX_Video-VSR_%7C_True_HDR-76B900?style=for-the-badge&logo=nvidia&logoColor=white" alt="AI Upscaling"></a>
  <a href="#-the-nvidia-dark-glass-aesthetic"><img src="https://img.shields.io/badge/Design-NVIDIA_Dark_Glass-0A0A0A?style=for-the-badge&logo=materialdesign&logoColor=00E676" alt="Aesthetics"></a>
</p>

A videophile-grade mpv suite for Direct3D 11 and NVIDIA RTX, built on `vo=gpu-next`: zero-copy hardware decoding, judder-free pacing, RTX AI upscaling & True HDR, a manual film grain controller, a 3-tier CRT effect, handheld LCD, aged VHS and retro Bayer dither shaders, a pixel art mode, a full-window Audio Player with live FFT spectrum & synced lyrics, a cursor-centric Image Viewer with EXIF inspector, an Optical Disc / ISO hub, diagnostic HUDs, and a glassmorphism UI — all drawn as vector ASS overlays.

<img width="3840" height="2160" alt="video" src="https://github.com/user-attachments/assets/b45b1426-dfce-4160-a775-dc20266da6d5" />

## 📑 Contents
[Aesthetic](#-the-nvidia-dark-glass-aesthetic) · [Engine](#-core-engine) · [Upscaling](#-upscaling--hdr) · [Film Grain](#-film-grain-controller) · [CRT](#-crt-effect-f6-f8) · [Pixel Art](#-pixel-art-mode-f9) · [Retro & LCD](#-retro--handheld-effects-f10-f12) · [Audio Player](#-studio-audio-player--lyrics-a-c) · [Image Viewer](#-image-viewer--exif-inspector-x) · [Disc & ISO Hub](#-optical-disc--iso-hub-ctrld) · [HUDs](#-diagnostic-huds) · [OSC](#-bottom-bar-osc) · [Clip Maker](#-clip-maker-e) · [Shortcuts](#️-shortcuts) · [Install](#-installation) · [Structure](#-file-structure)

## 💎 The NVIDIA Dark Glass Aesthetic

* **Obsidian glass cards** (`#0A0A0A`, ~80% opacity): readable over any video, artwork, or photo.
* **NVIDIA green** (`#00E676`) accents and **RivaTuner cyan** (`#00E5FF`) readouts, paired with `IBM Plex Sans JP` typography (`~~/fonts`).
* **OLED pure black** letterboxing (`#000000`).
* **Anti-collision docking**: toasts automatically reposition around active HUDs (bottom-center over the compact Sound Monitor, left-column below the Speaker Matrix in Full Audio Player mode).
* **DPI-aware scaling** from 1080p to 4K and ultra-wide.

## ⚡ Core Engine

* **Direct3D 11 flip presentation** with automatic color space detection and Windows HDR passthrough.
* **Zero-copy decoding** (`hwdec=d3d11va`): AV1 10-bit, HEVC, H.264, VP9.
* **Judder-free pacing**: `display-resample` + `oversample` + interpolation, 60 Hz to 240 Hz+.
* **Dedicated media profiles** (`configs/mpv_file_extensions.conf`): Lanczos with clamp & anti-ringing for video; pure black canvas for audio; fast `spline36`/`mitchell`, `hwdec=no`, `interpolation=no`, and `icc-profile-auto=yes` for high-resolution still images.

## 🚀 Upscaling & HDR

| Key | Engine | Notes |
| :---: | :--- | :--- |
| **`F1`** | NVIDIA RTX VSR | Tensor-core AI upscaling up to 4x (`Alt+F1` re-scales after a resize) |
| **`F2`** | NVIDIA NIS | Adaptive sharpening and upscaling shader (`LUMA` + `RGB` passes) |
| **`F3`** | AMD FSR 1.0 | EASU + RCAS (`LUMA` + `RGB` passes, NaN-safe limits) |
| **`F4`** | Qualcomm SGSR | Direction-aware spatial shader (`LUMA` + `RGB` passes) |
| **`h`** | RTX True HDR | SDR → HDR10 (PQ), with native-HDR protection |
| **`Alt+v`** | Horizontal Mirror | Rotation-aware GPU flip (`HFlip.glsl`), compatible with HW decode, VSR, True HDR & alpha PNGs |
| **`Backspace`** | Master reset | Clears shaders, VSR/HDR, grain, audio filters and geometry |

* **RTX True HDR compatibility**: `NVScaler.glsl`, `FSR.glsl`, and `SGSR.glsl` include dedicated `RGB` hook passes alongside their fast `LUMA` path, so all spatial upscalers continue to work when RTX True HDR outputs 10-bit `x2bgr10` RGB frames.
* Scalers are mutually exclusive; grain, CRT, and retro/handheld effects are kept when switching scaler or enabling VSR.

## 🎞️ Film Grain Controller

Fully manual dual-engine grain pipeline: dedicated hardware control for AV1 bitstreams and a custom GLSL shader for universal playback.

| Key | Action |
| :---: | :--- |
| **`g`** | Toggle **native AV1 hardware FGS** on/off (`format=film-grain=no`) |
| **`F5`** | Cycle **GLSL film grain** on any codec: `Off` → `Light` → `Medium` → `Heavy` |

* **Realistic GLSL grain** (`FilmGrain.glsl`): multi-scale, clumpy noise (fine crystals, mid clumps and soft dye clouds) instead of digital static, with a subtle colored component and optional exposure flicker.
* **Resolution-independent**: grain size is tied to frame height, so it looks the same at any source resolution or after upscaling.
* **New pattern on every frame**, with a density-based response: strongest in mid-tones and shadows, softer in highlights.
* **OLED-safe**: pitch blacks stay black.
* **Native AV1 grain detection**: the Sequence Header is parsed (MKV, MP4 or in-band) to tell whether a file carries film grain synthesis data.
* **Independent from debanding**: does not hijack or reset your `deband` settings.
* Tune `GrainStrength`, `GrainSize`, `GrainColorRatio` and `Flicker` in `FilmGrain.glsl`, or the preset table in `film-grain.lua`.

## 📺 CRT Effect (`F6`-`F8`)

A 3-tier physically-tuned CRT suite (`crt.lua` + `CRT.glsl`) toggled independently of scalers and grain:

| Key | Preset | Profile |
| :---: | :--- | :--- |
| **`F6`** | CRT High-Res (PVM) | 480p progressive Sony PVM / Trinitron style, fine aperture grille, clean RGB bandwidth |
| **`F7`** | CRT Medium-Res | 360-line 90s dot shadow mask, S-Video bandwidth, subtle interlace shimmer |
| **`F8`** | CRT Low-Res (TV) | 240p consumer TV, slot mask, composite/RF chroma bleed and analog ringing |

* **Physical tube modeling**: brightness-dependent beam (`BeamMin`/`BeamMax`), `MaskType` (`0` aperture grille / `1` slot mask / `2` dot shadow mask), `MaskBloom`, `ChromaBlur`, analog `Ringing`, `Interlace`, radial `Convergence`, dual-lobe Vogel-disk `Bloom`, SDF `Corner` & `EdgeShadow`, inner `BezelReflection`, `CRTGamma`, `soft_clip` highlight roll-off, and OLED-safe `GlassTint`.
* Pressing another CRT key switches preset directly; pressing the active key turns CRT off.
* Fades out scanlines/mask automatically when there are too few display pixels per source line.

## 🕹️ Pixel Art Mode (`F9`)

Cycles `Off` → `Nearest + Integer scale` → `Nearest + Fit window` → `Off`.

* **Integer scale** uses the largest whole-number zoom that fits the window, for perfectly even pixels, and re-snaps when you resize.
* Smoothing upscalers (VSR, NIS, FSR, SGSR) are disabled while the mode is active, while aesthetic effects (`CRT`, `LCD`, `RetroDither`) stack cleanly. Master reset ends it.

## 🧩 Retro & Handheld Effects (`F10`-`F12`)

Independent aesthetic hardware shaders toggled cleanly via `custom-notify-effect` (stackable with each other, `CRT`, and `Pixel Art`):

| Key | Shader | Description |
| :---: | :--- | :--- |
| **`F10`** | **Handheld LCD** (`LCD.glsl`) | Physical dot-matrix TFT (`OUTPUT` hook): black-matrix rounded RGB subpixel triads, `SubpixelHighlight` bleed, row-polarity `InversionShimmer`, 3×3 handheld TFT color matrix, protective `LensSheen`, recessed SDF bezel AO/reflection, `soft_clip`, and optional Game Boy DMG olive mode with 2-layer parallax drop-shadow (`DmgMode`). |
| **`F11`** | **Analog VHS** (`VHS.glsl`) | Aged magnetic tape (`MAIN` hook): NTSC YIQ asymmetric bandwidth (~240 TVL luma / ~40 TVL chroma + Y/C lag & 1H droop), VCR EQ overshoot, RF ghost echo, low-frequency YIQ chroma noise + RF snow, thin 1-line oxide dropout specks, and worn borders on all 4 sides (top tension flagging/fraying, bottom head-switching tear, sync-locked ragged left/right edges). |
| **`F12`** | **Retro Dither** (`RetroDither.glsl`) | Hardware color quantization & exact recursive 8×8 ordered Bayer dither (`MAIN` hook): supports `RGB555` (15-bit), `RGB444` (12-bit), `RGB333` (9-bit), and `RGB222` (6-bit) levels with adaptive virtual grid height (`MaxGridHeight`) and OLED-safe true blacks. |

## 🎵 Studio Audio Player & Lyrics (`a`, `c`)

<img width="3840" height="2160" alt="audio" src="https://github.com/user-attachments/assets/2e342638-91ca-44db-9f6d-8030f33ab6d3" />

Unified audio experience in `sound-monitor.lua` that adapts automatically to the loaded media:

* **Full-Window Audio Player**: opens automatically on pure audio and album-art files, docked seamlessly above the pinned bottom bar (`custom-osc.lua`) with cover art, 7.1 speaker matrix, signal/stream telemetry, and self-contained video key/filter protection.
* **Live FFT Spectrum Analyzer (`c`)**: zero-stutter single-init `lavfi-complex` `showfreqs` bar analyzer in NVIDIA Green. Pressing `c` toggles between Spectrum + Artwork and Artwork-only; pressing `a` switches between the Full Player HUD and Ambient Blurred Fullscreen Artwork.
* **Zero-Dependency Lyrics Engine**: automatically parses embedded tags (`LYRICS`, `SYNCEDLYRICS`, `SYLT`, `USLT`), binary MP3 ID3v2 `SYLT` frames, and sidecar `.lrc` files—including Enhanced LRC word-by-word karaoke sweep (`<mm:ss.xx>`) at 20 FPS—while suppressing duplicate native `.lrc` subtitles.
* **Unified Audiophile DSP (`A`, `b`, `B`)**: single-graph `af` pipeline with 85ms skip-debounce for Headphone DSP presets (`A`: 7.1 Spatial Expander, BS2B Crossfeed, Stereo Widener, Night Mode), zero-clipping Bass Boost (`b`: `+4/+7/+10 dB` with headroom attenuation), and native-aware Channel Soloing (`B`, `Ctrl+1-5,0`).
* **Compact Video HUD (`a`)**: when playing video, pressing `a` toggles the compact top-center Audio Monitor card.

## 🖼️ Image Viewer & EXIF Inspector (`x`)

Dedicated photo & artwork workflow in `image-viewer.lua`:

* **Cursor-Centric Zoom & Smart Pan**: `Wheel` / `Ctrl+Wheel` / `Ctrl++/-` zoom toward the cursor (`0.10x`–`32.0x`) with automatic pan bounds clamping. Left-click dragging pans smoothly when zoomed past the window, or drags the window when fit.
* **Dedicated Gallery Bottom Bar**: replaces the video OSC on still images with `|◀` / `▶|` gallery controls, index counter, `1:1 / FIT` (`1`), `ROT -90°/+90°`, `FLIP` (`Alt+v`), `OLED / GRID` (`t`), `EXIF` (`x`), and live format, resolution, zoom, scaler & HDR badges.
* **Transparency Checkerboard (`t`)**: toggles between Pure OLED Black (`#000000`) and a Dark Checkerboard alpha grid for transparent PNG, WebP, GIF, AVIF, and JPEG XL files.
* **Zero-Dependency EXIF Inspector (`x`)**: pure-Lua binary parser for JPEG (`APP1`), PNG (`IHDR` + `eXIf`), WebP (`RIFF EXIF`), and TIFF showing camera model, lens, focal length, aperture, shutter speed, ISO, date taken, color space, bit depth, and megapixels.
* **Clean Gallery Transitions**: resets rotation and horizontal mirror (`0` resets everything) when browsing between photos with `Left` / `Right`.

## 💿 Optical Disc & ISO Hub (`Ctrl+d`)

Full DVD-Video, Blu-ray & DVD-Audio support in `disc-menu.lua` (*requires mpv 0.42+ built with `libdvdnav` & `libbluray` for interactive menus*):

* **Dark Glass Disc Hub (`Ctrl+d`)**: asynchronous Windows optical drive scanner, native `.iso` file and `BDMV` / `VIDEO_TS` folder pickers, Blu-ray Region selector (`Auto` / `A` / `B` / `C`), Auto-Boot Disc Menu toggle, drive type override, and active disc navigation controls.
* **Auto-Detection**: dropping an `.iso` image (with binary `BDMV`/`VIDEO_TS` probing), `index.bdmv`, `VIDEO_TS.IFO`, disc folder, or `dvd://` / `bd://` / `dvda://` stream automatically configures menu boot, region, and DVD zero-readahead responsiveness.
* **Interactive Menu Controls**: `Ctrl+m` (Root/Top Menu), `Ctrl+M` (Blu-ray Popup / DVD Chapter Menu), and `Ctrl+g` (Force Menu Input) route arrow keys, `Enter`, and mouse clicks directly to `discnav` while hiding the bottom bar.

## 📊 Diagnostic HUDs

* **NVIDIA Monitor (`n`)**: clocks, GPU/NVDEC load, temperature, fan, power, VRAM, refresh rate, dropped frames, render latency, VRR detection.
* **Video Monitor (`i`)**: container, cache, codec, decoder, native AV1 grain / GLSL grain state (`AV1 FGS`, `Stripped / OFF`, `GLSL <preset>` or `N/A`), aspect ratio, effective upscaled resolution, bit depth, gamut and gamma.
* **Audio Monitor (`a`)**: full-window Audio Player on audio files, or compact 7.1 speaker matrix & DSP telemetry card over videos.
* **Image & EXIF Inspector (`x`)**: image format, megapixels, bit depth/alpha, viewport zoom/orientation, and embedded camera EXIF tags.
* **Keybindings Cheatsheet (`?`)**: parses `input.conf` live on every open with dynamic Image Viewer & Optical Disc sections, auto-fit scaling, and built-in resilient fallbacks. `ESC` closes it without quitting mpv.
* **Master view (`TAB`)**: opens or closes the Video and NVIDIA monitors together.

## 🎮 Bottom Bar (OSC)

* Standalone controller (`custom-osc.lua`) with a decoupled 60 FPS render loop, canvas window dragging, and double-click fullscreen protection over controls.
* Right-docked badges: resolution scaling, `[ROT X°]`, `[FLIP]`, `HW`/`SW`, grain tag (`[GPU GRAIN LIGHT/MEDIUM/HEAVY]` or `[AV1 FGS OFF]`), scaler, and dynamic range (`SDR`, `HDR10 (PQ)`, `HLG`, `RTX TRUE HDR`).
* Interactive controls: `|◀`, `▶`/`❚❚`, `▶|`, seekbar with chapter ticks & hover tooltips, clickable `-90°` / `+90°` / `FLIP` transform pills, clickable audio and subtitle track menus, and volume slider with wheel support.
* Context-aware: auto-pins in Audio Player mode, yields to the Image Gallery Bar on photos, and hides during Clip Maker or interactive disc menus.

## 🎬 Clip Maker (`E`)

* NVENC encoding (`avc`, `hevc`, `av1`) with CPU fallbacks (`x264`, `x265`, `vp9`, `gif`).
* Stability fixes: zero B-frames on NVENC MP4, automatic `yuv420p` for 10-bit/HDR sources, even-dimension clamping.
* Interactive crop selector with in-player A-B preview; auto-detects a portable `mpv.exe`.
* Triggered exclusively via `E` as configured in `input.conf`.

## ⌨️ Shortcuts

| Key | Action |
| :---: | :--- |
| `F1`–`F4` | RTX VSR · NIS · FSR 1.0 · SGSR |
| `F5` · `g` | Cycle GLSL film grain presets · toggle native AV1 FGS |
| `F6`–`F8` | CRT High-Res (PVM) · CRT Medium-Res · CRT Low-Res (TV) |
| `F9` | Pixel art mode |
| `F10`–`F12` | Handheld LCD · Analog VHS · Retro Bayer Dither |
| `h` · `Alt+v` | RTX True HDR · Horizontal Mirror (`HFlip.glsl`) |
| `f` · `Backspace` | Toggle fullscreen · Master reset |
| `n` · `i` · `a` · `TAB` | NVIDIA / Video / Audio HUDs · both video monitors |
| `c` | Toggle Audio FFT Spectrum Analyzer (Audio Player mode) |
| `1` · `0` · `t` · `x` | Image Viewer: 1:1 / Fit · Full Reset · OLED / Grid BG · EXIF HUD |
| `Ctrl+d` · `Ctrl+m` · `Ctrl+M` · `Ctrl+g` | Disc & ISO Hub · Root Menu · Popup Menu · Force Menu Input |
| `m` · `M` | Toggle frame pacing (`m`) · mute audio (`M` / Shift+M) |
| `A` · `b` · `B` | Headphone DSP · bass boost · channel solo (`Ctrl+1-5,0`) |
| `Mid-click` · `Ctrl+BS` | Reset zoom and pan |
| `E` · `?` | Clip Maker · Keybindings cheatsheet |

## 📦 Installation

**Requirements:** Windows with D3D11, an NVIDIA RTX GPU (for VSR / True HDR), and a recent mpv build with `gpu-next` (`mpv 0.42+` with `libdvdnav`/`libbluray` recommended for interactive optical disc menus).

1. Download or clone this repository.
2. Copy its contents into your mpv `portable_config` folder (or `%APPDATA%\mpv`).
3. Launch mpv. Press `?` to see every shortcut.

## 📂 File Structure
```
mpv/
├── mpv.conf · input.conf · fonts.conf
├── configs/ # file-extension profiles ([VIDEO], [AUDIO], [IMAGE])
├── fonts/ # bundled UI & subtitle fonts (IBM Plex Sans JP)
├── scalers/ # NVScaler, FSR, SGSR (scalers) · FilmGrain, CRT, LCD, VHS, RetroDither, HFlip (effects) (.glsl)
├── scripts/ # custom-osc, custom-notify, monitors (nvidia/video/sound), image-viewer, disc-menu, film-grain, crt, pixel-art, clip-maker, keybinds-hud, auto-hdr, auto-vsr
└── script-modules/ # dark-glass (theme), glass-card (rendering), suite-util (shared helpers)
```
## 📜 Credits & License

* **Core player:** [mpv](https://mpv.io), copyright mpv developers.
* **Shaders & Inspiration:** NVIDIA NIS (NVIDIA), FidelityFX FSR (AMD), Snapdragon GSR (Qualcomm); GLSL ports by [agyild](https://github.com/agyild/mpv-shaders); spectrum visualizer architecture inspired by [mfcc64/mpv-scripts](https://github.com/mfcc64/mpv-scripts).
* **Suite & Custom Shaders:** built and maintained by [askasys-code](https://github.com/askasys-code).
* **License:** [MIT](LICENSE).

* ---

### Support the Project

If `mpv-rtx` has improved your media viewing experience and you'd like to support my ongoing development, maintenance, and feature updates, consider buying me a coffee:

[![Buy Me a Coffee at ko-fi.com](https://img.shields.io/badge/Ko--fi-Buy%20me%20a%20coffee-ff5f5f?style=flat&logo=ko-fi&logoColor=white)](https://ko-fi.com/YOUR_USERNAME)
