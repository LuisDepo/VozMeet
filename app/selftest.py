"""
Autoprueba de VozMeet: separa voces y saca huellas sobre un tramo de un WAV.
Uso:  .venv/bin/python -m app.selftest [ruta.wav] [segundos]
No modifica la base de datos ni los archivos del usuario.
"""
import os, sys, time, wave, tempfile
os.environ.setdefault("KMP_DUPLICATE_LIB_OK", "TRUE")
from pathlib import Path


def main():
    from app.config import PROCESSED_DIR, HF_TOKEN
    wav = sys.argv[1] if len(sys.argv) > 1 else str(PROCESSED_DIR / "recording_1.wav")
    secs = float(sys.argv[2]) if len(sys.argv) > 2 else 300.0
    print(f"HF_TOKEN configurado: {'sí' if HF_TOKEN else 'NO'}")
    # Recorta los primeros `secs` segundos a un WAV temporal (no toca el original)
    tmp = Path(tempfile.gettempdir()) / "vozmeet_selftest.wav"
    with wave.open(wav, "rb") as src, wave.open(str(tmp), "wb") as dst:
        dst.setparams(src.getparams())
        dst.writeframes(src.readframes(int(src.getframerate() * secs)))
    print(f"Tramo de prueba: {secs:.0f}s de {wav}")

    t = time.time()
    from app.core.diarizer import diarize
    segs = diarize(str(tmp))
    spk = sorted({s['speaker'] for s in segs})
    print(f"DIARIZACION_OK: {len(spk)} voces, {len(segs)} turnos, {time.time()-t:.1f}s")
    for s_ in spk:
        dur = sum(x['end'] - x['start'] for x in segs if x['speaker'] == s_)
        print(f"  {s_}: {dur:.0f}s")

    t = time.time()
    from app.core.embedder import get_embedding
    best = max(segs, key=lambda x: x['end'] - x['start'])
    emb = get_embedding(str(tmp), best['start'], best['end'])
    print(f"HUELLA_OK: vector de {emb.shape[0]} dimensiones, {time.time()-t:.1f}s")
    tmp.unlink(missing_ok=True)
    print("AUTOPRUEBA COMPLETA")


if __name__ == "__main__":
    main()
