import Foundation
import CryptoKit
import JarvisMobileCore
@testable import DeskTwin

@MainActor func crossCheckVectors() throws {
    let v = try Native.json(Data(contentsOf:ev.root.appendingPathComponent("ios/Packages/JarvisMobileCore/TestVectors.json")))
    let seeds = try need(v["seedOffsets"] as? [String:Int])
    func seed(_ name:String,_ length:Int = 32) -> Data {
        let start = seeds[name]!
        return Data((start..<(start+length)).map(UInt8.init))
    }
    func value(_ name:String) -> String { v.mobileString(name)! }
    func hex(_ d:Data) -> String { d.map { String(format:"%02x",$0) }.joined() }
    let mac = try MobileIdentity(signingKey:seed("macSigningSeed"),agreementKey:seed("macAgreement"))
    let phone = try MobileIdentity(signingKey:seed("clientSigningSeed"),agreementKey:seed("clientAgreement"))
    let c = try Native.Agreement(rawRepresentation:seed("clientEphemeral"))
    let m = try Native.Agreement(rawRepresentation:seed("macEphemeral"))
    let nonce = seed("nonce",16), sn = seed("serverNonce",16), secret = seed("secret")
    for (field,d) in [("secret",secret),("nonce",nonce),("serverNonce",sn),("macIK",mac.ik),("macPK",mac.pk),
                      ("clientIK",phone.ik),("clientPK",phone.pk),("clientEph",c.publicKey.rawRepresentation),
                      ("macEph",m.publicKey.rawRepresentation)] {
        try require(Native.encode(d) == value(field) && Base64URL.encode(d) == value(field),field)
    }
    try require(Native.routingID(secret) == value("rid") && PairingURI.routingID(from:secret) == value("rid"))
    try require(Native.hostID(mac.ik) == value("host") && PhoneCrypto.hostRoutingID(macIK:mac.ik) == value("host"))
    try require(Native.deviceID(mac.ik,phone.ik) == value("device") && PhoneCrypto.deviceRoutingID(macIK:mac.ik,clientIK:phone.ik) == value("device"))
    let pair = try PhoneCrypto.pairPSK(pairSecret:secret,macIK:mac.ik,macPK:mac.pk)
    try require(hex(bytes(pair)) == value("pair") && bytes(pair) == Native.pairPSK(secret,macIK:mac.ik,macPK:mac.pk))
    let ts = try need(v.mobileInt("ts"))
    let hello = try PhoneCrypto.makeClientHello(identity:phone,ephemeral:c,deviceID:value("deviceID"),
                        deviceName:"iPhone",macIK:mac.ik,pairPSK:pair,nonce:nonce,ts:ts)
    try require(hello.pairProof == value("proof"))
    let suffix = c.publicKey.rawRepresentation + nonce + Native.be(UInt64(ts))
    let proof = HMAC<SHA256>.authenticationCode(for:phone.ik + phone.pk + suffix,using:pair)
    try require(Native.encode(Data(proof)) == value("proof"))
    var signed = hello
    signed.pairProof = nil; signed.sig = value("reauth")
    let t = Date(timeIntervalSince1970:Double(ts))
    try PhoneCrypto.verifyClientHello(signed,macIK:mac.ik,authentication:.registered(deviceID:hello.deviceID,ik:phone.ik,pk:phone.pk,revoked:false),now:t)
    let signedData = Native.bytes("jarvis-reauth-v1:") + mac.ik + suffix
    try require(phone.signing.publicKey.isValidSignature(try Native.decode(signed.sig),for:signedData))
    var server = try PhoneCrypto.makeServerHello(client:hello,identity:mac,ephemeral:m,serverNonce:sn,sessionID:value("sessionID"))
    server.serverSig = value("server")
    try PhoneCrypto.verifyServerHello(server,client:hello,macIK:mac.ik,macPK:mac.pk)
    let prefix = Native.bytes("jarvis-srv-hello-v1:") + phone.ik + c.publicKey.rawRepresentation
    let serverData = prefix + m.publicKey.rawRepresentation + nonce + sn
    try require(mac.signing.publicKey.isValidSignature(try Native.decode(server.serverSig),for:serverData))
    let persistent = try Native.agree(mac.agreement,phone.pk)
    let push = try PhoneCrypto.pushKey(staticKey:phone.agreement,peerPK:mac.pk,macIK:mac.ik,clientIK:phone.ik)
    let pk = Native.pushKey(persistent,macIK:mac.ik,clientIK:phone.ik)
    try require(pk == bytes(push) && hex(pk) == value("push"))
    let nativeKeys = try Native.sessionKeys(ephemeral:Native.agree(m,c.publicKey.rawRepresentation),
                        persistent:persistent,nonce:nonce,serverNonce:sn,sid:server.sessionID)
    let coreKeys = try PhoneCrypto.sessionKeys(identity:phone,ephemeral:c,client:hello,server:server,role:.client)
    try require(bytes(coreKeys.c2s) == nativeKeys.c2s && hex(nativeKeys.c2s) == value("c2s"))
    try require(bytes(coreKeys.s2c) == nativeKeys.s2c && hex(nativeKeys.s2c) == value("s2c"))
    let plain = Native.bytes(value("plaintext"))
    for role in [false,true] {
        var cipher = try MobileCipher(sid:server.sessionID,keys:nativeKeys,server:role)
        let core = E2EESessionCipher(keys:coreKeys,role:role ? .server : .client)
        let left = try cipher.seal(Native.json(plain))
        let right = try core.encrypt(plain)
        try require(right.seq == UInt64(v.mobileInt("sequence")!) && right.ct == value(role ? "s2cFrame" : "c2sFrame"))
        try require(try decode(left,EncryptedFrame.self) == right)
    }
    let blob = try Native.decode(value("enc"))
    try require(hex(blob.prefix(12)) == value("pushIV"))
    let box = try AES.GCM.seal(Native.bytes(value("pushJSON")),using:push,nonce:AES.GCM.Nonce(data:blob.prefix(12)),
                                authenticating:Native.bytes("jarvis-push-v1:" + hello.deviceID))
    try require(box.combined == blob)
    let a = try MobileEncryptedPush.decrypt(value("enc"),deviceID:hello.deviceID,pushKey:pk)
    let b = try EncryptedPushCodec.decrypt(enc:value("enc"),pushKey:push,deviceID:hello.deviceID)
    try require(try wire(a).mobileData() == wire(b).mobileData())
    ev.add("vector_parity")
}
