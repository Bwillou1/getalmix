#!/usr/bin/env bash
# ==============================================================================
#  Silicon Video Engine (SVE) — Interactive Studio Terminal Menu
#  Powered optionally by Charmbracelet Gum (https://github.com/charmbracelet/gum)
#  Charmbracelet Gum is licensed under the MIT License.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SVE="$SCRIPT_DIR/.build/release/sve"

if [[ ! -x "$SVE" ]]; then
  echo "Building Silicon Video Engine (release)..."
  (cd "$SCRIPT_DIR" && swift build -c release)
fi

run_with_gum() {
  clear
  gum style \
    --foreground 51 --border-foreground 141 --border double \
    --align center --width 66 --margin "1 2" --padding "1 2" \
    "⚡ SILICON VIDEO ENGINE (SVE)" \
    "Apple Silicon M1–M4 Native Video & AI Studio" \
    "Metal 3 • MetalFX • VideoToolbox ML • FoundationModels"

  while true; do
    CHOICE=$(gum choose \
      --cursor "▸ " \
      --cursor.foreground 212 \
      --selected.foreground 51 \
      --header "Choose a Studio Action:" \
      "🎬 AutoMaster 4K (ML Denoise + MetalFX + 3D LUT)" \
      "📱 Viral Shorts 9:16 (SmartCrop + Subs + LUT + AI Meta)" \
      "✨ Enhance 4K (MetalFX + 3D LUT + Bloom + ACES)" \
      "⚡ Turbo Parallel 4x (Multi-Engine GOP Chunk)" \
      "🤖 AI-Auto (Prompt → Execute via Apple FoundationModels)" \
      "🧠 AI Summary / Chapters / Meta / Translate" \
      "✂️  AutoCut Silence (Accelerate vDSP)" \
      "💬 Burn Animated Subtitles (Metal 3 + CoreText)" \
      "🎞️  ML Frame Interpolation (30 → 60/120 FPS)" \
      "🔍 ML Super-Resolution (Neural Engine)" \
      "📡 Live Stream H.264 Hardware (Network.framework)" \
      "🖥️  Capture Screen 60 FPS (ScreenCaptureKit)" \
      "📊 Hardware Info (sve info)" \
      "🚪 Exit")

    case "$CHOICE" in
      "🎬 AutoMaster 4K"*)
        IN=$(gum input --placeholder "Input video path (e.g. input.mp4)")
        OUT=$(gum input --value "master_4k.mp4" --placeholder "Output path")
        LUT=$(gum choose --header "Cinema 3D LUT:" "kodak2383" "tealorange" "cyberneon" "noir")
        DN=$(gum input --value "0.5" --placeholder "ML Denoise strength (0.0 - 1.0)")
        gum spin --spinner dot --title "Running AutoMaster 4K on M4..." -- \
          "$SVE" automaster --in "$IN" --out "$OUT" --lut "$LUT" --denoise "$DN" --res 4k
        gum style --foreground 84 "✓ Done → $OUT"
        ;;
      "📱 Viral Shorts 9:16"*)
        IN=$(gum input --placeholder "Landscape 16:9 video path")
        OUT=$(gum input --value "reel_9_16.mp4" --placeholder "Output vertical MP4")
        LUT=$(gum choose --header "Cinema 3D LUT:" "tealorange" "kodak2383" "cyberneon" "noir")
        META=""
        if gum confirm "Generate AI Title, Description & Hashtags?"; then META="--meta"; fi
        "$SVE" shorts --in "$IN" --out "$OUT" --lut "$LUT" $META
        ;;
      "✨ Enhance 4K"*)
        IN=$(gum input --placeholder "Input video path")
        OUT=$(gum input --value "enhanced_4k.mp4" --placeholder "Output path")
        LUT=$(gum choose --header "Cinema 3D LUT:" "kodak2383" "tealorange" "cyberneon" "noir")
        "$SVE" enhance --in "$IN" --out "$OUT" --res 4k --lut "$LUT" --sharpen 0.45 --bloom 0.15
        ;;
      "⚡ Turbo Parallel 4x"*)
        IN=$(gum input --placeholder "Input video path")
        OUT=$(gum input --value "turbo_4k.mp4" --placeholder "Output path")
        WORKERS=$(gum choose --header "Parallel workers:" "4" "6" "8" "2")
        "$SVE" turbo --in "$IN" --out "$OUT" --workers "$WORKERS" --res 4k --lut kodak2383
        ;;
      "🤖 AI-Auto"*)
        IN=$(gum input --placeholder "Input video path")
        OUT=$(gum input --value "ai_out.mp4" --placeholder "Output path")
        PROMPT=$(gum input --placeholder "Describe what you want (e.g. look kodak 2383 en 4k)")
        "$SVE" ai-auto --in "$IN" --out "$OUT" --prompt "$PROMPT"
        ;;
      "🧠 AI Summary"* )
        TASK=$(gum choose --header "AI Task:" "summary" "chapters" "meta" "translate")
        IN=$(gum input --placeholder "Input .srt / .txt / video.mp4")
        LANG=$(gum input --value "French" --placeholder "Target language")
        "$SVE" ai --task "$TASK" --in "$IN" --lang "$LANG"
        ;;
      "✂️  AutoCut Silence"*)
        IN=$(gum input --placeholder "Input video path")
        OUT=$(gum input --value "tight.mp4" --placeholder "Output path")
        DB=$(gum input --value "-35" --placeholder "Silence threshold (dBFS)")
        "$SVE" autocut-silence --in "$IN" --out "$OUT" --db "$DB"
        ;;
      "💬 Burn Animated Subtitles"*)
        IN=$(gum input --placeholder "Input video path")
        SRT=$(gum input --placeholder "Input .srt file")
        OUT=$(gum input --value "subtitled.mp4" --placeholder "Output path")
        LUT=$(gum choose --header "Cinema 3D LUT:" "tealorange" "kodak2383" "cyberneon" "noir")
        "$SVE" burn-subs --in "$IN" --srt "$SRT" --out "$OUT" --lut "$LUT"
        ;;
      "🎞️  ML Frame Interpolation"*)
        IN=$(gum input --placeholder "Input video path")
        OUT=$(gum input --value "smooth_60fps.mp4" --placeholder "Output path")
        FACTOR=$(gum choose --header "Multiplier:" "2" "4")
        "$SVE" interpolate --in "$IN" --out "$OUT" --factor "$FACTOR"
        ;;
      "🔍 ML Super-Resolution"*)
        IN=$(gum input --placeholder "Input video path")
        OUT=$(gum input --value "superres.mp4" --placeholder "Output path")
        "$SVE" superres --in "$IN" --out "$OUT" --scale 2
        ;;
      "📡 Live Stream H.264 Hardware"*)
        MODE=$(gum choose --header "Shader Mode:" "raymarch" "caustics" "nebula" "quantum" "cymatics")
        DUR=$(gum input --value "30" --placeholder "Duration (seconds)")
        PORT=$(gum input --value "8787" --placeholder "TCP port")
        "$SVE" stream --mode "$MODE" --res 720p --fps 60 --dur "$DUR" --port "$PORT"
        ;;
      "🖥️  Capture Screen 60 FPS"*)
        OUT=$(gum input --value "screen_60fps.mp4" --placeholder "Output path")
        DUR=$(gum input --value "5" --placeholder "Duration (seconds)")
        "$SVE" capture --out "$OUT" --dur "$DUR" --fps 60 --enhance
        ;;
      "📊 Hardware Info"*)
        "$SVE" info
        ;;
      "🚪 Exit"|"")
        gum style --foreground 141 "Bye!"
        exit 0
        ;;
    esac

    echo ""
    gum confirm "Run another action?" || exit 0
  done
}

if command -v gum >/dev/null 2>&1; then
  run_with_gum
else
  "$SVE" help
  echo ""
  echo "Tip: install Charmbracelet Gum (MIT License) for the interactive arrow-key studio menu:"
  echo "     brew install gum && ./sve-menu.sh"
fi
