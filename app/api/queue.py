from pathlib import Path
from typing import Optional
from fastapi import APIRouter, HTTPException
from pydantic import BaseModel
from app import settings as app_settings
from app.config import ALLOWED_EXTENSIONS, MAX_FILE_SIZE_BYTES, MAX_FILE_SIZE_MB
from app.core import queue_worker
from app.database.db import get_db

router = APIRouter()


class QueueAddPayload(BaseModel):
    paths: list[str] = []            # files read in place (no copy)
    recording_ids: list[int] = []    # already-registered recordings (upload fallback)
    output_dir: Optional[str] = None  # None → last chosen folder
    format: Optional[str] = None      # None → last chosen format
    language: Optional[str] = None    # "es" | "en"; None → last chosen


class ReprocessPayload(BaseModel):
    recording_ids: list[int]
    language: Optional[str] = None    # None → keep each recording's language


class SettingsPayload(BaseModel):
    export_format: Optional[str] = None
    last_output_dir: Optional[str] = None
    language: Optional[str] = None


def _validate_path(p: str) -> Path:
    path = Path(p).expanduser()
    if not path.is_file():
        raise ValueError(f"No se encontró el archivo: {path.name}")
    if path.suffix.lower() not in ALLOWED_EXTENSIONS:
        raise ValueError(f"Formato no soportado: {path.name}. Usa MP3, MP4, M4A o WAV.")
    if path.stat().st_size > MAX_FILE_SIZE_BYTES:
        raise ValueError(f"{path.name} supera el máximo de {MAX_FILE_SIZE_MB} MB.")
    from app.core.audio_extractor import quick_integrity_check
    problem = quick_integrity_check(path)
    if problem:
        raise ValueError(problem)
    return path


@router.get("/queue")
def get_queue():
    return queue_worker.snapshot()


@router.post("/queue/add")
def add_to_queue(payload: QueueAddPayload):
    st = app_settings.load()
    fmt = (payload.format or st["export_format"]).lower()
    if fmt not in app_settings.EXPORT_FORMATS:
        raise HTTPException(400, f"Formato de salida no válido: {fmt}")
    output_dir = payload.output_dir or st["last_output_dir"]
    if not output_dir or not Path(output_dir).expanduser().is_dir():
        raise HTTPException(400, "Elige una carpeta de salida válida.")
    language = (payload.language or st["language"]).lower()
    if language not in app_settings.LANGUAGES:
        raise HTTPException(400, f"Idioma no válido: {language}")
    if not payload.paths and not payload.recording_ids:
        raise HTTPException(400, "No hay grabaciones para procesar.")

    entries, errors = [], []
    # Validate everything first so a bad file doesn't leave half a batch queued.
    valid_paths = []
    for p in payload.paths:
        try:
            valid_paths.append(_validate_path(p))
        except ValueError as e:
            errors.append(str(e))
    with get_db() as conn:
        for path in valid_paths:
            cur = conn.execute(
                "INSERT INTO recordings (filename, original_path, status) VALUES (?, ?, 'uploaded')",
                (path.name, str(path)),
            )
            entries.append({"recording_id": cur.lastrowid, "filename": path.name,
                            "path": str(path)})
        for rid in payload.recording_ids:
            row = conn.execute(
                "SELECT id, filename, original_path FROM recordings WHERE id=?", (rid,)
            ).fetchone()
            if row:
                entries.append({"recording_id": row["id"], "filename": row["filename"],
                                "path": row["original_path"]})
            else:
                errors.append(f"Grabación {rid} no encontrada.")
    if not entries:
        raise HTTPException(400, " ".join(errors) or "No hay grabaciones válidas.")
    try:
        added = queue_worker.add(entries, str(Path(output_dir).expanduser()), fmt, language)
    except ValueError as e:
        # Undo the rows we just created for in-place paths.
        with get_db() as conn:
            for e_ in entries[:len(valid_paths)]:
                conn.execute("DELETE FROM recordings WHERE id=?", (e_["recording_id"],))
        raise HTTPException(409, str(e))
    app_settings.update(last_output_dir=str(Path(output_dir).expanduser()),
                        export_format=fmt, language=language)
    return {"added": added, "errors": errors}


@router.post("/queue/reprocess")
def reprocess(payload: ReprocessPayload):
    """Transcribe already-processed recordings again (keeps the WAV, so no
    audio conversion). The auto-saved file is REPLACED in place: same folder,
    same name, same format. Speaker names come back automatically from the
    saved voice profiles when the match is confident."""
    st = app_settings.load()
    if payload.language and payload.language not in app_settings.LANGUAGES:
        raise HTTPException(400, "Idioma no válido.")
    queued, errors = [], []
    for rid in payload.recording_ids:
        if queue_worker.contains_active(rid):
            errors.append(f"La grabación {rid} ya está en la cola.")
            continue
        with get_db() as conn:
            rec = conn.execute("SELECT * FROM recordings WHERE id=?", (rid,)).fetchone()
            if not rec:
                errors.append(f"Grabación {rid} no encontrada.")
                continue
            if rec["status"] == "processing":
                errors.append(f"{rec['filename']} se está procesando.")
                continue
            if not (rec["processed_path"] and Path(rec["processed_path"]).exists()) \
                    and not Path(rec["original_path"]).exists():
                errors.append(f"{rec['filename']}: ya no está el audio original.")
                continue
            conn.execute("DELETE FROM segments WHERE recording_id=?", (rid,))
            conn.execute("DELETE FROM recording_speakers WHERE recording_id=?", (rid,))
            language = payload.language or rec["transcribe_language"] or st["language"]
            conn.execute(
                "UPDATE recordings SET status='uploaded', error_message=NULL, pipeline_stage=NULL, "
                "quality_warning=NULL, completed_at=NULL, transcribe_language=? WHERE id=?",
                (language, rid))
        out_dir = rec["output_dir"] or st["last_output_dir"]
        fmt = rec["output_format"] or st["export_format"]
        if not out_dir or not Path(out_dir).is_dir():
            errors.append(f"{rec['filename']}: no hay carpeta de salida válida.")
            continue
        try:
            queued += queue_worker.add(
                [{"recording_id": rid, "filename": rec["filename"], "path": rec["original_path"]}],
                out_dir, fmt, language)
        except ValueError as e:
            errors.append(str(e))
            break
    if not queued and errors:
        raise HTTPException(409, " ".join(errors))
    return {"added": queued, "errors": errors}


@router.post("/queue/{recording_id}/remove")
def remove_from_queue(recording_id: int):
    if not queue_worker.remove(recording_id):
        raise HTTPException(409, "No se puede quitar: ya se está procesando o no está en la cola.")
    return {"ok": True}


@router.post("/queue/clear-finished")
def clear_finished():
    return {"removed": queue_worker.clear_finished()}


@router.get("/settings")
def get_settings():
    return app_settings.load()


@router.post("/settings")
def set_settings(payload: SettingsPayload):
    fmt = payload.export_format.lower() if payload.export_format else None
    if fmt and fmt not in app_settings.EXPORT_FORMATS:
        raise HTTPException(400, "Formato no válido.")
    lang = payload.language.lower() if payload.language else None
    if lang and lang not in app_settings.LANGUAGES:
        raise HTTPException(400, "Idioma no válido.")
    return app_settings.update(export_format=fmt, last_output_dir=payload.last_output_dir,
                               language=lang)
