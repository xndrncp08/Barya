import CryptoKit
import Foundation
import Security
import SQLite3

struct DeviceKeychain {
    var service = "com.barya.ios.secure-storage"

    func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    func read(_ account: String) throws -> Data? {
        var search = query(account)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw StorageError.keychain }
        return data
    }

    func write(_ data: Data, account: String) throws {
        let attributes = [kSecValueData as String: data]
        let status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw StorageError.keychain }
        var item = query(account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw StorageError.keychain }
    }

    func remove(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError.keychain }
    }
}

enum StorageError: LocalizedError {
    case keychain, database

    var errorDescription: String? {
        switch self {
        case .keychain: "Barya could not access secure device storage. Unlock this device and try again."
        case .database: "Barya could not access the offline wallet. Your latest change remains unsaved."
        }
    }
}

struct SecureWallet {
    private let file: URL
    private let key: SymmetricKey
    private let associatedData: Data

    init(directory: URL, scope: String, keychain: DeviceKeychain) throws {
        var directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let digest = Self.digest(scope)
        file = directory.appending(path: digest + ".sqlite3")
        associatedData = Data(scope.utf8)
        let account = "wallet-" + digest
        if let saved = try keychain.read(account) {
            key = SymmetricKey(data: saved)
        } else {
            guard !FileManager.default.fileExists(atPath: file.path) else { throw StorageError.keychain }
            let generated = SymmetricKey(size: .bits256)
            try keychain.write(generated.withUnsafeBytes { Data($0) }, account: account)
            key = generated
        }
    }

    /// Removes a scope's encrypted wallet and then its key, so nothing of that account stays on this device. The file
    /// goes first: a key without its file is harmless, but a file without its key could never be opened again.
    static func erase(directory: URL, scope: String, keychain: DeviceKeychain) throws {
        let digest = digest(scope)
        for suffix in ["", "-journal", "-wal", "-shm"] {
            let file = directory.appending(path: digest + ".sqlite3" + suffix)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
        try keychain.remove("wallet-" + digest)
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func load() throws -> LocalWallet {
        try withStatement("SELECT ciphertext FROM wallet_state WHERE id = 1") { statement in
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return LocalWallet() }
            guard result == SQLITE_ROW, let pointer = sqlite3_column_blob(statement, 0) else {
                throw StorageError.database
            }
            let ciphertext = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 0)))
            let sealed = try AES.GCM.SealedBox(combined: ciphertext)
            let data = try AES.GCM.open(sealed, using: key, authenticating: associatedData)
            return try JSONDecoder().decode(LocalWallet.self, from: data)
        }
    }

    func save(_ state: LocalWallet) throws {
        let data = try JSONEncoder().encode(state)
        guard let ciphertext = try AES.GCM.seal(data, using: key, authenticating: associatedData).combined else {
            throw StorageError.database
        }
        try withStatement("""
            INSERT INTO wallet_state (id, ciphertext) VALUES (1, ?)
            ON CONFLICT (id) DO UPDATE SET ciphertext = excluded.ciphertext
            """) { statement in
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            let result = ciphertext.withUnsafeBytes { bytes in
                sqlite3_bind_blob(statement, 1, bytes.baseAddress, Int32(bytes.count), transient)
            }
            guard result == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw StorageError.database }
        }
    }

    private func withStatement<Result>(_ sql: String, work: (OpaquePointer) throws -> Result) throws -> Result {
        var database: OpaquePointer?
        defer { if let database { sqlite3_close(database) } }
        guard sqlite3_open_v2(file.path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let database else { throw StorageError.database }
        guard sqlite3_exec(database, """
            CREATE TABLE IF NOT EXISTS wallet_state (
                id INTEGER PRIMARY KEY CHECK (id = 1), ciphertext BLOB NOT NULL
            ) STRICT
            """, nil, nil, nil) == SQLITE_OK else { throw StorageError.database }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw StorageError.database }
        defer { sqlite3_finalize(statement) }
        return try work(statement)
    }
}
