import Testing
import Foundation
@testable import SousCore

// MARK: - MockLLMClient

private final class MockLLMClient: LLMClient, @unchecked Sendable {
    private let responses: [Result<String, Error>]
    private(set) var callCount = 0

    init(_ responses: [Result<String, Error>]) {
        self.responses = responses
    }

    func send(_ request: LLMClientRequest) async throws -> LLMRawResponse {
        let idx = callCount
        callCount += 1
        switch responses[idx] {
        case .success(let text):
            return LLMRawResponse(rawText: text, requestId: request.requestId ?? "mock",
                                  attempt: idx + 1, timingMs: 1, transport: .mock)
        case .failure(let e):
            throw e
        }
    }
}

// MARK: - Fixtures

private extension OpenAILLMOrchestratorTests {
    var recipe: Recipe { SeedRecipes.sample() }

    func request(message: String = "Make it spicier") -> LLMRequest {
        LLMRequest(
            recipeId: SeedRecipes.recipeId.uuidString,
            recipeVersion: 1,
            hasCanvas: true,
            userMessage: message,
            recipeSnapshotForPrompt: SeedRecipes.sample(),
            userPrefs: LLMUserPrefs(hardAvoids: [])
        )
    }

    /// Valid LLM JSON response adding a note (uses known recipe IDs).
    func validJSON(patchSetId: String = "ps-1") -> String {
        """
        {
          "assistant_message": "Done.",
          "patchSet": {
            "patchSetId": "\(patchSetId)",
            "baseRecipeId": "\(SeedRecipes.recipeId.uuidString)",
            "baseRecipeVersion": 1,
            "patches": [{"type":"set_title","title":"Add chilli flakes"}]
          }
        }
        """
    }

    func nullPatchSetJSON() -> String {
        #"{"assistant_message":"What kind of spice?","patchSet":null}"#
    }

    func wrongRecipeIdJSON() -> String {
        """
        {"assistant_message":"Done.","patchSet":{"patchSetId":"ps-x","baseRecipeId":"AAAAAAAA-0000-0000-0000-000000000001","baseRecipeVersion":1,"patches":[{"type":"set_title","title":"hi"}]}}
        """
    }

    func wrongVersionJSON() -> String {
        """
        {"assistant_message":"Done.","patchSet":{"patchSetId":"ps-x","baseRecipeId":"\(SeedRecipes.recipeId.uuidString)","baseRecipeVersion":99,"patches":[{"type":"set_title","title":"hi"}]}}
        """
    }

    /// Targets the done step — fatal validator error.
    func doneStepMutationJSON() -> String {
        """
        {"assistant_message":"Done.","patchSet":{"patchSetId":"ps-x","baseRecipeId":"\(SeedRecipes.recipeId.uuidString)","baseRecipeVersion":1,"patches":[{"type":"update_step","id":"\(SeedRecipes.stepDoneId.uuidString)","text":"changed"}]}}
        """
    }

    /// Targets a non-existent step ID — recoverable validator error.
    func badStepIdJSON() -> String {
        let fakeId = UUID(uuidString: "CCCCCCCC-0000-0000-0000-000000000001")!
        return """
        {"assistant_message":"Done.","patchSet":{"patchSetId":"ps-x","baseRecipeId":"\(SeedRecipes.recipeId.uuidString)","baseRecipeVersion":1,"patches":[{"type":"update_step","id":"\(fakeId.uuidString)","text":"new"}]}}
        """
    }

    func orchestrator(_ responses: [Result<String, Error>]) -> (OpenAILLMOrchestrator, MockLLMClient) {
        let mock = MockLLMClient(responses)
        let orch = OpenAILLMOrchestrator(client: mock, model: "gpt-5.4-mini")
        return (orch, mock)
    }
}

// MARK: - Tests

@Suite("OpenAILLMOrchestrator")
struct OpenAILLMOrchestratorTests {

    @Test("valid patchSet returns .valid")
    func validPatchSet_returnsValid() async {
        let (orch, mock) = orchestrator([.success(validJSON())])
        let result = await orch.run(request())
        guard case .valid(let ps, _, _, _, _) = result else {
            Issue.record("Expected .valid, got \(result)"); return
        }
        #expect(ps.patches.count == 1)
        #expect(mock.callCount == 1)
    }

