# Benchmarks & Preuves réelles — Apple M4

Toutes les mesures ci-dessous ont été exécutées **en conditions réelles** sur la machine de développement.

## Configuration matérielle (`sve info`)

```text
CPU / SoC        : Apple M4 (Apple M4)
Logical Cores    : 10
Unified Memory   : 16.0 GB (Zero-Copy: YES)
Metal GPU        : Apple M4
GPU Working Set  : 11.84 GB
Dynamic Caching  : YES (M3/M4)
AV1 HW Decode    : YES (M3/M4)
HEVC HW Engine   : YES (VideoToolbox)
ProRes HW Engine : YES (Media Engine)
ML Frame Interp  : YES (VTFrameRateConversion 8K)
ML Super-Res     : YES (VT SuperResolution Scaler)
ML Motion Blur   : YES (VT Optical-Flow MotionBlur)
ML Temp Denoise  : YES (VT TemporalNoiseFilter)
On-Device LLM    : YES (Apple FoundationModels On-Device)
In-Flight Frames : 4 (async triple/quad buffering)
```

## Duel direct : `sve` vs `FFmpeg 9.1` (`1080p60 → 4K60 HEVC`, 180 frames)

Source identique : `bench_src.mp4` (`1920x1080 @ 60fps`, 3.0 s, 180 frames, 4.14 MB, générée par `sve sim --mode caustics`).

| Moteur | Pipeline exécuté | Temps réel | Vitesse | Sortie |
| :--- | :--- | :---: | :---: | :--- |
| **FFmpeg 9.1** | `scale=3840:2160:flags=lanczos,unsharp=5:5:0.8,eq=contrast=1.08:saturation=1.1` + `hevc_videotoolbox` | `8.09 s` (`user 14.44s`, `sys 0.40s`) | `22.2 FPS` | `ff_4k.mp4` |
| **SVE `enhance`** | Zero-Copy **MetalFX 4K** + **3D LUT `kodak2383` (`MTLTexture3D`)** + **ACES Filmic** + **CAS** + **Bloom** + VideoToolbox | **`4.95 s`** | **`36.3 FPS`** (`27.53 ms/frame`) | `7.57 MB` |
| **SVE `turbo --workers 4`** | 4 workers parallèles MetalFX 4K + 3D LUT `kodak2383` + assemblage passthrough sans perte | **`5.07 s`** | **`35.5 FPS`** (`28.19 ms/frame`) | `6.76 MB` (`3840x2160 @ 60/1`) |
| **SVE `automaster`** | `[1/2]` Débruitage Temporel ML (`VTTemporalNoiseFilter`) → `[2/2]` MetalFX 4K + LUT `tealorange` + ACES + CAS + Bloom | **`9.49 s`** | **`44.3 FPS`** (stage 1) / **`33.7 FPS`** (stage 2) | `8.84 MB` |

## Autres mesures vérifiées sur Apple M4

| Commande | Détail | Résultat mesuré |
| :--- | :--- | :--- |
| `sve sim --mode caustics --res 1080p --fps 60 --dur 3` | Génération GPU temps réel + HEVC | `180 frames` en **`2.76 s`** (**`65.2 FPS`**, `15.34 ms/frame`, `4.14 MB`) |
| `sve master-audio` | Mastering offline `AVAudioEngine` + EQ 3 bandes | **`0.015 s`** (`15 ms`) |
| `sve assemble` (`cymatics` audio-réactif FFT + titre + audio) | `1920x1080 @ 60fps` | `180 frames` en `10.07 s` (`17.9 FPS`, `5.49 MB`) |
| `sve cut --start 0.73 --end 2.41` | Smart Cut natif (`AVFoundation` + VideoToolbox + Passthrough) | Durée vérifiée **`1.680000 s`** exacte (`0.000 ms` de dérive) |
| `sve stream --mode caustics --res 720p --fps 60 --dur 2` | `VTCompressionSession` + `Network.framework` (`NWListener`) | `120 paquets H.264` (`0.78 MB`) en `2.00 s` (**`59.9 FPS`**) |
| `sve interpolate --factor 2` (`720p @ 30fps → 60fps`) | `VTFrameRateConversion` (Optical-Flow ML) | `119 frames` en `36.75 s` (`3.2 FPS`, sortie `1280x720 @ 60/1`) |
| `sve superres --scale 2` (`720p → 1080p`) | `VTLowLatencySuperResolutionScaler` | `60 frames` en `11.51 s` (`5.2 FPS`, sortie `1920x1080 @ 30/1`) |
| `sve smartcrop` (`16:9 → 9:16`) | `Vision` Neural Engine tracking | `120 frames`, sortie `1080x1920` |

## Micro-benchmarks bas niveau C++20 (`-O3 -mcpu=apple-m4`) & ARM64 NEON (`sve neon-bench`)

| Noyau bas niveau (`SVECoreCPP`) | Résultat mesuré sur Apple M4 |
| :--- | :---: |
| **Lock-Free SPSC Ring Buffer (`std::atomic`, aligné 64 octets)** | **`160.5 M ops/sec`** (5M paires push+pop) |
| **ARM64 NEON 4K Y-Plane SAD (`vabdq_u8`, `3840×2160`)** | **`656 FPS`** (`10.9 GB/s`) |
| **ARM64 NEON 4K Luma Stats (mean/min/max, `3840×2160`)** | **`687 FPS`** |

## Duel sur vraie vidéo libre de droits (Wikimedia Commons / NOAA Domaine Public)

Source réelle : `Jellyfish- 2016 Deepwater Exploration of the Marianas.webm` (10.85 MB, domaine public NOAA, extrait 6 s / 180 frames).

| Moteur | Pipeline exécuté | Temps réel | Vitesse | Sortie |
| :--- | :--- | :---: | :---: | :--- |
| **FFmpeg 9.1** | `scale=3840:2160:flags=lanczos,unsharp=5:5:0.8,eq=contrast=1.08:saturation=1.12` + `hevc_videotoolbox` | `28.28 s` (`user 14.75s`, `sys 0.73s`) | `6.4 FPS` | `ff_jelly_4k.mp4` |
| **SVE `enhance`** | Zero-Copy **MetalFX 4K** + **3D LUT `tealorange`** + **ACES** + **CAS** + VideoToolbox | **`14.65 s`** | **`12.3 FPS`** (`×1.93` plus rapide) | `7.25 MB` |
| **SVE `auto-grade`** | Analyse **Vision Neural Engine + ARM64 NEON** (`luma=21.7/255 → +0.69 EV, sat 1.14×, LUT cyberneon`) | **`7.99 s`** | **`22.5 FPS`** | `4.42 MB` |

## Reproduire le benchmark vous-même

```bash
cd silicon-video-engine
swift build -c release
.build/release/sve info
.build/release/sve sim --mode caustics --res 1080p --fps 60 --dur 3 --codec hevc --out bench_src.mp4
/usr/bin/time -p ffmpeg -y -v error -i bench_src.mp4 -vf "scale=3840:2160:flags=lanczos,unsharp=5:5:0.8,eq=contrast=1.08:saturation=1.1" -c:v hevc_videotoolbox -b:v 30M ff_4k.mp4
.build/release/sve enhance --in bench_src.mp4 --out sve_4k.mp4 --res 4k --lut kodak2383 --sharpen 0.45 --bloom 0.15
.build/release/sve turbo --in bench_src.mp4 --out sve_turbo_4k.mp4 --workers 4 --res 4k --lut kodak2383
.build/release/sve automaster --in bench_src.mp4 --out sve_automaster_4k.mp4 --lut tealorange --denoise 0.5
```
