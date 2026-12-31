import CryptoKit
import Foundation
import Security

private extension Data {
    var financeBase64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

struct FinanceProof {
    private let jwk: [String: String]

    init(publicKey: P256.Signing.PublicKey) {
        let xy = publicKey.rawRepresentation
        jwk = ["crv": "P-256", "kty": "EC", "x": xy.prefix(32).financeBase64URL,
               "y": xy.suffix(32).financeBase64URL]
    }

    init(key: SecKey) throws {
        guard let pub = SecKeyCopyPublicKey(key),
              let bytes = SecKeyCopyExternalRepresentation(pub, nil) as Data?,
              let publicKey = try? P256.Signing.PublicKey(x963Representation: bytes)
        else { throw FinanceFailure.unavailable }
        self.init(publicKey: publicKey)
    }

    func thumbprint() throws -> String {
        let bytes = try JSONSerialization.data(withJSONObject: jwk, options: [.sortedKeys])
        return Data(SHA256.hash(data: bytes)).financeBase64URL
    }

    static func sign(key: SecKey, url: URL, nonce: String?) throws -> String {
        try FinanceProof(key: key).sign(url: url, nonce: nonce) { input in
            var error: Unmanaged<CFError>?
            guard let der = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256,
                                                   input as CFData, &error) as Data? else {
                throw FinanceKeychain.failure(error)
            }
            guard let signature = try? P256.Signing.ECDSASignature(derRepresentation: der) else {
                throw FinanceFailure.unavailable
            }
            return signature
        }
    }

    func sign(url: URL, nonce: String?, signer: (Data) throws -> P256.Signing.ECDSASignature) throws -> String {
        let base = FinanceConfig.origin + "/account/api/v1/auth/desktop/"
        guard url.absoluteString == base + "token" || url.absoluteString == base + "logout" else {
            throw FinanceFailure.invalid
        }
        var random = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            throw FinanceFailure.unavailable
        }
        let header: [String: Any] = ["typ": "dpop+jwt", "alg": "ES256", "jwk": jwk]
        var claims: [String: Any] = ["htm": "POST", "htu": url.absoluteString,
                                     "iat": Int(Date().timeIntervalSince1970), "jti": Data(random).financeBase64URL]
        if let nonce {
            guard nonce.wholeMatch(of: #/[a-zA-Z0-9_-]{43}/#) != nil else { throw FinanceFailure.invalid }
            claims["nonce"] = nonce
        }
        let input = try [header, claims].map {
            try JSONSerialization.data(withJSONObject: $0, options: [.withoutEscapingSlashes]).financeBase64URL
        }.joined(separator: ".")
        let signature = try signer(Data(input.utf8))
        return input + "." + signature.rawRepresentation.financeBase64URL
    }
}