    @Test("patchSet null returns .noPatches")
    func nullPatchSet_returnsNoPatches() async {
        let (orch, mock) = orchestrator([.success(nullPatchSetJSON())])
        let result = await orch.run(request())
        guard case .noPatches(let msg, _, _, _, _) = result else {
            Issue.record("Expected .noPatches, got \(result)"); return
        }
        #expect(msg == "What kind of spice?")
        #expect(mock.callCount == 1)
    }

    @Test("recipeId mismatch returns .failure(.recipeIdMismatchFatal), no repair")
    func recipeIdMismatch_fatalNoRepair() async {
        let (orch, mock) = orchestrator([.success(wrongRecipeIdJSON())])
        let result = await orch.run(request())
        guard case .failure(_, _, _, _, let err) = result else {
            Issue.record("Expected .failure, got \(result)"); return
        }
        #expect(err == .recipeIdMismatchFatal)
        #expect(mock.callCount == 1)
    }

    @Test("baseRecipeVersion mismatch returns .failure(.validationExpired), no repair")
    func versionMismatch_expiredNoRepair() async {
        let (orch, mock) = orchestrator([.success(wrongVersionJSON())])
        let result = await orch.run(request())
        guard case .failure(_, _, _, _, let err) = result else {
            Issue.record("Expected .failure, got \(result)"); return
        }
        #expect(err == .validationExpired)
        #expect(mock.callCount == 1)
    }

    @Test("fatal validator error returns .failure(.validationFatal), no repair")
    func fatalValidatorError_noRepair() async {
        let (orch, mock) = orchestrator([.success(doneStepMutationJSON())])
        let result = await orch.run(request())
        guard case .failure(_, _, _, _, let err) = result else {
            Issue.record("Expected .failure, got \(result)"); return
        }
        #expect(err == .validationFatal)
        #expect(mock.callCount == 1)
    }

    @Test("recoverable validator error triggers repair; repair success returns .valid")
    func recoverableError_repairSucceeds() async {
        let (orch, mock) = orchestrator([
            .success(badStepIdJSON()),   // first call: recoverable (invalid step ID)
            .success(validJSON())         // repair call: valid
        ])
        let result = await orch.run(request())
        guard case .valid = result else {
            Issue.record("Expected .valid after repair, got \(result)"); return
        }
        #expect(mock.callCount == 2)
    }

    @Test("debug bundle carries stable eval fields: model, promptVersion, outcome, failureCategory, attemptCount")
    func debugBundle_stableEvalFields() async {
        // 1. valid result: model/promptVersion set, outcome="valid", failureCategory=nil
        let (orch1, _) = orchestrator([.success(validJSON())])
        let r1 = await orch1.run(request())
        guard case .valid(_, _, _, let d1, _) = r1 else { Issue.record("Expected .valid"); return }
        #expect(d1.model == "gpt-5.4-mini")
        #expect(d1.promptVersion == "v9")
        #expect(d1.outcome == "valid")
        #expect(d1.failureCategory == nil)
        #expect(d1.attemptCount == 1)

        // 2. repair path: attemptCount=2, outcome="valid", repairUsed=true
        let (orch2, _) = orchestrator([.success(badStepIdJSON()), .success(validJSON())])
        let r2 = await orch2.run(request())
        guard case .valid(_, _, _, let d2, _) = r2 else { Issue.record("Expected .valid after repair"); return }
        #expect(d2.attemptCount == 2)
        #expect(d2.outcome == "valid")
        #expect(d2.repairUsed == true)

        // 3. noPatches: outcome="noPatches", failureCategory=nil
        let (orch3, _) = orchestrator([.success(nullPatchSetJSON())])
        let r3 = await orch3.run(request())
        guard case .noPatches(_, _, let d3, _, _) = r3 else { Issue.record("Expected .noPatches"); return }
        #expect(d3.outcome == "noPatches")
        #expect(d3.failureCategory == nil)

        // 4. network failure: outcome="failure", failureCategory="network" (stable string)
        // Two failures needed: first triggers retry, second triggers repeat_failure termination.
        struct FakeNetworkError: Error {}
        let (orch4, _) = orchestrator([.failure(FakeNetworkError()), .failure(FakeNetworkError())])
        let r4 = await orch4.run(request())
        guard case .failure(_, _, _, let d4, _) = r4 else { Issue.record("Expected .failure"); return }
        #expect(d4.outcome == "failure")
        #expect(d4.failureCategory == "network")

        // 5. validationFatal: failureCategory="validationFatal"
        let (orch5, _) = orchestrator([.success(doneStepMutationJSON())])
        let r5 = await orch5.run(request())
        guard case .failure(_, _, _, let d5, _) = r5 else { Issue.record("Expected .failure"); return }
        #expect(d5.failureCategory == "validationFatal")
    }

