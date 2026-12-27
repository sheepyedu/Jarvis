"""Give the simulation an isolated home and an independent loopback voice peer."""
import os, pathlib, subprocess, sys, tempfile
out = pathlib.Path(__file__).resolve().parents[1] / "output/mobile-e2e"
with tempfile.TemporaryDirectory(prefix=".run.", dir=out) as folder:
    tmp = pathlib.Path(folder) / "tmp"
    tmp.mkdir()
    for name in ("relay.log", "pending.ndjson", "storage.bin", "faults.ndjson", "measurements.json"):
        (out / name).write_bytes(b"")
    env = dict(HOME=folder, CFFIXED_USER_HOME=folder, TMPDIR=str(tmp),
               LAB_HOME=folder, LAB_NODE=os.environ["LAB_NODE"], PATH="/usr/bin:/bin")
    with subprocess.Popen([env["LAB_NODE"], "codex-fixture.mjs"],env=env,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as fixture:
        try:
            env["LAB_CODEX"] = "http://127.0.0.1:" + str(int(fixture.stdout.readline()))
            code = subprocess.run(sys.argv[1:], env=env).returncode
        finally:
            fixture.stdin.close()
            try:
                fixture.wait(timeout=5)
            except subprocess.TimeoutExpired:
                fixture.terminate()
        sys.exit(code or fixture.returncode)
