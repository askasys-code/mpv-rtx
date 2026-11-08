# 🎛️ MPV-RTX (NVIDIA Dark Glass Edition)

<p align="center">
  <a href="https://mpv.io"><img src="https://img.shields.io/badge/MPV-gpu--next-00E676?style=for-the-badge&logo=mpv&logoColor=white" alt="Engine"></a>
  <a href="https://nvidia.com"><img src="https://img.shields.io/badge/RTX_Video-VSR_%7C_True_HDR-76B900?style=for-the-badge&logo=nvidia&logoColor=white" alt="AI Upscaling"></a>
  <a href="#-the-nvidia-dark-glass-aesthetic"><img src="https://img.shields.io/badge/Design-NVIDIA_Dark_Glass-0A0A0A?style=for-the-badge&logo=materialdesign&logoColor=00E676" alt="Aesthetics"></a>
</p>

A videophile-grade mpv setup for Direct3D 11 and NVIDIA RTX, built on `vo=gpu-next`: zero-copy hardware decoding, judder-free pacing, RTX AI upscaling, a manual film grain controller, a CRT effect, a pixel art mode, diagnostic HUDs and a glassmorphism UI, all drawn as vector ASS overlays.

<img width="3840" height="2160" alt="{05C12C6A-CC41-4814-91DD-260965ACBEE2}" src="https://github.com/user-attachments/assets/6f099302-a57b-4195-869b-371b57f223be" />

