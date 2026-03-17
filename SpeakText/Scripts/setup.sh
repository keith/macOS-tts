#!/bin/bash
set -e

echo "=== SpeakText Local Model Setup ==="
echo ""
echo "This script helps install Python dependencies for local AI TTS models."
echo "You can install one or more models depending on your needs."
echo ""

# Check Python
if ! command -v python3 &> /dev/null; then
    echo "ERROR: python3 not found. Install Python 3 first:"
    echo "  brew install python3"
    exit 1
fi

PYTHON=$(command -v python3)
echo "Using Python: $PYTHON"
echo "Python version: $($PYTHON --version)"
echo ""

echo "Available models:"
echo "  1) kokoro     - Kokoro 82M (best quality/speed ratio, recommended)"
echo "  2) piper      - Piper TTS (fastest, lightweight)"
echo "  3) bark       - Bark by Suno (most expressive, slowest)"
echo "  4) f5tts      - F5-TTS via MLX (high quality, Apple Silicon optimized)"
echo "  5) outetts    - OuteTTS (LLM-based TTS)"
echo "  6) cosyvoice  - CosyVoice by Qwen/Alibaba (multilingual)"
echo "  7) melo       - MeloTTS (efficient multilingual)"
echo "  8) all        - Install all models"
echo ""

read -rp "Which models to install? (comma-separated numbers, e.g. 1,2): " choices

install_kokoro() {
    echo "--- Installing Kokoro ---"
    $PYTHON -m pip install kokoro-onnx soundfile numpy
}

install_piper() {
    echo "--- Installing Piper ---"
    $PYTHON -m pip install piper-tts
}

install_bark() {
    echo "--- Installing Bark ---"
    $PYTHON -m pip install suno-bark scipy numpy
}

install_f5tts() {
    echo "--- Installing F5-TTS (MLX) ---"
    $PYTHON -m pip install f5-tts-mlx
}

install_outetts() {
    echo "--- Installing OuteTTS ---"
    $PYTHON -m pip install outetts
}

install_cosyvoice() {
    echo "--- Installing CosyVoice ---"
    $PYTHON -m pip install cosyvoice torch torchaudio
}

install_melo() {
    echo "--- Installing MeloTTS ---"
    $PYTHON -m pip install melotts
}

IFS=',' read -ra SELECTED <<< "$choices"
for choice in "${SELECTED[@]}"; do
    choice=$(echo "$choice" | tr -d ' ')
    case "$choice" in
        1) install_kokoro ;;
        2) install_piper ;;
        3) install_bark ;;
        4) install_f5tts ;;
        5) install_outetts ;;
        6) install_cosyvoice ;;
        7) install_melo ;;
        8)
            install_kokoro
            install_piper
            install_bark
            install_f5tts
            install_outetts
            install_cosyvoice
            install_melo
            ;;
        *) echo "Unknown choice: $choice" ;;
    esac
done

echo ""
echo "=== Setup complete ==="
echo "You can verify installed models by running:"
echo "  python3 Scripts/tts_generate.py --check"
