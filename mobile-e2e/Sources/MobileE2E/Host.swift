import Foundation
import CryptoKit
import JarvisMobileCore
@testable import DeskTwin

func sendWire(_ socket: URLSessionWebSocketTask, _ value: Wire) async throws {
    try await socket.send(.string(String(decoding: value.mobileData(), as: UTF8.self)))
}
func readWire(_ socket: URLSessionWebSocketTask) async throws -> Wire {
    switch try await socket.receive() {
    case .data(let data): return try Native.json(data)
    case .string(let s): return try Native.json(Data(s.utf8))
    @unknown default: throw Fault("unknown WS type")
    }
}

@MainActor final class Peer {
    let ws: URLSessionWebSocketTask
    let cid: String
    var auth: MobileHandshake
    init(_ ws: URLSessionWebSocketTask, _ cid: String, _ auth: MobileHandshake) {
        self.ws = ws; self.cid = cid; self.auth = auth
    }
    func send(_ payload: Wire) async throws {
        let frame = try auth.cipher.seal(payload)
        try await sendWire(ws, ["to":cid,"frame":frame])
        ev.add("encrypted_downlinks")
    }
}

// The twin owns scheduling, fault barriers and a synthetic desk. Pairing,
// crypto, RPCs, persistence, field revisions, gates, leases and voice all use
// the desktop's actual implementation (compiled as DeskTwin).
@MainActor final class Host {
    let lab: RelayLab
    let root: URL
    let desk = MobileTestBackend()
    let store: MobilePairingStore
    let push: MobilePushBridge
    var sync: MobileSyncCoordinator
    let bridge = MobileVoiceBridge()
    let session = URLSession(configuration:.ephemeral)
    var rid: String { store.hostRID }
    var rooms = [String:URLSessionWebSocketTask]()
    var peers = [String:Peer]()
    var skew: TimeInterval = 0
    var errors = [String]()
    var rejects = [String]()
    var requests = [MobileEnvelope]()
    var receipts = [String:[MobileBody]]()
    var committed = [String]()
    var beforeCommit: ((MobileEnvelope) async throws -> Void)?
    var voiceQueue = [(String,String,Wire)]()
    var syncEvents = [MobileSyncDelta]()
    var streamEvents = false
    var audio = [(String,Int,Data)]()
    var cancelled = [Int]()
    var hangups = [Bool]()
    var completed = [(String,UUID)]()
    var rate = [Double]()
    var lastOutput = 0.0
    var gaps = 0
    var snapshots = 0

