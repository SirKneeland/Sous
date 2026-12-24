import Foundation

// MARK: - MemoryItem

/// A single user-declared memory stored across sessions.
struct MemoryItem: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var text: String
    var firstPersonText: String
    var createdAt: Date

    init(text: String, firstPersonText: String = "", createdAt: Date = Date()) {
        self.id = UUID()
        self.text = text
        self.firstPersonText = firstPersonText
        self.createdAt = createdAt
    }

    /// Builds a memory with an explicit id — used when hydrating from the backend
    /// so the server-preserved identifier round-trips instead of being regenerated.
    init(id: UUID, text: String, firstPersonText: String = "", createdAt: Date = Date()) {
        self.id = id
        self.text = text
        self.firstPersonText = firstPersonText
        self.createdAt = createdAt
    }
}

// MARK: - AvoidOffer

/// Foods a saved memory rules out that are not on the avoid list yet.
struct AvoidOffer: Equatable {
    let memoryID: UUID
    let foods: [String]

    /// Identifies the question, so it is asked once. Editing the memory to name another
    /// food makes it a new question.
    var key: String { "\(memoryID.uuidString)|\(foods.joined(separator: ","))" }

    /// Keys of the offers the user has answered, either way.
    static let answeredDefaultsKey = "sous_answered_avoid_offers"
}

// MARK: - MemoriesPersistence

/// Reads and writes [MemoryItem] to UserDefaults.
/// Accepts an optional UserDefaults instance so tests can isolate against a throw-away suite.
enum MemoriesPersistence {

    static let userDefaultsKey = "sous_memories"

    /// Loads memories from `defaults`. Returns [] if absent or corrupt.
    static func load(from defaults: UserDefaults = .standard) -> [MemoryItem] {
        guard let data = defaults.data(forKey: userDefaultsKey),
              let items = try? JSONDecoder().decode([MemoryItem].self, from: data)
        else { return [] }
        return items
    }

    /// Saves memories to `defaults`. Silently no-ops on encoding failure.
    static func save(_ items: [MemoryItem], to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: userDefaultsKey)
    }

    /// Removes the memories entry from `defaults`.
    static func clear(from defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: userDefaultsKey)
    }
}
