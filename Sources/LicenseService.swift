import Foundation
import UIKit
import CryptoKit

// Mirrors the server contract: POST /api/redeem -> compact offline license.

enum LicenseError: LocalizedError {
    case badFormat
    case badPublicKey
    case badSignatureEncoding
    case badSignature
    case wrongApp
    case wrongDevice
    case expired
    case http(Int)
    case server(String, String?)

    var errorDescription: String? {
        switch self {
        case .badFormat:            return "许可证格式错误"
        case .badPublicKey:         return "公钥解析失败（内置公钥格式错误）"
        case .badSignatureEncoding: return "签名 DER/raw 解析失败"
        case .badSignature:         return "签名校验失败（公钥不匹配或数据被篡改）"
        case .wrongApp:             return "许可证不属于这个 App"
        case .wrongDevice:          return "许可证绑定的是其他设备"
        case .expired:              return "许可证已过期"
        case .http(let code):       return "服务器 HTTP \(code)"
        case .server(let code, let msg):
            return "服务器错误：\(code) \(msg ?? "")"
        }
    }
}

struct LicensePayload: Codable {
    let v: Int
    let lic_id: String
    let app: String
    let device: String
    let features: [String]
    let mode: String
    let iat: Double
    let exp: Double
    let grace: Double
    let key_id: String?

    var isPermanent: Bool { exp == 0 }
    var expiryDate: Date? { exp > 0 ? Date(timeIntervalSince1970: exp) : nil }
}

private struct RedeemResponse: Decodable {
    let code: String
    let reused: Bool?
    let license: String
    let lic_id: String?
    let features: [String]?
    let exp: Double?
}

private struct ServerErrorBody: Decodable {
    let code: String
    let message: String?
}

enum LicenseService {
    static let appID = "com.joym.legendhero.xianyu"
    static let keychainService = "com.example.licensedemo"

    // Stable install id. Keychain survives normal app uninstall on iOS.
    static var deviceID: String {
        if let data = keychainLoad("device_id"),
           let s = String(data: data, encoding: .utf8), !s.isEmpty {
            return s
        }
        let s = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        keychainSave(Data(s.utf8), account: "device_id")
        return s
    }

    static func redeem(server: String, card: String) async throws -> (LicensePayload, Bool) {
        var base = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.hasSuffix("/") { base += "/" }
        guard let baseURL = URL(string: base) else {
            throw LicenseError.server("BAD_URL", "服务器地址无效")
        }
        let url = baseURL.appendingPathComponent("api/redeem")

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "card": card.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
            "device_id": deviceID,
            "version": "1.0.0",
        ])

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw LicenseError.http(-1)
        }
        guard http.statusCode == 200 else {
            if let e = try? JSONDecoder().decode(ServerErrorBody.self, from: data) {
                throw LicenseError.server(e.code, e.message)
            }
            throw LicenseError.http(http.statusCode)
        }

        let out = try JSONDecoder().decode(RedeemResponse.self, from: data)
        let payload = try verify(token: out.license)
        keychainSave(Data(out.license.utf8), account: "offline_license")
        return (payload, out.reused ?? false)
    }

    /// Minimal ASN.1 DER ECDSA signature -> raw r||s (32+32 bytes).
    private static func derToRaw(_ der: Data) -> Data? {
        var i = 0

        func readByte() -> UInt8? {
            guard i < der.count else { return nil }
            defer { i += 1 }
            return der[i]
        }

        func readLength() -> Int? {
            guard let first = readByte() else { return nil }
            if first & 0x80 == 0 { return Int(first) }
            let n = Int(first & 0x7f)
            guard n > 0, n <= 4 else { return nil }
            var value = 0
            for _ in 0..<n {
                guard let b = readByte() else { return nil }
                value = (value << 8) | Int(b)
            }
            return value
        }

        guard let seq = readByte(), seq == 0x30, readLength() != nil else { return nil }
        guard let tagR = readByte(), tagR == 0x02,
              let rlen = readLength(), i + rlen <= der.count else { return nil }
        let r = der.subdata(in: i..<(i + rlen))
        i += rlen

        guard let tagS = readByte(), tagS == 0x02,
              let slen = readLength(), i + slen <= der.count else { return nil }
        let s = der.subdata(in: i..<(i + slen))

        func pad(_ b: Data) -> Data {
            var b = b
            while b.count > 32 && b.first == 0 { b.removeFirst() }
            if b.count < 32 { b = Data(repeating: 0, count: 32 - b.count) + b }
            return b
        }

        let rr = pad(r), ss = pad(s)
        guard rr.count == 32, ss.count == 32 else { return nil }
        return rr + ss
    }

    static func verify(token: String) throws -> LicensePayload {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let payloadData = Data(base64URLEncoded: String(parts[0])),
              let signatureData = Data(base64URLEncoded: String(parts[1])) else {
            throw LicenseError.badFormat
        }

        // 65-byte 0x04||X||Y is the x9.63 representation, NOT CryptoKit's
        // rawRepresentation (which is 64-byte X||Y in current SDKs).
        let publicKey: P256.Signing.PublicKey
        if let key = try? P256.Signing.PublicKey(x963Representation: LicensePublicKey.data) {
            publicKey = key
        } else if let key = try? P256.Signing.PublicKey(rawRepresentation: LicensePublicKey.data.dropFirst()) {
            publicKey = key
        } else {
            throw LicenseError.badPublicKey
        }

        // Try DER first (server signs with dsaEncoding = "der").
        var derParsed = false
        var rawParsed = false
        var valid = false

        if let signature = try? P256.Signing.ECDSASignature(derRepresentation: signatureData) {
            derParsed = true
            valid = publicKey.isValidSignature(signature, for: payloadData)
        }

        // Fallback: DER -> raw r||s, verify with rawRepresentation.
        if !valid, let raw = derToRaw(signatureData),
           let signature = try? P256.Signing.ECDSASignature(rawRepresentation: raw) {
            rawParsed = true
            valid = publicKey.isValidSignature(signature, for: payloadData)
        }

        guard valid else {
            throw (derParsed || rawParsed) ? LicenseError.badSignature
                                           : LicenseError.badSignatureEncoding
        }

        let payload = try JSONDecoder().decode(LicensePayload.self, from: payloadData)
        guard payload.v == 1, payload.app == appID else {
            throw LicenseError.wrongApp
        }
        guard payload.device == "*" || payload.device == deviceID else {
            throw LicenseError.wrongDevice
        }
        let now = Date().timeIntervalSince1970
        if payload.exp > 0 && now > payload.exp + payload.grace {
            throw LicenseError.expired
        }
        return payload
    }

    static func savedToken() -> String? {
        guard let data = keychainLoad("offline_license") else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func clearSavedLicense() {
        keychainDelete("offline_license")
    }

    // MARK: - Keychain

    static func keychainSave(_ data: Data, account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)

        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func keychainLoad(_ account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else {
            return nil
        }
        return result as? Data
    }

    static func keychainDelete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

extension Data {
    init?(base64URLEncoded string: String) {
        var s = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s.append("=") }
        self.init(base64Encoded: s)
    }
}
