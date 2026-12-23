from pathlib import Path


SETTINGS_FOLDERS = ('.tandem', '.vera')


def protected_settings() -> list[Path]:
    return [(Path.home() / name).resolve() for name in SETTINGS_FOLDERS]
