import CryptoKit
import Foundation
import Security

enum FinanceProofChecks {
    private static func decode(_ text: String) throws -> Data {
        let standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard !text.contains("="), let data = Data(base64Encoded: standard + String(repeating: "=", count: (4 - text.count % 4) % 4))
        else { throw FinanceFailure.invalid }
        return data
    }

    // Work-DPoP-样例.json v0.6.0. Keep only the public key, thumbprint and
    // detached SHA256(header.payload) + JOSE signature for each round.
    private static let xy = "MnoS8hmJJUijJiHZuAfYJhHXDUa1LZStAe77ay3QcwAj9P6s7KYMkDAaGUqGk5AAYW1FZMc7DaDoEfPlgtRYxQ"
    private static let thumbprint = "-wexh4HKnZuGP-GHUTkUtdszgO4W92c9hxItLH6Hehk"
    private static let vectors = [
        // exchange P1
        "L9V_4Q4dkVcTuThzaUHevtHDzb_0H9XA-xkSphT-GfSpXml88Ac4YI1SaokRWvYk38tXSEba0eXFs4gJ01doTSgRhZ44zbXjTM0N1VxvncnyycENDGcN6tg3sYiKDULF",
        // exchange P2
        "hVMwrnx8AGapsHLaZS790KxGYZMw_CyxeGBaPOLN3hyv6RoSHQkHON2GYiqpiR0mCCcntfgTFbVDU9cxIoiyCK-lKwzKK2jOgSSueGTVo7o5oirHwRGpj9DQHn_urSFP",
        // refresh P1
        "2KqgcbN7QdN4KpgDCRHFQnxmmMPtPFbW7EODymqJnrxW8sx8WH6NEfSZ_NKzFzYgnoXGunjvi7xws-tCzwchHUj9dF6HrKdhP8nPcPGl5RJMl-CMkY5EL1Xkh-O_vdlQ",
        // refresh P2
        "igBptobdzGQnFMy1g5v7sDU7lR0IADpi7g3a8W_C798q2rfRaZ51CPRDQeFeDpNt9ZCfFWxGiGkWf3w6RZEDS1LZ_DhQ7Ge54jmD5agwBmM4L42SHcRcvm7lAktYsbqh",
        // logout P1
        "24bQ_IifAdKBZjkDb9ybWjvWn1QCNd3U7otWGvx-F9TTz0Td9Y9BNXHVaL_tJW81AHn5YSuFr07MgDsf5NANzo2i80HJoZpQScAzVRTdpWFw6j5uCmy13h56bER9KNav",
        // logout P2
        "CqhiE5EW2UTxmLrrlJtnvATQilOJTqz3GOW3o9hgdCAIPVt8eGRflHHUeDsgoqK0acUtavyP-YGscEY2QR6CztXReXIy5RcasIOPcLLqn7EJlnMRenYULJWpiAcHF__2",
    ]

    private static func checkSamples() throws {
        let pub = try P256.Signing.PublicKey(rawRepresentation: decode(xy))
        let attrs: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                    kSecAttrKeyClass as String: kSecAttrKeyClassPublic]
        guard try FinanceProof(publicKey: pub).thumbprint() == thumbprint,
              let key = SecKeyCreateWithData(pub.x963Representation as CFData, attrs as CFDictionary, nil)
        else { throw FinanceFailure.invalid }
        for vector in vectors {
            let bytes = try decode(vector)
            let signature = try P256.Signing.ECDSASignature(rawRepresentation: bytes.suffix(64))
            guard bytes.count == 96,
                  SecKeyVerifySignature(key, .ecdsaSignatureDigestX962SHA256, bytes.prefix(32) as CFData,
                                        signature.derRepresentation as CFData, nil) else { throw FinanceFailure.invalid }
        }

