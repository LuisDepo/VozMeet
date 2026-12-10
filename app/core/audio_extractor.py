import subprocess
import shutil
import os
import wave
from pathlib import Path
from app.config import PROCESSED_DIR

# ffmpeg lookup: bundled binary first (installer drops it in INSTALL_DIR/bin),
# then Homebrew dirs. .app bundles don't inherit the shell PATH.
_BUNDLED_BIN = str(Path(__file__).resolve().parents[2] / "bin")
_EXTRA_PATHS = [
    _BUNDLED_BIN,          # ffmpeg instalado por el instalador de VozMeet
    "/opt/homebrew/bin",   # Apple Silicon
    "/usr/local/bin",      # Intel
    "/usr/bin",
]


def _find_bin(name: str) -> str:
    found = shutil.which(name)
    if found:
        return found
    for p in _EXTRA_PATHS:
        candidate = os.path.join(p, name)
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    raise RuntimeError(
        f"'{name}' no encontrado. Instálalo con: brew install ffmpeg\n"
        f"Buscado en: {os.environ.get('PATH', '')} + {_EXTRA_PATHS}"
    )


def extract_audio(input_path: str | Path, output_name: str | None = None) -> dict:
    ffmpeg = _find_bin("ffmpeg")
    input_path = Path(input_path)
    if output_name is None:
        output_name = input_path.stem + ".wav"
    output_path = PROCESSED_DIR / output_name

    cmd = [
        ffmpeg, "-y",
        "-i", str(input_path),
        "-map", "0:a:0",
        "-ac", "1",
        "-ar", "16000",
        "-af", "loudnorm",
        "-vn",
        str(output_path),
    ]
    # errors="replace": ffmpeg can emit non-UTF-8 bytes on stderr, which would
    # otherwise raise UnicodeDecodeError and abort extraction.
    # timeout: a malformed/streaming input must not hang the pipeline forever.
    try:
        result = subprocess.run(cmd, capture_output=True, text=True,
                                errors="replace", timeout=3600)
    except subprocess.TimeoutExpired:
        raise RuntimeError("ffmpeg tardó demasiado al extraer el audio (timeout).")
    if result.returncode != 0:
        err = result.stderr or ""
        if err.count("Invalid data found") >= 3 or "Rematrix is needed" in err:
            raise RuntimeError(
                "El archivo está dañado: el audio no corresponde a su índice interno "
                "(suele pasar con descargas incompletas o copias duplicadas). "
                "Descárgalo de nuevo desde Teams/OneDrive y verifica que se reproduzca "
                "completo.\n\nDetalle técnico:\n" + err[-800:])
        raise RuntimeError(
            f"Error al extraer audio con ffmpeg:\n{err[-2000:]}"
        )

    duration = _get_duration(output_path)
    return {"output_path": str(output_path), "duration": duration, "sample_rate": 16000}


def _get_duration(wav_path: Path) -> float:
    # The extracted file is always 16 kHz mono WAV — read duration with the
    # stdlib `wave` module so we don't depend on ffprobe being installed.
    try:
        with wave.open(str(wav_path), "rb") as wf:
            frames = wf.getnframes()
            rate = wf.getframerate()
            if rate:
                return frames / float(rate)
    except Exception:
        pass

    # Fallback: ffprobe if available (handles odd containers)
    try:
        ffprobe = _find_bin("ffprobe")
    except RuntimeError:
        return 0.0
    cmd = [
        ffprobe, "-v", "quiet",
        "-print_format", "json",
        "-show_format",
        str(wav_path),
    ]
    try:
        result = subprocess.run(cmd, capture_output=True, text=True,
                                errors="replace", timeout=60)
    except subprocess.TimeoutExpired:
        return 0.0
    if result.returncode == 0:
        import json
        try:
            data = json.loads(result.stdout)
            return float(data.get("format", {}).get("duration", 0))
        except Exception:
            return 0.0
    return 0.0


def quick_integrity_check(path: str | Path) -> str | None:
    """Decode 4 s of audio at 10 %, 50 % and 90 % of the file (≈2–4 s total).
    Returns an error message if the audio is clearly corrupted, else None.
    Catches broken downloads before they sit in the queue."""
    try:
        ffmpeg = _find_bin("ffmpeg")
    except RuntimeError:
        return None
    # Duration from `ffmpeg -i` (the app bundles ffmpeg but not ffprobe).
    import re
    duration = 0.0
    try:
        r = subprocess.run([ffmpeg, "-hide_banner", "-i", str(path)],
                           capture_output=True, text=True, errors="replace", timeout=30)
        m = re.search(r"Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)", r.stderr or "")
        if m:
            duration = int(m[1]) * 3600 + int(m[2]) * 60 + float(m[3])
    except Exception:
        pass
    if duration <= 0:
        return None
    bad_points = 0
    for frac in (0.1, 0.5, 0.9):
        try:
            r = subprocess.run(
                [ffmpeg, "-v", "error", "-ss", f"{duration * frac:.1f}", "-i", str(path),
                 "-t", "4", "-map", "0:a:0", "-vn", "-f", "null", "-"],
                capture_output=True, text=True, errors="replace", timeout=40)
            if (r.stderr or "").count("Invalid data found") >= 5 or "Rematrix is needed" in (r.stderr or ""):
                bad_points += 1
        except Exception:
            pass
    if bad_points:
        return (f"{Path(path).name} parece dañado (audio ilegible en {bad_points} de 3 puntos "
                "revisados). Descárgalo de nuevo y verifica que se reproduzca completo.")
    return None
