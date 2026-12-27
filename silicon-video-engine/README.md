# Silicon Video Engine (`sve`)

Moteur vidéo natif **100 % Apple Silicon (M1–M4, optimisé M4)** écrit en **Swift 6 + Metal 3 + MetalFX + VideoToolbox (`VTFrameProcessor` ML) + AVFoundation + CoreMedia + Accelerate + ScreenCaptureKit + Vision + Speech + Network.framework** — **zéro appel externe à `ffmpeg` ou `ffprobe`**.

> Voir les preuves complètes et les sorties brutes chronométrées sur Apple M4 dans [BENCHMARKS.md](BENCHMARKS.md).

---

## Benchmarks réels sur Apple M4 (`1080p60 → 4K60 HEVC`, 180 frames)

| Moteur | Pipeline exécuté | Temps réel | Vitesse |
| :--- | :--- | :---: | :---: |
| **FFmpeg 9.1** | `lanczos` 4K + `unsharp` + `eq` + `hevc_videotoolbox` | `8.09 s` | `22.2 FPS` |
| **SVE `enhance`** | Zero-Copy **MetalFX 4K** + **3D LUT `kodak2383`** + **ACES Filmic** + **CAS** + **Bloom** | **`4.95 s`** | **`36.3 FPS`** (`+63 %`) |
| **SVE `turbo --workers 4`** | 4 workers parallèles MetalFX 4K + 3D LUT + assemblage passthrough | **`5.07 s`** | **`35.5 FPS`** (`3840x2160 @ 60/1`) |
| **SVE `automaster`** | **Débruitage Temporel ML** (`44.3 FPS`) → **MetalFX 4K + LUT + ACES + CAS + Bloom** (`33.7 FPS`) | **`9.49 s`** | **2 passes matérielles** |

---

## Architecture & Modules (`Sources/SiliconVideoEngine/`)