    // MARK: - Retry / Backoff / TerminationReason Tests

    @Test("network failure then success: 2 attempts, terminationReason success")
    func networkFailureThenSuccess_twoAttempts() async {
        struct FakeNetworkError: Error {}
        let (orch, mock) = orchestrator([.failure(FakeNetworkError()), .success(validJSON())])
        let result = await orch.run(request())
        guard case .valid(_, _, _, let d, _) = result else {
            Issue.record("Expected .valid, got \(result)"); return
        }
        #expect(mock.callCount == 2)
        #expect(d.attemptCount == 2)
        #expect(d.terminationReason == "success")
    }

    @Test("network failure twice: terminates with repeat_failure")
    func networkFailureTwice_repeatFailure() async {
        struct FakeNetworkError: Error {}
        let (orch, mock) = orchestrator([.failure(FakeNetworkError()), .failure(FakeNetworkError())])
        let result = await orch.run(request())
        guard case .failure(_, _, _, let d, let err) = result else {
            Issue.record("Expected .failure, got \(result)"); return
        }
        #expect(err == .network)
        #expect(mock.callCount == 2)
        #expect(d.terminationReason == "repeat_failure")
    }

    @Test("recoverable validation failure triggers repair once then succeeds: terminationReason success")
    func recoverableValidation_repairSucceeds_terminationSuccess() async {
        let (orch, mock) = orchestrator([.success(badStepIdJSON()), .success(validJSON())])
        let result = await orch.run(request())
        guard case .valid(_, _, _, let d, _) = result else {
            Issue.record("Expected .valid after repair, got \(result)"); return
        }
        #expect(mock.callCount == 2)
        #expect(d.repairUsed == true)
        #expect(d.terminationReason == "success")
    }

    @Test("same decode failure signature on primary + repair: terminates with repeat_failure")
    func decodeInvalidJSON_sameSignatureOnRepair_repeatFailure() async {
        // Both responses trigger DecodeFailure.decodeInvalidJSON — assistant_message is a number,
        // not a String. The two raw strings are intentionally different so the rawText identity
        // check in repair() does not fire; only the failure-signature guard does.
        let jsonA = #"{"assistant_message": 1}"#
        let jsonB = #"{"assistant_message": 2}"#
        let (orch, mock) = orchestrator([.success(jsonA), .success(jsonB)])
        let result = await orch.run(request())
        guard case .failure(_, _, _, let d, _) = result else {
            Issue.record("Expected .failure, got \(result)"); return
        }
        #expect(d.terminationReason == "repeat_failure")
        #expect(d.repairUsed == true)
        #expect(d.attemptCount == 2)   // primary call + one repair call
        #expect(mock.callCount == 2)
    }

    @Test("repair returns identical rawText: terminates with repair_identical")
    func repair_identicalRawText_terminates() async {
        // Primary call returns JSON X that fails recoverable validation.
        // Repair call returns the exact same rawText X.
        // Orchestrator must terminate immediately — no further decode or repair.
        let (orch, mock) = orchestrator([.success(badStepIdJSON()), .success(badStepIdJSON())])
        let result = await orch.run(request())
        guard case .failure(_, _, _, let d, _) = result else {
            Issue.record("Expected .failure, got \(result)"); return
        }
        #expect(d.terminationReason == "repair_identical")
        #expect(d.repairUsed == true)
        #expect(d.attemptCount == 2)   // primary call + repair call
        #expect(mock.callCount == 2)
    }

    @Test("fatal validation terminates immediately with fatal_validation, no retry")
    func fatalValidation_terminatesImmediately() async {
        let (orch, mock) = orchestrator([.success(doneStepMutationJSON())])
        let result = await orch.run(request())
        guard case .failure(_, _, _, let d, let err) = result else {
            Issue.record("Expected .failure, got \(result)"); return
        }
        #expect(err == .validationFatal)
        #expect(mock.callCount == 1)
        #expect(d.terminationReason == "fatal_validation")
    }

