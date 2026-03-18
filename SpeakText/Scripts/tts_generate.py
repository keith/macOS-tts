#!/usr/bin/env python3
"""
Local TTS inference script for SpeakText.
Accepts JSON on stdin, generates audio, writes WAV to a temp file,
prints the output file path to stdout.

Input JSON:
{
    "text": "Hello world",
    "model": "kokoro",
    "speed": 1.0,
    "quality": 0.5,
    "voice": "default",
    "output": "/tmp/speaktext_output.wav"
}

Output: Prints the output WAV path on success, or "ERROR: ..." on failure.
"""

import json
import sys
import os
import tempfile
import importlib


def check_available():
    """Print available models as JSON and exit."""
    available = {}
    models = {
        "kokoro": "kokoro_onnx",
        "piper": "piper",
        "bark": "bark",
        "f5tts": "f5_tts_mlx",
        "outetts": "outetts",
        "cosyvoice": "cosyvoice",
        "melo": "melotts",
    }
    for name, module in models.items():
        try:
            importlib.import_module(module.split(".")[0])
            available[name] = True
        except ImportError:
            available[name] = False
    print(json.dumps(available))
    sys.exit(0)


def generate_kokoro(text: str, output: str, speed: float, voice: str, models_dir: str = ""):
    from kokoro_onnx import Kokoro
    import soundfile as sf
    import numpy as np

    model_path = os.path.join(models_dir, "kokoro-v0_19.onnx") if models_dir else "kokoro-v0_19.onnx"
    voices_path = os.path.join(models_dir, "voices.bin") if models_dir else "voices.bin"

    if not os.path.isfile(voices_path):
        raise FileNotFoundError(
            f"Voices file not found at {voices_path}\n"
            "You can download the voices file using the following command:\n"
            "wget https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin"
        )

    kokoro = Kokoro(model_path, voices_path)
    voice_name = voice if voice != "default" else "af_bella"
    samples, sample_rate = kokoro.create(text, voice=voice_name, speed=speed)
    sf.write(output, samples, sample_rate)


def generate_piper(text: str, output: str, speed: float, voice: str, models_dir: str = ""):
    import wave
    from piper import PiperVoice

    voice_name = voice if voice != "default" else "en_US-lessac-medium"
    piper_voice = PiperVoice.load(voice_name)

    with wave.open(output, "wb") as wav_file:
        piper_voice.synthesize(text, wav_file, length_scale=1.0 / max(speed, 0.1))


def generate_bark(text: str, output: str, speed: float, voice: str, models_dir: str = ""):
    from bark import SAMPLE_RATE, generate_audio, preload_models
    from scipy.io.wavfile import write as write_wav
    import numpy as np

    preload_models()

    speaker = voice if voice != "default" else "v2/en_speaker_6"
    audio_array = generate_audio(text, history_prompt=speaker)
    audio_array = np.int16(audio_array * 32767)
    write_wav(output, SAMPLE_RATE, audio_array)


def generate_f5tts(text: str, output: str, speed: float, voice: str, models_dir: str = ""):
    from f5_tts_mlx import generate as f5_generate

    f5_generate(text=text, output=output, speed=speed)


def generate_outetts(text: str, output: str, speed: float, voice: str, models_dir: str = ""):
    import outetts

    interface = outetts.InterfaceGGUF(
        model_version="0.3",
        backend="llama-cpp-python",
    )
    speaker = interface.load_default_speaker(name="en_male_1" if voice == "default" else voice)
    gen = interface.generate(text=text, speaker=speaker, temperature=0.1, max_length=4096)
    gen.save(output)


def generate_cosyvoice(text: str, output: str, speed: float, voice: str, models_dir: str = ""):
    from cosyvoice import CosyVoice
    import torchaudio

    model = CosyVoice("CosyVoice-300M-SFT")
    speech_type = voice if voice != "default" else "English Female"
    result = model.inference_sft(text, speech_type)
    torchaudio.save(output, result["tts_speech"], 22050)


def generate_melo(text: str, output: str, speed: float, voice: str, models_dir: str = ""):
    from melotts.api import TTS as MeloTTS

    model = MeloTTS(language="EN")
    speaker_ids = model.hps.data.spk2id
    speaker = list(speaker_ids.keys())[0] if voice == "default" else voice
    model.tts_to_file(text, speaker_ids[speaker], output, speed=speed)


GENERATORS = {
    "kokoro": generate_kokoro,
    "piper": generate_piper,
    "bark": generate_bark,
    "f5tts": generate_f5tts,
    "outetts": generate_outetts,
    "cosyvoice": generate_cosyvoice,
    "melo": generate_melo,
}


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "--check":
        check_available()
        return

    try:
        request = json.loads(sys.stdin.read())
    except json.JSONDecodeError as e:
        print(f"ERROR: Invalid JSON input: {e}", file=sys.stdout)
        sys.exit(1)

    text = request.get("text", "")
    model = request.get("model", "kokoro")
    speed = request.get("speed", 1.0)
    quality = request.get("quality", 0.5)
    voice = request.get("voice", "default")
    output = request.get("output", "")

    if not text:
        print("ERROR: No text provided")
        sys.exit(1)

    models_dir = request.get("models_dir", "")

    if not output:
        fd, output = tempfile.mkstemp(suffix=".wav", prefix="speaktext_")
        os.close(fd)

    if model not in GENERATORS:
        print(f"ERROR: Unknown model '{model}'. Available: {list(GENERATORS.keys())}")
        sys.exit(1)

    try:
        GENERATORS[model](text, output, speed, voice, models_dir=models_dir)
        print(output)
    except ImportError as e:
        print(f"ERROR: Model '{model}' not installed. {e}")
        sys.exit(1)
    except Exception as e:
        print(f"ERROR: Generation failed: {e}")
        sys.exit(1)


if __name__ == "__main__":
    main()
