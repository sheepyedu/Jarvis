"""MemoraX Work · Apple Watch 同步 (Apple Watch) iCloud speech-filtered recordings and timeline-accurate listening."""

from pathlib import Path

from .. import just_press_record as recordings

NAME = "jarvis-pulse"
TITLE = "MemoraX Work · Apple Watch 同步"
HOME = Path.home() / "Library/Application Support/Jarvis" / NAME
DEFAULT = (
    Path.home()
    / "Library/Mobile Documents/iCloud~com~jarvis~pulse/Documents/Recordings"
)


def configure(folder=DEFAULT, home=HOME, notes="", memory=False, full_memory=False):
    return recordings.configure(
        folder=folder, home=home, notes=notes, memory=memory, full_memory=full_memory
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
        argv, name=NAME, home=HOME, default_folder=DEFAULT, title=TITLE
    )
