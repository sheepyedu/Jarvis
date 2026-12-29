"""SQLite-backed model-driven memory. Backends are imported independently."""

from .engine import SCOPE, Track


def select(track, scope=SCOPE):
    if track == "A":
        from .astra import PROMPTS, Astra

        return Track(Astra([]), "codex app-server", PROMPTS, scope)
    if track in ("B+", "B-"):
        from .ark import PROMPTS, Ark

        return Track(Ark([], track == "B+"), "Ark Chat Completions", PROMPTS, scope)
    raise ValueError("Unknown track")
