#!/usr/bin/env python3
"""SpeakText's text-to-speech backend.

Run by the app with each engine's own Python venv. Modes:

  speaktext_tts.py --serve        Long-running worker (what the app uses). Keeps
                                  models loaded, splits text into sentences and
                                  streams one audio file per sentence, with a
                                  per-sentence audio cache. JSON lines protocol:
                                  requests on stdin, events on stdout.
  speaktext_tts.py --check MODEL  Prints "true" if MODEL's package imports.
  speaktext_tts.py < request.json One-shot generation (debugging), prints the
                                  output path.

Source of truth for the script embedded in the app. After editing, run
`python3 SpeakText/scripts/embed_python.py` to regenerate EmbeddedScript.swift.
"""
import contextlib
import hashlib
import importlib
import json
import os
import queue
import sys
import tempfile
import threading
import time
import traceback

# Bump when generated audio or timings change, to invalidate the audio cache.
SCRIPT_VERSION = 3


def _log(msg):
    print(msg, file=sys.stderr, flush=True)


def _quiet_stdout():
    # The app reads results from stdout, so anything a library prints there
    # would corrupt them. Send it to stderr instead.
    return contextlib.redirect_stdout(sys.stderr)


def _pick_voice(voice, choices, fallback):
    if voice and voice != "default" and voice in choices:
        return voice
    if voice and voice != "default":
        _log(f"Voice '{voice}' is not available for this model, using '{fallback}'")
    return fallback


