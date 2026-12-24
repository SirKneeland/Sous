import XCTest
import SousCore
@testable import SousApp

/// A saved allergy leads to an offer to add it to the avoid list, which is what new recipes
/// are checked against.
///
/// Every test is `async`, like the others that create an `AppStore`: releasing one from a
/// synchronous main-actor test crashes the test runner.
@MainActor
final class AvoidOfferTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var directory: URL!

    override func setUp() async throws {
        suiteName = "com.sous.avoidoffer.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    /// A second call acts as a relaunch: same storage, new store.
    private func makeStore() -> AppStore {
        AppStore(sessionsDirectory: directory, preferencesDefaults: defaults)
    }

    func test_proposedAllergy_isOfferedOnlyOnceSaved() async {
        let store = makeStore()
        store.proposeMemory(text: "You are allergic to peanuts")
        XCTAssertNil(store.avoidOffer)
        await store.saveMemoryOnly(text: "You are allergic to peanuts", firstPersonText: "I am allergic to peanuts",
                                   trigger: .countdownExpired)
        XCTAssertEqual(store.avoidOffer?.foods, ["peanuts"])
        XCTAssertEqual(store.userPreferences.hardAvoids, [], "Nothing is added without a tap")
    }

    func test_skippedMemory_isNotOffered() async {
        let store = makeStore()
        store.proposeMemory(text: "You are allergic to peanuts")
        store.dismissMemoryProposal()
        XCTAssertNil(store.avoidOffer)
    }

    func test_accepting_addsToTheListForGood() async throws {
        let store = makeStore()
        store.userPreferences.hardAvoids = ["cilantro"]
        store.addMemory("Your son is allergic to peanuts and shellfish")
        store.acceptAvoidOffer(try XCTUnwrap(store.avoidOffer))

        XCTAssertNil(store.avoidOffer)
        let relaunched = makeStore()
        XCTAssertEqual(relaunched.userPreferences.hardAvoids, ["cilantro", "peanuts", "shellfish"])
        XCTAssertNil(relaunched.avoidOffer)
    }

    func test_removingItFromTheListLater_doesNotAskAgain() async throws {
        let store = makeStore()
        store.addMemory("You avoid cilantro")
        store.acceptAvoidOffer(try XCTUnwrap(store.avoidOffer))
        store.updatePreferences(UserPreferences())
        XCTAssertNil(store.avoidOffer)
    }

    func test_declining_isRememberedAndAddsNothing() async throws {
        let store = makeStore()
        store.addMemory("You avoid cilantro")
        store.declineAvoidOffer(try XCTUnwrap(store.avoidOffer))

        let relaunched = makeStore()
        XCTAssertNil(relaunched.avoidOffer)
        XCTAssertEqual(relaunched.userPreferences.hardAvoids, [])
    }

    func test_unansweredOffer_survivesARelaunch() async {
        makeStore().addMemory("You avoid cilantro")
        XCTAssertEqual(makeStore().avoidOffer?.foods, ["cilantro"])
    }

    func test_severalMemories_areOfferedOneAtATime() async throws {
        let store = makeStore()
        store.addMemory("You avoid cilantro")
        store.addMemory("You cook on induction")
        store.addMemory("You are allergic to eggs")
        XCTAssertEqual(store.avoidOffer?.foods, ["cilantro"])
        store.declineAvoidOffer(try XCTUnwrap(store.avoidOffer))
        XCTAssertEqual(store.avoidOffer?.foods, ["eggs"])
    }

    func test_editingTheMemory_asksAboutTheNewFood() async throws {
        let store = makeStore()
        store.addMemory("You avoid cilantro")
        store.declineAvoidOffer(try XCTUnwrap(store.avoidOffer))
        var memory = store.memories[0]
        memory.text = "You avoid cilantro and dill"
        store.updateMemory(memory)
        XCTAssertEqual(store.avoidOffer?.foods, ["cilantro", "dill"])
    }

    func test_deletingTheMemory_withdrawsTheOffer() async {
        let store = makeStore()
        store.addMemory("You avoid cilantro")
        store.deleteMemory(store.memories[0])
        XCTAssertNil(store.avoidOffer)
    }

    func test_foodAlreadyOnTheList_isNotOffered() async {
        let store = makeStore()
        store.userPreferences.hardAvoids = ["nuts"]
        store.addMemory("You are allergic to peanuts")
        XCTAssertNil(store.avoidOffer)
    }

    func test_clearingLocalData_forgetsTheAnswers() async throws {
        let store = makeStore()
        store.addMemory("You avoid cilantro")
        store.declineAvoidOffer(try XCTUnwrap(store.avoidOffer))
        store.clearAllLocalData()
        XCTAssertNil(defaults.object(forKey: AvoidOffer.answeredDefaultsKey))
    }
}
