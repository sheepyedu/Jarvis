"""Content-addressed pre-run commitment. The public file contains no questions."""

import sys

from exam import HERE, HOME, REV, SETS, ZIP, digest, load, save, sha, verify_product
from rules import config


def signature():
    files = [
        HOME / s / f for s in SETS for f in ["corpus.db", "bank.json", "docs.json"]
    ]
    return dict(
        revision=REV,
        zip_sha256=ZIP,
        design=config(),
        scripts={
            p.name: sha(p)
            for p in (HERE / "selectors.json", HERE / "exam.py", HERE / "rules.py")
        },
        files={str(p.relative_to(HOME)): sha(p) for p in files},
        bundle_inputs={p.name: sha(p) for p in sorted((HOME / "inputs").iterdir())},
    )


def verify():
    verify_product()
    sig = signature()
    assert sig == load(HOME / "seal.json") == load(HERE / "LOCK.json")
    return digest(sig)


if __name__ == "__main__":
    if "freeze" in sys.argv:
        assert not (HOME / "runs").exists()
        assert not (HOME / "seal.json").exists()
        sig = signature()
        if (HERE / "LOCK.json").exists():
            assert sig == load(HERE / "LOCK.json")
        else:
            save(HERE / "LOCK.json", sig)
        save(HOME / "seal.json", sig)
    print(verify())