    @Test("expired validation terminates immediately with expired_validation, no retry")
    func expiredValidation_terminatesImmediately() async {
        let (orch, mock) = orchestrator([.success(wrongVersionJSON())])
        let result = await orch.run(request())
        guard case .failure(_, _, _, let d, let err) = result else {
            Issue.record("Expected .failure, got \(result)"); return
        }
        #expect(err == .validationExpired)
        #expect(mock.callCount == 1)
        #expect(d.terminationReason == "expired_validation")
    }

    @Test("auth error terminates immediately — not retried")
    func authError_terminatesImmediately_notRetried() async {
        let (orch, mock) = orchestrator([.failure(LLMError.auth)])
        let result = await orch.run(request())
        guard case .failure(_, _, _, let d, let err) = result else {
            Issue.record("Expected .failure, got \(result)"); return
        }
        #expect(err == .auth)
        #expect(mock.callCount == 1, "auth must not trigger any retry")
        #expect(d.failureCategory == "auth")
        #expect(d.terminationReason == "fatal_auth")
    }

    @Test("rateLimited error retries once then fails with repeat_failure")
    func rateLimited_retriesOnce_thenRepeatFailure() async {
        // Two consecutive rateLimited throws → repeat_failure on second.
        let (orch, mock) = orchestrator([
            .failure(LLMError.rateLimited(retryAfterSec: 0)),
            .failure(LLMError.rateLimited(retryAfterSec: 0)),
        ])
        let result = await orch.run(request())
        guard case .failure(_, _, _, let d, let err) = result else {
            Issue.record("Expected .failure, got \(result)"); return
        }
        #expect(err == .rateLimited(retryAfterSec: 0))
        #expect(mock.callCount == 2, "rateLimited must be retried exactly once")
        #expect(d.failureCategory == "rateLimited")
        #expect(d.terminationReason == "repeat_failure")
    }

    @Test("rateLimited failure message maps to quota/rate limit copy")
    func rateLimited_assistantMessage_isQuotaString() async {
        let (orch, _) = orchestrator([
            .failure(LLMError.rateLimited(retryAfterSec: nil)),
            .failure(LLMError.rateLimited(retryAfterSec: nil)),
        ])
        let result = await orch.run(request())
        guard case .failure(_, let msg, _, _, _) = result else {
            Issue.record("Expected .failure, got \(result)"); return
        }
        // Copy is owned by ChatFailure.classify (Milestone 30); assert the
        // orchestrator surfaces it rather than re-stating the sentence here.
        #expect(msg == ChatFailure.classify(.rateLimited(retryAfterSec: nil)).message)
    }

    // MARK: - Multimodal run() tests

    @Test("multimodal: payload too large returns .failure before any network call")
    func multimodal_payloadTooLarge_returnsFailureBeforeNetworkCall() async throws {
        // MockLLMClient with no configured responses — any network call would crash.
        let mock = MockLLMClient([])
        let orch = OpenAILLMOrchestrator(client: mock, model: "gpt-5.4-mini")

        // 10 MB + 1 byte exceeds the 10 MB internal gate.
        let bigData = Data(repeating: 0xFF, count: 10 * 1024 * 1024 + 1)
        let image = try PreparedImage(
            data: bigData, mimeType: "image/jpeg",
            widthPx: 1000, heightPx: 1000, originalByteCount: bigData.count
        )
        let req = MultimodalLLMRequest(base: request(), image: image)

        let result = await orch.run(req)

        #expect(mock.callCount == 0, "No network call must be made when image exceeds size limit")
        guard case .failure(_, let msg, _, _, let err) = result else {
            Issue.record("Expected .failure for oversized payload, got \(result)"); return
        }
        #expect(err == .badRequest)
        #expect(msg.contains("too large"))
    }

    @Test("multimodal: valid response returns .valid result via shared decode path")
    func multimodal_validResponse_returnsValid() async throws {
        let mock = MockLLMClient([.success(validJSON())])
        let orch = OpenAILLMOrchestrator(client: mock, model: "gpt-5.4-mini")

        let imageData = Data([0xFF, 0xD8, 0xFF])
        let image = try PreparedImage(
            data: imageData, mimeType: "image/jpeg",
            widthPx: 100, heightPx: 100, originalByteCount: 3
        )
        let req = MultimodalLLMRequest(base: request(), image: image)

        let result = await orch.run(req)

        #expect(mock.callCount == 1)
        guard case .valid(let ps, _, _, _, _) = result else {
            Issue.record("Expected .valid, got \(result)"); return
        }
        #expect(ps.patches.count == 1)
    }

