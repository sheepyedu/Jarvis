"""Isolated macOS integration checks. No SSH, user profiles or external agents."""
import base64
from contextlib import closing
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import sqlite3
import struct
import subprocess
import sys
import tempfile
import time
import wave
import zlib

ROOT = Path(__file__).resolve().parents[1]
DAEMON = ROOT / "Resources/JarvisRemote/jarvis_remote_daemon.py"
CHUNK = 384 * 1024


def wait_for(fn, timeout=10):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if result := fn():
            return result
        time.sleep(0.05)
    raise AssertionError(f"Timed out waiting for {fn}")


def png(width, height, header_only=False):
    def block(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    pixels = b"" if header_only else (b"\0" + b"\x33\x66\x99" * width) * height
    return (b"\x89PNG\r\n\x1a\n" + block(b"IHDR", header)
            + block(b"IDAT", zlib.compress(pixels)) + block(b"IEND", b""))


def fixtures(root):
    video = os.urandom(1_230_567)
    for name in ("video.mp4", "changing.bin", "changed-last.bin", "interrupt.mp4"):
        (root / name).write_bytes(video)
    (root / "empty.mp4").touch()
    (root / "说明.md").write_text("# 远程文件\n", encoding="utf-8")
    small = png(13, 7)
    for i in range(140):
        (root / f"{i}.png").write_bytes(small)
    large = png(1152, 1152)
    for i in range(6):
        (root / f"large{i}.png").write_bytes(large)
    (root / "bomb.png").write_bytes(png(8192, 4097, True))
    (root / "wide.png").write_bytes(png(32769, 1, True))
    with wave.open(str(root / "audio.wav"), "wb") as audio:
        audio.setparams((1, 2, 44100, 0, "NONE", ""))
        audio.writeframes(bytes(44100 * 2 * 15))
    # The daemon launches a real owner and reads stdout from this isolated JSONL agent.
    agent = root / "codex"
    agent.write_text(f"#!{sys.executable}\n" + r'''
import json, signal, sys
signal.alarm(180)
for i in range(1, 242):
    print(json.dumps({"n": i, "text": "x" * (110000 if i == 230 else 1400)}))
sys.stdout.flush()
for line in sys.stdin:
    print(json.dumps({"echo": json.loads(line)}), flush=True)
''')
    agent.chmod(0o700)


class Daemon:
    def __init__(self, root):
        ready = root / "state/daemon.json"
        wait_for(ready.exists)
        self.pin = json.loads(ready.read_text())
        self.headers = {"Authorization": "Bearer " + self.pin["auth_token"]}

    def connect(self):
        return http.client.HTTPConnection("127.0.0.1", self.pin["port"], timeout=10)

    def call(self, path, data=None):
        with closing(self.connect()) as conn:
            conn.request("GET" if data is None else "POST", "/v1/" + path,
                         body=None if data is None else json.dumps(data), headers=self.headers)
            response = conn.getresponse()
            result = json.load(response)
            assert response.status == 200, (path, result)
            return result


def history(root, daemon, sid):
    url = "agent/events?session_id=" + sid

    def page(params=""):
        return daemon.call(url + params)

    wait_for(lambda: page("&limit=1")["latest_seq"] == 241)
    recent = page("&direction=hydrate&limit=80")
    assert recent["verdict"] == "live" and recent["has_older"] and not recent["has_more"]
    rows = recent["events"]
    assert [r["seq"] for r in rows] == list(range(162, 242))
    short = rows[-12]
    assert short["seq"] == 230 and short["truncated"] and short["event"]["truncated"]
    full = daemon.call(f"agent/event?session_id={sid}&seq=230")
    raw = json.dumps(full["event"]).encode()
    assert full["event"] == {"n": 230, "text": "x" * 110000}
    assert short["full_bytes"] == full["full_bytes"] == len(raw)
    assert short["event"]["head"].encode() == raw[:16384]
    expected = rows
    while len(json.dumps(expected).encode()) > 50000:
        expected = expected[len(expected) // 2:]
    assert 1 < len(expected) < 80 and page("&direction=hydrate&limit=80&budget_bytes=50000")["events"] == expected
    older = "&direction=older&before_seq=241&limit="
    for requested, count in [(-1, 1), (0, 1), (37, 37), (999, 200)]:
        result = page(older + str(requested))
        assert [r["seq"] for r in result["events"]] == list(range(241-count, 241))
    # Remove a retained prefix from this isolated, quiescent journal to exercise gap recovery.
    with closing(sqlite3.connect(root / "state/sessions.sqlite3")) as db, db:
        db.execute("DELETE FROM events WHERE session_id=? AND seq<=20", (sid,))
    gap = page("&after_seq=5")
    assert gap["journal_gap"] and gap["oldest_seq"] == 21
    recovered = page("&direction=hydrate&limit=80")
    assert not recovered["journal_gap"] and recovered["events"] == rows
    with closing(daemon.connect()) as conn:
        conn.request("GET", "/v1/" + url + "&after_seq=241",
                     headers=dict(daemon.headers, Accept="text/event-stream"))
        response = conn.getresponse()
        assert response.status == 200 and response.getheader("Content-Type") == "text/event-stream"

        def frame():
            line = response.readline()
            assert line.startswith(b"data: ") and response.readline() == b"\n"
            return json.loads(line[6:])

        assert frame()["events"] == []
        packet = {"id": 42, "method": "initialize"}
        assert daemon.call("agent/send", dict(session_id=sid, message=packet))["queued"]
        assert frame()["events"] == [{"seq": 242, "event": {"echo": packet}}]
    print("PASS 3/7 live daemon hydrate, halving, truncation/full fetch, clamping, gap recovery and SSE", flush=True)


def upload(root, daemon, sid):
    data = os.urandom(900 * 1024)
    sizes = []
    for offset in range(0, len(data), CHUNK):
        chunk = data[offset:offset+CHUNK]
        sizes.append(len(chunk))
        final = offset + len(chunk) == len(data)
        result = daemon.call("fs/upload_chunk", dict(session_id=sid, upload_id="fixture", filename="附件.bin",
                                                     offset=offset, data_b64=base64.b64encode(chunk).decode(), final=final))
        assert result["size"] == offset + len(chunk) and result["complete"] == final
    assert sizes == [CHUNK, CHUNK, 132 * 1024]
    path = Path(result["path"])
    assert root.resolve() in path.resolve().parents and path.parent.name == sid
    assert hashlib.sha256(path.read_bytes()).digest() == hashlib.sha256(data).digest()
    daemon.call("agent/stop", dict(session_id=sid))
    wait_for(lambda: daemon.call("agent/events?limit=1&session_id=" + sid)["verdict"] == "exited")
    wait_for(lambda: not path.parent.exists())
    print("PASS 7/7 three upload chunks, SHA-256 and session cleanup", flush=True)


SWIFT = r'''
import CryptoKit
import AVFoundation

private func check(_ ok: Bool, line: Int = #line) {
    precondition(ok, "Remote media assertion failed on Swift line \(line)")
}

private func ladder() {
    typealias L = SshReconnectLadder
    let active: [Double] = [1,2,5,5,10,10,10,30,30]
    let idle: [Double] = [60,120,300]
    check(L.activeBackoffSeconds == active && L.idleBackoffSeconds == idle)
    for isIdle in [false,true] {
        let delays = isIdle ? idle : active
        for i in 0...12 {
            let base = delays[min(i,delays.count-1)]
            check(L.delay(attempt:i,idle:isIdle,jitterFraction:-1) == base)
            check(L.delay(attempt:i,idle:isIdle,jitterFraction:1) == base * 1.2)
            for _ in 0..<25 { check((base...base * 1.2).contains(L.delay(attempt:i,idle:isIdle))) }
        }
    }
    check(!L.isClockJump(elapsed:14,expectedHeartbeat:10))
    check(!L.isClockJump(elapsed:15,expectedHeartbeat:10))
    check(L.isClockJump(elapsed:15.001,expectedHeartbeat:10))
    check(L.classifyError("REMOTE HOST IDENTIFICATION HAS CHANGED") == .hostKeyChanged)
    check(L.classifyError("Permission denied") == .authRequired)
    check(L.classifyError("host_reinstalled") == .serverReplaced)
    check(L.classifyError("Connection reset") == .reconnecting)
    check(!L.shouldGiveUp(failedHandshakes:8) && L.shouldGiveUp(failedHandshakes:9))
    print("PASS 1/7 reconnect ladder, jitter, clock, error classification and give-up")
}

private func reveal() {
    let start = Date(timeIntervalSince1970:1000)
    for delay in [2.0,5.0] {
        var state = CalmStatusReveal(revealDelay:delay)
        func visible(_ t:Double, _ down:Bool) -> Bool { state.update(isDown:down,now:start.addingTimeInterval(t)) }
        check(!visible(0,true) && !visible(delay-0.01,true) && !visible(delay,false))
        check(state.downSince == nil)
        let shown = 10+delay
        check(!visible(10,true) && !visible(shown-0.1,true) && visible(shown,true))
        check(state.downSince == start.addingTimeInterval(10))
        check(visible(shown+0.1,false) && visible(shown+1.99,false) && !visible(shown+2,false))
        check(!visible(30,true) && visible(30+delay,true) && visible(40,true))
        check(state.downSince == start.addingTimeInterval(30))
        check(visible(41,false) && visible(41.99,false) && !visible(42,false))
    }
    print("PASS 2/7 chat and terminal blips, downSince, minimum visibility and healthy hold")
}

// Real /fs requests with the production JSON validators. Mutation occurs after
// a successful read so both the per-chunk and final-stat fences are exercised.
private actor LoopbackFS: RemoteFSBackend {
    let port:Int, token:String, instance:String
    let http:URLSession
    var reads = [Int]()
    var inFlight = 0, peak = 0
    var disconnected = false
    init(_ pin:[String:Any]) {
        port=pin["port"] as! Int
        token=pin["auth_token"] as! String
        instance=pin["server_instance_id"] as! String
        let config=URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary=[:]
        config.timeoutIntervalForRequest=8
        http=URLSession(configuration:config)
    }
    func reset() { reads=[]; peak=0 }
    func disconnect(_ value:Bool) { disconnected=value }
    func call(_ context:ChatRemoteContext, _ action:String, _ args:[String:Any]) async throws -> [String:Any] {
        guard instance == context.serverInstanceID else {throw RemoteFailure.untrusted("server replaced")}
        if disconnected {throw RemoteFailure.disconnected("tunnel closed")}
        var req=URLRequest(url:URL(string:"http://127.0.0.1:\(port)/v1/fs/\(action)")!)
        req.httpMethod="POST"
        req.httpBody=try JSONSerialization.data(withJSONObject:args)
        req.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
        inFlight+=1
        peak=max(peak,inFlight)
        defer {inFlight-=1}
        let (data,response)=try await http.data(for:req)
        let row=try JSONSerialization.jsonObject(with:data) as! [String:Any]
        guard (response as! HTTPURLResponse).statusCode == 200 else {throw RemoteFailure.service(row["error"] as! String)}
        return row
    }
    func stat(context:ChatRemoteContext,path:String) async throws -> RemoteFileStat {
        try await RemoteFileStat.parse(call(context,"stat",["path":path]))
    }
    func readChunk(context:ChatRemoteContext,path:String,offset:Int64,length:Int) async throws -> RemoteChunkReply {
        reads.append(length)
        let reply=try await RemoteChunkReply.parse(call(context,"read_chunk",["path":path,"offset":offset,"length":length]))
        if (offset == 0 && (path.hasSuffix("/changing.bin") || path.hasSuffix("/interrupt.mp4"))) ||
           (reply.eof && path.hasSuffix("/changed-last.bin")) {
            let handle=try FileHandle(forWritingTo:URL(fileURLWithPath:path))
            try handle.seekToEnd()
            try handle.write(contentsOf:Data([0]))
            try handle.close()
            try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSince1970:123)],ofItemAtPath:path)
        }
        return reply
    }
}

private struct Checks {
    let root:URL
    let context:ChatRemoteContext
    let fs:LoopbackFS
    let video:Data
    let session:URLSession
    init() throws {
        let dir=URL(fileURLWithPath:ProcessInfo.processInfo.environment["JARVIS_WORK_FIXTURE"]!)
        root=dir
        let pin=try JSONSerialization.jsonObject(with:Data(contentsOf:dir.appendingPathComponent("state/daemon.json"))) as! [String:Any]
        context=ChatRemoteContext(serverID:"local-fixture",serverInstanceID:pin["server_instance_id"] as! String,workspacePath:dir.path)
        fs=LoopbackFS(pin)
        video=try Data(contentsOf:dir.appendingPathComponent("video.mp4"))
        let config=URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary=[:]
        config.timeoutIntervalForRequest=10
        config.urlCache=nil
        session=URLSession(configuration:config)
    }
    func read() async throws {
        let reader=RemoteFilePreviewReader(backend:fs)
        let chunk=384*1024
        let data=try await reader.readAll(context:context,path:"./video.mp4")
        check(SHA256.hash(data:data) == SHA256.hash(data:video))
        check(await fs.reads == [chunk,chunk,chunk,video.count-3*chunk])
        let note=try await reader.readAll(context:context,path:"说明.md")
        check(String(decoding:note,as:UTF8.self) == "# 远程文件\n")
        for name in ["../file","dir/../../file","bad\u{00}name","dir/\nfile"] {
            do { _=try RemoteFilePreviewReader.resolve(context:context,path:name); preconditionFailure() }
            catch RemoteMediaError.invalidPath {}
        }
        do { _=try await reader.readAll(context:context,path:"video.mp4",maxBytes:10); preconditionFailure() }
        catch RemoteMediaError.fileTooLarge {}
        for name in ["changing.bin","changed-last.bin"] {
            do { _=try await reader.readAll(context:context,path:name); preconditionFailure() }
            catch RemoteMediaError.fileChangedDuringRead {}
        }
        let dest=root.appendingPathComponent("saved")
        try note.write(to:dest)
        do { try await reader.download(context:context,path:"changing.bin",to:dest); preconditionFailure() }
        catch RemoteMediaError.fileChangedDuringRead {}
        check(try Data(contentsOf:dest) == note)
        try await reader.download(context:context,path:"video.mp4",to:dest)
        check(try Data(contentsOf:dest) == video)
        let attrs=try FileManager.default.attributesOfItem(atPath:dest.path)
        check((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        print("PASS 4/7 verified 384 KiB chunks, SHA-256, UTF-8, TOCTOU during/after read, atomic download")
    }

    func images() async throws {
        let png=try Data(contentsOf:root.appendingPathComponent("0.png"))
        let image=try ImageBombGuard.decodeSafeThumbnail(data:png)
        check(image.width == 13 && image.height == 7)
        for data in [png + Data(count:8*1024*1024),try Data(contentsOf:root.appendingPathComponent("bomb.png")),
                     try Data(contentsOf:root.appendingPathComponent("wide.png"))] {
            do { _=try ImageBombGuard.decodeSafeThumbnail(data:data,maxPixelSize:6144); preconditionFailure() }
            catch RemoteMediaError.imageBombRejected {}
        }
        let cache=RemoteThumbnailCache(backend:fs)
        func load(_ name:String) async throws {
            _=try await cache.loadImage(file:TranscriptFile(path:name+".png",location:""),context:context)
        }
        await fs.reset()
        try await withThrowingTaskGroup(of:Void.self) { group in
            for i in 0..<128 { group.addTask { try await load(String(i)) } }
            try await group.waitForAll()
        }
        check(await fs.peak == 2)
        check(await cache.count == 128)
        // Establish known recency independently of the first 128 completions.
        for i in 0..<128 { try await load(String(i)) }
        try await load("0")
        for i in 128..<140 { try await load(String(i)) }
        check(await cache.count == 128)
        check(await cache.totalBytes <= 16*1024*1024)
        check(await fs.reads.count == 140)
        try await load("0")
        check(await fs.reads.count == 140)
        try await load("1")
        check(await fs.reads.count == 141)
        for i in 0..<6 {
            try await load("large\(i)")
            check(await cache.totalBytes <= 16*1024*1024)
        }
        check(await cache.count < 6)
        check(await cache.totalBytes > 0)
        print("PASS 5/7 PNG bomb gates, concurrent limit, true LRU promotion, item and byte eviction")
    }

    @discardableResult func request(_ url:URL, _ status:Int, method:String="GET", range:String?=nil,
                                    body:Data=Data()) async throws -> HTTPURLResponse {
        var req=URLRequest(url:url)
        req.httpMethod=method
        req.setValue(range,forHTTPHeaderField:"Range")
        let (data,reply)=try await session.data(for:req)
        let http=reply as! HTTPURLResponse
        check(http.statusCode == status)
        check(data == body)
        check(http.value(forHTTPHeaderField:"Cache-Control") == "no-store")
        return http
    }

    func ranges() async throws {
        let proxy=RemoteMediaRangeProxy(backend:fs)
        let url=try await proxy.register(context:context,remotePath:"video.mp4",filename:"video.mp4")
        let token=url.deletingLastPathComponent().lastPathComponent
        check(url.host == "127.0.0.1" && url.path == "/media/\(token)/video.mp4" && token.count == 32)
        let total=video.count
        await fs.reset()
        let head=try await request(url,200,method:"HEAD")
        check(head.value(forHTTPHeaderField:"Content-Length") == String(total))
        check(head.value(forHTTPHeaderField:"Accept-Ranges") == "bytes")
        check(head.value(forHTTPHeaderField:"Content-Type") == "video/mp4")
        let partial=try await request(url,206,method:"HEAD",range:"bytes=12-25")
        check(partial.value(forHTTPHeaderField:"Content-Range") == "bytes 12-25/\(total)")
        check(partial.value(forHTTPHeaderField:"Content-Length") == "14")
        check(await fs.reads.isEmpty)
        let first=try await request(url,206,range:"bytes=0-65535",body:video[..<65536])
        check(first.value(forHTTPHeaderField:"Content-Range") == "bytes 0-65535/\(total)")
        check(first.value(forHTTPHeaderField:"Content-Length") == "65536")
        await fs.reset()
        let multi=try await request(url,206,range:"bytes=100000-700000",body:video[100000...700000])
        check(multi.value(forHTTPHeaderField:"Content-Range") == "bytes 100000-700000/\(total)")
        check(await fs.reads == [262144,262144,75713])
        try await request(url,206,range:"bytes=-37",body:video.suffix(37))
        try await request(url,206,range:"bytes=\(total-15)-",body:video.suffix(15))
        try await request(url,206,range:"bytes=\(total-10)-9999999999999999999999",body:video.suffix(10))
        try await request(url,200,body:video)
        for value in ["bytes=99999999-","bytes=4-2","bytes=-0","bytes=-","bytes=+1-2","bytes=1-2,5-6","bad=0-1"] {
            let bad=try await request(url,416,range:value)
            check(bad.value(forHTTPHeaderField:"Content-Range") == "bytes */\(total)")
        }
        let post=try await request(url,405,method:"POST")
        check(post.value(forHTTPHeaderField:"Allow") == "GET, HEAD")
        try await request(url.deletingLastPathComponent().appendingPathComponent("other"),404)
        let empty=try await proxy.register(context:context,remotePath:"empty.mp4",filename:"空 文件.mp4")
        try await request(empty,200)
        try await request(empty,416,range:"bytes=0-")
        await proxy.unregister(token:empty.deletingLastPathComponent().lastPathComponent)
        try await request(empty,404)
        await fs.disconnect(true)
        try await request(url,502)
        await fs.disconnect(false)
        try await request(url,200,method:"HEAD")
        let replaced=ChatRemoteContext(serverID:context.serverID,serverInstanceID:"other",workspacePath:context.workspacePath)
        let stale=try await proxy.register(context:replaced,remotePath:"video.mp4",filename:"video.mp4")
        try await request(stale,410)
        try await request(stale,404)
        let changed=try await proxy.register(context:context,remotePath:"interrupt.mp4",filename:"interrupt.mp4")
        do {
            let (data,_)=try await session.data(from:changed)
            check(data.count <= 262144)
        } catch is URLError {}
        try await request(changed,404)
        let audio=try await proxy.register(context:context,remotePath:"audio.wav",filename:"audio.wav")
        let asset=AVURLAsset(url:audio)
        check(try await asset.load(.isPlayable))
        await proxy.unregister(token:audio.deletingLastPathComponent().lastPathComponent)
        try FileManager.default.removeItem(at:root.appendingPathComponent("video.mp4"))
        try await request(url,410)
        try await request(url,404)
        print("PASS 6/7 real HTTP HEAD/GET/POST, single and multi-chunk ranges, 404/405/410/416/502, interrupted stream and playable AVURLAsset")
    }
}

@main struct MediaChecks {
    static func main() async throws {
        if CommandLine.arguments.last == "timing" { ladder(); reveal(); return }
        let run=try Checks()
        try await run.read()
        try await run.images()
        try await run.ranges()
    }
}
'''


def build(root):
    developer = subprocess.check_output(["bash", "Tools/developer-dir.sh"], cwd=ROOT, text=True).strip()
    sdk = Path(subprocess.check_output(
        ["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True,
        env=dict(os.environ, DEVELOPER_DIR=developer),
    ).strip()).resolve()
    print(f"Compiling with {sdk.name}", flush=True)
    app = ROOT / "Jarvis/JarvisApp.swift"
    sources = sorted(str(p) for p in app.parent.glob("*.swift") if p != app)
    program = re.sub(r"@main struct JarvisDesktop .*?^}", "", app.read_text(), count=1, flags=re.M | re.S)
    binary = root / "media-check"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-D", "JARVIS_ASSISTANT_FIXTURE", "-D", "JARVIS_WORK_TEST",
                    "-D", "JARVIS_MEMORY_TEST", "-whole-module-optimization", "-Onone", "-swift-version", "5",
                    "-sdk", str(sdk), "-target", os.uname().machine + "-apple-macos26.0", *sources, "-", "-o", str(binary)],
                   input=program + "\n" + SWIFT, text=True, check=True, cwd=ROOT, env=dict(os.environ, DEVELOPER_DIR=developer))
    return str(binary)


def main(root):
    binary = build(root)
    env = dict(HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root), PATH=str(root)+":/usr/bin:/bin",
               JARVIS_WORK_FIXTURE=str(root), JARVIS_PROJECT_ROOT=str(root), NSUnbufferedIO="YES", LANG="en_US.UTF-8")
    subprocess.run([binary, "timing"], env=env, cwd=root, check=True, timeout=20)
    fixtures(root)
    process = subprocess.Popen([sys.executable, "-I", "-B", str(DAEMON), "--state", str(root / "state")],
                               env=env, cwd=root, stdin=subprocess.DEVNULL)
    sid = None
    try:
        daemon = Daemon(root)
        session = daemon.call("agent/launch", dict(agent="codex", cwd=str(root), operation_id="media"))
        sid = session["session_id"]
        assert session["verdict"] == "live"
        history(root, daemon, sid)
        subprocess.run([binary, "media"], env=env, cwd=root, check=True, timeout=120)
        upload(root, daemon, sid)
        sid = None
    finally:
        try:
            if sid:
                daemon.call("agent/stop", dict(session_id=sid))
                wait_for(lambda: daemon.call("agent/events?limit=1&session_id=" + sid)["verdict"] == "exited")
        finally:
            process.terminate()
            process.wait(timeout=10)
    print("PASS all 7 remote media and pagination groups")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Run with Python assertions enabled")
    with tempfile.TemporaryDirectory(prefix="Jarvis-Remote-Media-") as tmp:
        main(Path(tmp).resolve())
