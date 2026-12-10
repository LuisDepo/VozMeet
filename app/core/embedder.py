from pathlib import Path
from typing import Optional
import numpy as np
from app.config import SPEECHBRAIN_MODEL, VOICE_SAMPLES_DIR, SAMPLE_DURATION_SECONDS

_classifier = None


def _get_classifier():
    global _classifier
    if _classifier is None:
        # SpeechBrain 1.0+ moved EncoderClassifier to speechbrain.inference;
        # older releases keep it in speechbrain.pretrained. Support both so a
        # fresh arm64 install (which pulls current speechbrain) doesn't break
        # speaker matching with an ImportError.
        from app.core.audio_compat import apply as _compat
        _compat()  # must run before importing speechbrain (torchaudio 2.9+)
        try:
            from speechbrain.inference import EncoderClassifier
        except ImportError:
            from speechbrain.pretrained import EncoderClassifier
        _classifier = EncoderClassifier.from_hparams(
            source=SPEECHBRAIN_MODEL,
            savedir=str(Path.home() / ".cache" / "speechbrain" / "ecapa-tdnn"),
            run_opts={"device": "cpu"},
        )
    return _classifier


def get_embedding(audio_path: str | Path, start: float = 0.0, end: Optional[float] = None) -> np.ndarray:
    import torch
    from app.core.audio_compat import load_wav_tensor

    # Read our own 16 kHz mono WAV (cached across speakers) — torchaudio.load
    # needs torchcodec on torchaudio 2.9+ and failed here before.
    waveform, sr = load_wav_tensor(str(audio_path))

    start_frame = max(0, int(start * sr))
    end_frame = int(end * sr) if end is not None else waveform.shape[1]
    end_frame = min(end_frame, waveform.shape[1])
    # A sub-frame turn (start≈end after int()) yields an empty slice, which
    # makes encode_batch throw or produce NaNs. Require at least 0.2s of audio.
    min_frames = int(0.2 * sr)
    if end_frame - start_frame < min_frames:
        end_frame = min(start_frame + min_frames, waveform.shape[1])
        start_frame = max(0, end_frame - min_frames)
    segment = waveform[:, start_frame:end_frame]
    if segment.shape[1] == 0:
        raise RuntimeError("segmento de audio vacío para embedding")

    if sr != 16000:
        import torchaudio
        segment = torchaudio.functional.resample(segment, sr, 16000)

    if segment.shape[0] > 1:
        segment = segment.mean(dim=0, keepdim=True)

    classifier = _get_classifier()
    with torch.no_grad():
        embedding = classifier.encode_batch(segment)

    emb = embedding.squeeze().numpy()
    norm = np.linalg.norm(emb)
    if norm > 0:
        emb = emb / norm
    return emb.astype(np.float32)


def _find_ffmpeg() -> str:
    import shutil, os
    found = shutil.which("ffmpeg")
    if found:
        return found
    bundled = str(Path(__file__).resolve().parents[2] / "bin")
    for p in [bundled, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]:
        candidate = os.path.join(p, "ffmpeg")
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    raise RuntimeError("ffmpeg no encontrado")


def extract_sample(
    audio_path: str | Path,
    start: float,
    end: float,
    output_name: str,
) -> str:
    import subprocess
    duration = min(end - start, SAMPLE_DURATION_SECONDS)
    output_path = VOICE_SAMPLES_DIR / output_name
    cmd = [
        _find_ffmpeg(), "-y",
        "-i", str(audio_path),
        "-ss", str(start),
        "-t", str(duration),
        "-ac", "1",
        "-ar", "16000",
        str(output_path),
    ]
    subprocess.run(cmd, capture_output=True, check=True, timeout=120)
    return str(output_path)


def compute_similarity(emb1: np.ndarray, emb2: np.ndarray) -> float:
    a = emb1 / (np.linalg.norm(emb1) + 1e-8)
    b = emb2 / (np.linalg.norm(emb2) + 1e-8)
    return float(np.dot(a, b))


def average_embeddings(embeddings: list[np.ndarray]) -> np.ndarray:
    stacked = np.stack(embeddings, axis=0)
    avg = np.mean(stacked, axis=0)
    norm = np.linalg.norm(avg)
    return (avg / norm).astype(np.float32) if norm > 0 else avg.astype(np.float32)