    @Test("multimodal: auth error terminates immediately without retry")
    func multimodal_authError_noRetry() async throws {
        let mock = MockLLMClient([.failure(LLMError.auth)])
        let orch = OpenAILLMOrchestrator(client: mock, model: "gpt-5.4-mini")

        let imageData = Data([0xFF, 0xD8, 0xFF])
        let image = try PreparedImage(
            data: imageData, mimeType: "image/jpeg",
            widthPx: 100, heightPx: 100, originalByteCount: 3
        )
        let req = MultimodalLLMRequest(base: request(), image: image)

        let result = await orch.run(req)

        #expect(mock.callCount == 1, "auth must not trigger any retry in multimodal path")
        guard case .failure(_, _, _, let d, let err) = result else {
            Issue.record("Expected .failure, got \(result)"); return
        }
        #expect(err == .auth)
        #expect(d.terminationReason == "fatal_auth")
    }

    @Test("proposed_memory field is decoded and returned in result")
    func proposedMemory_isParsedFromJSON() async {
        let json = """
        {"assistant_message":"Got it!","patchSet":null,"proposed_memory":"I avoid cilantro"}
        """
        let (orch, _) = orchestrator([.success(json)])
        let result = await orch.run(request())
        guard case .noPatches(let msg, _, _, let memory, _) = result else {
            Issue.record("Expected .noPatches, got \(result)"); return
        }
        #expect(msg == "Got it!")
        #expect(memory == "I avoid cilantro")
    }

    @Test("absent proposed_memory field yields nil proposedMemory")
    func proposedMemory_absent_isNil() async {
        let (orch, _) = orchestrator([.success(nullPatchSetJSON())])
        let result = await orch.run(request())
        guard case .noPatches(_, _, _, let memory, _) = result else {
            Issue.record("Expected .noPatches, got \(result)"); return
        }
        #expect(memory == nil)
    }

    // MARK: - Mise en place in RECIPE CONTEXT

    @Test("RECIPE CONTEXT serialises mise en place entries, components and their IDs")
    func miseEnPlaceInRecipeContext() {
        let orch = OpenAILLMOrchestrator(client: MockLLMClient([]), model: "gpt-5.4-mini")
        let recipe = SeedRecipes.sampleWithMiseEnPlace()
        let req = LLMRequest(
            recipeId: SeedRecipes.recipeId.uuidString,
            recipeVersion: 1,
            hasCanvas: true,
            userMessage: "put the amounts in the mise en place",
            recipeSnapshotForPrompt: recipe,
            userPrefs: LLMUserPrefs(hardAvoids: [])
        )
        let context = orch.buildDebugPromptStrings(for: req).context
        #expect(context.contains("miseEnPlace: ["))
        #expect(context.contains(SeedRecipes.mepSpiceBowlId.uuidString))
        #expect(context.contains(SeedRecipes.mepCuminId.uuidString))
        #expect(context.contains("\"vesselName\":\"Spice Bowl\""))
        #expect(context.contains("\"type\":\"solo\""))
        #expect(context.contains("Mince 4 garlic cloves"))
    }

    @Test("RECIPE CONTEXT reports the recipe's own servings when known")
    func servingsInRecipeContext() {
        let orch = OpenAILLMOrchestrator(client: MockLLMClient([]), model: "gpt-5.4-mini")
        var recipe = SeedRecipes.sample()
        recipe.servings = 4
        let req = LLMRequest(
            recipeId: SeedRecipes.recipeId.uuidString,
            recipeVersion: 1,
            hasCanvas: true,
            userMessage: "scale this to 8",
            recipeSnapshotForPrompt: recipe,
            userPrefs: LLMUserPrefs(hardAvoids: [])
        )
        #expect(orch.buildDebugPromptStrings(for: req).context.contains("servings: 4"))
    }

    @Test("RECIPE CONTEXT omits the servings line when the recipe has no known yield")
    func servingsAbsentFromRecipeContext() {
        let orch = OpenAILLMOrchestrator(client: MockLLMClient([]), model: "gpt-5.4-mini")
        #expect(!orch.buildDebugPromptStrings(for: request()).context.contains("servings:"))
    }

