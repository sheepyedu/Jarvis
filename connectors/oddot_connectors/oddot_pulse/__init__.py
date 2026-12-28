"""Oddot Pulse (Apple Watch) iCloud speech-filtered recordings and timeline-accurate listening."""

import os
from pathlib import Path

from .. import just_press_record as recordings

NAME = "oddot-pulse"
TITLE = "Oddot Pulse"
HOME = Path.home() / "Library/Application Support/Oddot" / NAME
DEFAULT = (
    Path.home()
    / "Library/Mobile Documents/iCloud~com~oddot~pulse/Documents/Recordings"
)


def recording_folder(home=HOME):
    """Use the same Watch documents folder as Mac to-do sync and preview."""
    settings = home.parent / "watch" / "config-v1.json"
    try:
        config = recordings.read(settings)
    except (OSError, ValueError):
        return DEFAULT
    if not isinstance(config, dict):
        return DEFAULT
    custom = config.get("customDocumentsPath")
    if isinstance(custom, str) and custom.strip().startswith("/") and "\0" not in custom:
        documents = Path(os.path.normpath(custom.strip()))
        if documents not in (Path("/"), Path.home()):
            return documents / "Recordings"
    container = config.get("containerID")
    if not isinstance(container, str) or not container.strip() or "/" in container or "\0" in container:
        return DEFAULT
    return (Path.home() / "Library/Mobile Documents" / container.strip().replace(".", "~")
            / "Documents/Recordings")


def configure(folder=None, home=HOME, notes="", memory=False, full_memory=False):
    return recordings.configure(
        folder=folder or recording_folder(home), home=home, notes=notes, memory=memory, full_memory=full_memory
    )


def sync(home=HOME, media=recordings.native, listener=recordings.listen, automatic=False, bridge=None):
    return recordings.sync(
        home=home,
        media=media,
        listener=listener,
        automatic=automatic,
        bridge=bridge,
        name=NAME,
        title=TITLE,
    )


def main(argv):
    return recordings.main(
        argv, name=NAME, home=HOME, default_folder=recording_folder(HOME), title=TITLE
    )
