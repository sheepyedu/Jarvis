import Foundation
import CryptoKit

// Offline wire probe. Use the same iOS core, identity and device ID before
// and after a LAN-to-relay handoff. All records travel in private pipes.
@main struct ReconnectProbe {
    static func line() throws -> String {
        guard let value = readLine() else { throw MobileProtocolError.invalidFrame }
        return value
    }

    static func write<T: Encodable>(_ value: T) throws {
        FileHandle.standardOutput.write(try MobileJSON.encoder().encode(value) + Data([10]))
    }

    static func main() throws {
        guard isatty(STDIN_FILENO) == 0, isatty(STDOUT_FILENO) == 0 else { return }
        let offer = try PairingURI(line())
        let phone = MobileIdentity()
        let id = UUID().uuidString
        let fingerprint = SHA256.hash(data: offer.ik).prefix(12).map { String(format: "%02X", $0) }.joined(separator: " ")
        try write(fingerprint)
        for first in [true, false, false] {
            if !first {
                guard let relay = try URL(string: line()) else { throw MobileProtocolError.invalidEndpoint }
                try PairingURI.validateEndpoint(relay, lan: false)
                try write(MobileCrypto.hostRoutingID(macIK: offer.ik))
            }
            let ephemeral = MobileCrypto.EphemeralKey()
            let psk = first ? try MobileCrypto.pairPSK(pairSecret: offer.code, macIK: offer.ik, macPK: offer.pk) : nil
            let hello = try MobileCrypto.makeClientHello(
                identity: phone, ephemeral: ephemeral, deviceID: id, deviceName: "QA iPhone",
                macIK: offer.ik, pairPSK: psk)
            try write(hello)
            let server = try MobileJSON.decoder().decode(ServerHello.self, from: Data(line().utf8))
            try MobileCrypto.verifyServerHello(server, client: hello, macIK: offer.ik, macPK: offer.pk)
            let keys = try MobileCrypto.sessionKeys(
                identity: phone, ephemeral: ephemeral, client: hello, server: server, role: .client)
            let channel = E2EESessionCipher(keys: keys, role: .client)
            let probe = MobileEnvelope(kind: .ping, op: "ping")
            try write(channel.encrypt(MobileJSON.encoder().encode(probe)))
            let received = try MobileJSON.decoder().decode(EncryptedFrame.self, from: Data(line().utf8))
            let pong = try MobileJSON.decoder().decode(MobileEnvelope.self, from: channel.decrypt(received))
            guard pong.id == probe.id, pong.kind == .pong else { throw MobileProtocolError.invalidFrame }
            try write(true)
        }
    }
}