    @Test("RECIPE CONTEXT omits the mise en place line when the recipe has none")
    func miseEnPlaceAbsentInRecipeContext() {
        let orch = OpenAILLMOrchestrator(client: MockLLMClient([]), model: "gpt-5.4-mini")
        let context = orch.buildDebugPromptStrings(for: request()).context
        #expect(!context.contains("miseEnPlace"))
    }

    @Test("System prompt teaches the mise en place operations when a section exists")
    func miseEnPlaceInSystemPrompt() {
        let orch = OpenAILLMOrchestrator(client: MockLLMClient([]), model: "gpt-5.4-mini")
        let req = LLMRequest(
            recipeId: SeedRecipes.recipeId.uuidString,
            recipeVersion: 1,
            hasCanvas: true,
            userMessage: "put the amounts in the mise en place",
            recipeSnapshotForPrompt: SeedRecipes.sampleWithMiseEnPlace(),
            userPrefs: LLMUserPrefs(hardAvoids: [])
        )
        let system = orch.buildDebugPromptStrings(for: req).system
        #expect(system.contains("update_mise_en_place_component"))
        #expect(system.contains("add_mise_en_place_entry"))
        #expect(system.contains("never with add_step, update_step, or remove_step"))
    }

    @Test("System prompt withholds the mise en place operations when no section exists")
    func miseEnPlaceOpsAbsentFromSystemPrompt() {
        let orch = OpenAILLMOrchestrator(client: MockLLMClient([]), model: "gpt-5.4-mini")
        let system = orch.buildDebugPromptStrings(for: request()).system
        #expect(!system.contains("update_mise_en_place_component"))
        #expect(system.contains("this recipe has no mise en place section yet"))
        #expect(system.contains("must never produce add_step"))
    }

    // MARK: - Recipe generation prompt

    private func avoidContext(hasCanvas: Bool, hardAvoids: [String] = ["gluten"]) -> String {
        let orch = OpenAILLMOrchestrator(client: MockLLMClient([]), model: "gpt-5.4-mini")
        return orch.buildDebugPromptStrings(for: LLMRequest(
            recipeId: SeedRecipes.recipeId.uuidString,
            recipeVersion: 1,
            hasCanvas: hasCanvas,
            userMessage: "Beef and broccoli stir-fry for 4. Generate the recipe.",
            recipeSnapshotForPrompt: SeedRecipes.sample(),
            userPrefs: LLMUserPrefs(hardAvoids: hardAvoids)
        )).context
    }

    @Test("With no recipe yet, the hard-avoid warning asks for a safe version, not for permission")
    func hardAvoidWarningBeforeARecipe() {
        let context = avoidContext(hasCanvas: false)
        #expect(context.contains("HARD AVOIDS ACTIVE: gluten"))
        #expect(context.contains("generate the safe version"))
        #expect(!context.contains("ask the user how to proceed"))
    }

    @Test("With no recipe yet, an allergy saved as a memory is marked as binding")
    func memoriesHeaderBeforeARecipe() {
        let orch = OpenAILLMOrchestrator(client: MockLLMClient([]), model: "gpt-5.4-mini")
        func context(hasCanvas: Bool) -> String {
            orch.buildDebugPromptStrings(for: LLMRequest(
                recipeId: SeedRecipes.recipeId.uuidString,
                recipeVersion: 1,
                hasCanvas: hasCanvas,
                userMessage: "Hummus for 6. Generate the recipe.",
                recipeSnapshotForPrompt: SeedRecipes.sample(),
                userPrefs: LLMUserPrefs(hardAvoids: [], memories: ["Your daughter has a sesame allergy"])
            )).context
        }
        #expect(context(hasCanvas: false).contains("as binding as a hard avoid):\n• Your daughter has a sesame allergy"))
        #expect(context(hasCanvas: true).contains("memories (user context for all sessions):\n•"))
    }

    @Test("With a recipe open, the hard-avoid warning still stops the patch and asks")
    func hardAvoidWarningOnACanvas() {
        let context = avoidContext(hasCanvas: true)
        #expect(context.contains("HARD AVOIDS ACTIVE: gluten"))
        #expect(context.contains("set patchSet: null"))
        #expect(context.contains("ask the user how to proceed"))
    }
}
