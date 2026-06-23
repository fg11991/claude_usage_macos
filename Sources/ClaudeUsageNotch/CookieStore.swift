import Foundation
import CommonCrypto
import SQLite3

/// Reads and decrypts the claude.ai `sessionKey` cookie that the Claude desktop
/// app stores. Decryption uses the Chromium-on-macOS scheme:
///   key = PBKDF2-HMAC-SHA1(keychainPassword, "saltysalt", 1003, 16 bytes)
///   AES-128-CBC, IV = 16 × 0x20, PKCS7 padding, "v10" prefix stripped.
///
/// The keychain read triggers a one-time user authorization prompt for the
/// "Claude Safe Storage" item. The token value itself is never logged.
enum CookieStore {
    static let cookiesPath = NSHomeDirectory()
        + "/Library/Application Support/Claude/Cookies"
    static let keychainService = "Claude Safe Storage"

    enum CookieError: Error, CustomStringConvertible {
        case noCookieRow, noKeychainKey, decryptFailed, notUTF8
        var description: String {
            switch self {
            case .noCookieRow:   return "sessionKey cookie not found in Claude's Cookies DB"
            case .noKeychainKey: return "could not read '\(keychainService)' from Keychain (denied?)"
            case .decryptFailed: return "AES decrypt failed"
            case .notUTF8:       return "decrypted value was not valid UTF-8"
            }
        }
    }

    static func sessionKey() throws -> String {
        guard let encrypted = try readEncryptedSessionCookie() else { throw CookieError.noCookieRow }
        guard let password = keychainPassword() else { throw CookieError.noKeychainKey }

        // Strip the "v10"/"v11" version prefix.
        let cipher = encrypted.count > 3 ? encrypted.subdata(in: 3 ..< encrypted.count) : encrypted

        let salt = Data("saltysalt".utf8)
        let key = pbkdf2SHA1(password: password, salt: salt, rounds: 1003, keyLength: 16)
        let iv = Data(repeating: 0x20, count: 16)
        guard let plain = aesCBCDecrypt(key: key, iv: iv, data: cipher) else {
            throw CookieError.decryptFailed
        }

        // Newer Chromium prepends a 32-byte SHA-256 domain hash before the value.
        if let s = String(data: plain, encoding: .utf8), s.hasPrefix("sk-ant") { return s }
        if plain.count > 32 {
            let stripped = plain.subdata(in: 32 ..< plain.count)
            if let s = String(data: stripped, encoding: .utf8),
               s.hasPrefix("sk-ant") || !s.isEmpty { return s }
        }
        guard let s = String(data: plain, encoding: .utf8) else { throw CookieError.notUTF8 }
        return s
    }

    // MARK: - SQLite

    private static func readEncryptedSessionCookie() throws -> Data? {
        var db: OpaquePointer?
        // Open read-only + immutable so we don't fight the app's WAL lock.
        let uri = "file:\(cookiesPath)?immutable=1"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        let sql = "SELECT encrypted_value FROM cookies WHERE host_key LIKE '%claude.ai' AND name='sessionKey' ORDER BY LENGTH(encrypted_value) DESC LIMIT 1"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        if sqlite3_step(stmt) == SQLITE_ROW, let blob = sqlite3_column_blob(stmt, 0) {
            let count = Int(sqlite3_column_bytes(stmt, 0))
            return Data(bytes: blob, count: count)
        }
        return nil
    }

    // MARK: - Keychain

    private static func keychainPassword() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            Log.write("keychain read status=\(status)")
            return nil
        }
        return data
    }

    // MARK: - Crypto primitives

    private static func pbkdf2SHA1(password: Data, salt: Data, rounds: Int, keyLength: Int) -> Data {
        var derived = Data(count: keyLength)
        let status = derived.withUnsafeMutableBytes { dPtr in
            salt.withUnsafeBytes { sPtr in
                password.withUnsafeBytes { pPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pPtr.baseAddress!.assumingMemoryBound(to: CChar.self), password.count,
                        sPtr.baseAddress!.assumingMemoryBound(to: UInt8.self), salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), UInt32(rounds),
                        dPtr.baseAddress!.assumingMemoryBound(to: UInt8.self), keyLength
                    )
                }
            }
        }
        return status == kCCSuccess ? derived : Data()
    }

    private static func aesCBCDecrypt(key: Data, iv: Data, data: Data) -> Data? {
        guard !key.isEmpty, !data.isEmpty else { return nil }
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outCount = out.count
        var moved = 0
        let status = out.withUnsafeMutableBytes { oPtr in
            data.withUnsafeBytes { dPtr in
                iv.withUnsafeBytes { ivPtr in
                    key.withUnsafeBytes { kPtr in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES128),
                            CCOptions(kCCOptionPKCS7Padding),
                            kPtr.baseAddress, key.count,
                            ivPtr.baseAddress,
                            dPtr.baseAddress, data.count,
                            oPtr.baseAddress, outCount, &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return out.prefix(moved)
    }
}
