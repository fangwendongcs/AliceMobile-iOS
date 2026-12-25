import Foundation

struct ManagedMemoryItem: Decodable, Equatable, Identifiable {
    var id: Int
    var type: String
    var scope: String
    var avatarId: String
    var sessionId: String?
    var profileId: String?
    var content: String
    var status: String
    var version: String
}

struct MemoryOwnership: Decodable, Equatable {
    var profileId: String?
    var scope: String
    var migrationRequired: Bool
}

struct ManagedMemoryList: Decodable, Equatable {
    var used: Bool
    var status: String
    var count: Int
    var items: [ManagedMemoryItem]
    var totalCount: Int?
    var nextCursor: String?
    var ownership: MemoryOwnership?
}

struct MemoryManagementPage: Decodable, Equatable {
    var sessionId: String
    var avatarId: String
    var longTerm: ManagedMemoryList
}

struct MemoryMutationResult: Decodable, Equatable {
    var item: ManagedMemoryItem?
    var deleted: Bool?
    var unchanged: Bool?
    var historyReset: Bool
    var longTerm: ManagedMemoryList
}

// The API uses JavaScript safe integers and opaque versions. Keep validation at
// the wire boundary; the client must never manufacture a version for an edit.
enum MemoryWireValidation {
    static let maximumID = 9_007_199_254_740_991

    static func validID(_ value: Int) -> Bool { value > 0 && value <= maximumID }
    static func validVersion(_ value: String) -> Bool {
        value.range(of: "^v1-[a-f0-9]{64}$", options: .regularExpression) != nil
    }
    static func validCursor(_ value: String) -> Bool {
        value.range(of: "^[1-9][0-9]*$", options: .regularExpression) != nil
            && Int(value).map(validID) == true
    }
    static func invalid() -> AliceAPIError { .invalidResponse }
}

extension ManagedMemoryItem {
    private enum CodingKeys: String, CodingKey { case id, type, scope, avatarId, sessionId, profileId, content, status, version }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int.self, forKey: .id)
        type = try values.decode(String.self, forKey: .type)
        scope = try values.decode(String.self, forKey: .scope)
        avatarId = try values.decode(String.self, forKey: .avatarId)
        sessionId = try values.decodeIfPresent(String.self, forKey: .sessionId)
        profileId = try values.decodeIfPresent(String.self, forKey: .profileId)
        content = try values.decode(String.self, forKey: .content)
        status = try values.decode(String.self, forKey: .status)
        version = try values.decode(String.self, forKey: .version)
        guard MemoryWireValidation.validID(id), MemoryWireValidation.validVersion(version),
              !type.isEmpty, ["profile", "session", "global"].contains(scope), !avatarId.isEmpty,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              content.utf16.count <= 240, status == "active",
              scope != "profile" || profileId?.isEmpty == false else { throw MemoryWireValidation.invalid() }
    }
}

extension MemoryOwnership {
    private enum CodingKeys: String, CodingKey { case profileId, scope, migrationRequired }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        profileId = try values.decodeIfPresent(String.self, forKey: .profileId)
        scope = try values.decode(String.self, forKey: .scope)
        migrationRequired = try values.decode(Bool.self, forKey: .migrationRequired)
        guard (scope == "profile" && profileId?.isEmpty == false)
            || (scope == "session" && profileId == nil) else { throw MemoryWireValidation.invalid() }
    }
}

extension ManagedMemoryList {
    private enum CodingKeys: String, CodingKey { case used, status, count, items, totalCount, nextCursor, ownership }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        used = try values.decode(Bool.self, forKey: .used)
        status = try values.decode(String.self, forKey: .status)
        count = try values.decode(Int.self, forKey: .count)
        items = try values.decode([ManagedMemoryItem].self, forKey: .items)
        totalCount = try values.decodeIfPresent(Int.self, forKey: .totalCount)
        nextCursor = try values.decodeIfPresent(String.self, forKey: .nextCursor)
        ownership = try values.decodeIfPresent(MemoryOwnership.self, forKey: .ownership)
        guard count == items.count, count <= 100 else { throw MemoryWireValidation.invalid() }
        switch status {
        case "ready":
            guard let totalCount, totalCount >= count, ownership != nil,
                  values.contains(.nextCursor), used == !items.isEmpty,
                  zip(items, items.dropFirst()).allSatisfy({ $0.id > $1.id }) else { throw MemoryWireValidation.invalid() }
            if let nextCursor {
                guard MemoryWireValidation.validCursor(nextCursor), let last = items.last,
                      nextCursor == String(last.id), totalCount > count else { throw MemoryWireValidation.invalid() }
            }
        case "unavailable":
            guard !used, count == 0, nextCursor == nil,
                  totalCount == nil || totalCount == 0 else { throw MemoryWireValidation.invalid() }
        default:
            throw MemoryWireValidation.invalid()
        }
    }
}

extension MemoryManagementPage {
    private enum CodingKeys: String, CodingKey { case sessionId, avatarId, longTerm }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try values.decode(String.self, forKey: .sessionId)
        avatarId = try values.decode(String.self, forKey: .avatarId)
        longTerm = try values.decode(ManagedMemoryList.self, forKey: .longTerm)
        guard !sessionId.isEmpty, !avatarId.isEmpty,
              longTerm.items.allSatisfy({ $0.avatarId == avatarId }) else { throw MemoryWireValidation.invalid() }
    }
}

extension MemoryMutationResult {
    private enum CodingKeys: String, CodingKey { case item, deleted, unchanged, historyReset, longTerm }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        item = try values.decodeIfPresent(ManagedMemoryItem.self, forKey: .item)
        deleted = try values.decodeIfPresent(Bool.self, forKey: .deleted)
        unchanged = try values.decodeIfPresent(Bool.self, forKey: .unchanged)
        historyReset = try values.decode(Bool.self, forKey: .historyReset)
        longTerm = try values.decode(ManagedMemoryList.self, forKey: .longTerm)
        guard longTerm.status == "ready",
              (item != nil && deleted == nil && unchanged != true && historyReset)
                || (item == nil && deleted == true && historyReset == (unchanged != true)) else {
            throw MemoryWireValidation.invalid()
        }
    }
}