    init(_ lab: RelayLab) throws {
        self.lab = lab
        root = ev.scratch.appendingPathComponent("host-" + uid())
        store = MobilePairingStore(root: root)
        sync = MobileSyncCoordinator(root:root,backend:desk)
        push = MobilePushBridge(store:store)
        try store.configure(relayURL:lab.base,accessToken:"")
        try store.setEnabled(true)
        configure()
        bridge.output = { [weak self] sid,op,body in self?.voiceQueue.append((sid,op,body)) }
        bridge.onAudio = { [weak self] id,turn,pcm in self?.audio.append((id,turn,pcm)) }
        bridge.onCancel = { [weak self] _,turn in self?.cancelled.append(turn) }
        bridge.onHangup = { [weak self] _,keep in self?.hangups.append(keep) }
        bridge.backgroundDone = { [weak self] id,chat in self?.completed.append((id,chat)) }
    }
    func configure() {
        sync.voiceStart = { [bridge] body,device,sid in try bridge.start(body,sid:sid,deviceID:device.id) }
        sync.sendPush = { [push] id in try await push.test(deviceID:id) }
        sync.onEvent = { [weak self] delta in
            if self?.streamEvents == true { self?.syncEvents.append(delta) }
        }
    }
    func restartSync() {
        sync = MobileSyncCoordinator(root:root,backend:desk)
        configure()
    }
    func open(_ room: String? = nil) async throws {
        let room = room ?? rid
        let ws = session.webSocketTask(with:lab.socket(room))
        ws.maximumMessageSize = 524288
        ws.resume()
        let status = try await readWire(ws)
        try require(status.mobileBool("host_online") == true, "host did not join relay")
        rooms[room] = ws
        Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let packet = try await readWire(ws)
                    guard let self, self.rooms[room] === ws else { return }
                    if packet.mobileString("t") == "relay_status" {
                        if packet.mobileInt("clients") == 0 { self.clear(ws) }
                        continue
                    }
                    let cid = try need(packet.mobileString("cid"))
                    let frame = try need(packet["frame"] as? Wire)
                    try await self.receive(ws, room, cid, frame)
                }
            } catch {
                guard let self, self.rooms[room] === ws else { return }
                if ws.closeCode != .goingAway && !(error is URLError) {
                    self.errors.append("Host loop: \(error)")
                }
                self.rooms[room] = nil
                self.clear(ws)
            }
        }
    }
    func clear(_ ws: URLSessionWebSocketTask) {
        for (cid,peer) in peers where peer.ws === ws {
            sync.disconnect(deviceID:peer.auth.deviceID,sid:peer.auth.cipher.sid)
            bridge.disconnect(peer.auth.cipher.sid)
            peers[cid] = nil
        }
    }
    func close() {
        let old = rooms
        rooms.removeAll()
        for ws in old.values { clear(ws); ws.cancel(with:.goingAway,reason:nil) }
        bridge.stop()
        rate.removeAll()
    }
    func check() throws { try require(errors.isEmpty,errors.joined(separator:", ")) }
    func invite() async throws -> PairingURI {
        let token = try store.pairing(lan:"",name:"Test Mac",refresh:true)
        try require(store.qrImage != nil)
        ev.secrets.insert(Native.encode(token.code))
        try await open(token.rid)
        // Preserve all pinned keys and QR fields, converting only the endpoint
        // for local clear-WS transport. The public relay API requires WSS.
        let local = MobilePairingURI(relay:"",lan:lab.phoneURL(token.rid).absoluteString,
                         macPK:token.macPK,macIK:token.macIK,code:token.code,expires:token.expires,name:token.name)
        let qr = try PairingURI(local.link)
        try require(qr.rid == token.rid && qr.ik == store.macIK && qr.pk == store.macPK)
        return qr
    }
    func waitSlot() async throws {
        // Stay below the production 240 fps sliding limit. No relay tuning.
        while true {
            let now = uptime()
            rate.removeAll { now - $0 > 1010 }
            if rate.count < 195 { rate.append(now); return }
            try await sleepMS(max(2,Int(rate[0]+1012-now)))
        }
    }
    func receive(_ ws: URLSessionWebSocketTask,_ room: String,_ cid: String,_ frame: Wire) async throws {
        if frame.mobileString("t") == "hello" {
            let auth: MobileHandshake
            do {
                auth = try store.authenticate(frame,room:room,now:Date().addingTimeInterval(skew))
            } catch {
                rejects.append((error as? MobileError)?.rawValue ?? "authentication")
                // A generic handshake failure bounds the wait for intentionally
                // rejected probes. No reason or identity leaves the host.
                try await sendWire(ws,["to":cid,"frame":["t":"rejected"]])
                return
            }
            peers[cid] = Peer(ws,cid,auth)
            ev.add(frame["sig"] == nil ? "pairs" : "signed_reauth")
            try await sendWire(ws,["to":cid,"frame":auth.hello])
            return
        }
        guard let peer = peers[cid], let device = store.device(peer.auth.deviceID) else { return }
        let raw: Wire
        do { raw = try peer.auth.cipher.open(frame) }
        catch MobileError.replay { rejects.append("replay"); return }
        catch CryptoKitError.authenticationFailure { rejects.append("tag"); return }
        let envelope = try decode(raw,MobileEnvelope.self)
        let sid = peer.auth.cipher.sid
        ev.add("encrypted_uplinks")
        requests.append(envelope)
        if envelope.kind == .ping {
            try await waitSlot()
            try await peer.send(wire(envelope.response(body:envelope.body)))
            return
        }
        if let beforeCommit { try await beforeCommit(envelope) }
        let isMedia = envelope.op.hasPrefix("voice.") && envelope.op != "voice.start"
        let began = uptime()
        var value: Wire
        do {
            if isMedia {
                value = try bridge.handle(envelope.op,body:try wire(envelope.body),sid:sid)
            } else {
                value = try await sync.handle(raw,device:device,sid:sid,now:Date().addingTimeInterval(skew))
            }
        } catch let error as MobileError {
            value = ["ok":false,"error":error.rawValue]
        }
        ev.measure("mac_handler_ms",uptime()-began)
        if value.mobileBool("gap") == true { gaps += 1 }
        if envelope.op == "sync.snapshot" { snapshots += 1 }
        if let opID = envelope.opId {
            receipts[opID,default:[]].append(try decode(value,MobileBody.self))
            if value["error"] == nil && value["conflict"] == nil && value["needs_confirm"] == nil && value["deduped"] == nil {
                committed.append(opID)
            }
        }
        try await flush()
        if envelope.kind == .req {
            let reply = envelope.response(body:try decode(value,MobileBody.self),cursor:Int(sync.syncCursor))
            try await waitSlot()
            try await peer.send(wire(reply))
        } else if value["error"] != nil { errors.append("unexpected media error on " + envelope.op) }
    }
    func flush() async throws {
        let events = syncEvents
        syncEvents.removeAll()
        for delta in events {
            let msg = MobileEnvelope(kind:.event,op:delta.op,cursor:Int(delta.seq),body:try decode(delta.body,MobileBody.self))
            for peer in Array(peers.values) {
                try await waitSlot()
                try await peer.send(wire(msg))
            }
        }
        let pending = voiceQueue
        voiceQueue.removeAll()
        for (sid,op,body) in pending {
            let peer = try need(peers.values.first { $0.auth.cipher.sid == sid },"no active peer")
            let msg = MobileEnvelope(kind:.voice,op:op,body:try decode(body,MobileBody.self))
            try await waitSlot()
            try await peer.send(wire(msg))
        }
    }
    func revoke(_ id: String) async throws {
        try store.revoke(deviceID:id)
        sync.lock(deviceID:id)
        for (cid,peer) in peers where peer.auth.deviceID == id {
            let msg = MobileEnvelope(kind:.event,op:"device.revoke_notice",body:["device_id":.string(id)])
            try await peer.send(wire(msg))
            bridge.disconnect(peer.auth.cipher.sid)
            peers[cid] = nil
        }
    }
    func propose(_ key: String,_ title: String = "Review draft") {
        desk.dream.messages.append(.init(id:key,at:Date(),kind:"proposal",title:title,text:"Complete the review",refs:[],replay:false))
    }
    func gate(_ job: String, _ key: String) throws {
        try require(desk.work[job] != nil)
        desk.work[job]?["gates"] = [["id":key,"question":"Approve the draft?","choices":["approved","denied"]] as Wire]
        desk.work[job]?["status"] = "waiting"
        try sync.refresh()
    }
    func nativeSnapshot(_ id: String) async throws -> SyncSnapshot {
        let device = try need(store.device(id))
        let raw = try await sync.handle(["op":"sync.snapshot","body":Wire()],device:device,sid:"direct")
        try require(raw["next_offset"] == nil, "unexpected paged host comparison")
        return try decode(raw,SyncSnapshot.self)
    }
}
