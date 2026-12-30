"""Internal one-command desktop pipe. No source names, model keys or prompts in argv."""

import argparse
import asyncio
import json
import os
import sys
from pathlib import Path

from dreamlite.store import pack, require

from .ledger import Library
from .lite import Interrupted, study


async def execute(library, request, exchange):
    command = request["command"]
    if command == "study":
        return await study(library, request, exchange)
    with library.lock() as directory:
        if command == "sync":
            return library.sync()
        if command == "create":
            return {"id": library.create(request["name"])}
        with library.open(request["project"]) as store:
            library.reconcile(store)
            if command == "add":
                require(request["epoch"] == store.snapshot()[2])
                library.add(store, directory, request["selection"])
            elif command == "inspect":
                return library.inspect(store, request)
            else:
                require(command == "show")
            return library.show(store)


def receive():
    line = sys.stdin.buffer.readline(2 * 1024 * 1024)
    if not line.endswith(b"\n"):
        raise Interrupted
    return json.loads(line)


def main(argv=None):
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True, type=Path)
    args = parser.parse_args(argv)
    seq = 0

    async def exchange(role, prompt, fingerprint):
        nonlocal seq
        seq += 1
        print(
            pack(
                {"seq": seq, "role": role, "prompt": prompt, "fingerprint": fingerprint}
            ),
            flush=True,
        )
        reply = receive()
        require(reply["seq"] == seq)
        return reply["text"]

    try:
        result = asyncio.run(execute(Library(args.root), receive(), exchange))
        print(pack({"result": result}), flush=True)
        return 0
    except Exception:  # noqa: BLE001 - never disclose payloads across the pipe
        # Parser, filesystem, SQLite and model errors can contain private data.
        print(pack({"failed": True}), flush=True)
        return 1


if __name__ == "__main__":
    sys.exit(main())
