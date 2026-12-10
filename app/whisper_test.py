"""
Prueba de transcripción (v1.8): compara Whisper medium vs large-v3-turbo, ambos
con los arreglos anti-bucle, sobre los tramos que fallaron. Solo lee los WAV;
no toca la base de datos ni los archivos de salida.

Uso:  .venv/bin/python -m app.whisper_test
"""
import os, sys, time, wave, tempfile, re
os.environ.setdefault("KMP_DUPLICATE_LIB_OK", "TRUE")
from pathlib import Path

CASES = [
    # (wav, start_s, dur_s, qué se espera)
    ("recording_3.wav", 0, 1800, "Consiliatura 18, min 0–30 (hueco previo en 28:12–28:36)"),
]
MODELS = [
    ("turbo", "mlx-community/whisper-large-v3-turbo"),
]


def cut(src, start, dur):
    tmp = Path(tempfile.gettempdir()) / f"vozmeet_wtest_{Path(src).stem}_{start}.wav"
    with wave.open(str(src), "rb") as a, wave.open(str(tmp), "wb") as b:
        b.setparams(a.getparams())
        a.setpos(int(start * a.getframerate()))
        b.writeframes(a.readframes(int(dur * a.getframerate())))
    return tmp


def fmt(t):
    return f"{int(t // 60):02d}:{int(t % 60):02d}"


def main():
    from app.config import PROCESSED_DIR
    from app.core.transcriber import _transcribe_mlx
    for wav, start, dur, label in CASES:
        src = PROCESSED_DIR / wav
        if not src.exists():
            print(f"\n(omitido: no existe {src})")
            continue
        clip = cut(src, start, dur)
        print("\n" + "=" * 78 + f"\n{label}")
        for name, repo in MODELS:
            t0 = time.time()
            r = _transcribe_mlx(str(clip), "es", None, repo)
            el = time.time() - t0
            segs, q = r["segments"], r["quality"]
            text = " ".join(s["text"] for s in segs)
            last = segs[-1]["end"] if segs else 0
            print(f"\n--- {name}: {el:.0f}s para {dur // 60} min "
                  f"({dur / max(el, 1):.1f}x tiempo real) | idioma {r['language']} | "
                  f"{len(segs)} líneas (quitadas {q['removed']}, repetición cruda "
                  f"{q['repeat_ratio']:.0%}) | última línea en {fmt(last)}")
            print(f"    voz detectada {q.get('speech_seconds', 0) / 60:.1f} min | huecos encontrados "
                  f"{q.get('gaps_found', 0)} | líneas recuperadas {q.get('gap_lines_recovered', 0)} | "
                  f"voz sin texto al final {q.get('uncovered_speech_seconds', 0):.0f}s "
                  f"{q.get('uncovered_spans', [])}")
            if q["warning"]:
                print("    ⚠️ " + q["warning"])
            print("    'Consiliatura' aparece", len(re.findall(r"Consiliatura", text)), "veces")
            for s in segs[:6]:
                print(f"    [{fmt(s['start'])}] {s['text'][:100]}")
            tail = [s for s in segs if 1680 <= s["start"] <= 1740]
            if tail:
                print("    …tramo 28:00–29:00 (donde estaba el hueco):")
                for s in tail:
                    print(f"    [{fmt(s['start'])}] {s['text'][:100]}")
        clip.unlink(missing_ok=True)
    print("\nPRUEBA TERMINADA")


if __name__ == "__main__":
    main()