- **`HardwareProfiler.swift`** : Détection du SoC (M1–M4), cœurs, mémoire unifiée, Dynamic Caching, décodage matériel AV1, encodage HEVC/ProRes et accélérateurs ML `VTFrameProcessor`.
- **`MetalShaders.swift` & `MetalProcessor.swift`** : Pipeline **Zero-Copy** (`CVMetalTextureCache` + `IOSurface`), upscaler matériel **`MTLFXSpatialScaler` en cache**, **3D LUT `.cube` (`MTLTextureType.type3D`)**, **CAS Sharpen**, **ACES Filmic Tone Mapping**, Bloom GPU, Débruitage bilatéral, transitions GPU (`crossfade`, `zoomBlur`, `softWipe`, `rgbGlitch`), et 5 simulations temps réel (`nebula`, `caustics`, `quantum`, `raymarch` 3D SDF, `cymatics` audio-réactif).
- **`LUT3DEngine.swift`** : Chargeur de fichiers `.cube` (DaVinci Resolve) et presets cinéma intégrés (`kodak2383`, `tealorange`, `cyberneon`, `noir`).
- **`AppleNeuralVideoProcessor.swift`** : Accès direct aux 4 processeurs matériels ML VideoToolbox :
  - `VTFrameRateConversionConfiguration` (interpolation Optical-Flow jusqu'en 8K)
  - `VTLowLatencySuperResolutionScalerConfiguration` (Super-Résolution ML)
  - `VTMotionBlurConfiguration` (Motion Blur cinéma par Optical Flow)
  - `VTTemporalNoiseFilterConfiguration` (Débruitage Temporel multi-frames)
- **`VideoToolboxEngine.swift`** : Encodage/décodage matériel (`h264`, `hevc`, `hevc10`, `prores422`) avec quad-buffering asynchrone et entrelacement audio/vidéo concurrent.
- **`ParallelChunkEngine.swift`** : Transcodeur parallèle multi-moteurs (`sve turbo`) découpant la vidéo en chunks traités simultanément puis réassemblés sans perte (`AVAssetExportPresetPassthrough`).
- **`SmartCutEngine.swift`** : Découpage **Smart Cut** 100 % natif (inspection des keyframes CoreMedia, ré-encodage VideoToolbox uniquement sur la bordure de GOP, passthrough sans perte à l'intérieur) + détection de scènes vectorisée **`Accelerate vDSP`**.
- **`TimelineAssemblyEngine.swift`** : Assemblage multi-pistes **Vidéo + Images + Simulations audio-réactives + Titres vectoriels 4K (`CoreText`) + Mixage audio (`AVMutableAudioMix` avec fondus)** via JSON ou CLI.
- **`AudioEnginePro.swift`** : Analyse spectrale FFT temps réel (`vDSP_fft_zrip` basses/aigus) et mastering audio hors-ligne 3 bandes (`AVAudioEngine` + `AVAudioUnitEQ`).
- **`ScreenCaptureEngine.swift`** : Capture écran Retina 60 FPS (`ScreenCaptureKit`) avec amélioration Metal optionnelle en direct.
- **`LiveStreamEngine.swift`** : Streaming matériel H.264 temps réel (`VTCompressionSession` + `Network.framework` `NWListener`).
- **`SmartCropAndSpeech.swift`** : Recadrage automatique `16:9 → 9:16` par suivi de saillance (`Vision` Neural Engine) et sous-titres `.srt` sur appareil (`Speech`).
- **`AppleLLMEngine.swift`** : LLM **Apple `FoundationModels` sur appareil** (zéro clé API, zéro serveur) pour résumer (`summary`), chapitrer (`chapters`), générer titre/description/hashtags (`meta`), traduire des `.srt` (`translate`), planifier (`ai --task edit`) et **exécuter automatiquement** (`ai-auto`) un montage en langage naturel.
- **`StudioWowEngine.swift`** : Générateur 1-clic **`sve shorts`** (`16:9 → 9:16` + débruitage ML + sous-titres GPU + 3D LUT + métadonnées IA), incrustation GPU **`sve burn-subs`** (pastilles `CoreText` animées sur Metal 3), et suppression automatique des silences **`sve autocut-silence`** (`Accelerate vDSP`).
- **`MagicFeaturesEngine.swift`** : Détourage cinéma sans fond vert **`sve bg-remove`** (`Vision` Neural Engine + bokeh / fond vert / shaders 3D), auto-clipper **`sve highlights`** (`Accelerate vDSP`), et dossier magique automatique **`sve watch`**.
- **`VirtualCamera/`** : Blueprint **`CoreMediaIO`** System Extension pour caméra virtuelle macOS.
- **`TerminalUI.swift`** : Interface terminal colorée ANSI (bannières, encadrés, badges d’état, barres de progression en direct avec FPS).
- **`NativeMediaFetchEngine.swift`** : Téléchargement réseau natif `URLSession` HTTP/3 multi-connexions et flux HLS (`.m3u8`) en parallèle avec sélection automatique de la meilleure qualité.

---

## Démarrage ultra-simple (5 commandes à retenir)

```bash
cd silicon-video-engine
swift build -c release

# 1. Menu interactif coloré (le plus facile — flèches du clavier)
brew install gum && ./sve-menu.sh

# 2. Parler directement à Apple Intelligence dans le Terminal (local, gratuit)
.build/release/sve ask "Explique-moi c'est quoi HDR en 2 phrases"
.build/release/sve chat

# 3. Sublimer une vidéo en 4K (Débruitage ML + MetalFX 4K + Look Cinéma)
.build/release/sve automaster --in ma_video.mp4 --out master_4k.mp4

# 4. Transformer une vidéo en Short/Reel 9:16 avec sous-titres & titre IA
.build/release/sve shorts --in ma_video.mp4 --out short.mp4 --meta

# 5. Voir les infos & vitesses de ton Mac M1–M4
.build/release/sve info
```

## Toutes les commandes avancées

```bash
# Profil matériel & capacités ML M4
.build/release/sve info

# Pipeline 1-clic Studio (Débruitage Temporel ML + MetalFX 4K + 3D LUT + ACES + CAS + Bloom)
.build/release/sve automaster --in raw.mp4 --out master_4k.mp4 --lut tealorange --denoise 0.5 --res 4k

# Upscaling MetalFX 4K + 3D LUT cinéma
.build/release/sve enhance --in input.mp4 --out output_4k.mp4 --res 4k --lut kodak2383 --sharpen 0.45 --bloom 0.15

# Mode Turbo parallèle 4x
.build/release/sve turbo --in input.mp4 --out turbo_4k.mp4 --workers 4 --res 4k --lut kodak2383

# Interpolation ML 30 -> 60 FPS / ralenti fluide, Super-Résolution ML, Motion Blur ML, Débruitage Temporel ML
.build/release/sve interpolate --in video.mp4 --out smooth_60fps.mp4 --factor 2
.build/release/sve superres --in video_720p.mp4 --out video_ml.mp4 --scale 2
.build/release/sve motionblur --in video.mp4 --out cinema.mp4 --strength 55
.build/release/sve denoise-ml --in noisy.mp4 --out clean.mp4 --strength 0.65

# Mastering audio & assemblage complet Son + Image + Vidéo + Simulation FFT + Titre 4K
.build/release/sve master-audio --in voix.aiff --out voix_master.m4a --bass 3.5 --presence 2.5 --air 2.0
.build/release/sve assemble --sim cymatics --audio voix_master.m4a --title "STUDIO M4" --res 1080p --fps 60 --dur 10 --out film.mp4

# Découpage Smart Cut natif, SmartCrop 9:16, Sous-titres IA, Capture 60 FPS & Live Stream
.build/release/sve cut --in film.mp4 --out clip.mp4 --start 0.73 --end 2.41
.build/release/sve scenes --in film.mp4 --threshold 0.20
.build/release/sve beats --in film.mp4 --db -12.0
.build/release/sve smartcrop --in film.mp4 --out vertical_9_16.mp4
.build/release/sve captions --in film.mp4 --out subs.srt --locale fr-FR

# Assistant LLM Apple FoundationModels sur appareil (zéro API, zéro cloud)
.build/release/sve ai --task summary --in subs.srt --lang French
.build/release/sve ai --task chapters --in subs.srt --lang French
.build/release/sve ai --task meta --in subs.srt --lang French
.build/release/sve ai --task translate --in subs.srt --lang English --out subs_en.srt
.build/release/sve ai --task edit --in raw.mp4 --out out_4k.mp4 --prompt "applique kodak 2383 avec débruitage et exporte en 4k"
.build/release/sve ai-auto --in raw.mp4 --out out_4k.mp4 --prompt "ameliore en 1080p avec un look kodak 2383" --yes

# Mode 1-clic Viral Reel 9:16, sous-titres GPU animés & suppression auto des silences
.build/release/sve shorts --in landscape.mp4 --out viral_9_16.mp4 --lut tealorange --denoise 0.4 --meta
.build/release/sve burn-subs --in video.mp4 --srt subs.srt --out video_subs.mp4 --lut tealorange
.build/release/sve autocut-silence --in podcast.mp4 --out tight.mp4 --db -35 --min-silence 0.45

# Détourage magique sans fond vert, Auto-Clipper & Dossier magique
.build/release/sve bg-remove --in video.mp4 --out bokeh.mp4 --bg bokeh
.build/release/sve highlights --in long.mp4 --out clips_dir --count 3 --dur 15
.build/release/sve watch --in ~/Movies/SVE-Drop --out ~/Movies/SVE-Ready --preset automaster --lut tealorange
.build/release/sve capture --out ecran.mp4 --dur 10 --fps 60 --enhance
.build/release/sve stream --mode raymarch --res 720p --fps 60 --dur 30 --port 8787

# Téléchargement HTTP/3 & HLS parallèle + upscale 4K optionnel
.build/release/sve fetch --url "https://..." --out video.mp4 --workers 8 --enhance-4k
```

---

## Prérequis

- macOS 14+ (Apple Silicon M1 / M2 / M3 / M4)
- Swift 6 (Command Line Tools ou Xcode)
- `VTFrameRateConversion` / `VTMotionBlur` : macOS 15.4+
- `VTLowLatencySuperResolutionScaler` / `VTTemporalNoiseFilter` : macOS 26.0+
- *(Optionnel)* [`charmbracelet/gum`](https://github.com/charmbracelet/gum) (`brew install gum`) pour le menu interactif `./sve-menu.sh`

## Licences tierces & Crédits

- Menu interactif optionnel [`sve-menu.sh`](sve-menu.sh) : utilise [`charmbracelet/gum`](https://github.com/charmbracelet/gum) — **Licence MIT** (© Charmbracelet, Inc.). Sans `gum`, `sve` fonctionne entièrement avec son interface terminal ANSI native intégrée (`TerminalUI.swift`).