        // Optionally verify the original handoff file against all six detached vectors.
        if let path = ProcessInfo.processInfo.environment["FINANCE_DPOP_SAMPLES"] {
            let file = try Data(contentsOf: URL(fileURLWithPath: path))
            guard let doc = try JSONSerialization.jsonObject(with: file) as? [String: Any],
                  doc["expected_jkt"] as? String == thumbprint,
                  let rows = doc["samples"] as? [[String: Any]], rows.count == 6 else { throw FinanceFailure.invalid }
            for (row, vector) in zip(rows, vectors) {
                guard let proof = row["compact"] as? String else { throw FinanceFailure.invalid }
                let parts = proof.components(separatedBy: ".")
                let digest = Data(SHA256.hash(data: Data(parts.prefix(2).joined(separator: ".").utf8)))
                guard parts.count == 3, try digest + decode(parts[2]) == decode(vector),
                      try pub.isValidSignature(P256.Signing.ECDSASignature(rawRepresentation: decode(parts[2])),
                                               for: Data(parts.prefix(2).joined(separator: ".").utf8))
                else { throw FinanceFailure.invalid }
            }
            print("PASS Finance v0.6.0 original DPoP samples (6)")
        }
    }

    static func run() throws {
        try checkSamples()
        // Nonpersistent test key. Exercise the same Security DER-to-JOSE path as in the app.
        let attrs: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                    kSecAttrKeySizeInBits as String: 256]
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, nil) else { throw FinanceFailure.unavailable }
        try checkGenerated(jkt: FinanceProof(key: key).thumbprint()) { url, nonce in
            try FinanceProof.sign(key: key, url: url, nonce: nonce)
        }
        print("PASS Finance detached DPoP vectors (6), generated proofs (6), target and nonce validation")

        #if DEBUG && JARVIS_FINANCE_WORK_TEST
        let trial = FinanceTrialKeys()
        let ref = UUID().uuidString
        trial.put(Data([1]), ref: ref)
        guard trial.read(ref: ref) == Data([1]) else { throw FinanceFailure.storage }
        if SecureEnclave.isAvailable {
            try checkGenerated(jkt: trial.create(ref: ref)) { url, nonce in
                try trial.proof(ref: ref, url: url, nonce: nonce)
            }
            print("PASS Finance temporary Secure Enclave DPoP proofs (6)")
        } else {
            do {
                _ = try trial.create(ref: ref)
                throw FinanceFailure.invalid
            } catch FinanceFailure.unavailable {}
            print("SKIP Secure Enclave unavailable, verified fail-closed trial")
        }
        trial.dropKey(ref: ref)
        trial.remove(ref: ref)
        for keys in [trial, FinanceTrialKeys()] {
            guard keys.read(ref: ref) == nil else { throw FinanceFailure.storage }
            do {
                let target = FinanceConfig.origin + "/account/api/v1/auth/desktop/token"
                _ = try keys.proof(ref: ref, url: URL(string: target)!, nonce: nil)
                throw FinanceFailure.invalid
            } catch FinanceFailure.expired {}
        }
        #endif
    }

    private static func checkGenerated(jkt: String, sign: (URL, String?) throws -> String) throws {
        let base = FinanceConfig.origin + "/account/api/v1/auth/desktop/"
        var ids = Set<String>()
        for endpoint in ["token", "token", "logout"] {
            let url = URL(string: base + endpoint)!
            for nonce: String? in [nil, String(repeating: "a", count: 43)] {
                let start = Int(Date().timeIntervalSince1970)
                let proof = try sign(url, nonce)
                let parts = proof.components(separatedBy: ".")
                guard parts.count == 3,
                      let header = try JSONSerialization.jsonObject(with: decode(parts[0])) as? [String: Any],
                      header.count == 3, header["alg"] as? String == "ES256", header["typ"] as? String == "dpop+jwt",
                      let jwk = header["jwk"] as? [String: String], jwk.count == 4, jwk["crv"] == "P-256", jwk["kty"] == "EC",
                      let x = jwk["x"], let y = jwk["y"], x.count == 43, y.count == 43,
                      let claims = try JSONSerialization.jsonObject(with: decode(parts[1])) as? [String: Any],
                      claims.count == (nonce == nil ? 4 : 5), claims["nonce"] as? String == nonce,
                      claims["htm"] as? String == "POST", claims["htu"] as? String == url.absoluteString,
                      let iat = claims["iat"] as? Int, (start...Int(Date().timeIntervalSince1970)).contains(iat),
                      let jti = claims["jti"] as? String, jti.count == 43, try decode(jti).count == 32,
                      ids.insert(jti).inserted else { throw FinanceFailure.invalid }
                let pub = try P256.Signing.PublicKey(rawRepresentation: decode(x) + decode(y))
                let sig = try P256.Signing.ECDSASignature(rawRepresentation: decode(parts[2]))
                guard try FinanceProof(publicKey: pub).thumbprint() == jkt,
                      pub.isValidSignature(sig, for: Data(parts.prefix(2).joined(separator: ".").utf8))
                else { throw FinanceFailure.invalid }
            }
        }
        for (address, nonce) in [(base + "token?", nil), (base + "logout#x", nil), (base + "me", nil),
                                 ("https://example.invalid/token", nil), (base + "token", "short")] {
            do {
                _ = try sign(URL(string: address)!, nonce)
                throw FinanceFailure.denied
            } catch FinanceFailure.invalid {}
        }
    }
}
