import AnkiMobile
import CryptoKit
import Foundation
import Security

struct Deck: Decodable, Identifiable {
    let id: Int64
    let name: String
    let unmarked: Int
    let children: [Deck]

    func rows(depth: Int = 0) -> [DeckRow] {
        [DeckRow(deck: self, depth: depth)] + children.flatMap { $0.rows(depth: depth + 1) }
    }
}

struct DeckRow: Identifiable {
    let deck: Deck
    let depth: Int
    var id: Int64 { deck.id }
}

enum StudyGroup: Int, CaseIterable, Identifiable {
    case unmarked, familiar, known
    var id: Self { self }
    var name: String { ["Unmarked", "Familiar", "Known"][rawValue] }
    var symbol: String { ["circle", "circle.lefthalf.filled", "checkmark.circle"][rawValue] }
}

struct Groups: Decodable {
    let name: String
    let unmarked, familiar, known: [Int64]

    subscript(group: StudyGroup) -> [Int64] {
        switch group {
        case .unmarked: unmarked
        case .familiar: familiar
        case .known: known
        }
    }
}

struct CardClip: Codable {
    let filename, text, lang: String?
    let voices: [String]?
    let speed: Double?
}

struct CardSide: Codable {
    let html: String
    let clips: [CardClip]
}

struct TypedField: Codable {
    let expected, font: String
    let size: Int
    let combining, ignoreCase: Bool
}

struct Face: Codable {
    let id: Int64
    let ordinal, flag: Int
    let marked: Bool
    let front, back: CardSide
    let css: String
    let autoplay, replayQuestion, hidePlayButtons: Bool
    let typing: TypedField?
}

struct MediaSyncStatus: Decodable {
    let active: Bool
    let progress: String?
}

struct Account: Codable {
    let name, key: String
    var endpoint: String?

    var authorization: [String: Any] {
        var fields: [String: Any] = ["key": key]
        if let endpoint { fields["endpoint"] = endpoint }
        return fields
    }
}

struct SyncReply: Decodable {
    enum Change: Int, Decodable { case none, normal, full, download, upload }
    let required: Change
    let endpoint: String?
    let message: String
    let mediaUSN: Int
}

struct StudyError: LocalizedError {
    let message: String
    var authentication = false
    var errorDescription: String? { message }
}

private struct Reply<T: Decodable>: Decodable {
    let value: T?
    let error: String?
    let authentication: Bool?
}

// The native handle owns the SQLite collection and Anki's sync runtime. Calls
// share one actor so a mark can never overlap undo or collection replacement.
actor CollectionWorker {
    private let handle = ar_create()
    private var openFolder: URL?

    deinit { ar_destroy(handle) }

    private func call<T: Decodable>(_ command: String, _ input: [String: Any] = [:]) throws -> T {
        var fields = input
        fields["command"] = command
        let data = try JSONSerialization.data(withJSONObject: fields)
        let request = String(decoding: data, as: UTF8.self)
        guard let response = request.withCString({ ar_call(handle, $0) }) else {
            throw StudyError(message: "The collection could not respond.")
        }
        defer { ar_free_string(response) }
        let reply = try JSONDecoder().decode(Reply<T>.self, from: Data(String(cString: response).utf8))
        if let value = reply.value { return value }
        throw StudyError(message: reply.error ?? "Collection error.", authentication: reply.authentication == true)
    }

    func open(name: String) throws {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let identifier = SHA256.hash(data: Data(name.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
        try open(folder: root.appendingPathComponent(identifier, isDirectory: true))
    }

    func open(folder: URL) throws {
        if openFolder == folder { return }
        try close()
        let _: Bool = try call("open", ["folder": folder.path])
        openFolder = folder
    }

    func close() throws {
        if openFolder != nil {
            let _: Bool = try call("close")
            openFolder = nil
        }
    }

    var mediaDirectory: URL? { openFolder?.appendingPathComponent("collection.media", isDirectory: true) }

    func comparison(_ field: TypedField, typed: String) throws -> String {
        try call("compare", ["expected": field.expected, "typed": typed,
                             "combining": field.combining, "ignore_case": field.ignoreCase])
    }

    func mediaStatus() throws -> MediaSyncStatus { try call("media_status") }
    func decks() throws -> [Deck] { try call("decks") }
    func groups(_ deck: Int64) throws -> Groups { try call("groups", ["deck": deck]) }
    func card(_ id: Int64) throws -> Face { try call("card", ["id": id]) }
    func mark(deck: Int64, id: Int64, from: StudyGroup, to: StudyGroup) throws -> Bool {
        try call("mark", ["deck": deck, "id": id, "from": from.rawValue, "to": to.rawValue])
    }
    func undo() throws { let _: Bool = try call("undo") }

    func login(name: String, password: String, endpoint: String? = nil) throws -> Account {
        var fields = ["username": name, "password": password]
        fields["endpoint"] = endpoint
        return Account(name: name, key: try call("login", fields), endpoint: endpoint)
    }

    func sync(_ account: Account) throws -> SyncReply { try call("sync", ["auth": account.authorization]) }

    func fullSync(_ account: Account, upload: Bool, mediaUSN: Int) throws {
        guard let openFolder else { throw StudyError(message: "Open the collection before syncing.") }
        let _: Bool = try call("full_sync", [
            "auth": account.authorization, "upload": upload, "media_usn": mediaUSN,
            "backup_folder": openFolder.appendingPathComponent("Backups").path,
        ])
    }
}

enum AccountStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "AnkiReimagined.AnkiWeb",
        kSecAttrAccount as String: "active",
    ]
    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    static func load() throws -> Account? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { throw StudyError(message: "Could not read the saved account.") }
        return try JSONDecoder().decode(Account.self, from: data)
    }
    static func save(_ account: Account) throws {
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(account),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            try check(SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil))
        } else { try check(status) }
    }
    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
}
