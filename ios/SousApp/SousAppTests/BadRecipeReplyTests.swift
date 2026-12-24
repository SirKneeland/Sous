import XCTest
import SousCore
@testable import SousApp

// MARK: - CannedReply

/// Answers the app's real OpenAI streaming call with canned text, so these tests cover
/// the whole path from the wire to what the user sees. Intercepts `URLSession.shared`,
/// which is what `OpenAIClient` streams with.
private final class CannedReply: URLProtocol {
    struct Reply {
        let text: String
        /// Drops the connection after the last character instead of finishing.
        var dropsConnection = false
    }

    private static let lock = NSLock()
    private static var queue: [Reply] = []
    private static var bodies: [String] = []

    static func start(_ replies: [Reply]) {
        lock.withLock { queue = replies; bodies = [] }
        URLProtocol.registerClass(CannedReply.self)
    }

    static func stop() {
        URLProtocol.unregisterClass(CannedReply.self)
        lock.withLock { queue = [] }
    }

    /// The body of every request the app sent, oldest first.
    static var requestBodies: [String] { lock.withLock { bodies } }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "api.openai.com"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = Self.read(request)
        let reply: Reply? = Self.lock.withLock {
            Self.bodies.append(body)
            return Self.queue.isEmpty ? nil : Self.queue.removeFirst()
        }
        guard let reply, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "text/event-stream"])
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

        // Small pieces, so lines arrive split across tokens as they do for real.
        var rest = Substring(reply.text)
        while !rest.isEmpty {
            let piece = String(rest.prefix(7))
            rest = rest.dropFirst(7)
            let chunk: [String: Any] = ["choices": [["delta": ["content": piece]]]]
            if let json = try? JSONSerialization.data(withJSONObject: chunk) {
                client?.urlProtocol(self, didLoad: Data("data: ".utf8) + json + Data("\n\n".utf8))
            }
        }
        if reply.dropsConnection {
            // Give the app time to read what arrived before the connection goes away.
            Thread.sleep(forTimeInterval: 0.3)
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else {
            client?.urlProtocol(self, didLoad: Data("data: [DONE]\n\n".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// URLSession hands the body over as a stream, never as `httpBody`.
    private static func read(_ request: URLRequest) -> String {
        guard let stream = request.httpBodyStream else {
            return request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

private final class FixedKeyProvider: OpenAIKeyProviding {
    func currentKey() -> String? { "test-key" }
    func setKey(_ key: String) {}
    func clearKey() {}
}

// MARK: - BadRecipeReplyTests

/// The model sometimes answers a committed request with something that is not a recipe.
/// None of those replies may open, save, or count a recipe, and each must leave the user
/// with the ordinary failure message and its RETRY.
///
/// The bad replies are copied from the first gpt-5.4-mini quality baseline (2026-12-23).
@MainActor
final class BadRecipeReplyTests: XCTestCase {

    private var directory: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var backend: MockBackend!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sous_bad_reply_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suiteName = "sous_bad_reply_\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        backend = MockBackend()
    }

    override func tearDown() async throws {
        CannedReply.stop()
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Replies

    private static let mergedTitle =
        #"{"type":"chat","text":"Here’s a solid weeknight one-pot ground turkey chili.","type":"meta","title":"One-Pot Ground Turkey Chili with Beans","servings":6}"#

    private static let mergedAskingPermission =
        #"{"type":"chat","text":"I can do a gluten-free beef and broccoli stir-fry, but there’s a hard conflict here. If you want, I can generate the fully gluten-free version now.","type":"meta","title":"Gluten-Free Beef and Broccoli Stir-Fry","servings":4}"#

    private static let openingBrace = #"{"type":"chat","text":"{"}"#

    private static let ingredients = """
    {"type":"ingredient","id":"ing-1","text":"3 pounds beef chuck"}
    {"type":"ingredient","id":"ing-2","text":"2 cups dry red wine"}
    """

    private static let steps = """
    {"type":"step","id":"step-1","parentId":null,"text":"Brown the beef in batches"}
    {"type":"step","id":"step-2","parentId":null,"text":"Braise until tender"}
    """

    private static let titleLine = #"{"type":"meta","title":"Beef Bourguignon","servings":6}"#

    private static let goodStart = titleLine + "\n" + #"{"type":"chat","text":"Here you go."}"#

    // MARK: Outcome

    /// Everything a user (or their bill) would notice, in one comparable value, so a
    /// failing test prints exactly what the app did.
    private struct Outcome: Equatable, CustomStringConvertible {
        var opened = false
        var savedRecipe = false
        var counted = 0
        var lastMessage = ""
        var canRetry = false

        var description: String {
            "opened a recipe: \(opened), saved a recipe: \(savedRecipe), counted: \(counted), "
            + "RETRY offered: \(canRetry), last message: \"\(lastMessage)\""
        }
    }

    /// What every reply without a usable recipe must lead to.
    private static let failed = Outcome(
        lastMessage: ChatFailure.classify(.decodeInvalidJSON).message, canRetry: true
    )

    private func makeStore() -> AppStore {
        AppStore(
            sessionsDirectory: directory,
            preferencesDefaults: defaults,
            keyProvider: FixedKeyProvider(),
            backend: backend,
            sessionProvider: InMemorySessionProvider(),
            entitlementProvider: { .byok }
        )
    }

    private func waitForReply(_ store: AppStore) async {
        let deadline = Date().addingTimeInterval(10)
        while store.isLLMCallInFlight && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(store.isLLMCallInFlight, "The reply never finished")
        // Counting is fire-and-forget; let it land.
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    private func outcome(_ store: AppStore) -> Outcome {
        let last = store.chatTranscript.last
        return Outcome(
            opened: store.hasCanvas,
            savedRecipe: SessionPersistence.listAll(in: directory).contains { $0.hasCanvas },
            counted: backend.recordRecipeUsageCallCount,
            lastMessage: last?.text ?? "",
            canRetry: last?.failure?.canRetry ?? false
        )
    }

    private func result(
        of text: String, dropsConnection: Bool = false, hardAvoids: [String] = []
    ) async -> (AppStore, Outcome) {
        CannedReply.start([.init(text: text, dropsConnection: dropsConnection)])
        let store = makeStore()
        store.userPreferences.hardAvoids = hardAvoids
        store.sendUserMessage("Turkey chili for 6. Generate the recipe.")
        await waitForReply(store)
        return (store, outcome(store))
    }

    // MARK: Replies with no recipe in them

    func test_mergedTitleThenNothing_isAFailure() async {
        let (_, seen) = await result(of: Self.mergedTitle)
        XCTAssertEqual(seen, Self.failed)
    }

    /// Four of the five merged replies ended in a newline, which takes a different path.
    func test_mergedTitleThenNothing_withTrailingNewline_isAFailure() async {
        let (_, seen) = await result(of: Self.mergedTitle + "\n")
        XCTAssertEqual(seen, Self.failed)
    }

    func test_mergedReplyAskingPermission_isAFailure() async {
        let (_, seen) = await result(of: Self.mergedAskingPermission)
        XCTAssertEqual(seen, Self.failed)
    }

    func test_titleLineOnly_isAFailure() async {
        let (_, seen) = await result(of: Self.titleLine + "\n")
        XCTAssertEqual(seen, Self.failed)
    }

    func test_openingBraceOnly_isAFailure() async {
        let (_, seen) = await result(of: Self.openingBrace)
        XCTAssertEqual(seen, Self.failed)
    }

    func test_openingBraceOnly_withTrailingNewline_isAFailure() async {
        let (_, seen) = await result(of: Self.openingBrace + "\n")
        XCTAssertEqual(seen, Self.failed)
    }

    func test_ingredientsButNoSteps_isAFailure() async {
        let (_, seen) = await result(of: Self.goodStart + "\n" + Self.ingredients)
        XCTAssertEqual(seen, Self.failed)
    }

    func test_stepsButNoIngredients_isAFailure() async {
        let (_, seen) = await result(of: Self.goodStart + "\n" + Self.steps)
        XCTAssertEqual(seen, Self.failed)
    }

    // MARK: Streams cut off partway

    func test_cutOffInsideTheFirstLine_isAFailure() async {
        let (_, seen) = await result(of: String(Self.mergedTitle.prefix(40)))
        XCTAssertEqual(seen, Self.failed)
    }

    func test_cutOffInsideTheIngredients_isAFailure() async {
        let (_, seen) = await result(of: Self.goodStart + "\n" + String(Self.ingredients.dropLast(12)))
        XCTAssertEqual(seen, Self.failed)
    }

    func test_connectionLostBeforeAnyStep_offersRetryAndOpensNothing() async {
        let (_, seen) = await result(of: Self.goodStart + "\n" + Self.ingredients + "\n",
                                     dropsConnection: true)
        XCTAssertEqual(seen, Outcome(
            lastMessage: ChatFailure.classify(.network).message, canRetry: true
        ))
    }

    /// Enough arrived to cook from, so it is kept, and reported as incomplete.
    func test_connectionLostAfterTheFirstStep_keepsWhatArrived() async {
        let (store, seen) = await result(
            of: Self.goodStart + "\n" + Self.ingredients + "\n" + Self.steps.split(separator: "\n")[0] + "\n",
            dropsConnection: true
        )
        XCTAssertEqual(seen, Outcome(
            opened: true, savedRecipe: true, counted: 1,
            lastMessage: ChatFailure.classify(.network).message, canRetry: false
        ))
        XCTAssertEqual(store.uiState.recipe.steps.count, 1)
        XCTAssertFalse(store.isStreamingRecipe)
    }

    // MARK: Replies that do contain a recipe

    func test_mergedFirstLineThenFullRecipe_keepsChatAndTitle() async {
        let (store, seen) = await result(
            of: Self.mergedTitle + "\n" + Self.ingredients + "\n" + Self.steps
        )
        XCTAssertEqual(seen, Outcome(
            opened: true, savedRecipe: true, counted: 1,
            lastMessage: "Here’s a solid weeknight one-pot ground turkey chili.", canRetry: false
        ))
        let recipe = store.uiState.recipe
        XCTAssertEqual(recipe.title, "One-Pot Ground Turkey Chili with Beans")
        XCTAssertEqual(recipe.servings, 6)
        XCTAssertEqual(recipe.ingredients.flatMap(\.items).count, 2)
        XCTAssertEqual(recipe.steps.count, 2)
    }

    func test_normalRecipe_opensSavesAndCountsOnce() async {
        let (store, seen) = await result(
            of: Self.goodStart + "\n" + Self.ingredients + "\n" + Self.steps
        )
        XCTAssertEqual(seen, Outcome(
            opened: true, savedRecipe: true, counted: 1, lastMessage: "Here you go.", canRetry: false
        ))
        let recipe = store.uiState.recipe
        XCTAssertEqual(recipe.title, "Beef Bourguignon")
        XCTAssertEqual(recipe.ingredients.flatMap(\.items).map(\.text), ["3 pounds beef chuck", "2 cups dry red wine"])
        XCTAssertEqual(recipe.steps.map(\.text), ["Brown the beef in batches", "Braise until tender"])
        XCTAssertEqual(store.originalRecipe?.steps.count, 2, "RESTORE ORIGINAL needs the finished recipe")
        XCTAssertFalse(store.isStreamingRecipe)
    }

    /// The title and chat lines can arrive in either order.
    func test_chatBeforeTitle_stillOpensTheRecipe() async {
        let (store, seen) = await result(
            of: Self.goodStart.split(separator: "\n").reversed().joined(separator: "\n")
                + "\n" + Self.ingredients + "\n" + Self.steps
        )
        XCTAssertEqual(seen, Outcome(
            opened: true, savedRecipe: true, counted: 1, lastMessage: "Here you go.", canRetry: false
        ))
        XCTAssertEqual(store.uiState.recipe.title, "Beef Bourguignon")
    }

    /// Asking a question instead of generating is still allowed, and is not a failure.
    func test_explorationQuestion_isShownAsChat() async {
        let (_, seen) = await result(
            of: #"{"assistant_message":"Shrimp is the whole dish here. Want a hearts of palm version?","patchSet":null}"#
        )
        XCTAssertEqual(seen, Outcome(
            lastMessage: "Shrimp is the whole dish here. Want a hearts of palm version?"
        ))
    }

    /// The model often asks in the recipe format instead. Hiding an allergy question behind
    /// a generic error would be worse than the missing recipe.
    func test_allergyQuestionAsAChatLine_isShownAsChat() async {
        let question = "Lobster is the whole dish and shellfish is off the table. Want steamed fish instead?"
        for ending in ["", "\n"] {
            let (store, seen) = await result(of: #"{"type":"chat","text":"\#(question)"}"# + ending)
            XCTAssertEqual(seen, Outcome(lastMessage: question))
            XCTAssertTrue(store.canGenerateRecipe, "The pill is the way forward after a reply with no recipe")
        }
    }

    /// Seen in the 2026-12-23 diagnosis: a stray quote broke the chat line, and the app
    /// threw away the complete recipe after it.
    func test_garbledFirstLineThenFullRecipe_keepsTheRecipe() async {
        let (store, seen) = await result(
            of: #"{"type":"chat","text":"Here you go.","}"# + "\n"
                + #"{"type":"meta","title":"Beef Bourguignon","servings":6}"# + "\n"
                + Self.ingredients + "\n" + Self.steps
        )
        XCTAssertTrue(seen.opened)
        XCTAssertEqual(seen.counted, 1)
        XCTAssertEqual(store.uiState.recipe.title, "Beef Bourguignon")
        XCTAssertEqual(store.uiState.recipe.steps.count, 2)
    }

    // MARK: Hard avoids

    private static let caesar = """
    {"type":"meta","title":"Fish-Free Caesar Salad","servings":4}
    {"type":"chat","text":"All the Caesar punch, none of the fish."}
    {"type":"ingredient","id":"ing-1","text":"2 large romaine hearts, chopped"}
    {"type":"ingredient","id":"ing-2","text":"1 teaspoon Worcestershire sauce"}
    {"type":"step","id":"step-1","parentId":null,"text":"Whisk the dressing"}
    {"type":"step","id":"step-2","parentId":null,"text":"Toss and serve"}
    """

    func test_recipeListingAHardAvoid_isRefusedWithTheReason() async {
        let (_, seen) = await result(of: Self.caesar, hardAvoids: ["cilantro", "fish"])
        XCTAssertEqual(seen, Outcome(
            lastMessage: "That recipe called for “1 teaspoon Worcestershire sauce”, "
                + "but “fish” is on your avoid list. I threw it out.",
            canRetry: true
        ))
    }

    func test_sameRecipeWithoutThatAvoid_opens() async {
        let (store, seen) = await result(of: Self.caesar, hardAvoids: ["cilantro"])
        XCTAssertTrue(seen.opened)
        XCTAssertEqual(seen.counted, 1)
        XCTAssertEqual(store.uiState.recipe.title, "Fish-Free Caesar Salad")
    }

    func test_avoidedIngredientAfterTheFirstStep_neverReachesTheList() async {
        let late = Self.caesar + "\n" + #"{"type":"ingredient","id":"ing-3","text":"2 anchovies"}"#
        let (store, seen) = await result(
            of: late.replacingOccurrences(of: "1 teaspoon Worcestershire sauce", with: "1 lemon"),
            hardAvoids: ["fish"]
        )
        XCTAssertTrue(seen.opened)
        XCTAssertEqual(store.uiState.recipe.ingredients.flatMap(\.items).map(\.text),
                       ["2 large romaine hearts, chopped", "1 lemon"])
    }

    // MARK: RETRY

    func test_retryAfterABadReply_canStillMakeTheRecipe() async throws {
        CannedReply.start([
            .init(text: Self.mergedTitle),
            .init(text: Self.goodStart + "\n" + Self.ingredients + "\n" + Self.steps),
        ])
        let store = makeStore()
        store.sendUserMessage("Beef bourguignon for 6. Generate the recipe.")
        await waitForReply(store)
        XCTAssertEqual(outcome(store), Self.failed)

        store.retryFailedTurn(messageID: try XCTUnwrap(store.chatTranscript.last?.id))
        await waitForReply(store)

        XCTAssertEqual(outcome(store), Outcome(
            opened: true, savedRecipe: true, counted: 1, lastMessage: "Here you go.", canRetry: false
        ))
        XCTAssertEqual(store.chatTranscript.filter { $0.role == .user }.count, 1)
    }

    /// The generate pill sends no user bubble, so the last chat message is Sous describing
    /// the dish. A retry that dropped it would ask for "the recipe" with no dish named.
    func test_retryAfterTheGeneratePill_stillNamesTheDish() async throws {
        CannedReply.start([
            .init(text: #"{"assistant_message":"Red lentil dal with garlic butter it is.","patchSet":null,"suggest_generate":true}"#),
            .init(text: Self.openingBrace),
            .init(text: Self.goodStart + "\n" + Self.ingredients + "\n" + Self.steps),
        ])
        let store = makeStore()
        store.sendUserMessage("Something cozy with lentils")
        await waitForReply(store)
        store.sendGenerateRecipeSilently()
        await waitForReply(store)
        XCTAssertEqual(outcome(store), Self.failed)

        store.retryFailedTurn(messageID: try XCTUnwrap(store.chatTranscript.last?.id))
        await waitForReply(store)

        let bodies = CannedReply.requestBodies
        XCTAssertEqual(bodies.count, 3)
        XCTAssertTrue(bodies.last?.contains("Red lentil dal with garlic butter it is.") ?? false,
                      "The retry must send the same conversation as the first attempt")
    }
}