def _write_wav(output, samples, sample_rate):
    """Write mono float samples as 16-bit PCM WAV (stdlib only, plus numpy)."""
    import wave

    import numpy as np

    audio = np.clip(np.asarray(samples, dtype=np.float32).reshape(-1), -1.0, 1.0)
    with wave.open(output, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(int(sample_rate))
        w.writeframes((audio * 32767).astype("<i2").tobytes())


def _u16(text, i):
    """UTF-16 offset (NSRange units) of code point offset i in text."""
    return len(text[:i].encode("utf-16-le")) // 2


# Loaded models, one per engine, kept between requests so only the first
# request pays the load time. Switching an engine's variant (e.g. Qwen3 0.6B
# to 1.7B) replaces the old one to bound memory.
_MODELS = {}


def _cached_model(engine, key, load):
    entry = _MODELS.get(engine)
    if entry is None or entry[0] != key:
        _MODELS.pop(engine, None)
        _MODELS[engine] = (key, load())
    return _MODELS[engine][1]


# ---- Word timings (for highlighting the word being spoken) ----------------
#
# Timings are lists of {"loc", "len", "start", "end"}: loc/len in UTF-16 units
# (NSRange) of the spoken text, start/end in seconds. Kokoro reports exact
# timings; for other engines they are estimated from the text and the audio's
# pauses.

_WT_CLOSERS = ")]}'" + chr(34) + "”’»"
_WT_PUNCT = set(".,!?;:—…()“”'" + chr(34))
_WT_PAUSE = {0: 0.0, 1: 1.0, 2: 2.0}  # in syllable units; tuned on real audio

def _wt_spans(text):
    spans, i, n = [], 0, len(text)
    while i < n:
        if text[i].isspace():
            i += 1
            continue
        j = i
        while j < n and not text[j].isspace():
            j += 1
        spans.append((i, j))
        i = j
    return spans

def _wt_spoken_words(text):
    # Tokens that are spoken: skip tags like [laugh], <sigh>, [S1] and bare punctuation.
    out = []
    for a, b in _wt_spans(text):
        tok = text[a:b]
        if (tok[:1] == "[" and tok[-1:] == "]") or (tok[:1] == "<" and tok[-1:] == ">"):
            continue
        if any(c.isalnum() for c in tok):
            out.append((a, b))
    return out

def _wt_syllables(tok):
    w = "".join(c for c in tok.lower() if c.isalpha())
    n, prev = 0, False
    for c in w:
        v = c in "aeiouy"
        if v and not prev:
            n += 1
        prev = v
    if w.endswith("e") and n > 1 and not w.endswith(("le", "ee")):
        n -= 1
    return max(1, n) if w else 0

def _wt_weight(tok):
    return 0.5 + _wt_syllables(tok) + 1.2 * sum(c.isdigit() for c in tok)

def _wt_break(text, tok, end):
    core = tok.rstrip(_WT_CLOSERS)
    if chr(10) in text[end:end + 3] or core[-1:] in ".!?":
        return 2
    if core[-1:] in ",;:—–" or tok in ("-", "--"):
        return 1
    return 0

def _wt_load_mono(path):
    import wave
    import numpy as np
    try:
        with wave.open(path, "rb") as w:
            sr, ch, sw = w.getframerate(), w.getnchannels(), w.getsampwidth()
            raw = w.readframes(w.getnframes())
        if sw == 2:
            a = np.frombuffer(raw, "<i2").astype(np.float32) / 32768.0
        elif sw == 4:
            a = np.frombuffer(raw, "<i4").astype(np.float32) / 2147483648.0
        elif sw == 1:
            a = (np.frombuffer(raw, np.uint8).astype(np.float32) - 128.0) / 128.0
        else:
            return None, 0
        if ch > 1:
            a = a.reshape(-1, ch).mean(axis=1)
        return a, sr
    except Exception:
        try:
            import soundfile as sf
            a, sr = sf.read(path, dtype="float32", always_2d=True)
            return a.mean(axis=1), sr
        except Exception:
            return None, 0

def _wt_speech_and_pauses(audio, sr):
    # Start/end of speech and the silent gaps inside it, from a 10 ms RMS envelope.
    import numpy as np
    hop = max(1, int(sr * 0.01))
    n = len(audio) // hop
    if n < 3:
        return 0.0, len(audio) / sr, []
    rms = np.sqrt((audio[: n * hop].reshape(n, hop).astype(np.float64) ** 2).mean(axis=1))
    loud = np.percentile(rms, 95)
    if loud <= 0:
        return 0.0, len(audio) / sr, []
    voiced = rms > loud * (10 ** (-35 / 20))
    idx = np.nonzero(voiced)[0]
    if len(idx) == 0:
        return 0.0, len(audio) / sr, []
    first, last = int(idx[0]), int(idx[-1]) + 1
    pauses, run = [], None
    for f in range(first, last):
        if not voiced[f]:
            if run is None:
                run = f
        elif run is not None:
            if f - run >= 8:
                pauses.append((run * 0.01, f * 0.01))
            run = None
    return first * 0.01, last * 0.01, pauses

def _wt_estimate(text, audio_path):
    # Weight words by syllables, then anchor sentence/clause breaks to real
    # pauses in the audio so the estimate does not drift on long text.
    audio, sr = _wt_load_mono(audio_path)
    if audio is None or not sr:
        return []
    start, end, pauses = _wt_speech_and_pauses(audio, sr)
    words = []
    for a, b in _wt_spoken_words(text):
        tok = text[a:b]
        words.append({"a": a, "b": b, "w": _wt_weight(tok), "brk": _wt_break(text, tok, b)})
    if not words:
        return []
    words[-1]["brk"] = 0

    def span(i, j):
        return sum(w["w"] for w in words[i:j + 1]) + sum(_WT_PAUSE[w["brk"]] for w in words[i:j])

    def place(i, j, t0, t1):
        total = span(i, j)
        r = (t1 - t0) / total if total > 0 else 0.0
        t = t0
        for k in range(i, j + 1):
            words[k]["s"] = t
            t += words[k]["w"] * r
            words[k]["e"] = t
            if k < j:
                t += _WT_PAUSE[words[k]["brk"]] * r

    cur_i, cur_t, used = 0, start, 0
    for k in range(len(words) - 1):
        w = words[k]
        if k < cur_i or not w["brk"]:
            continue
        remaining = span(cur_i, len(words) - 1)
        rate = (end - cur_t) / remaining if remaining > 0 else 0.0
        expected = cur_t + rate * span(cur_i, k)
        seg = expected - cur_t
        tol = max(0.3, 0.35 * seg) if w["brk"] == 2 else max(0.2, 0.25 * seg)
        best = None
        for p in range(used, len(pauses)):
            ps, pe = pauses[p]
            if ps <= cur_t + 0.05:
                continue
            if ps > expected + tol:
                break
            d = abs(ps - expected)
            if d <= tol and (best is None or d < best[0]):
                best = (d, p)
        if best is not None:
            ps, pe = pauses[best[1]]
            place(cur_i, k, cur_t, ps)
            cur_i, cur_t, used = k + 1, pe, best[1] + 1
    place(cur_i, len(words) - 1, cur_t, end)
    return [(w["a"], w["b"], w["s"], w["e"]) for w in words]

def _wt_kokoro(text, tokenizer, timings, lang="en-us"):
    # Kokoro reports a duration per phoneme. Group phonemes into spoken words
    # (split at spaces), then map them back to the text's words. Numbers and
    # symbols can expand to several spoken words ("2026" -> four), so those
    # tokens are phonemized on their own to count them.
    groups, cur = [], []
    for t in timings:
        if t.phoneme == " ":
            if cur:
                groups.append((cur[0].start, cur[-1].end))
                cur = []
        elif t.phoneme not in _WT_PUNCT:
            cur.append(t)
    if cur:
        groups.append((cur[0].start, cur[-1].end))
    # Every token counts, since Kokoro also reads emoji ("waving hand") and
    # tags like [laugh]; tokens it doesn't speak (e.g. a dash) count 0.
    words, counts = [], []
    for a, b in _wt_spans(text):
        core = text[a:b].strip(".,!?;:—…()“”'’" + chr(34))
        if core and core.replace("'", "").replace("’", "").isalpha():
            n = 1
        else:
            ph = tokenizer.phonemize(text[a:b], lang)
            n = sum(1 for g in ph.split() if any(c not in _WT_PUNCT for c in g))
        if n:
            words.append((a, b))
            counts.append(n)
    if not groups or not words:
        return []
    n_groups, n_text = len(groups), sum(counts)
    if n_groups != n_text:
        _log(f"[timings] Kokoro word mapping approximate ({n_groups} spoken vs {n_text} expected)")
    out, gi = [], 0
    for (a, b), n in zip(words, counts):
        if n_groups == n_text:
            lo, hi = gi, gi + n
        else:
            lo = round(gi * n_groups / n_text)
            hi = max(lo + 1, round((gi + n) * n_groups / n_text))
        gi += n
        lo, hi = min(lo, n_groups - 1), min(hi, n_groups)
        out.append((a, b, groups[lo][0], groups[hi - 1][1]))
    return out


# ---- Engines ------------------------------------------------------------------
#
# Each generator writes `text` as speech to the WAV file `output`. It may return
# exact word timings as [(start, end, t0, t1)] (code point offsets into `text`,
# seconds); otherwise timings are estimated from the audio.


def generate_kokoro(text, output, speed, voice, models_dir="", **_):
    from kokoro_onnx import Kokoro
    import soundfile as sf

    # The "-timed" export (kokoro-onnx model-files-v1.1) reports phoneme
    # durations, which give exact word timings for highlighting.
    model_path = os.path.join(models_dir, "kokoro-v1.0-timed.onnx")
    voices_path = os.path.join(models_dir, "voices-v1.0.bin")
    kokoro = _cached_model("kokoro", model_path, lambda: Kokoro(model_path, voices_path))
    voice_name = _pick_voice(voice, kokoro.get_voices(), "af_bella")
    speed = min(max(float(speed), 0.5), 2.0)
    samples, sample_rate, timings = kokoro.create_timed(text, voice=voice_name, speed=speed)
    sf.write(output, samples, sample_rate)
    return _wt_kokoro(text, kokoro.tokenizer, timings) if timings else None


POCKET_VOICES = [
    "alba", "anna", "azelma", "charles", "cosette", "eponine", "eve",
    "fantine", "george", "jane", "javert", "jean", "marius", "mary",
    "michael", "paul", "vera", "bill_boerst", "caro_davy",
    "peter_yearsley", "stuart_bell",
]
_POCKET_STATES = {}


def generate_pockettts(text, output, speed, voice, models_dir="", **_):
    from pocket_tts import TTSModel

    name = _pick_voice(voice, POCKET_VOICES, "alba")
    with _quiet_stdout():
        model = _cached_model("pockettts", "default", lambda: (_log("[Pocket TTS] Loading model..."), TTSModel.load_model())[1])
        if name not in _POCKET_STATES:
            _log(f"[Pocket TTS] Loading voice {name}...")
            _POCKET_STATES[name] = model.get_state_for_audio_prompt(name)
        audio = model.generate_audio(_POCKET_STATES[name], text)
    _write_wav(output, audio.detach().cpu().numpy(), model.sample_rate)


SUPERTONIC_VOICES = ["F1", "F2", "F3", "F4", "F5", "M1", "M2", "M3", "M4", "M5"]
_SUPERTONIC_STYLES = {}


def generate_supertonic(text, output, speed, voice, models_dir="", quality=0.5, **_):
    from supertonic import TTS

    name = _pick_voice(voice, SUPERTONIC_VOICES, "F1")
    # More diffusion steps = better quality. Never go below 5: at 2 steps the
    # output is badly degraded (UTMOS ~1.5 vs ~4.3 at 5 steps).
    steps = 5 if quality < 0.33 else (8 if quality < 0.66 else 12)
    with _quiet_stdout():
        tts = _cached_model("supertonic", "supertonic-3", lambda: TTS(model="supertonic-3"))
        if name not in _SUPERTONIC_STYLES:
            _SUPERTONIC_STYLES[name] = tts.get_voice_style(name)
        wav, _duration = tts.synthesize(
            text, voice_style=_SUPERTONIC_STYLES[name], total_steps=steps, speed=speed, lang="en"
        )
    _write_wav(output, wav, tts.sample_rate)


def generate_qwen3tts(text, output, speed, voice, models_dir="", quality=0.5, **_):
    import numpy as np
    from mlx_audio.tts.utils import load_model

    # The quality slider picks the model size: 1.7B at the "Quality" preset, 0.6B otherwise.
    if quality >= 0.66:
        model_id = "mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-6bit"
    else:
        model_id = "mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit"
    speaker = _pick_voice(voice, ["Ryan", "Aiden", "Vivian", "Serena"], "Ryan")
    with _quiet_stdout():
        model = _cached_model("qwen3tts", model_id, lambda: (_log(f"[Qwen3-TTS] Loading {model_id}..."), load_model(model_id))[1])
        results = list(model.generate_custom_voice(text=text, speaker=speaker, language="auto"))
    if not results:
        raise RuntimeError("Qwen3-TTS produced no audio")
    audio = np.concatenate([np.array(r.audio, dtype=np.float32).reshape(-1) for r in results])
    _write_wav(output, audio, results[0].sample_rate)


def generate_kittentts(text, output, speed, voice, models_dir="", **_):
    import platform
    from kittenml import KittenTTS

    # The MLX backend runs the 1.7B model on the Apple Silicon GPU; PyTorch
    # on the CPU elsewhere (much slower than real time).
    on_apple_silicon = sys.platform == "darwin" and platform.machine() == "arm64"
    backend = "mlx" if on_apple_silicon else None
    with _quiet_stdout():
        model = _cached_model(
            "kittentts", backend,
            lambda: (_log(f"[KittenTTS] Loading KittenTTS 2 (backend={backend or 'torch'})..."),
                     KittenTTS("KittenML/kitten-tts-2", backend=backend))[1],
        )
        name = _pick_voice(voice, model.available_voices, "Bella")
        model.generate_to_file(text, output, voice=name)


def generate_selftest(text, output, speed, voice, models_dir="", **_):
    """Dependency-free test engine (a tone per word) for the app's CI self-test."""
    import math
    import struct
    import wave

    if voice == "slow":
        time.sleep(0.3)
    sr = 16000
    tone = b"".join(struct.pack("<h", int(6000 * math.sin(2 * math.pi * 440 * i / sr))) for i in range(int(sr * 0.15)))
    gap = b"\x00\x00" * int(sr * 0.05)
    frames, spans, t = [], [], 0.0
    for a, b in _wt_spoken_words(text):
        frames += [tone, gap]
        spans.append((a, b, t, t + 0.15))
        t += 0.2
    with wave.open(output, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes(b"".join(frames) or gap)
    return spans


GENERATORS = {
    "kokoro": generate_kokoro,
    "pockettts": generate_pockettts,
    "supertonic": generate_supertonic,
    "qwen3tts": generate_qwen3tts,
    "kittentts": generate_kittentts,
    "selftest": generate_selftest,
}

MODULES = {
    "kokoro": "kokoro_onnx",
    "pockettts": "pocket_tts",
    "supertonic": "supertonic",
    "qwen3tts": "mlx_audio",
    "kittentts": "kittenml",
    "selftest": "wave",
}


def check_available(model_name=None):
    names = [model_name] if model_name else list(MODULES)
    result = {}
    for name in names:
        try:
            importlib.import_module(MODULES.get(name, name))
            result[name] = True
        except Exception:
            result[name] = False
    print(("true" if result[model_name] else "false") if model_name else json.dumps(result))


# ---- Sentence chunking --------------------------------------------------------
#
# Speech is generated and played one sentence at a time, so playback starts as
# soon as the first sentence is ready, and each sentence is cached on its own.

_SENTENCE_END = ".!?…"
_CLAUSE_END = ",;:—–"
_ABBREVIATIONS = {
    "dr", "mr", "mrs", "ms", "st", "jr", "sr", "vs", "etc", "prof", "inc",
    "ltd", "co", "no", "fig", "approx", "dept", "est", "mt", "ft", "e.g", "i.e",
}


def _is_abbreviation(text, seg_start, dot):
    k = dot
    while k > seg_start and not text[k - 1].isspace():
        k -= 1
    token = text[k:dot].lstrip("([{" + chr(34) + "'“‘").lower()
    if not token:
        return False
    if token in _ABBREVIATIONS:
        return True
    if len(token) == 1 and token.isalpha():  # an initial, as in "J. Smith"
        return True
    return "." in token and all(len(p) <= 2 for p in token.split("."))  # "U.S", "a.m"


def _sentences(text):
    spans, n, i, start = [], len(text), 0, 0
    while i < n:
        c = text[i]
        if c == "\n":
            spans.append((start, i))
            start = i + 1
        elif c in _SENTENCE_END:
            j = i + 1
            while j < n and (text[j] in _SENTENCE_END or text[j] in _WT_CLOSERS):
                j += 1
            if (j >= n or text[j].isspace()) and not (c == "." and _is_abbreviation(text, start, i)):
                spans.append((start, j))
                start = j
            i = j
            continue
        i += 1
    spans.append((start, n))
    out = []
    for a, b in spans:
        while a < b and text[a].isspace():
            a += 1
        while b > a and text[b - 1].isspace():
            b -= 1
        if a < b:
            out.append((a, b))
    return out


def _split_long(text, a, b, max_len):
    """Split an over-long sentence at clause breaks, else at spaces."""
    parts = []
    while b - a > max_len:
        window = text[a:a + max_len]
        cut = max((window.rfind(p) for p in _CLAUSE_END), default=-1)
        if cut < max_len // 3:
            cut = window.rfind(" ")
        if cut <= 0:
            cut = max_len - 1
        end = a + cut + 1
        parts.append((a, end))
        a = end
        while a < b and text[a].isspace():
            a += 1
    if a < b:
        parts.append((a, b))
    return parts


def _tail_pause(text, b):
    """Silence to leave after a chunk ending at b, so joined chunks sound natural."""
    core = text[:b].rstrip(_WT_CLOSERS)
    if text[b:b + 1] == "\n":
        return 0.35
    if core[-1:] in _SENTENCE_END:
        return 0.3
    if core[-1:] in _CLAUSE_END:
        return 0.15
    return 0.05


def split_chunks(text, max_len=280, min_len=24):
    """Split text into chunks [(start, end, tail_pause)] of roughly one sentence.

    Fragments with nothing to say (e.g. a lone "...") are folded into a
    neighbour, very short sentences are merged with the next one, and long
    sentences are split at clause breaks.
    """
    merged = []
    pending = None
    for a, b in _sentences(text):
        if pending is not None:
            a = pending
            pending = None
        speakable = any(ch.isalnum() for ch in text[a:b])
        if not speakable:
            if merged:
                merged[-1] = (merged[-1][0], b)
            else:
                pending = a
            continue
        if merged and (merged[-1][1] - merged[-1][0]) < min_len and (b - merged[-1][0]) <= max_len:
            merged[-1] = (merged[-1][0], b)
        else:
            merged.append((a, b))
    chunks = []
    for a, b in merged:
        for pa, pb in _split_long(text, a, b, max_len):
            chunks.append((pa, pb, _tail_pause(text, pb)))
    return chunks


# ---- Audio cache --------------------------------------------------------------


def _cache_key(req, chunk_text, tail):
    model = req.get("model")
    quality = float(req.get("quality", 0.5))
    quality_bucket = (0 if quality < 0.33 else (1 if quality < 0.66 else 2)) if model in ("qwen3tts", "supertonic") else 0
    speed = round(float(req.get("speed", 1.0)), 2) if model in ("kokoro", "supertonic") else 0
    raw = json.dumps(
        [SCRIPT_VERSION, model, req.get("voice", "default"), speed, quality_bucket, chunk_text, tail],
        ensure_ascii=False,
    )
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()


def _prune_cache(cache_dir, limit_bytes):
    """Delete least recently used cache files until under 80% of the limit."""
    files = []
    for root, _dirs, names in os.walk(cache_dir):
        for name in names:
            path = os.path.join(root, name)
            try:
                st = os.stat(path)
            except OSError:
                continue
            files.append((st.st_mtime, st.st_size, path))
    total = sum(size for _, size, _ in files)
    if total <= limit_bytes:
        return
    for _mtime, size, path in sorted(files):
        with contextlib.suppress(OSError):
            os.remove(path)
        total -= size
        if total <= limit_bytes * 0.8:
            break
    _log(f"[cache] pruned to {total / 1e6:.0f} MB")


def _pad_tail(path, seconds):
    """Make sure the audio ends with at least `seconds` of silence."""
    try:
        import numpy as np
    except ImportError:
        return
    audio, sr = _wt_load_mono(path)
    if audio is None or not sr:
        return
    _start, end, _pauses = _wt_speech_and_pauses(audio, sr)
    missing = seconds - (len(audio) / sr - end)
    if missing > 0.01:
        _write_wav(path, np.concatenate([audio, np.zeros(int(missing * sr), np.float32)]), sr)


# ---- Worker -------------------------------------------------------------------
#
# Requests (stdin, one JSON object per line):
#   {"cmd": "speak", "id", "model", "text", "voice", "speed", "quality",
#    "models_dir", "cache_dir", "cache_limit_mb"}
#   {"cmd": "cancel", "id"}    stop after the chunk being generated
# Events (stdout, one JSON object per line):
#   {"type": "ready", "version"}
#   {"id", "type": "plan", "chunks": [{"loc", "len"}]}             UTF-16 ranges
#   {"id", "type": "chunk", "index", "path", "cached", "words": [{"loc", "len", "start", "end"}]}
#   {"id", "type": "done"} | {"id", "type": "cancelled"} | {"id", "type": "error", "message"}


def _speak_chunk(req, chunk, path, tail):
    """Generate one chunk into the cache; returns its word timings (chunk-relative)."""
    started = time.time()
    tmp = f"{path[:-4]}.{os.getpid()}.tmp.wav"
    exact = GENERATORS[req["model"]](
        chunk, tmp, req.get("speed", 1.0), req.get("voice", "default"),
        models_dir=req.get("models_dir", ""), quality=req.get("quality", 0.5),
    )
    spans = []
    try:
        spans = exact if exact else _wt_estimate(chunk, tmp)
    except Exception as e:
        _log(f"[timings] skipped: {e}")
    if tail:
        try:
            _pad_tail(tmp, tail)
        except Exception as e:
            _log(f"[worker] could not pad pause: {e}")
    words = [
        {"loc": _u16(chunk, a), "len": _u16(chunk, b) - _u16(chunk, a), "start": round(t0, 3), "end": round(t1, 3)}
        for (a, b, t0, t1) in spans
    ]
    with open(path + ".words.json.tmp", "w") as f:
        json.dump(words, f)
    os.replace(path + ".words.json.tmp", path + ".words.json")
    os.replace(tmp, path)
    _log(f"[worker] {req['model']}: {len(chunk)} chars in {time.time() - started:.2f}s ({'exact' if exact else 'estimated'} timings)")
    return words


def plan_chunks(req, text):
    """The chunks a request is spoken as: [(start, end, tail_pause, cache_key)].

    A chunk's cache key depends only on its own text (plus the request's model,
    voice and settings), never on its position. So after an edit, every
    sentence that didn't change, including the old last one when text is
    appended, is served from the cache and only edited sentences are generated.
    """
    return [(a, b, tail, _cache_key(req, text[a:b], tail)) for a, b, tail in split_chunks(text)]


def _serve_speak(req, emit, cancelled):
    rid, text, model = req.get("id"), req.get("text", ""), req.get("model")
    if model not in GENERATORS:
        raise ValueError(f"Unknown model '{model}'. Available: {list(GENERATORS)}")
    chunks = plan_chunks(req, text)
    if not chunks:
        raise ValueError("Nothing to speak")
    emit({"id": rid, "type": "plan", "chunks": [
        {"loc": _u16(text, a), "len": _u16(text, b) - _u16(text, a)} for a, b, _, _ in chunks
    ]})
    cache_dir = req.get("cache_dir") or os.path.join(tempfile.gettempdir(), "speaktext-cache")
    for index, (a, b, tail, key) in enumerate(chunks):
        if rid in cancelled:
            emit({"id": rid, "type": "cancelled"})
            return
        chunk = text[a:b]
        folder = os.path.join(cache_dir, key[:2])
        os.makedirs(folder, exist_ok=True)
        path = os.path.join(folder, key + ".wav")
        cached = os.path.exists(path) and os.path.exists(path + ".words.json")
        if cached:
            for p in (path, path + ".words.json"):
                with contextlib.suppress(OSError):
                    os.utime(p)
            with open(path + ".words.json") as f:
                words = json.load(f)
        else:
            words = _speak_chunk(req, chunk, path, tail)
        base = _u16(text, a)
        for w in words:
            w["loc"] += base
        emit({"id": rid, "type": "chunk", "index": index, "path": path, "cached": cached, "words": words})
    emit({"id": rid, "type": "done"})


def serve():
    # Keep the real stdout for protocol messages only; send everything else,
    # including output from C libraries, to stderr (the app's log).
    proto = os.fdopen(os.dup(1), "w", encoding="utf-8", buffering=1)
    os.dup2(2, 1)
    sys.stdout = sys.stderr
    lock = threading.Lock()

    def emit(obj):
        line = json.dumps(obj, ensure_ascii=False)
        with lock:
            proto.write(line + "\n")
            proto.flush()

    requests, cancelled = queue.Queue(), set()

    def read_requests():
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except ValueError:
                _log(f"[worker] ignoring bad request: {line[:200]}")
                continue
            if msg.get("cmd") == "cancel":
                cancelled.add(msg.get("id"))
            else:
                requests.put(msg)
        requests.put(None)  # stdin closed: the app quit or stopped us

    threading.Thread(target=read_requests, daemon=True).start()
    emit({"type": "ready", "version": SCRIPT_VERSION})
    last_prune = 0.0
    while True:
        req = requests.get()
        if req is None:
            return
        if req.get("cmd") != "speak":
            continue
        rid = req.get("id")
        try:
            if rid in cancelled:
                emit({"id": rid, "type": "cancelled"})
            else:
                _serve_speak(req, emit, cancelled)
        except Exception as e:
            traceback.print_exc(file=sys.stderr)
            emit({"id": rid, "type": "error", "message": f"{type(e).__name__}: {e}"})
        cancelled.discard(rid)
        if time.time() - last_prune > 300 and req.get("cache_dir"):
            last_prune = time.time()
            with contextlib.suppress(Exception):
                _prune_cache(req["cache_dir"], int(req.get("cache_limit_mb", 1024)) * 1_000_000)


# ---- One-shot mode (debugging) ------------------------------------------------


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "--serve":
        serve()
        return
    if len(sys.argv) > 1 and sys.argv[1] == "--check":
        check_available(sys.argv[2] if len(sys.argv) > 2 else None)
        return
    try:
        request = json.loads(sys.stdin.read())
    except json.JSONDecodeError as e:
        print(f"ERROR: Invalid JSON input: {e}")
        sys.exit(1)
    text, model = request.get("text", ""), request.get("model", "kokoro")
    output = request.get("output") or tempfile.mkstemp(suffix=".wav", prefix="speaktext_")[1]
    if not text:
        print("ERROR: No text provided")
        sys.exit(1)
    if model not in GENERATORS:
        print(f"ERROR: Unknown model '{model}'. Available: {list(GENERATORS)}")
        sys.exit(1)
    try:
        with _quiet_stdout():
            exact = GENERATORS[model](
                text, output, request.get("speed", 1.0), request.get("voice", "default"),
                models_dir=request.get("models_dir", ""), quality=request.get("quality", 0.5),
            )
            spans = exact if exact else _wt_estimate(text, output)
        words = [
            {"loc": _u16(text, a), "len": _u16(text, b) - _u16(text, a), "start": round(t0, 3), "end": round(t1, 3)}
            for (a, b, t0, t1) in spans
        ]
        with open(output + ".words.json", "w") as f:
            json.dump(words, f)
        print(output)
    except ImportError as e:
        traceback.print_exc(file=sys.stderr)
        print(f"ERROR: Missing Python module for '{model}' (try reinstalling it in Settings): {e}")
        sys.exit(1)
    except Exception as e:
        traceback.print_exc(file=sys.stderr)
        print(f"ERROR: Generation failed: {e}")
        sys.exit(1)


if __name__ == "__main__":
    main()
