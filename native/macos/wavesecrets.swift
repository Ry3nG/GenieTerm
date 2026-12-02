// Copyright 2026, GenieTerm. Apache-2.0.

import CryptoKit
import Foundation
import Network
import Security

// wavesrv owns the encrypted file. The native application holds its key in the
// login Keychain, separately for each profile.
actor WaveSecrets {
    private let account: String
    private var key: SymmetricKey?

    init(profile: URL, temporary: Bool) {
        account = profile.standardizedFileURL.resolvingSymlinksInPath().path
        if temporary { key = SymmetricKey(size: .bits256) }
    }

    private func storageKey(create: Bool) throws -> SymmetricKey {
        if let key { return key }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.ry3ng.genieterm.native",
            kSecAttrAccount as String: account,
        ]
        var result: CFTypeRef?
        query[kSecReturnData as String] = true
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 {
            let existing = SymmetricKey(data: bytes)
            key = existing
            return existing
        }
        guard create, status == errSecItemNotFound else {
            throw WaveError("Cannot read this profile’s key from the login Keychain.")
        }
        let fresh = SymmetricKey(size: .bits256)
        query[kSecReturnData as String] = nil
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueData as String] = fresh.withUnsafeBytes { Data($0) }
        let saved = SecItemAdd(query as CFDictionary, nil)
        if saved == errSecDuplicateItem { return try storageKey(create: false) }
        guard saved == errSecSuccess else { throw WaveError("Cannot store the encryption key in the login Keychain.") }
        key = fresh
        return fresh
    }

    func encrypt(_ value: String) throws -> String {
        let box = try AES.GCM.seal(Data(value.utf8), using: storageKey(create: true))
        guard let bytes = box.combined else { throw WaveError("Encryption failed.") }
        return "gt1:" + bytes.base64EncodedString()
    }

    func decrypt(_ value: String) throws -> String {
        guard value.hasPrefix("gt1:"), let bytes = Data(base64Encoded: String(value.dropFirst(4))) else {
            throw WaveError("Invalid native secret format.")
        }
        let box = try AES.GCM.SealedBox(combined: bytes)
        let result = try AES.GCM.open(box, using: storageKey(create: false))
        guard let text = String(data: result, encoding: .utf8) else { throw WaveError("Invalid decrypted text.") }
        return text
    }

    static func online() async -> Bool {
        let monitor = NWPathMonitor()
        let updates = AsyncStream<Bool> { output in
            monitor.pathUpdateHandler = { output.yield($0.status != .unsatisfied) }
            monitor.start(queue: .global(qos: .utility))
        }
        defer { monitor.cancel() }
        return await updates.first(where: { _ in true }) ?? false
    }
}
