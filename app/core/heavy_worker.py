"""
Isolated worker for the GPU/Metal-heavy pipeline stage.

Run as:  python -m app.core.heavy_worker <wav_path> <out_json> [--no-diarize]

Transcription (mlx / faster-whisper) and diarization (pyannote, optionally on
Metal/MPS) both touch C-extensions that can abort() the whole process on some
machines (notably certain M1 configs). Running them here, in a child process,
means such a crash returns a non-zero exit code instead of killing the main
VozMeet app — the parent can then disable the offending accelerator and retry
on CPU.

Live transcription progress is streamed to stdout as "PROGRESS <frac>" lines.
The final result (transcript + diarization) is written as JSON to <out_json>.
"""
import os
import sys
import json
import concurrent.futures


def serve() -> int:
    """Persistent mode for the queue: keep Whisper + pyannote loaded and
    process one job per stdin line ({"wav": ..., "out": ...}).

    Per job, stdout gets "PROGRESS <frac>" lines, then "JOBDONE 0" (result
    JSON written to "out") or "JOBDONE 1" (Python error, traceback above it).
    A native crash kills the process; the parent sees EOF and falls back to
    the one-shot CPU path, exactly as before."""
    import traceback
    from app.core.transcriber import transcribe

    def _progress(frac: float):
        try:
            sys.stdout.write("PROGRESS %.4f\n" % float(frac))
            sys.stdout.flush()
        except Exception:
            pass

    import app.core.transcriber as _tr

    def _stage(msg: str):
        try:
            sys.stdout.write("STAGE " + msg.replace("\n", " ") + "\n")
            sys.stdout.flush()
        except Exception:
            pass
    _tr.stage_hook = _stage

    ex = concurrent.futures.ThreadPoolExecutor(max_workers=2)
    sys.stdout.write("READY\n")
    sys.stdout.flush()
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            job = json.loads(line)
            wav_path, out_json = job["wav"], job["out"]
            language = job.get("language") or None
        except Exception:
            sys.stdout.write("JOBDONE 1\n")
            sys.stdout.flush()
            continue

        diarization, diarization_error = [], None
        fut_di = None
        try:
            from app.core.diarizer import diarize
            fut_di = ex.submit(diarize, wav_path)
        except Exception as e:
            diarization_error = str(e) or repr(e)
        fut_tx = ex.submit(transcribe, wav_path, language, _progress)

        ok = True
        try:
            transcript = fut_tx.result()
        except Exception:
            traceback.print_exc()
            ok = False
        if fut_di is not None and not fut_di.done():
            _stage("Texto listo · terminando la separación de voces…")
        if fut_di is not None:
            try:
                diarization = fut_di.result()
            except Exception as e:
                sys.stderr.write("diarization failed, continuing transcript-only: %r\n" % e)
                traceback.print_exc()
                diarization, diarization_error = [], (str(e) or repr(e))
        try:
            from app.core.audio_compat import load_wav_tensor
            load_wav_tensor.cache_clear()  # don't keep the last WAV in RAM
        except Exception:
            pass

        if ok:
            with open(out_json, "w") as f:
                json.dump({"transcript": transcript, "diarization": diarization,
                           "diarization_error": diarization_error}, f)
        sys.stdout.flush()
        sys.stderr.flush()
        sys.stdout.write("JOBDONE %d\n" % (0 if ok else 1))
        sys.stdout.flush()
    return 0


def main() -> int:
    if "--serve" in sys.argv:
        return serve()
    if len(sys.argv) < 3:
        sys.stderr.write("usage: heavy_worker <wav_path> <out_json> [--no-diarize]\n")
        return 2
    wav_path, out_json = sys.argv[1], sys.argv[2]
    no_diarize = "--no-diarize" in sys.argv
    diarization_error = None
    language = None
    if "--lang" in sys.argv:
        i = sys.argv.index("--lang")
        language = sys.argv[i + 1] if i + 1 < len(sys.argv) else None

    from app.core.transcriber import transcribe

    def _progress(frac: float):
        try:
            sys.stdout.write("PROGRESS %.4f\n" % float(frac))
            sys.stdout.flush()
        except Exception:
            pass

    if no_diarize:
        # Transcription only — never imports torch/pyannote, always works.
        transcript = transcribe(wav_path, language, _progress)
        diarization = []
    else:
        import traceback
        from app.core.diarizer import diarize
        ex = concurrent.futures.ThreadPoolExecutor(max_workers=2)
        future_tx = ex.submit(transcribe, wav_path, language, _progress)
        future_di = ex.submit(diarize, wav_path)
        # Transcription is mandatory. If it fails while diarization is still
        # running (e.g. a long pyannote/HF model download), we must NOT wait to
        # join that thread — ThreadPoolExecutor threads are non-daemon, so a
        # normal raise/sys.exit would block at interpreter shutdown until
        # diarization finishes. Print the error for the parent's log tail, then
        # os._exit(1) to terminate immediately (this is an isolated worker
        # process, so a hard exit is safe and the parent reports the failure).
        try:
            transcript = future_tx.result()
        except Exception:
            traceback.print_exc()
            sys.stdout.flush()
            sys.stderr.flush()
            os._exit(1)
        # Diarization is best-effort: if it fails, still emit the transcript with
        # no speaker turns (the parent synthesises a single speaker). This avoids
        # failing the whole run over a diarization-only problem (bad HF token,
        # MPS hiccup) when we already have a good transcript.
        try:
            diarization = future_di.result()
        except Exception as e:
            sys.stderr.write("diarization failed, continuing transcript-only: %r\n" % e)
            traceback.print_exc()
            diarization = []
            diarization_error = str(e) or repr(e)
        ex.shutdown(wait=False)

    with open(out_json, "w") as f:
        json.dump({"transcript": transcript, "diarization": diarization,
                   "diarization_error": diarization_error}, f)

    sys.stdout.write("DONE\n")
    sys.stdout.flush()
    return 0


if __name__ == "__main__":
    sys.exit(main())
