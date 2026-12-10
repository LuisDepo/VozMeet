"""
Processing queue (v1.7): up to MAX_QUEUE_ITEMS recordings processed one after
another in a single background thread, sharing one persistent heavy worker so
Whisper/pyannote load once per queue run instead of once per file.

Each finished recording is auto-saved to the output folder chosen when it was
queued; speaker identification stays a separate, later step per recording
(confirming names re-saves the same file).
"""
import threading
import time
from typing import Optional
from app.config import MAX_QUEUE_ITEMS
from app.database.db import get_db
from app.logger import get_logger

log = get_logger("queue")

_lock = threading.Lock()
_items: list[dict] = []
_thread: Optional[threading.Thread] = None

_ACTIVE = ("queued", "processing")


def snapshot() -> dict:
    with _lock:
        items = [dict(i) for i in _items]
        running = _thread is not None and _thread.is_alive()
    now = time.time()
    pos = 0
    for it in items:
        if it["status"] == "queued":
            pos += 1
            it["position"] = pos
        if it.get("started_at"):
            it["elapsed"] = round((it.get("finished_at") or now) - it["started_at"], 1)
    return {"items": items, "running": running, "max_items": MAX_QUEUE_ITEMS, "now": now,
            "active": sum(1 for i in items if i["status"] in _ACTIVE)}


def is_running() -> bool:
    with _lock:
        return _thread is not None and _thread.is_alive()


def add(entries: list[dict], output_dir: str, fmt: str, language: str = "es") -> list[dict]:
    """entries: [{"recording_id", "filename", "path"}]. Raises ValueError if
    the queue would exceed MAX_QUEUE_ITEMS active items."""
    global _thread
    with _lock:
        active = sum(1 for i in _items if i["status"] in _ACTIVE)
        if active + len(entries) > MAX_QUEUE_ITEMS:
            raise ValueError(
                f"La cola admite máximo {MAX_QUEUE_ITEMS} grabaciones pendientes "
                f"(hay {active} en cola).")
        added = []
        for e in entries:
            item = {
                "recording_id": e["recording_id"],
                "filename": e["filename"],
                "path": e["path"],
                "output_dir": output_dir,
                "format": fmt,
                "language": language,
                "status": "queued",
                "percent": 0,
                "stage": "En cola",
                "detail": "",
                "output_path": None,
                "error": None,
                "queued_at": time.time(),
                "started_at": None,
                "finished_at": None,
            }
            _items.append(item)
            added.append(dict(item))
        if _thread is None or not _thread.is_alive():
            _thread = threading.Thread(target=_run, daemon=True, name="vozmeet-queue")
            _thread.start()
    log.info("Queued %d recording(s) → %s (%s)", len(added), output_dir, fmt)
    return added


def contains_active(recording_id: int) -> bool:
    with _lock:
        return any(i["recording_id"] == recording_id and i["status"] in _ACTIVE for i in _items)


def remove(recording_id: int) -> bool:
    """Remove an item that hasn't started yet (or a finished one from the list)."""
    with _lock:
        for i, it in enumerate(_items):
            if it["recording_id"] == recording_id and it["status"] != "processing":
                _items.pop(i)
                return True
    return False


def mark_identified(recording_id: int, output_path: Optional[str] = None):
    """Called after the user confirms speaker names for a queued recording."""
    with _lock:
        for it in _items:
            if it["recording_id"] == recording_id:
                it["needs_identify"] = False
                if output_path:
                    it["output_path"] = output_path


def clear_finished() -> int:
    with _lock:
        before = len(_items)
        _items[:] = [i for i in _items if i["status"] in _ACTIVE]
        return before - len(_items)


def _next_item() -> Optional[dict]:
    global _thread
    with _lock:
        for it in _items:
            if it["status"] == "queued":
                it["status"] = "processing"
                it["stage"] = "Iniciando"
                it["started_at"] = time.time()
                return it
        _thread = None  # nothing left: let add() start a fresh thread later
        return None


def _set(item: dict, **kw):
    with _lock:
        item.update(kw)


def _run():
    from app.core.pipeline import (
        HeavySession, register_progress_callback, _pipeline_worker,
    )
    from app.api.export import write_to_output_folder

    heavy = HeavySession()
    try:
        while True:
            item = _next_item()
            if item is None:
                break
            rid = item["recording_id"]

            # Claim the recording atomically (same rule as /api/process).
            with get_db() as conn:
                cur = conn.execute(
                    "UPDATE recordings SET status='processing', transcribe_language=? "
                    "WHERE id=? AND status!='processing'",
                    (item.get("language") or "es", rid),
                )
            if cur.rowcount == 0:
                _set(item, status="error", stage="Error",
                     error="La grabación ya se está procesando.")
                continue

            def _cb(data, _item=item):
                pct = data.get("percent", 0)
                if pct is None or pct < 0:
                    return
                _set(_item, percent=int(pct), stage=data.get("stage", ""),
                     detail=data.get("detail", ""))

            register_progress_callback(rid, _cb)
            _pipeline_worker(rid, item["path"], heavy)  # synchronous; records errors in DB

            with get_db() as conn:
                rec = conn.execute(
                    "SELECT status, error_message, quality_warning FROM recordings WHERE id=?", (rid,)
                ).fetchone()
            status = rec["status"] if rec else "error"
            if rec and rec["quality_warning"]:
                _set(item, warning=rec["quality_warning"])
            if status in ("identifying", "completed", "done"):
                try:
                    out = write_to_output_folder(rid, item["format"], item["output_dir"])
                    _set(item, status="done", percent=100, stage="Listo", finished_at=time.time(),
                         detail="Guardado en la carpeta de salida", output_path=out,
                         needs_identify=(status == "identifying"))
                except Exception as e:
                    log.exception("[%d] Auto-save failed", rid)
                    _set(item, status="done", percent=100, stage="Listo (sin guardar)", finished_at=time.time(),
                         detail="", error=f"No se pudo guardar el archivo: {e}",
                         needs_identify=(status == "identifying"))
            else:
                msg = (rec["error_message"] or "Error desconocido") if rec else "Error desconocido"
                last = [l for l in msg.strip().splitlines() if l.strip()]
                _set(item, status="error", stage="Error", finished_at=time.time(),
                     error=last[-1][:300] if last else msg[:300])
    except Exception:
        log.exception("Queue thread crashed")
    finally:
        heavy.close()