## 📑 Contents
[Aesthetic](#-the-nvidia-dark-glass-aesthetic) · [Engine](#-core-engine) · [Upscaling](#-upscaling--hdr) · [Film Grain](#-film-grain-controller) · [CRT](#-crt-effect-f6) · [Pixel Art](#-pixel-art-mode-f9) · [HUDs](#-diagnostic-huds) · [OSC](#-bottom-bar-osc) · [Clip Maker](#-clip-maker-e) · [Shortcuts](#️-shortcuts) · [Install](#-installation) · [Structure](#-file-structure)

## 💎 The NVIDIA Dark Glass Aesthetic

* **Obsidian glass cards** (`#0A0A0A`, ~80% opacity): readable over any video.
* **NVIDIA green** (`#00E676`) accents and **RivaTuner cyan** (`#00E5FF`) readouts.
* **OLED pure black** letterboxing (`#000000`).
* **Anti-collision docking**: toasts move out of the way of active HUDs.
* **DPI-aware scaling** from 1080p to 4K and ultra-wide.

## ⚡ Core Engine

* **Direct3D 11 flip presentation** with automatic color space detection and Windows HDR passthrough.
* **Zero-copy decoding** (`hwdec=d3d11va`): AV1 10-bit, HEVC, H.264, VP9.
* **Judder-free pacing**: `display-resample` + `oversample` + interpolation, 60 Hz to 240 Hz+.
* **Clean scaling**: Lanczos with clamp and anti-ringing; dedicated fast `[IMAGE]` profile for photos.

## 🚀 Upscaling & HDR

| Key | Engine | Notes |
| :---: | :--- | :--- |
| **`F1`** | NVIDIA RTX VSR | Tensor-core AI upscaling up to 4x (`Alt+F1` re-scales after a resize) |
| **`F2`** | NVIDIA NIS | Adaptive sharpening and upscaling shader |
| **`F3`** | AMD FSR 1.0 | EASU + RCAS |
| **`F4`** | Qualcomm SGSR | Single-pass edge-aware shader |
| **`h`** | RTX True HDR | SDR → HDR10 (PQ), with native-HDR protection |
| **`Backspace`** | Master reset | Clears shaders, VSR/HDR, grain, audio filters and geometry |

* Scalers are mutually exclusive; grain and CRT effects are kept when switching scaler or enabling VSR.
* `F5`–`F9` are covered below. `F7` and `F8` are reserved for future shaders.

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

## 📺 CRT Effect (`F6`)

A single-pass CRT shader (`CRT.glsl`) toggled independently of scalers and grain:

* **Scanlines** locked to the source line count (capped by `MaxLines`, 480 by default), with beam thickness growing with brightness.
* **RGB aperture grille**, analog horizontal softness, cylindrical curvature and vignette.
* Fades out automatically when there are too few display pixels per source line, so it is meant for low-resolution content upscaled to a larger screen.
* Every parameter is exposed at the top of `CRT.glsl`.

## 🕹️ Pixel Art Mode (`F9`)

Cycles `Off` → `Nearest + Integer scale` → `Nearest + Fit window` → `Off`.

* **Integer scale** uses the largest whole-number zoom that fits the window, for perfectly even pixels, and re-snaps when you resize.
* Smoothing upscalers (VSR, NIS, FSR, SGSR) are disabled while the mode is active. Master reset ends it.

## 📊 Diagnostic HUDs

* **NVIDIA Monitor (`n`)**: clocks, GPU/NVDEC load, temperature, fan, power, VRAM, refresh rate, dropped frames, render latency, VRR detection.
* **Video Monitor (`i`)**: container, cache, codec, decoder, native AV1 grain / GLSL grain state (`AV1 FGS`, `Stripped / OFF`, `GLSL <preset>` or `N/A`), aspect ratio, effective upscaled resolution, bit depth, gamut and gamma.
* **Audio Monitor (`a`)**: 7.1 speaker matrix, sample rate and bit depth, A/V drift, headphone DSP presets (`A`), zero-clipping bass boost (`b`) and channel soloing (`B`, `Ctrl+1-5,0`).
* **Keybindings Cheatsheet (`?`)**: parses `input.conf` live on every open with built-in resilient fallbacks. `ESC` closes it without quitting mpv.
* **Master view (`TAB`)**: opens or closes the Video and NVIDIA monitors together.

## 🎮 Bottom Bar (OSC)

* Standalone controller with a decoupled 60 FPS render loop and window dragging from anywhere on the video.
* Right-docked badges: resolution scaling, `HW`/`SW`, scaler, dynamic range (`SDR`, `HDR10 (PQ)`, `HLG`, `RTX TRUE HDR`) and grain tag (`[GPU GRAIN LIGHT/MEDIUM/HEAVY]` or `[AV1 FGS OFF]`), shown only when active.
* Clickable audio and subtitle track menus, volume slider with wheel support, chapter ticks with hover tooltips.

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
| `F6` | CRT effect |
| `F7` · `F8` | Reserved for future shaders |
| `F9` | Pixel art mode |
| `h` | RTX True HDR |
| `Backspace` | Master reset |
| `n` · `i` · `a` · `TAB` | NVIDIA / Video / Audio monitors · both video monitors |
| `m` · `M` | Toggle frame pacing (`m`) · mute audio (`M` / Shift+M) |
| `A` · `b` · `B` | Headphone DSP · bass boost · channel solo |
| `Mid-click` · `Ctrl+BS` | Reset zoom and pan |
| `E` | Clip Maker |
| `?` | Keybindings cheatsheet |

## 📦 Installation

**Requirements:** Windows with D3D11, an NVIDIA RTX GPU (for VSR / True HDR) and a recent mpv build with `gpu-next`.

1. Download or clone this repository.
2. Copy its contents into your mpv `portable_config` folder (or `%APPDATA%\mpv`).
3. Launch mpv. Press `?` to see every shortcut.

## 📂 File Structure

```
mpv/
├── mpv.conf · input.conf · fonts.conf
├── configs/          # file-extension lists
├── scalers/          # NVScaler, FSR, SGSR (scalers) · FilmGrain, CRT (effects) (.glsl)
├── scripts/          # OSC, monitors, film-grain, pixel-art, clip-maker, keybinds-hud, auto-hdr, auto-vsr, notify
└── script-modules/   # dark-glass (theme), glass-card (rendering), suite-util (shared helpers)
```

## 📜 Credits & License

* **Core player:** [mpv](https://mpv.io), copyright mpv developers.
* **Shaders:** NVIDIA NIS (NVIDIA), FidelityFX FSR (AMD), Snapdragon GSR (Qualcomm); GLSL ports by [agyild](https://github.com/agyild/mpv-shaders).
* **Suite:** built and maintained by [askasys-code](https://github.com/askasys-code).
* **License:** [MIT](LICENSE).
