import CryptoKit
import Foundation
import LocalAuthentication
import Security
import TaskbarCore

struct ClipboardKeyError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? {
        L10n.tr("Clipboard history is unavailable. Could not access its encryption key.")
    }
}

struct ClipboardCrypto: Sendable {
    private let encryption: SymmetricKey
    let deduplication: SymmetricKey

    init(master: SymmetricKey) {
        func derive(_ label: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: master, info: Data(label.utf8), outputByteCount: 32)
        }
        encryption = derive("clipboard.encryption")
        deduplication = derive("clipboard.deduplication")
    }

    static func loadKey(create: Bool) throws -> SymmetricKey {
        let context = LAContext()
        context.interactionNotAllowed = true
        var item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "app.propermultitask.mac.clipboard",
            kSecAttrAccount: "master-key",
            kSecUseDataProtectionKeychain: true,
            kSecAttrSynchronizable: false,
            kSecUseAuthenticationContext: context,
        ]
        var result: CFTypeRef?
        var query = item
        query[kSecReturnData] = true
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound && create {
            let key = SymmetricKey(size: .bits256)
            item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecValueData] = key.withUnsafeBytes { Data($0) }
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw ClipboardKeyError(status: added) }
            return key
        }
        guard status == errSecSuccess else { throw ClipboardKeyError(status: status) }
        guard let bytes = result as? Data, bytes.count == 32 else { throw ClipboardKeyError(status: errSecDecode) }
        return SymmetricKey(data: bytes)
    }

    var keyCheck: String {
        Data(HMAC<SHA256>.authenticationCode(for: Data("clipboard.store".utf8), using: deduplication)).base64EncodedString()
    }

    func seal(_ data: Data, id: String, field: String) throws -> Data {
        // CryptoKit generates a fresh standard-length nonce, so the combined representation is available.
        try AES.GCM.seal(data, using: encryption, authenticating: Data((id + "." + field).utf8)).combined!
    }

    func open(_ data: Data, id: String, field: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: encryption, authenticating: Data((id + "." + field).utf8))
    }
}

extension String {
    var clipboardFolded: String {
        folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
    }
}
