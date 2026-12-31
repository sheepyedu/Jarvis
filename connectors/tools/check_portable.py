"""Verify a relocated helper with an empty home. No access to account data."""

import json
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

source = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory(prefix="Jarvis-Portable-") as temporary:
    root = Path(temporary)
    home = root / "另一个 用户"
    app = home / "Applications" / "MemoraX Work.app"
    shutil.copytree(source, app)
    resources = app / "Contents/Resources/Connector"
    exe = app / "Contents/MacOS/MemoraX Work"
    env = {"HOME": str(home), "PATH": "/bin:/usr/bin", "LC_ALL": "en_US.UTF-8"}
    subprocess.run(
        ["/usr/bin/codesign", "--verify", "--strict", "--deep", app], check=True
    )
    subprocess.run([exe, "--connector", "self-check"], env=env, cwd=root, check=True)

    def run(*args, code=0, request=None):
        p = subprocess.run(
            [
                resources / "python/bin/python3.12",
                "-I",
                "-B",
                "-S",
                resources / "run.py",
                *args,
            ],
            env=env,
            cwd=root,
            input=json.dumps(request).encode() if request else None,
            check=False,
            capture_output=True,
            timeout=35,
        )
        assert p.returncode == code, (args, p.returncode, p.stderr[:180])
        if not code:
            return json.loads(p.stdout)

    sources = run("--cli", "describe")["sources"]
    assert set(sources) == {
        "antigravity", "browser", "calendar", "claude", "codex", "codex-remote",
        "eml", "feishu", "github", "gmail", "imap", "jarvis-pulse", "just-press-record",
        "messages", "notion", "orca", "tencent-meeting", "usage", "whatsapp", "x", "zoom",
    }
    assert sources["x"]["auth"] == "local_archive" and not sources["x"]["scheduled"]
    assert sources["feishu"]["auth"] == "browser_oauth"
    assert "app_password_imap" in sources["gmail"]["auth_options"]
    assert "personal_access_token" in sources["github"]["auth_options"]
    assert set(sources["browser"]["browsers"]) == {"safari", "chrome", "edge", "brave"}
    assert run("--cli", "jarvis", "status")["installed"]
    run("--sync", "login", "gmail", code=77)
    run("--cli", "github", "deploy", code=64)
    run("--cli", "wechat", "sync", code=64)
    run("batch", "invalid", code=2)
    file = home / "Library/Safari/History.db"
    file.parent.mkdir(exist_ok=True, parents=True)
    db = sqlite3.connect(file)
    db.executescript("""CREATE TABLE history_items(id INTEGER PRIMARY KEY,url);
        CREATE TABLE history_visits(id INTEGER PRIMARY KEY,history_item,visit_time REAL,title);
        INSERT INTO history_items VALUES(1,'https://example.com/test');
        INSERT INTO history_visits VALUES(1,1,800000000,'Test');""")
    db.close()
    assert run("browser", "discover")["result"] == ["safari:Default"]
    assert run("browser", "bind", "--include", "safari:Default")["ok"]

    def setup(source, operation, code=0, **options):
        return run(
            "--setup",
            request=dict(source=source, operation=operation, **options),
            code=code,
        )

    # An unconfigured home must never auto-adopt the builder's login.
    for provider in ("gmail", "imap", "notion", "zoom"):
        setup(provider, "check", 1)
    assert not list(
        (home / "Library/Application Support/Jarvis/connectors").rglob("*.ref")
    )
    snapshot = setup("browser", "inventory")
    assert snapshot["selected"] == ["safari:Default"]
    setup("browser", "apply", 1, selected=["safari:Default"], revision="stale")
    assert setup(
        "browser", "apply", selected=snapshot["selected"], revision=snapshot["revision"]
    )["ok"]
    jobs = {x["id"] for x in setup("jarvis", "inventory")["rows"]}
    assert {"orca", "antigravity", "claude"} <= jobs and "local_agents" not in jobs
    categories = setup("x", "inventory")
    assert {r["id"] for r in categories["rows"]} == {"post", "reply", "like", "bookmark"}
    setup("x", "apply", 1, account="demo", revision=categories["revision"], selected=["post"])
    assert not (home / "Library/Application Support/Jarvis/x/settings.json").exists()
    setup("x", "apply", 1, selected=["history"], revision="stale")
    # Exercise the same inventory/apply request as the desktop, with no Chrome profile.
    run("--cli", "x", "install", code=64)
    archive = home / "X 归档.zip"
    with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as z:
        rows = {
            "account": [{"account": {"username": "demo", "accountId": "12345"}}],
            "tweets": [{"tweet": {"id_str": "1001", "full_text": "测试"}},
                       {"tweet": {"id_str": "1002", "full_text": "ok", "in_reply_to_status_id_str": "1001"}}],
            "like": [{"like": {"tweetId": "1003", "fullText": "example"}}],
            "bookmark": [{"bookmark": {"tweetId": "1004"}}],
        }
        for name, data in rows.items():
            z.writestr("export/data/" + name + ".js",
                       "window.YTD." + name + ".part0 = " + json.dumps(data) + ";")
    cfg = home / "Library/Application Support/Jarvis/x/settings.json"
    setup("x", "apply", 1, account="other", selected=["post"],
          revision=categories["revision"], path=str(archive))
    assert not cfg.exists()
    for added in (4, 0):
        receipt = setup("x", "apply", account="@demo", path=str(archive),
                        revision=setup("x", "inventory")["revision"],
                        selected=["post", "reply", "like", "bookmark"])
        assert receipt["observed"] == 4 and receipt["new"] == added, receipt
    assert json.loads(cfg.read_text())["mode"] == "archive"
    assert not (home / "Library/Application Support/Google/Chrome").exists()
    with sqlite3.connect(cfg.parent / "events.sqlite3") as cache:
        assert cache.execute("select count(*) from events").fetchone() == (4,)
    print("PASS X ZIP: wrong user rejected, four categories imported twice without duplicates or Chrome")
    setup("gmail", "google", 1, path=str(root / "missing.json"))
    setup("gmail", "purge", 1)
    setup("zoom", "sync", 1, days=75)
    setup("wechat", "inventory", 1)
    for _ in range(2):
        assert run("batch", "browser")["sources"]["browser"]["ok"]
    cache = home / "Library/Application Support/Jarvis/browser/visits.sqlite3"
    assert sqlite3.connect(cache).execute("select count(*) from visits").fetchone() == (
        1,
    )
    # The host is empty. Create history files only, no application, extension or browser state.
    expected = {"safari:Default"}
    for family, folder in (("chrome", "Google/Chrome"), ("edge", "Microsoft Edge"),
                           ("brave", "BraveSoftware/Brave-Browser")):
        expected.add(family + ":Profile 1")
        profile = home / "Library/Application Support" / folder / "Profile 1"
        profile.mkdir(parents=True)
        with sqlite3.connect(profile / "History") as history:
            history.executescript("""
                CREATE TABLE urls(id INTEGER PRIMARY KEY,url,title,hidden DEFAULT 0);
                CREATE TABLE visits(id INTEGER PRIMARY KEY,url,visit_time INTEGER,visit_duration,originator_cache_guid,transition);
                INSERT INTO visits VALUES(1,1,13380163200000000,1000000,'',0);
            """)
            history.execute("INSERT INTO urls VALUES(1,?,'History sample',0)",
                            ("https://example.org/" + family,))
    inventory = setup("browser", "inventory")
    assert {r["id"] for r in inventory["rows"]} == expected
    assert setup("browser", "apply", selected=sorted(expected), revision=inventory["revision"])["ok"]
    assert run("batch", "browser")["sources"]["browser"]["ok"]
    with sqlite3.connect(cache) as browser:
        assert browser.execute("select count(*) from visits").fetchone() == (4,)
    print("PASS Safari, Chrome, Edge and Brave history fixtures without extensions")
    mail = root / "test.eml"
    mail.write_text(
        "Subject: Fixture\nFrom: demo@example.org\nMessage-ID: <one@example.org>\n\nExample"
    )
    assert run("--cli", "sync", "eml", "--path", str(mail), "--limit", "1")
    assert run("--cli", "sync", "eml", "--path", str(mail), "--limit", "1")
    assert not list(app.rglob("*.pyc"))
    assert not list(app.rglob("*.sqlite*"))
    assert not list(app.rglob("*.pem")) or all(
        p.name == "cacert.pem" for p in app.rglob("*.pem")
    )
    print(
        f"PASS relocated bundle, clean HOME, {len(sources)} adapters, Safari & EML sync, no duplicate, rejected invalid jobs"
    )
