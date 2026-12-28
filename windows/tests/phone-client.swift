import Foundation

// Cross-runtime probe. Compiled with the unmodified iOS JarvisMobileCore sources.
@main struct CheckWindowsPeer {
    static func line() throws -> String {
        guard let s = readLine() else { throw MobileProtocolError.invalidFrame }
        return s
    }
    static func send<T: Encodable>(_ value: T) throws {
        let line = try MobileJSON.encoder().encode(value)
        FileHandle.standardOutput.write(line + Data([10]))
    }
    static func main() throws {
        let offer = try PairingURI(line())
        let client = MobileIdentity()
        let id = UUID().uuidString
        for first in [true, false] {
            let ephemeral = MobileCrypto.EphemeralKey()
            let psk = try MobileCrypto.pairPSK(pairSecret: offer.code, macIK: offer.ik, macPK: offer.pk)
            let hello = try MobileCrypto.makeClientHello(identity: client, ephemeral: ephemeral, deviceID: id,
                deviceName: "iPhone 测试", macIK: offer.ik, pairPSK: first ? psk : nil)
            try send(hello)
            let server = try MobileJSON.decoder().decode(ServerHello.self, from: Data(line().utf8))
            try MobileCrypto.verifyServerHello(server, client: hello, macIK: offer.ik, macPK: offer.pk)
            let keys = try MobileCrypto.sessionKeys(identity: client, ephemeral: ephemeral, client: hello, server: server, role: .client)
            let channel = E2EESessionCipher(keys: keys, role: .client)
            let ask = MobileEnvelope(op: "sync.snapshot")
            try send(channel.encrypt(MobileJSON.encoder().encode(ask)))
            let response = try MobileJSON.decoder().decode(EncryptedFrame.self, from: Data(line().utf8))
            let reply = try MobileJSON.decoder().decode(MobileEnvelope.self, from: channel.decrypt(response))
            guard reply.id == ask.id, reply.kind == .res else { throw MobileProtocolError.invalidFrame }
            let state = try JSONValue.object(reply.body).decode(SyncSnapshot.self)
            try send(["todos":state.todos.count,"memories":state.memories.count,"chats":state.chats.count,"work":state.workSessions.count])
        }
    }
}
