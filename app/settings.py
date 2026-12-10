"""Small persistent user settings (~/VozMeet/settings.json)."""
import json
import threading
from pathlib import Path
from app.config import PROJECT_DIR

SETTINGS_PATH = PROJECT_DIR / "settings.json"
EXPORT_FORMATS = ("docx", "txt", "md")
_DEFAULTS = {"last_output_dir": "", "export_format": "docx", "language": "es"}
LANGUAGES = ("es", "en")
_lock = threading.Lock()


def load() -> dict:
    data = dict(_DEFAULTS)
    try:
        with open(SETTINGS_PATH, encoding="utf-8") as f:
            data.update({k: v for k, v in json.load(f).items() if k in _DEFAULTS})
    except Exception:
        pass
    if data["export_format"] not in EXPORT_FORMATS:
        data["export_format"] = "docx"
    if data["language"] not in LANGUAGES:
        data["language"] = "es"
    return data


def update(**changes) -> dict:
    with _lock:
        data = load()
        for k, v in changes.items():
            if k in _DEFAULTS and v is not None:
                data[k] = v
        if data["export_format"] not in EXPORT_FORMATS:
            data["export_format"] = "docx"
        if data["language"] not in LANGUAGES:
            data["language"] = "es"
        tmp = SETTINGS_PATH.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
        tmp.replace(SETTINGS_PATH)
        return data
