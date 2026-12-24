import Combine
import Foundation
import SousCore
import UIKit

// MARK: - QuotedRowContext

/// Carries the recipe row the user tapped "Ask Sous" on. Cleared after the message is sent.
struct QuotedRowContext: Equatable {
    enum RowType: Equatable { case ingredient, step }
    let type: RowType
    let text: String
}

// MARK: - UIState projection helpers (app-layer only)

extension UIState {
    var isSheetPresented: Bool {
        if case .recipeOnly = self { return false }
        if case .voiceActive = self { return false }
        return true
    }

    var isVoiceActive: Bool {
        if case .voiceActive = self { return true }
        return false
    }

    var isPatchProposed: Bool {
        if case .patchProposed = self { return true }
        return false
    }

    var isPatchReview: Bool {
        if case .patchReview = self { return true }
        return false
    }
}

/// Tracks the active stage of the import pipeline. Used by the loading UI to show stage-aware copy.
/// `converting` reuses the import loading screen for the post-import unit conversion flow.
enum ImportLoadingStage { case ocr, llm, converting, rescaling }

// MARK: - AppStore

@MainActor
final class AppStore: ObservableObject {
    @Published var uiState: UIState
    @Published var chatTranscript: [ChatMessage] = []
    @Published var llmDebugStatus: String? = nil
    /// True while any LLM call (text or multimodal) is in flight. Drives the thinking indicator.
    @Published var isThinking: Bool = false
    /// Partial assistant message text being streamed in real time. Non-nil while streaming
    /// is in progress and content has been received. Cleared when the result is processed.
    @Published var streamingAssistantMessage: String? = nil
    /// The debug bundle from the most recent LLM run. Updated on every result path.
    @Published var lastDebugBundle: LLMDebugBundle? = nil
#if DEBUG
    /// The LLMRequest most recently dispatched to the orchestrator. Used by the
    /// 5-tap diagnostic exporter to reconstruct the exact system prompt snapshot.
    var lastDebugLLMRequest: LLMRequest? = nil
    /// The most recent recipe import attempt, input through raw response. Used by the
    /// 5-tap diagnostic exporter, which otherwise sees nothing of an import.
    var lastImportDebugRecord: ImportDebugRecord? = nil
    /// Rolling log of every turn that could have produced a memory, and what became of it.
    /// Capped at `maxMemoryDecisionLogEntries`, oldest dropped first.
    var memoryDecisionLog: [MemoryDecisionRecord] = []
    /// Index into `memoryDecisionLog` of the proposal currently on screen, if any.
    private var pendingMemoryDecisionIndex: Int? = nil
    /// When this AppStore was created — used to mark memories added during this app run.
    let debugRunStartedAt = Date()

    static let maxMemoryDecisionLogEntries = 20
#endif
    /// True when a recipe canvas exists (user has at least one recipe). False in blank/exploration state.
    @Published var hasCanvas: Bool
    /// True when the LLM has signalled readiness to generate a recipe (exploration phase only).
    /// Drives the "Make this recipe" pill in the chat input bar.
    @Published var canGenerateRecipe: Bool = false

    /// Toggle via setUseLiveLLM(_:) so cancellation side-effects are applied correctly.
    private(set) var useLiveLLM = true

    /// False when a test orchestrator is injected; skips all disk I/O so tests
    /// are isolated from the real session file and from each other.
    private var isPersistenceEnabled: Bool

    /// True once the current session has earned a history entry — either the user has sent a
    /// message or a recipe canvas has been created.  False for freshly-created blank sessions
    /// so that tapping "New Recipe" and immediately leaving doesn't litter the history store.
    private var isSessionPersistable: Bool = false

    /// Override in tests to point AppStore at a temp directory.
    /// Nil means use SessionPersistence.sessionsDirectory (Documents).
    private let sessionsDirectory: URL?

    /// Override in tests to isolate photo file I/O.
    /// Nil means use PhotoPersistence.defaultBaseDirectory (Documents/photos).
    private let photosBaseDirectory: URL?

    /// Override in tests to isolate UserDefaults reads/writes.
    /// Nil means use UserDefaults.standard.
    private let preferencesDefaults: UserDefaults?

    @Published var showRecentRecipes: Bool = false
    /// True while the import sheet is presented. Set to false by AppStore on successful import or by the sheet on cancel.
    @Published var isShowingImportSheet: Bool = false
#if DEBUG
    /// Set only by `-sous-fixture photoFailed`, so the chat sheet opens the photo
    /// sheet straight onto its failure state. Never set in the real app.
    @Published var debugForcePhotoFailure: Bool = false
    /// Set only by the attachment-strip fixtures, so the composer can be parked on a
    /// state that is otherwise too brief or too rare to photograph.
    @Published var debugForceAttachmentState: String? = nil
#endif
    /// Non-nil when an import attempt failed. Observed by RecipeImportSheet to switch into error state.
    @Published var importError: String? = nil
    /// True while the mise en place LLM call is in flight. Drives the trigger loading state.
    @Published var miseEnPlaceIsLoading: Bool = false
    /// Non-nil when mise en place fails or finds nothing. Shown inline near the trigger.
    @Published var miseEnPlaceError: String? = nil
    /// Fires once when import succeeds, so the loading view can animate to 100% before the sheet dismisses.
    @Published var importSuccess: Bool = false
    /// True when the imported recipe's unit system differs from the user's preference.
    /// Cleared when the user taps Convert or Keep Original in the conversion prompt.
    @Published var showUnitConversionPrompt: Bool = false
    /// Tracks the active stage of the import pipeline for stage-aware loading UI.
    @Published var importLoadingStage: ImportLoadingStage = .llm
    @Published var userPreferences: UserPreferences = UserPreferences()
    /// User-declared memories included as context in every LLM request.
    @Published var memories: [MemoryItem] = []
    /// A memory text the LLM has proposed to save. Non-nil while the toast is showing.
    @Published var pendingMemoryProposal: String? = nil
    /// Avoid-list offers the user has answered, by `AvoidOffer.key`.
    @Published private var answeredAvoidOffers: Set<String> = []
    /// True when a non-empty API key is stored in the Keychain. Drives the first-launch onboarding callout.
    @Published var hasAPIKey: Bool
    /// The recipe row the user asked Sous about via the swipe action. Shown as a quote chip
    /// in the chat composer; consumed and cleared when the user sends a message.
    @Published var quotedRowContext: QuotedRowContext? = nil
    /// Whether the Ingredients section is expanded on the recipe canvas.
    /// Persisted in SessionSnapshot so it survives relaunch and recipe switches.
    @Published var ingredientsExpanded: Bool = true
    /// Whether completed steps are shown on the recipe canvas.
    /// When false, done steps are hidden while TODO steps remain visible.
    /// Persisted in SessionSnapshot so it survives relaunch and recipe switches.
    @Published var stepsCompletedExpanded: Bool = false
    /// Whether the mise en place section is expanded on the recipe canvas.
    /// Persisted in SessionSnapshot so it survives relaunch and recipe switches.
    @Published var miseEnPlaceExpanded: Bool = false
    /// True while a recipe is being built via the streaming creation path.
    /// Drives a loading indicator on the canvas until the title arrives.
    @Published var isStreamingRecipe: Bool = false
    /// Write-once snapshot of the recipe as it looked when the canvas was first created.
    /// Nil for legacy sessions (loaded from disk before v6). Never updated after initial set.
    @Published var originalRecipe: Recipe? = nil
#if DEBUG
    /// Guards `applyDebugFixture` so a re-run `.task` cannot clobber live edits.
    private var hasAppliedDebugFixture = false
    /// Set only by `-sous-fixture recipeFailed`, so the real send path runs offline.
    private var debugStreamingClient: (any StreamingLLMClient)?
#endif

    /// Tracks the most recently opened IngredientGroup during streaming recipe creation.
    private var streamingCurrentGroupId: UUID? = nil

    private let maxMessages = 200
    private let liveLLMModel = "gpt-5.4-mini"
    private let multimodalLLMModel = "gpt-5.4-mini"
    private let proposer: any PatchProposer = MockPatchProposer()
    private var nextLLMContext: NextLLMContext? = nil

    /// Backend sync surface (preferences/memories/profile). Nil in unit tests that
    /// don't exercise sync; the live app attaches `SousAPIClient.shared` at launch
    /// via `attachBackend(_:)`. All sync calls are best-effort and fail silently —
    /// local state is always the source of truth for the current session.
    private var backend: (any SousSyncBackend)?

    /// Resolves the current server-computed entitlement, used by `makeLLMClient`
    /// to fork BYOK (direct OpenAI) vs. non-BYOK (Sous backend proxy). Set by the
    /// app at launch (`ContentView`); nil in unit tests, which inject a
    /// `testOrchestrator` and never construct a live transport.
    var entitlementProvider: (() -> Entitlement?)?
    /// Supplies the Sous session token for proxied calls (defaults to the keychain).
    private let sessionProvider: any SousSessionProviding

    // MARK: - In-flight tracking

    /// Injected at init for testing; nil means use the live OpenAI orchestrator.
    private let testOrchestrator: (any LLMOrchestrator)?
    /// Injected at init for testing mise en place; nil means use the live MiseEnPlaceService.
    private let testMiseEnPlaceService: (any MiseEnPlaceServiceProtocol)?
    /// The active LLM Task. Non-nil while a call is in flight.
    private var llmTask: Task<Void, Never>?
    /// Separate task slot for mise en place — independent of the chat LLM task.
    private var miseEnPlaceTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    /// Monotonically incremented per send. Used by the deferred cleanup to avoid
    /// clearing a newer task's reference when an old (cancelled) task finishes.
    private var llmGeneration = 0

    /// Cache of AI-generated summaries for pre-canvas sessions.
    /// Key: recipe UUID. Warmed from disk on every `loadRecentSessions()` call.
    /// Mutated on the main actor; not published — RecentRecipesView drives its own
    /// shimmer/display state and consults this cache on every sidebar open.
    var sessionSummaryCache: [UUID: SessionSummaryCacheEntry] = [:]

    private var hasPendingPatch: Bool {
        switch uiState {
        case .patchProposed, .patchReview: return true
        default: return false
        }
    }

    var lastPatchDecision: PatchDecision? { nextLLMContext?.lastPatchDecision }

    let keyProvider: any OpenAIKeyProviding

    private func resolvedAPIKey() -> String? {
        if let key = keyProvider.currentKey() { return key }
#if DEBUG
        let envKey = ProcessInfo.processInfo.environment["OPENAI_API_KEY"]
        if envKey?.isEmpty == false { return envKey }
#endif
        return nil
    }

    /// Builds the LLM transport for a single call. BYOK-eligible users call OpenAI
    /// directly (unchanged); all other entitlements route through the Sous backend
    /// proxy (`ProxyOpenAIClient`), which records usage and enforces the recipe cap.
    /// `isNewRecipe` is forwarded to the proxy so it can decide whether to count the
    /// request against the recipe cap; `recipeId` enables per-recipe abuse accounting.
    /// Internal (not private) so routing can be unit-tested.
    func makeLLMClient(isNewRecipe: Bool, recipeId: String) -> any StreamingLLMClient {
#if DEBUG
        if let debugStreamingClient { return debugStreamingClient }
#endif
        if entitlementProvider?() != .byok,
           let token = sessionProvider.load(), !token.isEmpty {
            return ProxyOpenAIClient(sessionToken: token, isNewRecipe: isNewRecipe, recipeId: recipeId)
        }
        return OpenAIClient(apiKey: resolvedAPIKey())
    }

    static let recipeId            = UUID(uuidString: "00000000-0000-0000-FFFF-000000000001")!
    static let ingredientGroupId   = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
    static let ingredientFlourId   = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let ingredientSaltId    = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    static let ingredientWaterId   = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    static let stepMixId         = UUID(uuidString: "00000000-0000-0000-0001-000000000001")!
    static let stepBakeId        = UUID(uuidString: "00000000-0000-0000-0001-000000000002")!
    static let stepDoneId        = UUID(uuidString: "00000000-0000-0000-0001-000000000003")!

    init(testOrchestrator: (any LLMOrchestrator)? = nil,
         testMiseEnPlaceService: (any MiseEnPlaceServiceProtocol)? = nil,
         sessionsDirectory: URL? = nil,
         photosBaseDirectory: URL? = nil,
         preferencesDefaults: UserDefaults? = nil,
         keyProvider: any OpenAIKeyProviding = KeychainOpenAIKeyProvider(),
         backend: (any SousSyncBackend)? = nil,
         sessionProvider: any SousSessionProviding = KeychainSousSessionProvider(),
         entitlementProvider: (() -> Entitlement?)? = nil) {
        self.testOrchestrator = testOrchestrator
        self.testMiseEnPlaceService = testMiseEnPlaceService
        self.keyProvider = keyProvider
        self.backend = backend
        self.sessionProvider = sessionProvider
        self.entitlementProvider = entitlementProvider
        self.sessionsDirectory = sessionsDirectory
        self.photosBaseDirectory = photosBaseDirectory
        self.preferencesDefaults = preferencesDefaults
        isPersistenceEnabled = (testOrchestrator == nil)
        hasAPIKey = keyProvider.currentKey() != nil

        if isPersistenceEnabled {
            userPreferences = UserPreferencesPersistence.load(from: preferencesDefaults ?? .standard)
            memories = MemoriesPersistence.load(from: preferencesDefaults ?? .standard)
            answeredAvoidOffers = Set((preferencesDefaults ?? .standard)
                .stringArray(forKey: AvoidOffer.answeredDefaultsKey) ?? [])
        }

        if testOrchestrator == nil {
            // Try loading the most recent per-recipe session.
            var snapshot = SessionPersistence.listAll(in: sessionsDirectory).first

            // Migration from M10/M11: if no per-recipe sessions exist, check the legacy file.
            if snapshot == nil {
                let legacyURL = (sessionsDirectory ?? SessionPersistence.sessionsDirectory)
                    .appendingPathComponent("sous_session.json")
                if let legacy = SessionPersistence.load(from: legacyURL),
                   legacy.schemaVersion == SessionSnapshot.currentSchemaVersion {
                    let newURL = SessionPersistence.fileURL(for: legacy.recipe.id, in: sessionsDirectory)
                    try? SessionPersistence.save(legacy, to: newURL)
                    SessionPersistence.clear(at: legacyURL)
                    snapshot = legacy
                }
            }

            if let snapshot {
                // Restore saved session
                isSessionPersistable = true
                hasCanvas = snapshot.hasCanvas
                chatTranscript = snapshot.chatMessages
                nextLLMContext = snapshot.nextLLMContext
                originalRecipe = snapshot.originalRecipe
                ingredientsExpanded = snapshot.ingredientsExpanded
                stepsCompletedExpanded = snapshot.stepsCompletedExpanded
                miseEnPlaceExpanded = snapshot.miseEnPlaceExpanded
                if snapshot.hasCanvas {
                    if let patch = snapshot.pendingPatchSet {
                        // Auto-advance past patchProposed: restore directly into patchReview.
                        let proposed = UIState.patchProposed(
                            recipe: snapshot.recipe,
                            patchSet: patch,
                            validation: nil,
                            hidden: HiddenContext()
                        )
                        uiState = UIStateMachine.reduce(proposed, .validatePatch)
                    } else {
                        uiState = .recipeOnly(recipe: snapshot.recipe)
                    }
                } else {
                    // Restore blank/exploration state — preserve transcript for ongoing exploration
                    uiState = .chatOpen(recipe: snapshot.recipe, draftUserText: "", hidden: HiddenContext())
                }
            } else {
                // First launch (no valid session): blank/exploration state
                hasCanvas = false
                uiState = .chatOpen(
                    recipe: Recipe(id: UUID(), version: 1, title: "New Recipe"),
                    draftUserText: "",
                    hidden: HiddenContext()
                )
                chatTranscript = []
            }
        } else {
            // Test mode: predictable seed data so existing tests remain stable
            hasCanvas = true
            let recipe = Recipe(
                id: Self.recipeId,
                version: 1,
                title: "Simple Bread",
                ingredients: [
                    IngredientGroup(id: Self.ingredientGroupId, header: nil, items: [
                        Ingredient(id: Self.ingredientFlourId, text: "2 cups flour"),
                        Ingredient(id: Self.ingredientSaltId,  text: "1 tsp salt"),
                        Ingredient(id: Self.ingredientWaterId, text: "3/4 cup water"),
                    ]),
                ],
                steps: [
                    Step(id: Self.stepMixId,  text: "Mix dry ingredients",       status: .todo),
                    Step(id: Self.stepBakeId, text: "Bake at 375°F for 30 min",  status: .todo),
                    Step(id: Self.stepDoneId, text: "Let cool on rack",           status: .done),
                ]
            )
            uiState = .recipeOnly(recipe: recipe)
            chatTranscript = [
                ChatMessage(role: .system,    text: "Sous is ready. Tap the mic or type to get started."),
                ChatMessage(role: .assistant, text: "Hi! I'm looking at your Simple Bread recipe. What would you like to change?"),
                ChatMessage(role: .assistant, text: "Tip: use the Debug panel to simulate a patch if you want to test the review flow."),
            ]
        }

        // Persist collapsed-section state whenever the user toggles either section.
        // .dropFirst() skips the initial emission so these don't fire during init/restore.
        // newValue is passed through to saveSession because @Published fires in willSet —
        // before the backing store is updated — so reading self.ingredientsExpanded /
        // self.stepsCompletedExpanded at sink time would capture the old value.
        $ingredientsExpanded
            .dropFirst()
            .sink { [weak self] newValue in
                self?.saveSession(ingredientsExpanded: newValue)
            }
            .store(in: &cancellables)
        $stepsCompletedExpanded
            .dropFirst()
            .sink { [weak self] newValue in
                self?.saveSession(stepsCompletedExpanded: newValue)
            }
            .store(in: &cancellables)
        $miseEnPlaceExpanded
            .dropFirst()
            .sink { [weak self] newValue in
                self?.saveSession(miseEnPlaceExpanded: newValue)
            }
            .store(in: &cancellables)
    }

    deinit {
        llmTask?.cancel()
        miseEnPlaceTask?.cancel()
    }

    // MARK: - Preferences

    /// Updates in-memory preferences, persists them locally, and syncs to the
    /// backend in the background. Sync failures are silent.
    func updatePreferences(_ prefs: UserPreferences) {
        userPreferences = prefs
        if isPersistenceEnabled {
            UserPreferencesPersistence.save(prefs, to: preferencesDefaults ?? .standard)
        }
        syncPreferencesToBackend()
    }

    /// Fire-and-forget preference sync. No-op when no backend is attached or no
    /// session token is stored; never surfaces errors to the user.
    private func syncPreferencesToBackend() {
        guard let backend else { return }
        let snapshot = userPreferences
        Task { try? await backend.syncPreferences(snapshot) }
    }

    // MARK: - Memories

    /// Adds a new memory and persists it.
    func addMemory(_ text: String, firstPersonText: String? = nil) {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed.last == "." { trimmed = String(trimmed.dropLast()) }
        let fp = firstPersonText ?? MemoryPersonConverter.naiveToFirstPerson(trimmed)
        memories.append(MemoryItem(text: trimmed, firstPersonText: fp))
        saveMemories()
    }

    /// Replaces an existing memory (matched by id) and persists.
    func updateMemory(_ item: MemoryItem) {
        guard let idx = memories.firstIndex(where: { $0.id == item.id }) else { return }
        var sanitized = item
        if sanitized.text.last == "." { sanitized.text = String(sanitized.text.dropLast()) }
        memories[idx] = sanitized
        saveMemories()
    }

    /// Removes a memory and persists.
    func deleteMemory(_ item: MemoryItem) {
        memories.removeAll { $0.id == item.id }
        saveMemories()
    }

    /// Records the turn in the debug decision log and shows the proposal, if there is one.
    /// Every path that can return a `proposed_memory` funnels through here, including the
    /// turns where nothing was proposed — the no-proposal turns are what make the rate legible.
    func handleProposedMemory(_ proposal: String?, turnSource: String) {
#if DEBUG
        logMemoryDecision(proposal: proposal, turnSource: turnSource)
#endif
        if let proposal { proposeMemory(text: proposal) }
    }

    /// Sets the pending memory proposal shown in the toast. Replaces any existing proposal.
    func proposeMemory(text: String) {
        pendingMemoryProposal = text
        SousHaptics.play(.notice)
    }

#if DEBUG
    private func logMemoryDecision(proposal: String?, turnSource: String) {
        // A new proposal displaces whatever was still counting down.
        if proposal != nil, let index = pendingMemoryDecisionIndex,
           memoryDecisionLog.indices.contains(index),
           memoryDecisionLog[index].fate == .pending {
            memoryDecisionLog[index].fate = .supersededByLaterProposal
        }

        let record = MemoryDecisionRecord(
            timestamp: Date(),
            turnSource: turnSource,
            proposedText: proposal,
            duplicateOf: proposal.flatMap {
                MemoryDecisionRecord.duplicate(of: $0, among: memories.map(\.text))
            },
            memoriesInContextCount: memories.count,
            fate: proposal == nil ? .noProposal : .pending
        )
        memoryDecisionLog.append(record)

        pendingMemoryDecisionIndex = proposal == nil ? nil : memoryDecisionLog.count - 1

        if memoryDecisionLog.count > Self.maxMemoryDecisionLogEntries {
            let overflow = memoryDecisionLog.count - Self.maxMemoryDecisionLogEntries
            memoryDecisionLog.removeFirst(overflow)
            pendingMemoryDecisionIndex = pendingMemoryDecisionIndex.map { $0 - overflow }
        }
    }

    /// Resolves the proposal currently on screen. Ignored once it has already resolved, so a
    /// save followed by the toast's dismissal doesn't overwrite the save with a skip.
    private func resolveMemoryDecision(_ fate: MemoryDecisionRecord.Fate) {
        guard let index = pendingMemoryDecisionIndex,
              memoryDecisionLog.indices.contains(index),
              memoryDecisionLog[index].fate == .pending
        else { return }
        memoryDecisionLog[index].fate = fate
        if case .saved = fate { pendingMemoryDecisionIndex = nil }
    }
#endif

    /// Saves the proposed memory (with optional edits) and clears the toast.
    /// When firstPersonText is nil, generates it via MemoryPersonConverter before saving.
    func confirmMemory(text: String, firstPersonText: String? = nil) async {
        let fp: String
        if let provided = firstPersonText {
            fp = provided
        } else {
            fp = await MemoryPersonConverter.toFirstPerson(text: text)
        }
        addMemory(text, firstPersonText: fp)
#if DEBUG
        resolveMemoryDecision(.saved(trigger: .tappedSave, savedText: text))
#endif
        pendingMemoryProposal = nil
        SousHaptics.play(.confirm)
    }

    /// Saves the proposed memory without dismissing the toast. The toast remains visible
    /// so the countdown can complete before `dismissMemoryProposal` is called.
    func saveMemoryOnly(text: String, firstPersonText: String? = nil,
                        trigger: MemorySaveTrigger = .tappedSave) async {
        let fp: String
        if let provided = firstPersonText {
            fp = provided
        } else {
            fp = await MemoryPersonConverter.toFirstPerson(text: text)
        }
        addMemory(text, firstPersonText: fp)
#if DEBUG
        resolveMemoryDecision(.saved(trigger: trigger, savedText: text))
#endif
        SousHaptics.play(.confirm)
    }

    /// Discards the pending memory proposal without saving.
    func dismissMemoryProposal() {
#if DEBUG
        // Only marks a skip when the proposal hasn't already resolved — the toast calls this
        // after a save too, to take itself off screen.
        resolveMemoryDecision(.skipped)
#endif
        pendingMemoryProposal = nil
    }

    // MARK: Avoid list offer

    /// The next memory whose foods belong on the avoid list, or nil. Worked out from what is
    /// saved, so it survives a relaunch, covers memories saved before this existed, and goes
    /// away if the memory is deleted. Shown in chat until answered, one memory at a time.
    var avoidOffer: AvoidOffer? {
        for memory in memories {
            let foods = AvoidSuggestion.foods(in: memory.text, notCoveredBy: userPreferences.hardAvoids)
            let offer = AvoidOffer(memoryID: memory.id, foods: foods)
            if !foods.isEmpty, !answeredAvoidOffers.contains(offer.key) { return offer }
        }
        return nil
    }

    func acceptAvoidOffer(_ offer: AvoidOffer) {
        // Marked first: if the user later takes the food off the list, that is final too.
        markAnswered(offer)
        var prefs = userPreferences
        prefs.hardAvoids += offer.foods
        updatePreferences(prefs)
        SousHaptics.play(.confirm)
    }

    func declineAvoidOffer(_ offer: AvoidOffer) {
        markAnswered(offer)
    }

    private func markAnswered(_ offer: AvoidOffer) {
        answeredAvoidOffers.insert(offer.key)
        if isPersistenceEnabled {
            (preferencesDefaults ?? .standard).set(answeredAvoidOffers.sorted(), forKey: AvoidOffer.answeredDefaultsKey)
        }
    }

    private func saveMemories() {
        if isPersistenceEnabled {
            MemoriesPersistence.save(memories, to: preferencesDefaults ?? .standard)
        }
        syncMemoriesToBackend()
    }

    /// Fire-and-forget memory sync (full-list replace). No-op without a backend
    /// or session token; never surfaces errors.
    private func syncMemoriesToBackend() {
        guard let backend else { return }
        let snapshot = memories
        Task { try? await backend.syncMemories(snapshot) }
    }

    // MARK: - Backend sync

    /// Attaches the backend client. Called once at launch by the live app.
    func attachBackend(_ backend: any SousSyncBackend) {
        self.backend = backend
    }

    /// Fetches the current billing-period usage summary for the Account screen.
    /// Returns nil when no backend is attached or the request fails — the Settings
    /// view shows a "--" placeholder on nil.
    func fetchUsageSummary() async -> UsageSummary? {
        guard let backend else { return nil }
        return try? await backend.fetchUsageSummary()
    }

    /// Records a newly created recipe with the backend so the recipe-cap counter
    /// (and, for trial users, the trial counter) advances. This fires the moment a
    /// recipe canvas is created and is the SINGLE, reliable counting signal for all
    /// users — the proxy only *enforces* the cap, it no longer increments it. A
    /// request-time header can't know whether a call will actually produce a recipe,
    /// so counting at creation time is the only way the count stays correct across
    /// every generation path (commit, direct generation, import). Fire-and-forget.
    private func recordNewRecipeCreated() {
        guard let backend else { return }
        Task { try? await backend.recordRecipeUsage() }
    }

    /// Best-effort sync of the editable display name to the backend.
    func updateDisplayName(_ name: String?) {
        guard let backend else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed?.isEmpty == false) ? trimmed : nil
        Task { try? await backend.updateDisplayName(value) }
    }

    /// Hydrates preferences and memories from the backend after a fresh sign-in.
    /// Server wins on conflict; device-local fields (voice, unit system) and any
    /// local-only items created before sign-in are preserved and pushed up.
    func hydrateFromBackend() async {
        guard let backend else { return }

        // Preferences: overlay only the fields the server owns. If the server has
        // nothing yet (first sign-in), keep local and push it up.
        if let serverPrefs = try? await backend.fetchPreferences() {
            if Self.hasServerPreferences(serverPrefs) {
                var merged = userPreferences
                merged.hardAvoids = serverPrefs.hardAvoids
                merged.servingSize = serverPrefs.servingSize
                merged.equipment = serverPrefs.equipment
                merged.customInstructions = serverPrefs.customInstructions
                merged.personalityMode = serverPrefs.personalityMode
                userPreferences = merged
                if isPersistenceEnabled {
                    UserPreferencesPersistence.save(merged, to: preferencesDefaults ?? .standard)
                }
            } else {
                syncPreferencesToBackend()
            }
        }

        // Memories: union by id, server winning on conflicts. Empty server → push
        // local up so the account starts with the device's existing memories.
        if let serverMemories = try? await backend.fetchMemories() {
            if serverMemories.isEmpty {
                if !memories.isEmpty { syncMemoriesToBackend() }
            } else {
                let serverIds = Set(serverMemories.map { $0.id })
                let localOnly = memories.filter { !serverIds.contains($0.id) }
                memories = serverMemories + localOnly
                if isPersistenceEnabled {
                    MemoriesPersistence.save(memories, to: preferencesDefaults ?? .standard)
                }
                if !localOnly.isEmpty { syncMemoriesToBackend() }
            }
        }
    }

    /// True when the server actually holds preference data (vs. empty defaults
    /// returned for a user who has never synced).
    private static func hasServerPreferences(_ p: UserPreferences) -> Bool {
        !p.hardAvoids.isEmpty
            || p.servingSize != nil
            || !p.equipment.isEmpty
            || !p.customInstructions.isEmpty
    }

    /// Wipes all device-local user data: preferences, memories, and every saved
    /// recipe session. Used on account deletion. Returns to the blank state.
    func clearAllLocalData() {
        memories = []
        answeredAvoidOffers = []
        userPreferences = UserPreferences()
        if isPersistenceEnabled {
            MemoriesPersistence.clear(from: preferencesDefaults ?? .standard)
            UserPreferencesPersistence.clear(from: preferencesDefaults ?? .standard)
            (preferencesDefaults ?? .standard).removeObject(forKey: AvoidOffer.answeredDefaultsKey)
        }
        SessionPersistence.clearAll(in: sessionsDirectory)
        keyProvider.clearKey()
        nextLLMContext = nil
        startNewSession()
    }

    // MARK: - New Session

#if DEBUG
    /// Loads a debug UI fixture straight into `uiState`, bypassing the LLM. Used for
    /// unattended simulator verification — see `DebugFixture`. Idempotent: a second
    /// call with the same fixture is a no-op, so it is safe to call from a `.task`
    /// that may re-run.
    func applyDebugFixture(_ fixture: DebugFixture.Kind) {
        guard !hasAppliedDebugFixture else { return }
        hasAppliedDebugFixture = true

        let recipe = DebugFixture.recipe()
        // Memories are real user context, so every fixture carries a few — it keeps the
        // Memories screen reachable and the LLM context realistic.
        if memories.isEmpty { memories = DebugFixture.memories() }
        // Only its own fixture shows the avoid-list offer. In memory only.
        while fixture != .avoidOffer, let offer = avoidOffer { answeredAvoidOffers.insert(offer.key) }
        // Canvasless fixtures land on the fullscreen chat. The overlay chat used over
        // a canvas animates in from off-screen on a *change* of isChatOpen, which a
        // fixture that launches already-open never triggers — see docs/KnownIssues.md.
        let canvaslessFixtures: [DebugFixture.Kind] = [
            .explore, .memoryToast, .avoidOffer, .photoFailed, .attachPreparing, .attachFailed,
            .chatRetry, .chatWall, .recipeFailed, .recipeAvoided,
        ]
        hasCanvas = !canvaslessFixtures.contains(fixture)
        canGenerateRecipe = fixture == .explore
        originalRecipe = canvaslessFixtures.contains(fixture) ? nil : DebugFixture.originalRecipe()
        chatTranscript = [
            ChatMessage(role: .assistant,
                        text: "Fixture loaded. This recipe came from DebugFixture, not the model.")
        ]

        switch fixture {
        // The billing walls sit over a canvas; ContentView presents them.
        case .paywall, .capReached:
            uiState = .recipeOnly(recipe: recipe)
        case .memoryToast:
            // The toast lives in the chat sheet, so the chat has to be what is on screen.
            uiState = .chatOpen(
                recipe: Recipe(id: UUID(), version: 1, title: "New Recipe"),
                draftUserText: "",
                hidden: HiddenContext()
            )
            pendingMemoryProposal = "You cook on induction"
        case .avoidOffer:
            uiState = .chatOpen(
                recipe: Recipe(id: UUID(), version: 1, title: "New Recipe"),
                draftUserText: "",
                hidden: HiddenContext()
            )
            // ADD writes to the avoid list, so nothing here may reach the saved one.
            backend = nil
            isPersistenceEnabled = false
            userPreferences.hardAvoids = []
            memories = [MemoryItem(text: "Your son is allergic to peanuts and shellfish")]
        case .explore:
            uiState = .chatOpen(
                recipe: Recipe(id: UUID(), version: 1, title: "New Recipe"),
                draftUserText: "",
                hidden: HiddenContext()
            )
        case .canvas:
            uiState = .recipeOnly(recipe: recipe)
        case .chatRetry, .chatWall:
            // The failure bubble lives in the chat, so the chat has to be on screen.
            // The failure is built through ChatFailure.classify — the same call the
            // real failure path makes — so the fixture cannot show copy or a control
            // that production would not.
            uiState = .chatOpen(
                recipe: Recipe(id: UUID(), version: 1, title: "New Recipe"),
                draftUserText: "",
                hidden: HiddenContext()
            )
            let userText = "Can I swap the butter for olive oil?"
            let error: LLMError = (fixture == .chatRetry) ? .network : .capReached
            let failure = ChatFailure.classify(error)
            chatTranscript = [
                ChatMessage(role: .user, text: userText),
                ChatMessage(
                    role: .assistant,
                    text: failure.message,
                    failure: ChatFailureRecord(
                        failure: failure,
                        retry: ChatFailureRecord.RetryPayload(
                            userText: userText, referencedItem: nil, isNewRecipe: false
                        )
                    )
                ),
            ]
        case .recipeFailed, .recipeAvoided:
            // Runs the real send path against canned replies: the first stops after the
            // title or lists an avoided ingredient, and RETRY gets a complete recipe.
            uiState = .chatOpen(
                recipe: Recipe(id: UUID(), version: 1, title: "New Recipe"),
                draftUserText: "",
                hidden: HiddenContext()
            )
            chatTranscript = []
            // Offline like every fixture: the recipe RETRY makes must not be reported.
            backend = nil
            debugStreamingClient = DebugCannedRecipeClient(
                firstReply: fixture == .recipeFailed
                    ? DebugCannedRecipeClient.titleOnly : DebugCannedRecipeClient.avoidedIngredient
            )
            // In memory only, so the next launch is not left with this avoid.
            if fixture == .recipeAvoided { userPreferences.hardAvoids = ["fish"] }
            sendUserMessage("Turkey chili for 6, one pot. Generate the recipe.")
        case .miseEnPlace:
            // Strip the section so the trigger shows, and clear the "don't show
            // again" flag so the modal is reachable on every launch.
            var stripped = recipe
            stripped.miseEnPlace = nil
            UserDefaults.standard.set(false, forKey: "miseEnPlaceConfirmed")
            uiState = .recipeOnly(recipe: stripped)
        case .attachPreparing, .attachFailed:
            // The strip lives in the chat, so the chat has to be on screen.
            uiState = .chatOpen(
                recipe: Recipe(id: UUID(), version: 1, title: "New Recipe"),
                draftUserText: "",
                hidden: HiddenContext()
            )
            debugForceAttachmentState = (fixture == .attachPreparing) ? "preparing" : "failed"
        case .photoFailed:
            // The photo sheet lives in the chat, so the chat has to be on screen.
            uiState = .chatOpen(
                recipe: Recipe(id: UUID(), version: 1, title: "New Recipe"),
                draftUserText: "",
                hidden: HiddenContext()
            )
            debugForcePhotoFailure = true
        case .importLoading:
            // The sheet opens straight into the crawl when the stage is .converting —
            // the same path a unit conversion takes. No request is in flight, so the
            // bar crawls and stops rather than completing.
            uiState = .recipeOnly(recipe: recipe)
            importLoadingStage = .converting
            isShowingImportSheet = true
        case .review:
            let patchSet = DebugFixture.patchSet()
            // The validator runs for real — a bad fixture shows up as an invalid
            // patch rather than a review screen that lies about being applicable.
            let validation = PatchValidator.validate(
                patchSet: patchSet,
                recipe: recipe,
                hardAvoids: userPreferences.hardAvoids
            )
            uiState = .patchReview(
                recipe: recipe,
                patchSet: patchSet,
                validation: validation,
                hidden: HiddenContext()
            )
        }
    }
#endif

    /// Clears the current session and returns to the blank starting state.
    /// The previous recipe stays on disk so it appears in Recent Recipes.
    func startNewSession() {
        cancelLiveLLM()
        hasCanvas = false
        canGenerateRecipe = false
        isSessionPersistable = false
        originalRecipe = nil
        uiState = .chatOpen(
            recipe: Recipe(id: UUID(), version: 1, title: "New Recipe"),
            draftUserText: "",
            hidden: HiddenContext()
        )
        chatTranscript = []
        nextLLMContext = nil
        ingredientsExpanded = true
        stepsCompletedExpanded = false
        miseEnPlaceExpanded = false
    }

    /// Starts a new session immediately (previous session stays on disk in Recent Recipes).
    func requestNewSession() {
        startNewSession()
    }

    // MARK: - Recipe Reset

    /// Resets all step statuses to todo, clears mise en place check states, and clears any pending patch.
    /// Recipe content (title, ingredients, steps text, notes, mise en place entries) is unchanged.
    /// Chat history is preserved.
    func resetRecipe() {
        cancelLiveLLM()
        let recipe = uiState.recipe
        let resetSteps = recipe.steps.map { Step(id: $0.id, text: $0.text, status: .todo) }
        let resetMEP = recipe.miseEnPlace.map { entries in
            entries.map { entry in
                switch entry.content {
                case .solo(let instruction, _):
                    return MiseEnPlaceEntry(id: entry.id, content: .solo(instruction: instruction, isDone: false))
                case .group(let vesselName, let components):
                    let reset = components.map { MiseEnPlaceComponent(id: $0.id, text: $0.text, isDone: false) }
                    return MiseEnPlaceEntry(id: entry.id, content: .group(vesselName: vesselName, components: reset))
                }
            }
        }
        let reset = Recipe(
            id: recipe.id,
            version: recipe.version + 1,
            title: recipe.title,
            ingredients: recipe.ingredients,
            steps: resetSteps,
            notes: recipe.notes,
            miseEnPlace: resetMEP,
            servings: recipe.servings
        )
        uiState = .recipeOnly(recipe: reset)
        ingredientsExpanded = true
        stepsCompletedExpanded = false
        miseEnPlaceExpanded = false
        saveSession()
    }

    // MARK: - Restore Original Recipe

    /// Reverts recipe content to the first-ever accepted version and wipes the chat history.
    /// `originalRecipe` is preserved so the user can restore again if they accept new patches.
    func restoreOriginalRecipe() {
        guard let original = originalRecipe else { return }
        cancelLiveLLM()
        let resetSteps = original.steps.map { Step(id: $0.id, text: $0.text, status: .todo) }
        let resetMEP = original.miseEnPlace.map { entries in
            entries.map { entry in
                switch entry.content {
                case .solo(let instruction, _):
                    return MiseEnPlaceEntry(id: entry.id, content: .solo(instruction: instruction, isDone: false))
                case .group(let vesselName, let components):
                    let reset = components.map { MiseEnPlaceComponent(id: $0.id, text: $0.text, isDone: false) }
                    return MiseEnPlaceEntry(id: entry.id, content: .group(vesselName: vesselName, components: reset))
                }
            }
        }
        let restored = Recipe(
            id: original.id,
            version: original.version + 1,
            title: original.title,
            ingredients: original.ingredients,
            steps: resetSteps,
            notes: original.notes,
            miseEnPlace: resetMEP,
            servings: original.servings
        )
        uiState = .recipeOnly(recipe: restored)
        chatTranscript = []
        nextLLMContext = nil
        ingredientsExpanded = true
        stepsCompletedExpanded = false
        miseEnPlaceExpanded = false
        saveSession()
    }

    // MARK: - Recent Recipes

    /// Returns all saved recipe sessions, most recent first (current recipe is always first slot).
    /// Also warms `sessionSummaryCache` from each pre-canvas session's persisted cachedSummary,
    /// so the sidebar can display stored summaries immediately without re-running the model.
    func loadRecentSessions() -> [SessionSnapshot] {
        guard isPersistenceEnabled else { return [] }
        let sessions = Array(SessionPersistence.listAll(in: sessionsDirectory).prefix(20))
        for snapshot in sessions where !snapshot.hasCanvas {
            if let entry = snapshot.cachedSummary {
                sessionSummaryCache[snapshot.recipe.id] = entry
            }
        }
        return sessions
    }

    /// Persists an AI-generated summary for a pre-canvas session.
    /// Updates the in-memory cache and writes to the session file on disk so the
    /// summary survives app restarts without re-running the model.
    func updateSessionSummary(recipeId: UUID, messageCount: Int, summary: String) {
        let entry = SessionSummaryCacheEntry(messageCount: messageCount, summary: summary)
        sessionSummaryCache[recipeId] = entry
        guard isPersistenceEnabled else { return }
        let url = SessionPersistence.fileURL(for: recipeId, in: sessionsDirectory)
        if recipeId == uiState.recipe.id {
            // Active session: use the normal save path so makeSnapshot includes the entry.
            saveSession()
        } else {
            // Non-active session: load, patch cachedSummary only, save.
            guard let existing = SessionPersistence.load(from: url) else { return }
            let updated = SessionSnapshot(
                schemaVersion: existing.schemaVersion,
                hasCanvas: existing.hasCanvas,
                recipe: existing.recipe,
                pendingPatchSet: existing.pendingPatchSet,
                chatMessages: existing.chatMessages,
                nextLLMContext: existing.nextLLMContext,
                savedAt: existing.savedAt,
                ingredientsExpanded: existing.ingredientsExpanded,
                stepsCompletedExpanded: existing.stepsCompletedExpanded,
                miseEnPlaceExpanded: existing.miseEnPlaceExpanded,
                cachedSummary: entry,
                originalRecipe: existing.originalRecipe
            )
            try? SessionPersistence.save(updated, to: url)
        }
    }

    /// Deletes the on-disk session for `snapshot`.
    func deleteRecentSession(_ snapshot: SessionSnapshot) {
        guard isPersistenceEnabled else { return }
        SessionPersistence.delete(recipeId: snapshot.recipe.id, in: sessionsDirectory)
        PhotoPersistence.deletePhotoDirectory(for: snapshot.recipe.id, baseDirectory: photosBaseDirectory)
    }

    /// Deletes the currently active recipe's session from disk and transitions to a new blank session.
    /// Called when the user confirms deletion of the active recipe from the History screen.
    func deleteActiveSessionAndStartNew() {
        if isPersistenceEnabled {
            let recipeId = uiState.recipe.id
            SessionPersistence.delete(recipeId: recipeId, in: sessionsDirectory)
            PhotoPersistence.deletePhotoDirectory(for: recipeId, baseDirectory: photosBaseDirectory)
        }
        startNewSession()
    }

    /// Resumes a previous session immediately (switch is non-destructive — current session stays on disk).
    /// No-ops if the snapshot's recipe ID matches the already-active session, preventing spurious
    /// duplicate resumes triggered by RecentRecipesView's initial render on app launch.
    func requestResumeSession(_ snapshot: SessionSnapshot) {
        guard snapshot.recipe.id != uiState.recipe.id else { return }
        resumeSession(snapshot)
    }

    /// Loads `snapshot` into the store as the active session.
    func resumeSession(_ snapshot: SessionSnapshot) {
        cancelLiveLLM()
        canGenerateRecipe = false
        isSessionPersistable = true
        hasCanvas = snapshot.hasCanvas
        originalRecipe = snapshot.originalRecipe
        chatTranscript = snapshot.chatMessages
        nextLLMContext = snapshot.nextLLMContext
        // uiState must be set before ingredientsExpanded / stepsCompletedExpanded so that
        // the Combine sinks — which call saveSession() — write to the new recipe's file,
        // not the outgoing recipe's file.
        if snapshot.hasCanvas {
            if let patch = snapshot.pendingPatchSet {
                // Auto-advance past patchProposed: restore directly into patchReview.
                let proposed = UIState.patchProposed(
                    recipe: snapshot.recipe,
                    patchSet: patch,
                    validation: nil,
                    hidden: HiddenContext()
                )
                uiState = UIStateMachine.reduce(proposed, .validatePatch)
            } else {
                uiState = .recipeOnly(recipe: snapshot.recipe)
            }
        } else {
            uiState = .chatOpen(recipe: snapshot.recipe, draftUserText: "", hidden: HiddenContext())
        }
        ingredientsExpanded = snapshot.ingredientsExpanded
        stepsCompletedExpanded = snapshot.stepsCompletedExpanded
        miseEnPlaceExpanded = snapshot.miseEnPlaceExpanded
    }

    // MARK: - Live LLM toggle

    /// Canonical way to toggle useLiveLLM. Cancels any in-flight request when turning off.
    func setUseLiveLLM(_ enabled: Bool) {
        if useLiveLLM && !enabled { cancelLiveLLM() }
        useLiveLLM = enabled
    }

    /// Cancels the in-flight LLM Task (if any) and clears the task reference immediately.
    /// The Task body checks Task.isCancelled after the orchestrator returns and discards
    /// the result without mutating state.
    func cancelLiveLLM() {
        llmTask?.cancel()
        llmTask = nil
    }

    // MARK: - Chat

    /// Opens the chat sheet and sets a quoted row context (from the "Ask Sous" swipe action).
    func openChatWithRowContext(type: QuotedRowContext.RowType, text: String) {
        quotedRowContext = QuotedRowContext(type: type, text: text)
        send(.openChat)
    }

    /// Routes a voice-captured transcript through the standard LLM pipeline.
    /// Appends a user bubble and fires the LLM call, identical to sendUserMessage.
    func sendVoiceTranscript(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !hasPendingPatch else { return }
        if useLiveLLM && llmTask != nil {
            llmDebugStatus = "blocked_inflight_llm"
            return
        }
        append(ChatMessage(role: .user, text: trimmed))
        if useLiveLLM {
            llmGeneration += 1
            let gen = llmGeneration
            llmTask = Task { await self.sendWithLLM(trimmed, generation: gen) }
        }
    }

    func sendUserMessage(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !hasPendingPatch else { return }
        // Single-flight: block (not cancel) if a live LLM call is already in flight.
        // User bubble is intentionally NOT appended when blocked.
        if useLiveLLM && llmTask != nil {
            llmDebugStatus = "blocked_inflight_llm"
            return
        }
        #if DEBUG
        switch trimmed.lowercased() {
        case "trigger":
            canGenerateRecipe = true
            return
        case "trigger lorem":
            canGenerateRecipe = true
            append(ChatMessage(role: .assistant, text: """
                Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat. Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur. Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.

                Sed ut perspiciatis unde omnis iste natus error sit voluptatem accusantium doloremque laudantium, totam rem aperiam, eaque ipsa quae ab illo inventore veritatis et quasi architecto beatae vitae dicta sunt explicabo. Nemo enim ipsam voluptatem quia voluptas sit aspernatur aut odit aut fugit, sed quia consequuntur magni dolores eos qui ratione voluptatem sequi nesciunt. Neque porro quisquam est, qui dolorem ipsum quia dolor sit amet, consectetur, adipisci velit, sed quia non numquam eius modi tempora incidunt ut labore et dolore magnam aliquam quaerat voluptatem.

                Ut enim ad minima veniam, quis nostrum exercitationem ullam corporis suscipit laboriosam, nisi ut aliquid ex ea commodi consequatur? Quis autem vel eum iure reprehenderit qui in ea voluptate velit esse quam nihil molestiae consequatur, vel illum qui dolorem eum fugiat quo voluptas nulla pariatur?
                """))
            return
        default:
            break
        }
        #endif
        append(ChatMessage(role: .user, text: trimmed))
        // Capture and clear quoted context before dispatching — it applies only to this send.
        let capturedItem: ReferencedItem? = quotedRowContext.map { ctx in
            ReferencedItem(type: ctx.type == .ingredient ? .ingredient : .step, text: ctx.text)
        }
        quotedRowContext = nil
        if useLiveLLM {
            llmGeneration += 1
            let gen = llmGeneration
            llmTask = Task { await self.sendWithLLM(trimmed, referencedItem: capturedItem, generation: gen) }
        } else {
            let patchSet = proposer.propose(userText: trimmed, recipe: uiState.recipe)
            send(.patchReceived(patchSet))
            append(ChatMessage(role: .assistant, text: "Proposed changes are ready — review them on the recipe."))
        }
    }

    /// Returns a safe display string for the assistant's conversational message.
    /// If the model returns JSON in assistant_message (e.g. a bare "{" when it confused
    /// which field to put the patchSet in), substitute a context-appropriate fallback so
    /// the PatchReview "Sous says..." banner always shows natural language.
    private func sanitizedAssistantMessage(_ message: String, hasCanvas: Bool) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.first != "{", trimmed.first != "[" else {
            return hasCanvas ? "Here are the proposed changes." : "Your recipe is ready to review."
        }
        return message
    }

    /// Non-private so the DEBUG diagnostic exporter can rebuild an equivalent
    /// LLMRequest when the in-memory `lastDebugLLMRequest` was lost to a relaunch.
    func buildLLMUserPrefs() -> LLMUserPrefs {
        LLMUserPrefs(
            hardAvoids: userPreferences.hardAvoids,
            servingSize: userPreferences.servingSize,
            equipment: userPreferences.equipment,
            customInstructions: userPreferences.customInstructions,
            memories: memories.map { $0.text },
            personalityMode: userPreferences.personalityMode,
            preferredUnitSystem: userPreferences.preferredUnitSystem.rawValue
        )
    }

    private func sendWithLLM(_ userText: String, referencedItem: ReferencedItem? = nil, dropConversationHistoryTail: Bool = true, isNewRecipe: Bool = false, generation: Int) async {
        // Clear llmTask when this generation's call ends (natural or cancelled).
        // The generation guard prevents an old cancelled task from clearing a newer task's ref.
        defer {
            if llmGeneration == generation {
                llmTask = nil
                isThinking = false
                streamingAssistantMessage = nil
            }
        }
        isThinking = true
        streamingAssistantMessage = nil
        llmDebugStatus = "calling"
        let recipe = uiState.recipe
        let hidden: HiddenContext
        if case .chatOpen(_, _, let h) = uiState { hidden = h } else { hidden = HiddenContext() }

        let request = LLMRequest(
            recipeId: recipe.id.uuidString,
            recipeVersion: recipe.version,
            hasCanvas: hasCanvas,
            userMessage: LLMContextComposer.composeUserMessage(userText: userText, hidden: hidden),
            recipeSnapshotForPrompt: recipe,
            userPrefs: buildLLMUserPrefs(),
            nextLLMContext: nextLLMContext,
            conversationHistory: buildConversationHistory(dropLastEntry: dropConversationHistoryTail),
            referencedItem: referencedItem
        )
#if DEBUG
        lastDebugLLMRequest = request
#endif

        // ── BYOK vs. PROXY ROUTING FORK (Project 3) ──────────────────────────
        // BYOK-eligible users keep calling OpenAI directly via `OpenAIClient`; all
        // other entitlements route through the Sous backend proxy
        // (`ProxyOpenAIClient` → /proxy/chat), which records usage and enforces the
        // recipe cap. The fork lives in `makeLLMClient`; the rest of this method is
        // transport-agnostic.
        let llmClient = makeLLMClient(isNewRecipe: isNewRecipe, recipeId: recipe.id.uuidString)

        // Creation streaming path: bypass the standard orchestrator decode+validate pipeline.
        // Only active when there is no canvas yet, not an import call, and no test orchestrator.
        if !request.hasCanvas && !request.isImportExtraction && testOrchestrator == nil {
            let orchForCreation = OpenAILLMOrchestrator(
                client: llmClient,
                streamingClient: llmClient,
                model: liveLLMModel
            )
            await streamCreationRecipe(
                request: request,
                streamingClient: llmClient,
                orchestrator: orchForCreation,
                generation: generation,
                retryUserText: userText
            )
            return
        }

        let orchestrator: any LLMOrchestrator = testOrchestrator ?? OpenAILLMOrchestrator(
            client: llmClient,
            streamingClient: llmClient,   // explicit injection avoids runtime existential cast
            model: liveLLMModel
        )

        // Each streaming token is dispatched directly to the main actor via a fire-and-forget
        // Task. These tasks are enqueued on the main actor queue *before* orchestrator.run
        // returns, so they execute before sendWithLLM's continuation resumes — no extra
        // synchronisation needed.
        let result = await orchestrator.run(request, onStreamToken: { [weak self] token in
            guard let self else { return }
            Task { @MainActor [self] in
                self.streamingAssistantMessage = (self.streamingAssistantMessage ?? "") + token
            }
        })

        // Cancellation guard: if the task was cancelled while awaiting, discard the result.
        // nextLLMContext is intentionally NOT cleared so it applies to the next successful call.
        guard !Task.isCancelled else {
            llmDebugStatus = "cancelled"
            return
        }

        switch result {
        case .valid(let patchSet, let assistantMessage, _, let debug, let proposedMemory):
            lastDebugBundle = debug
            // Receipt-time stale-state check against CURRENT recipe (not the request snapshot).
            // Guards races where the recipe was mutated while the LLM call was in flight.
            let current = uiState.recipe
            if patchSet.baseRecipeId != current.id {
                append(ChatMessage(role: .assistant, text: assistantMessage))
                llmDebugStatus = "fatal_recipeIdMismatch"
                return
            }
            if patchSet.baseRecipeVersion != current.version {
                append(ChatMessage(role: .assistant, text: assistantMessage))
                llmDebugStatus = "expired_recipeVersionMismatch"
                return
            }
            nextLLMContext = nil
            send(.patchReceived(patchSet))
            // Guard against the model embedding JSON in assistant_message (e.g. returning
            // "{" when it starts to write the patchSet into the wrong field). Only a
            // natural-language string should ever appear in the PatchReview "Sous says..." banner.
            let safeMessage = sanitizedAssistantMessage(assistantMessage, hasCanvas: hasCanvas)
            append(ChatMessage(role: .assistant, text: safeMessage))
            llmDebugStatus = "succeeded"
            handleProposedMemory(proposedMemory, turnSource: userText)

        case .noPatches(let assistantMessage, _, let debug, let proposedMemory, let suggestGenerate):
            lastDebugBundle = debug
            nextLLMContext = nil
            append(ChatMessage(role: .assistant, text: assistantMessage))
            llmDebugStatus = "succeeded"
            handleProposedMemory(proposedMemory, turnSource: userText)
            if !hasCanvas, let sg = suggestGenerate { canGenerateRecipe = sg }

        case .failure(let fallbackPatchSet, let assistantMessage, _, let debug, let error):
            lastDebugBundle = debug
            if let fallback = fallbackPatchSet {
                send(.patchReceived(fallback))
            }
            // Milestone 30: the failure bubble carries its own recovery. The turn is
            // stored verbatim on the message so RETRY re-sends exactly what the user
            // asked, and so it survives a relaunch with the transcript.
            let failure = ChatFailure.classify(error)
            let record = ChatFailureRecord(
                failure: failure,
                retry: ChatFailureRecord.RetryPayload(
                    userText: userText,
                    referencedItem: referencedItem,
                    isNewRecipe: isNewRecipe
                )
            )
            append(ChatMessage(role: .assistant, text: assistantMessage, failure: record))
            llmDebugStatus = "failed"
        }
    }

    // MARK: - Generate recipe silently

    /// Sends "Generate the recipe." to the LLM without appending a user bubble to the transcript.
    /// Used by the "Make this recipe" pill button.
    func sendGenerateRecipeSilently() {
        guard !hasPendingPatch else { return }
        if useLiveLLM && llmTask != nil {
            llmDebugStatus = "blocked_inflight_llm"
            return
        }
        if useLiveLLM {
            llmGeneration += 1
            let gen = llmGeneration
            llmTask = Task { await self.sendWithLLM("Generate the recipe.", dropConversationHistoryTail: false, isNewRecipe: true, generation: gen) }
        }
    }

    // MARK: - Photo send support

    /// Whether a patch is currently pending review. Exposed for photo send guard checks.
    var hasActivePatch: Bool { hasPendingPatch }

    /// Whether a live LLM call (text or multimodal) is currently in flight.
    var isLLMCallInFlight: Bool { useLiveLLM && llmTask != nil }

    /// Appends a user chat message after successful photo preparation.
    /// Called by the view only after `PhotoSendCoordinator.send(text:recipe:)` returns non-nil.
    /// If `imageData` is provided, the JPEG bytes are written to disk and the relative path
    /// is stored in the message for inline rendering.
    func appendPhotoMessage(_ text: String, imageData: Data? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let messageId = UUID()
        var photoPath: String? = nil
        if let data = imageData, isPersistenceEnabled {
            photoPath = PhotoPersistence.save(
                imageData: data,
                messageId: messageId,
                recipeId: uiState.recipe.id,
                baseDirectory: photosBaseDirectory
            )
        }
        append(ChatMessage(
            id: messageId,
            role: .user,
            text: trimmed.isEmpty ? "[Photo]" : trimmed,
            photoPath: photoPath
        ))
    }

    /// Dispatches a multimodal LLM call using the prepared image.
    ///
    /// Single-flight enforced identically to text sends: blocked if a call is already
    /// in-flight or a patch is pending.  The `base` LLMRequest from the coordinator is
    /// rebuilt here so that `nextLLMContext`, `userPrefs`, and a fresh recipe snapshot
    /// are always injected from AppStore's canonical state.
    func sendMultimodalRequest(_ multimodalReq: MultimodalLLMRequest) {
        guard !hasPendingPatch else { return }
        guard useLiveLLM else { return }
        if llmTask != nil {
            llmDebugStatus = "blocked_inflight_llm"
            return
        }
        llmGeneration += 1
        let gen = llmGeneration
        llmTask = Task { await self.sendWithMultimodalLLM(multimodalReq, generation: gen) }
    }

    private func sendWithMultimodalLLM(_ multimodalReq: MultimodalLLMRequest, generation: Int) async {
        defer {
            if llmGeneration == generation {
                llmTask = nil
                isThinking = false
            }
        }
        isThinking = true
        llmDebugStatus = "calling"
        let recipe = uiState.recipe
        let hidden: HiddenContext
        if case .chatOpen(_, _, let h) = uiState { hidden = h } else { hidden = HiddenContext() }

        // Rebuild the base LLMRequest with proper session context from AppStore state.
        // The coordinator's base.userMessage carries the user's text; everything else is
        // sourced fresh so stale snapshots from the coordinator don't reach the orchestrator.
        let base = LLMRequest(
            recipeId: recipe.id.uuidString,
            recipeVersion: recipe.version,
            hasCanvas: hasCanvas,
            userMessage: LLMContextComposer.composeUserMessage(
                userText: multimodalReq.base.userMessage,
                hidden: hidden
            ),
            recipeSnapshotForPrompt: recipe,
            userPrefs: buildLLMUserPrefs(),
            nextLLMContext: nextLLMContext,
            conversationHistory: buildConversationHistory()
        )
        let request = MultimodalLLMRequest(base: base, image: multimodalReq.image)

        let orchestrator: any LLMOrchestrator = testOrchestrator ?? OpenAILLMOrchestrator(
            client: makeLLMClient(isNewRecipe: false, recipeId: recipe.id.uuidString),
            model: multimodalLLMModel
        )
        let result = await orchestrator.run(request)

        guard !Task.isCancelled else {
            llmDebugStatus = "cancelled"
            return
        }

        switch result {
        case .valid(let patchSet, let assistantMessage, _, let debug, let proposedMemory):
            lastDebugBundle = debug
            let current = uiState.recipe
            if patchSet.baseRecipeId != current.id {
                append(ChatMessage(role: .assistant, text: assistantMessage))
                llmDebugStatus = "fatal_recipeIdMismatch"
                return
            }
            if patchSet.baseRecipeVersion != current.version {
                append(ChatMessage(role: .assistant, text: assistantMessage))
                llmDebugStatus = "expired_recipeVersionMismatch"
                return
            }
            nextLLMContext = nil
            send(.patchReceived(patchSet))
            append(ChatMessage(role: .assistant, text: assistantMessage))
            llmDebugStatus = "succeeded"
            handleProposedMemory(proposedMemory, turnSource: "photo sent into chat: \(multimodalReq.base.userMessage)")

        case .noPatches(let assistantMessage, _, let debug, let proposedMemory, _):
            lastDebugBundle = debug
            nextLLMContext = nil
            append(ChatMessage(role: .assistant, text: assistantMessage))
            llmDebugStatus = "succeeded"
            handleProposedMemory(proposedMemory, turnSource: "photo sent into chat: \(multimodalReq.base.userMessage)")

        case .failure(let fallbackPatchSet, let assistantMessage, _, let debug, _):
            lastDebugBundle = debug
            if let fallback = fallbackPatchSet {
                send(.patchReceived(fallback))
            }
            append(ChatMessage(role: .assistant, text: assistantMessage))
            llmDebugStatus = "failed"
        }
    }

    // MARK: - Mise en place

    /// Triggers the mise en place transformation for the current recipe.
    /// Single-flight: does nothing if a call is already in flight.
    func triggerMiseEnPlace() {
        guard miseEnPlaceTask == nil else { return }
        miseEnPlaceError = nil
        miseEnPlaceIsLoading = true
        miseEnPlaceTask = Task { await self.runMiseEnPlaceLLM() }
    }

    /// Reverts a mise en place item to not-done. Only called during the drain-phase
    /// countdown window; the UI guards the call site.
    /// The `id` may be a solo entry's ID or a component's ID inside a group.
    func markMiseEnPlaceUndone(_ id: UUID) {
        var recipe = uiState.recipe
        guard var entries = recipe.miseEnPlace else { return }
        var found = false
        for i in entries.indices {
            let entry = entries[i]
            switch entry.content {
            case .solo(let instruction, true) where entry.id == id:
                entries[i] = MiseEnPlaceEntry(id: entry.id, content: .solo(instruction: instruction, isDone: false))
                found = true
            case .group(let vesselName, var components):
                if let j = components.firstIndex(where: { $0.id == id && $0.isDone }) {
                    components[j] = MiseEnPlaceComponent(id: components[j].id, text: components[j].text, isDone: false)
                    entries[i] = MiseEnPlaceEntry(id: entry.id, content: .group(vesselName: vesselName, components: components))
                    found = true
                }
            default:
                break
            }
            if found { break }
        }
        guard found else { return }
        recipe.miseEnPlace = entries
        uiState = uiState.replacingRecipe(recipe)
        saveSession()
    }

    /// Marks a mise en place item as done. The `id` may be a solo entry's ID or
    /// a component's ID inside a group.
    func markMiseEnPlaceDone(_ id: UUID) {
        var recipe = uiState.recipe
        guard var entries = recipe.miseEnPlace else { return }
        var found = false
        for i in entries.indices {
            let entry = entries[i]
            switch entry.content {
            case .solo(let instruction, false) where entry.id == id:
                entries[i] = MiseEnPlaceEntry(id: entry.id, content: .solo(instruction: instruction, isDone: true))
                found = true
            case .group(let vesselName, var components):
                if let j = components.firstIndex(where: { $0.id == id && !$0.isDone }) {
                    components[j] = MiseEnPlaceComponent(id: components[j].id, text: components[j].text, isDone: true)
                    entries[i] = MiseEnPlaceEntry(id: entry.id, content: .group(vesselName: vesselName, components: components))
                    found = true
                }
            default:
                break
            }
            if found { break }
        }
        guard found else { return }
        recipe.miseEnPlace = entries
        uiState = uiState.replacingRecipe(recipe)
        saveSession()
    }

    func updateTitle(_ newTitle: String) {
        var recipe = uiState.recipe
        recipe.title = newTitle
        uiState = uiState.replacingRecipe(recipe)
        saveSession()
    }

    private func runMiseEnPlaceLLM() async {
        defer {
            miseEnPlaceTask = nil
            miseEnPlaceIsLoading = false
        }

        // When a test service is injected, bypass the API key check — the mock ignores it.
        let service: any MiseEnPlaceServiceProtocol
        let apiKey: String
        if let testService = testMiseEnPlaceService {
            service = testService
            apiKey = "__test__"
        } else if entitlementProvider?() != .byok, let token = sessionProvider.load(), !token.isEmpty {
            // Non-BYOK: route mise en place through the Sous proxy (server holds the
            // OpenAI key). The session token is the Bearer credential.
            service = MiseEnPlaceService(endpoint: SousBackendConfig.proxyChatURL)
            apiKey = token
        } else {
            // BYOK (or unauthenticated dev): call OpenAI directly with the local key.
            guard let key = resolvedAPIKey() else {
                miseEnPlaceError = "Couldn't generate mise en place — try again"
                return
            }
            service = MiseEnPlaceService()
            apiKey = key
        }

        let recipe = uiState.recipe

        do {
            let response = try await service.run(recipe: recipe, apiKey: apiKey)

            guard !Task.isCancelled else { return }

            if response.miseEnPlace.isEmpty {
                miseEnPlaceError = "No prep steps found to separate"
                return
            }

            let mepSteps: [MiseEnPlaceEntry] = response.miseEnPlace.map { entry in
                switch entry {
                case .group(let vesselName, let componentTexts):
                    let components = componentTexts.map { MiseEnPlaceComponent(text: $0) }
                    return MiseEnPlaceEntry(content: .group(vesselName: vesselName, components: components))
                case .solo(let instruction):
                    return MiseEnPlaceEntry(content: .solo(instruction: instruction, isDone: false))
                }
            }
            let updatedProcedure = preservingDoneStatus(
                newTexts: response.updatedSteps,
                existingSteps: recipe.steps
            )

            var updatedRecipe = recipe
            updatedRecipe.version += 1
            updatedRecipe.miseEnPlace = mepSteps
            updatedRecipe.steps = updatedProcedure
            uiState = uiState.replacingRecipe(updatedRecipe)
            saveSession()

        } catch {
            guard !Task.isCancelled else { return }
            miseEnPlaceError = "Couldn't generate mise en place — try again"
        }
    }

    /// Re-creates procedure steps from the LLM-returned texts, preserving `done` status
    /// where the step text matches an existing done step exactly.
    private func preservingDoneStatus(newTexts: [String], existingSteps: [Step]) -> [Step] {
        let doneTexts = Set(existingSteps.filter { $0.status == .done }.map { $0.text })
        return newTexts.map { text in
            Step(text: text, status: doneTexts.contains(text) ? .done : .todo)
        }
    }

    // MARK: - Recipe Import

    /// Starts an import from pasted text. Skips OCR — text goes directly to the LLM structuring call.
    func sendImportRequest(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        importError = nil
        importSuccess = false
        importLoadingStage = .llm
        llmGeneration += 1
        let gen = llmGeneration
        llmTask = Task { await self.sendWithImportLLM(trimmed, generation: gen) }
    }

    /// Starts an import from a UIImage. Runs Vision OCR on-device first, then sends the
    /// extracted text to the LLM structuring call. No image is sent to OpenAI.
    func sendImportRequest(image: UIImage) {
        importError = nil
        importSuccess = false
        importLoadingStage = .ocr
        llmGeneration += 1
        let gen = llmGeneration
        llmTask = Task { await self.sendWithImportFromImage(image, generation: gen) }
    }

    private func sendWithImportFromImage(_ image: UIImage, generation: Int) async {
        defer {
            if llmGeneration == generation {
                llmTask = nil
                isThinking = false
            }
        }
        isThinking = true
        llmDebugStatus = "calling"

#if DEBUG
        let photoDescription = ImportDebugRecord.describe(image)
#else
        let photoDescription: String? = nil
#endif

        guard let ocrText = await RecipeOCRService.recognizeText(in: image), !ocrText.isEmpty else {
            importError = "Couldn't read text from this photo. Try a clearer image or paste the recipe text instead."
#if DEBUG
            // OCR failed before the LLM was ever called — record it anyway, since this is
            // exactly the case that used to leave no trace at all in the diagnostic export.
            lastImportDebugRecord = ImportDebugRecord(
                source: .photo,
                timestamp: Date(),
                inputText: "",
                imageDescription: photoDescription,
                request: nil,
                rawResponse: nil,
                outcome: .ocrFailed,
                debug: nil
            )
#endif
            return
        }

        guard !Task.isCancelled else {
            llmDebugStatus = "cancelled"
            return
        }

        importLoadingStage = .llm
        let shouldConvert = await runImportLLM(userText: ocrText, generation: generation,
                                               isTextImport: false, photoDescription: photoDescription)
        if shouldConvert {
            Task { @MainActor [self] in self.showUnitConversionPrompt = true }
        }
    }

    private func sendWithImportLLM(_ userText: String, generation: Int) async {
        defer {
            if llmGeneration == generation {
                llmTask = nil
                isThinking = false
            }
        }
        isThinking = true
        llmDebugStatus = "calling"
        let shouldConvert = await runImportLLM(userText: userText, generation: generation, isTextImport: true)
        if shouldConvert {
            Task { @MainActor [self] in self.showUnitConversionPrompt = true }
        }
    }

    /// Shared LLM call body for both image and text import paths.
    /// Applies the extracted PatchSet directly — no patch review.
    /// Returns true if the unit conversion prompt should be shown.
    private func runImportLLM(userText: String, generation: Int, isTextImport: Bool,
                              photoDescription: String? = nil) async -> Bool {
        let recipe = uiState.recipe

        let request = LLMRequest(
            recipeId: recipe.id.uuidString,
            recipeVersion: recipe.version,
            hasCanvas: false,
            userMessage: userText,
            recipeSnapshotForPrompt: recipe,
            userPrefs: buildLLMUserPrefs(),
            nextLLMContext: nil,
            conversationHistory: [],
            isImportExtraction: true
        )

#if DEBUG
        // Without this, the diagnostic exporter falls back to reconstructing an ordinary
        // chat request and prints a prompt the import never sent.
        lastDebugLLMRequest = request

        func recordImport(_ raw: LLMRawResponse?,
                          _ outcome: ImportDebugRecord.Outcome,
                          _ debug: LLMDebugBundle?) {
            lastImportDebugRecord = ImportDebugRecord(
                source: isTextImport ? .pastedText : .photo,
                timestamp: Date(),
                inputText: userText,
                imageDescription: photoDescription,
                request: request,
                rawResponse: raw?.rawText,
                outcome: outcome,
                debug: debug
            )
        }
#endif

        // Import extraction produces a new recipe → counts against the recipe cap.
        let llmClient = makeLLMClient(isNewRecipe: true, recipeId: recipe.id.uuidString)
        let orchestrator: any LLMOrchestrator = testOrchestrator ?? OpenAILLMOrchestrator(
            client: llmClient,
            streamingClient: llmClient,
            model: liveLLMModel
        )

        let result = await orchestrator.run(request)

        #if DEBUG
        print("[runImportLLM] raw result: \(result)")
        #endif

        guard !Task.isCancelled else {
            llmDebugStatus = "cancelled"
            return false
        }

        switch result {
        case .valid(let patchSet, let assistantMessage, let raw, let debug, _):
            lastDebugBundle = debug
            let current = uiState.recipe
            guard patchSet.baseRecipeId == current.id,
                  patchSet.baseRecipeVersion == current.version else {
                importError = "Couldn't extract this recipe. Please try again."
                llmDebugStatus = "fatal_recipeIdMismatch"
#if DEBUG
                recordImport(raw, .failed("recipe ID/version mismatch — the extracted patch targeted a different recipe"), debug)
#endif
                return false
            }
            guard let extracted = try? PatchApplier.apply(patchSet: patchSet, to: current) else {
                importError = "Couldn't apply the extracted recipe. Please try again."
                llmDebugStatus = "failed"
#if DEBUG
                recordImport(raw, .failed("the extracted patch could not be applied to the empty recipe"), debug)
#endif
                return false
            }
            // Apply directly — no patch review for import.
            uiState = .recipeOnly(recipe: extracted)
            hasCanvas = true
            isSessionPersistable = true
            // Capture the initial recipe state once, on first canvas creation.
            if originalRecipe == nil {
                originalRecipe = extracted
                // Imported recipe creation → count it with the backend.
                recordNewRecipeCreated()
            }
            chatTranscript = [ChatMessage(role: .assistant, text: assistantMessage)]
            nextLLMContext = nil
            llmDebugStatus = "succeeded"
            saveSession()
            importSuccess = true
#if DEBUG
            recordImport(raw, .succeeded, debug)
#endif
            // Check whether the imported recipe's units differ from the user's preference.
            // Return true to signal the caller to show the prompt after llmTask is cleared.
            if let detected = await UnitSystemDetector.detect(recipe: extracted) {
                let preferred = userPreferences.preferredUnitSystem
                let detectedSystem: UnitSystem = detected == .imperial ? .imperial : .metric
                if detectedSystem != preferred {
                    return true
                }
            }
            // Sheet handles dismissal after animating progress to 100% — see RecipeImportSheet.
            return false

        case .noPatches(_, let raw, let debug, _, _):
            lastDebugBundle = debug
            importError = isTextImport
                ? "Couldn't extract a recipe from this text — please check the text and try again."
                : "Couldn't extract a recipe here. Try a clearer photo or paste the text instead."
            llmDebugStatus = "failed"
#if DEBUG
            recordImport(raw, .failed("the model replied conversationally instead of extracting a recipe"), debug)
#endif
            return false

        case .failure(_, _, let raw, let debug, let error):
            lastDebugBundle = debug
            importError = isTextImport
                ? "Couldn't extract a recipe from this text — please check the text and try again."
                : "Couldn't extract this recipe — try a clearer photo, or paste the text instead."
            llmDebugStatus = "failed"
#if DEBUG
            recordImport(raw, .failed("LLM call failed (\(error))"), debug)
#endif
            return false
        }
    }

    // MARK: - Unit Conversion

    /// Fires a silent LLM request to convert the imported recipe's units to the user's
    /// preferred system. The conversion instruction is NEVER added to chatTranscript —
    /// the request is built directly and forced to a PatchSet response. The converted
    /// recipe is applied directly to the canvas (no patch review), exactly like import.
    func convertImportedRecipeUnits() {
        showUnitConversionPrompt = false
        sendConversionRequest(targetSystem: userPreferences.preferredUnitSystem)
    }

    /// Dispatches a unit-conversion LLM call without touching chatTranscript.
    /// Reuses the import loading screen (re-presents the import sheet in `converting`
    /// stage). Respects the single-flight guard and the pending-patch guard — skips
    /// silently if a call is already in flight or a patch is already pending.
    private func sendConversionRequest(targetSystem: UnitSystem) {
        guard !hasPendingPatch else { return }
        guard useLiveLLM else { return }
        // Single-flight: skip silently if a live LLM call is already in flight.
        if llmTask != nil {
            llmDebugStatus = "blocked_inflight_llm"
            return
        }
        // Reuse the import loading screen, with conversion-specific copy.
        importError = nil
        importSuccess = false
        importLoadingStage = .converting
        isShowingImportSheet = true
        llmGeneration += 1
        let gen = llmGeneration
        llmTask = Task { await self.runConversionLLM(targetSystem: targetSystem, generation: gen) }
    }

    /// Builds the conversion request directly (the same way runImportLLM does), runs the
    /// orchestrator, and applies a valid PatchSet directly to the canvas — no patch review.
    /// Failures dismiss the loading screen silently; the recipe stays in its original units.
    private func runConversionLLM(targetSystem: UnitSystem, generation: Int) async {
        defer {
            if llmGeneration == generation {
                llmTask = nil
                isThinking = false
            }
        }
        isThinking = true
        llmDebugStatus = "calling"
        let recipe = uiState.recipe

        let request = LLMRequest(
            recipeId: recipe.id.uuidString,
            recipeVersion: recipe.version,
            hasCanvas: true,
            userMessage: targetSystem == .metric
                ? "Convert this recipe to metric units."
                : "Convert this recipe to imperial units.",
            recipeSnapshotForPrompt: recipe,
            userPrefs: buildLLMUserPrefs(),
            nextLLMContext: nil,
            conversationHistory: [],
            isImportExtraction: false,
            isUnitConversion: true
        )

        // Editing an existing recipe → not a new recipe.
        let llmClient = makeLLMClient(isNewRecipe: false, recipeId: recipe.id.uuidString)
        let orchestrator: any LLMOrchestrator = testOrchestrator ?? OpenAILLMOrchestrator(
            client: llmClient,
            streamingClient: llmClient,
            model: liveLLMModel
        )

        let result = await orchestrator.run(request)

        guard !Task.isCancelled else {
            llmDebugStatus = "cancelled"
            return
        }

        switch result {
        case .valid(let patchSet, _, _, let debug, _):
            lastDebugBundle = debug
            // Receipt-time stale-state check against the CURRENT recipe.
            let current = uiState.recipe
            guard patchSet.baseRecipeId == current.id,
                  patchSet.baseRecipeVersion == current.version,
                  let converted = try? PatchApplier.apply(patchSet: patchSet, to: current) else {
                // Couldn't apply — dismiss the loading screen silently, keep original units.
                importLoadingStage = .llm
                isShowingImportSheet = false
                llmDebugStatus = "failed"
                return
            }
            // Apply directly — no patch review, no chat bubble. Mirrors runImportLLM.
            uiState = .recipeOnly(recipe: converted)
            // The converted recipe is the user's intended baseline — reset originalRecipe
            // so "restore to original" doesn't revert to the pre-conversion units.
            originalRecipe = converted
            saveSession()
            // Trigger the import loading screen's success dismissal animation.
            importSuccess = true
            llmDebugStatus = "succeeded"

        case .noPatches, .failure:
            // Dismiss the loading screen silently — the recipe stays in its original units.
            importLoadingStage = .llm
            isShowingImportSheet = false
            llmDebugStatus = "failed"
        }
    }

    // MARK: - Serving size rescale

    /// Asks the LLM to rescale the recipe to `servings` people. Unlike unit conversion,
    /// the resulting PatchSet goes through normal patch review — the user accepts or rejects.
    /// Reuses the import loading screen (with rescaling copy) as the in-flight indicator.
    func requestServingsRescale(to servings: Int) {
        guard !hasPendingPatch else { return }
        guard useLiveLLM else { return }
        // Single-flight: skip silently if a live LLM call is already in flight.
        if llmTask != nil {
            llmDebugStatus = "blocked_inflight_llm"
            return
        }
        importError = nil
        importSuccess = false
        importLoadingStage = .rescaling
        isShowingImportSheet = true
        llmGeneration += 1
        let gen = llmGeneration
        llmTask = Task { await self.runRescaleLLM(targetServings: servings, generation: gen) }
    }

    /// Builds the rescale request, runs the orchestrator, and routes a valid PatchSet into
    /// the normal patch-review flow (unlike conversion, which applies directly). The requested
    /// servings value is forced onto the PatchSet so that accepting carries it through to the
    /// recipe (PatchApplier prefers patchSet.servings). Failures dismiss the loading screen
    /// silently and leave the recipe unchanged.
    private func runRescaleLLM(targetServings: Int, generation: Int) async {
        defer {
            if llmGeneration == generation {
                llmTask = nil
                isThinking = false
            }
        }
        isThinking = true
        llmDebugStatus = "calling"
        let recipe = uiState.recipe

        let request = LLMRequest(
            recipeId: recipe.id.uuidString,
            recipeVersion: recipe.version,
            hasCanvas: true,
            userMessage: "Please rescale this recipe to serve \(targetServings) people. Adjust ingredient quantities, cooking times, vessel sizes, and any procedure steps where scaling would affect the outcome (e.g. cooking times, pan sizes).",
            recipeSnapshotForPrompt: recipe,
            userPrefs: buildLLMUserPrefs(),
            nextLLMContext: nextLLMContext,
            conversationHistory: buildConversationHistory(dropLastEntry: false)
        )

        // Editing an existing recipe (rescale) → not a new recipe.
        let llmClient = makeLLMClient(isNewRecipe: false, recipeId: recipe.id.uuidString)
        let orchestrator: any LLMOrchestrator = testOrchestrator ?? OpenAILLMOrchestrator(
            client: llmClient,
            streamingClient: llmClient,
            model: liveLLMModel
        )

        let result = await orchestrator.run(request)

        guard !Task.isCancelled else {
            llmDebugStatus = "cancelled"
            return
        }

        switch result {
        case .valid(let patchSet, let assistantMessage, _, let debug, let proposedMemory):
            lastDebugBundle = debug
            // Receipt-time stale-state check against the CURRENT recipe.
            let current = uiState.recipe
            guard patchSet.baseRecipeId == current.id,
                  patchSet.baseRecipeVersion == current.version else {
                importLoadingStage = .llm
                isShowingImportSheet = false
                llmDebugStatus = "expired_recipeVersionMismatch"
                return
            }
            // Force the requested servings so accepting the patch updates recipe.servings to N.
            var finalPatchSet = patchSet
            finalPatchSet.servings = targetServings
            // Dismiss the loading screen and enter patch review.
            importLoadingStage = .llm
            isShowingImportSheet = false
            nextLLMContext = nil
            send(.patchReceived(finalPatchSet))
            let safeMessage = sanitizedAssistantMessage(assistantMessage, hasCanvas: true)
            append(ChatMessage(role: .assistant, text: safeMessage))
            llmDebugStatus = "succeeded"
            handleProposedMemory(proposedMemory, turnSource: "serving rescale to \(targetServings) — no user message")

        case .noPatches, .failure:
            // Dismiss the loading screen silently — the recipe stays unchanged.
            importLoadingStage = .llm
            isShowingImportSheet = false
            llmDebugStatus = "failed"
        }
    }

    // MARK: - Failed turn recovery (Milestone 30)

    /// Set when a failed turn hit a billing wall and the user tapped its CTA.
    /// ContentView owns the paywall/cap routing, so it observes this rather than
    /// AppStore reaching into presentation state.
    @Published var billingWallRequested = false
    /// Set when a failed turn hit an auth wall and the user tapped its CTA.
    @Published var signInWallRequested = false

    /// Re-sends the turn recorded on a failed message, unchanged.
    ///
    /// The failure bubble is removed first, which leaves the user's own message as
    /// the transcript tail — exactly the shape `sendWithLLM` expects, so the retry
    /// builds the same request the original send did.
    ///
    /// Blocked while a patch is pending or another call is in flight: single-flight
    /// is the same invariant as a first send, and a retry must not become a second
    /// way to get two calls running at once.
    func retryFailedTurn(messageID: UUID) {
        guard let index = chatTranscript.firstIndex(where: { $0.id == messageID }),
              let record = chatTranscript[index].failure,
              let payload = record.retry,
              record.failure.isRetryable
        else { return }
        guard !hasPendingPatch else { return }
        if useLiveLLM && llmTask != nil {
            llmDebugStatus = "blocked_inflight_llm"
            return
        }

        chatTranscript.remove(at: index)
        saveSession()
        // The generate pill adds no user bubble, so the tail is then Sous's own message
        // naming the dish. Only drop the tail when it is the turn being re-sent.
        let tailIsThisTurn = chatTranscript.last?.role == .user

        guard useLiveLLM else {
            let patchSet = proposer.propose(userText: payload.userText, recipe: uiState.recipe)
            send(.patchReceived(patchSet))
            append(ChatMessage(role: .assistant, text: "Proposed changes are ready — review them on the recipe."))
            return
        }

        llmGeneration += 1
        let gen = llmGeneration
        llmTask = Task {
            await self.sendWithLLM(
                payload.userText,
                referencedItem: payload.referencedItem,
                dropConversationHistoryTail: tailIsThisTurn,
                isNewRecipe: payload.isNewRecipe,
                generation: gen
            )
        }
    }

    /// Routes the CTA on a non-retryable failure to whoever can actually clear it.
    func handleFailureWallTap(_ wall: ChatFailureWall) {
        switch wall {
        case .cap:        billingWallRequested = true
        case .auth:       signInWallRequested = true
        case .missingKey: break   // copy points at Settings; nothing to present here
        }
    }

    private func append(_ message: ChatMessage) {
        chatTranscript.append(message)
        if chatTranscript.count > maxMessages {
            chatTranscript.removeFirst(chatTranscript.count - maxMessages)
        }
        // Persist after every user or assistant message so the transcript
        // survives a crash between the user sending and the AI replying.
        if message.role == .user || message.role == .assistant {
            if message.role == .user { isSessionPersistable = true }
            saveSession()
        }
    }

    /// Builds the prior-turn history to include in the next LLM request.
    ///
    /// When `dropLastEntry` is true (the default), the last transcript entry is removed
    /// because it is the user message that was just appended before the async send and
    /// is already carried in LLMRequest.userMessage — including it again would duplicate it.
    /// Pass `false` for silent sends (e.g. "Generate the recipe.") that append no user
    /// bubble to the transcript; in those cases the tail entry is an assistant message
    /// and must be preserved so the model has full context.
    ///
    /// Filters out system messages and caps at 20 entries (10 full turns).
    /// Non-private for the same reason as `buildLLMUserPrefs()`.
    func buildConversationHistory(dropLastEntry: Bool = true) -> [LLMMessage] {
        let base = dropLastEntry ? Array(chatTranscript.dropLast()) : chatTranscript
        return base
            // Failure bubbles are UI chrome ("I couldn't connect"), not something
            // Sous said. Replaying them would teach the model to apologise.
            .filter { $0.failure == nil }
            .filter { $0.role == .user || $0.role == .assistant }
            .suffix(20)
            .map { msg in
                let role: LLMMessage.Role = msg.role == .user ? .user : .assistant
                return LLMMessage(role: role, content: msg.text)
            }
    }

    func send(_ event: UIEvent) {
        let prev = uiState
        uiState = UIStateMachine.reduce(uiState, event)

        // Auto-advance: skip the patchProposed intermediate state.
        // Any transition that lands in patchProposed immediately runs validation
        // and enters patchReview — no separate user action required.
        if case .patchProposed = uiState {
            uiState = UIStateMachine.reduce(uiState, .validatePatch)
        }

        // When the first recipe is accepted from blank state, reveal the canvas.
        if case .acceptPatch = event, !hasCanvas, case .recipeOnly = uiState {
            hasCanvas = true
            isSessionPersistable = true
        }
        // Record patch decision only after the transition succeeds.
        switch event {
        case .acceptPatch:
            if case .patchReview(_, let ps, _, _) = prev, case .recipeOnly = uiState {
                nextLLMContext = NextLLMContext(lastPatchDecision: PatchDecision(
                    patchSetId: ps.patchSetId.uuidString,
                    decision: .accepted,
                    decidedAtMs: Int(Date().timeIntervalSinceReferenceDate * 1000)
                ))
                // Auto-expand ingredients when accepting a patch that touched them.
                if ps.patches.contains(where: {
                    switch $0 {
                    case .addIngredient, .updateIngredient, .removeIngredient: return true
                    default: return false
                    }
                }) {
                    ingredientsExpanded = true
                }
            }
        case .rejectPatch:
            if case .patchReview(_, let ps, _, _) = prev, case .chatOpen = uiState {
                nextLLMContext = NextLLMContext(lastPatchDecision: PatchDecision(
                    patchSetId: ps.patchSetId.uuidString,
                    decision: .rejected,
                    decidedAtMs: Int(Date().timeIntervalSinceReferenceDate * 1000)
                ))
            }
        default:
            break
        }
        // Persist after events that change recipe state, pending patch, or nextLLMContext.
        switch event {
        case .patchReceived, .acceptPatch, .rejectPatch, .markStepDone, .markStepUndone:
            saveSession()
        default:
            break
        }
    }

    // MARK: - Session persistence

    /// Saves a snapshot of the current session state to disk.
    ///
    /// Called synchronously on the main actor.  The JSON payload is small
    /// (recipe + ≤20 messages + optional patch) so the write is negligible.
    /// `Data.write(options: .atomic)` handles crash-safety via temp-file + rename.
    private func saveSession(
        ingredientsExpanded overrideIngredients: Bool? = nil,
        stepsCompletedExpanded overrideStepsCompleted: Bool? = nil,
        miseEnPlaceExpanded overrideMiseEnPlace: Bool? = nil
    ) {
        guard isPersistenceEnabled else { return }
        guard isSessionPersistable else { return }
        let url = SessionPersistence.fileURL(for: uiState.recipe.id, in: sessionsDirectory)
        try? SessionPersistence.save(
            makeSnapshot(
                ingredientsExpanded: overrideIngredients,
                stepsCompletedExpanded: overrideStepsCompleted,
                miseEnPlaceExpanded: overrideMiseEnPlace
            ),
            to: url
        )
    }

    private func makeSnapshot(
        ingredientsExpanded overrideIngredients: Bool? = nil,
        stepsCompletedExpanded overrideStepsCompleted: Bool? = nil,
        miseEnPlaceExpanded overrideMiseEnPlace: Bool? = nil
    ) -> SessionSnapshot {
        let pendingPatch: PatchSet? = {
            switch uiState {
            case .patchProposed(_, let ps, _, _),
                 .patchReview(_, let ps, _, _):
                return ps
            default:
                return nil
            }
        }()
        // Persist the last 20 user/assistant messages — same cap as
        // buildConversationHistory() so the LLM always has the full context.
        let messages = Array(
            chatTranscript
                .filter { $0.role == .user || $0.role == .assistant }
                .suffix(20)
        )
        return SessionSnapshot(
            schemaVersion: SessionSnapshot.currentSchemaVersion,
            hasCanvas: hasCanvas,
            recipe: uiState.recipe,
            pendingPatchSet: pendingPatch,
            chatMessages: messages,
            nextLLMContext: nextLLMContext,
            savedAt: Date(),
            ingredientsExpanded: overrideIngredients ?? ingredientsExpanded,
            stepsCompletedExpanded: overrideStepsCompleted ?? stepsCompletedExpanded,
            miseEnPlaceExpanded: overrideMiseEnPlace ?? miseEnPlaceExpanded,
            cachedSummary: sessionSummaryCache[uiState.recipe.id],
            originalRecipe: originalRecipe
        )
    }

    // MARK: - Streaming Recipe Creation

    /// Creates an empty recipe, makes the canvas visible, and marks streaming as active.
    /// Mirrors the import extraction bypass: no patch review, no PatchApplier.
    /// Must not call cancelLiveLLM — this is invoked from within the streaming task itself.
    func beginStreamedRecipe() {
        let emptyRecipe = Recipe(id: uiState.recipe.id, version: 1, title: "")
        hasCanvas = true
        isSessionPersistable = true
        isStreamingRecipe = true
        streamingCurrentGroupId = nil
        nextLLMContext = nil
        uiState = .recipeOnly(recipe: emptyRecipe)
    }

    /// Applies a single parsed NDJSON line to the live recipe.
    func applyStreamedLine(_ line: StreamedRecipeLine) {
        var recipe = uiState.recipe
        switch line {
        case .chat(let text):
            append(ChatMessage(role: .assistant, text: text))

        case .meta(let title, let servings):
            recipe.title = title
            recipe.servings = servings
            uiState = uiState.replacingRecipe(recipe)

        case .ingredientGroup(let header):
            let group = IngredientGroup(header: header)
            streamingCurrentGroupId = group.id
            recipe.ingredients.append(group)
            uiState = uiState.replacingRecipe(recipe)

        case .ingredient(let idString, let text):
            let ingredient = Ingredient(id: UUID(uuidString: idString) ?? UUID(), text: text)
            if let gid = streamingCurrentGroupId,
               let idx = recipe.ingredients.firstIndex(where: { $0.id == gid }) {
                recipe.ingredients[idx].items.append(ingredient)
            } else {
                var group = IngredientGroup()
                group.items.append(ingredient)
                streamingCurrentGroupId = group.id
                recipe.ingredients.append(group)
            }
            uiState = uiState.replacingRecipe(recipe)

        case .step(let idString, let parentIdString, let text):
            let stepId = UUID(uuidString: idString) ?? UUID()
            let newStep = Step(id: stepId, text: text)
            if let parentStr = parentIdString, let parentId = UUID(uuidString: parentStr) {
                recipe.steps = appendSubStep(newStep, parentId: parentId, in: recipe.steps)
            } else {
                recipe.steps.append(newStep)
            }
            uiState = uiState.replacingRecipe(recipe)

        case .note(let idString, let title, let body):
            let section = NoteSection(
                id: UUID(uuidString: idString) ?? UUID(),
                header: title,
                items: [body]
            )
            var notes = recipe.notes ?? []
            notes.append(section)
            recipe.notes = notes
            uiState = uiState.replacingRecipe(recipe)
        }
    }

    /// Marks streaming complete and persists the assembled recipe to disk.
    func finalizeStreamedRecipe() {
        isStreamingRecipe = false
        streamingCurrentGroupId = nil
        // Capture the initial recipe state once, on first canvas creation.
        let isFirstCanvas = originalRecipe == nil
        if isFirstCanvas {
            originalRecipe = uiState.recipe
            // First-time recipe creation → count it with the backend.
            recordNewRecipeCreated()
        }
        saveSession()
    }

    // MARK: - Streaming Recipe Creation (NDJSON path)

    /// Streams a creation response from the model, parsing NDJSON lines and applying them to
    /// the canvas incrementally. Falls back to handleExplorationResponse if the model outputs
    /// standard exploration JSON instead of NDJSON.
    ///
    /// The canvas stays closed until an ingredient *and* a step have arrived; earlier lines
    /// are held. The model can stop after the title, and opening is what saves the recipe
    /// and spends one of the user's recipes, so nothing may open before there is something
    /// to cook. A reply that never gets that far is reported as a failed turn.
    private func streamCreationRecipe(
        request: LLMRequest,
        streamingClient: any StreamingLLMClient,
        orchestrator: OpenAILLMOrchestrator,
        generation: Int,
        retryUserText: String? = nil
    ) async {
        let clientRequest = orchestrator.buildCreationStreamClientRequest(for: request)
        let llmStream = streamingClient.stream(clientRequest)

        var lineBuffer = ""
        var accumulatedText = ""
        var hasBegunRecipe = false
        var heldLines: [StreamedRecipeLine] = []
        /// The first ingredient that broke a hard avoid. Set only while the canvas is closed.
        var refused: (ingredient: String, avoid: String)? = nil

        func receive(_ rawLine: String) {
            // A line that does not parse is skipped, wherever it is, so one garbled line
            // cannot throw away the recipe that follows it.
            for line in StreamedRecipeLine.parseAll(rawLine) where refused == nil {
                if case .ingredient(_, let text) = line,
                   let avoid = HardAvoidCheck.violation(in: text, hardAvoids: request.userPrefs.hardAvoids) {
                    // Ingredients come before the first step, which is what opens the canvas:
                    // none of 3,041 saved replies did otherwise. Should one ever arrive late,
                    // it is still kept off the list.
                    if !hasBegunRecipe { refused = (text, avoid) }
                    continue
                }
                if hasBegunRecipe {
                    applyStreamedLine(line)
                    continue
                }
                heldLines.append(line)
                if Self.hasIngredientAndStep(heldLines) {
                    openStreamedRecipe(with: heldLines)
                    heldLines = []
                    hasBegunRecipe = true
                }
            }
        }

        do {
            for try await token in llmStream {
                if Task.isCancelled { break }
                accumulatedText += token
                lineBuffer += token

                while let newlineIdx = lineBuffer.firstIndex(of: "\n") {
                    let line = String(lineBuffer[lineBuffer.startIndex..<newlineIdx])
                    lineBuffer = String(lineBuffer[lineBuffer.index(after: newlineIdx)...])
                    receive(line)
                }
                if refused != nil { break }
            }
        } catch {
            if hasBegunRecipe { finalizeStreamedRecipe() }
            guard llmGeneration == generation else { return }
            // Milestone 30: the creation turn gets the same recovery as every other
            // turn. A stream that already began writing a recipe mutated state, so
            // that turn is reported without a RETRY — re-sending it is the patch
            // contract's business, not a one-tap affordance.
            appendCreationFailure(.classify((error as? LLMError) ?? .network),
                                  retryUserText: hasBegunRecipe ? nil : retryUserText)
            return
        }

        guard !Task.isCancelled else { return }

        // Process any remaining content in the line buffer after stream ends
        receive(lineBuffer)

        guard llmGeneration == generation else { return }

        if let refused {
            appendCreationFailure(
                ChatFailure(
                    kind: .rephrase,
                    message: "That recipe called for “\(refused.ingredient)”, but “\(refused.avoid)” is on your avoid list. I threw it out."
                ),
                retryUserText: retryUserText
            )
        } else if hasBegunRecipe {
            finalizeStreamedRecipe()
        } else if let reply = Self.chatOnlyReply(heldLines) {
            // The model talked instead of generating, usually to ask about an allergy.
            // That is worth reading. The generate pill is the way forward from here.
            nextLLMContext = nil
            append(ChatMessage(role: .assistant, text: reply))
            canGenerateRecipe = true
            llmDebugStatus = "succeeded"
        } else if !heldLines.isEmpty {
            // The model started a recipe but never gave an ingredient and a step.
            appendCreationFailure(.classify(.decodeInvalidJSON), retryUserText: retryUserText)
        } else {
            // Exploration mode: model returned standard JSON rather than NDJSON
            handleExplorationResponse(accumulatedText, retryUserText: retryUserText)
        }
    }

    private static func hasIngredientAndStep(_ lines: [StreamedRecipeLine]) -> Bool {
        var ingredient = false, step = false
        for line in lines {
            switch line {
            case .ingredient: ingredient = true
            case .step:       step = true
            default:          break
            }
        }
        return ingredient && step
    }

    /// The message in a reply that is nothing but chat, or nil when the reply also began a
    /// recipe or its text is stray JSON (the model has sent a bare "{" as its whole answer).
    private static func chatOnlyReply(_ lines: [StreamedRecipeLine]) -> String? {
        var reply: String? = nil
        for line in lines {
            guard case .chat(let text) = line else { return nil }
            reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let reply, !reply.isEmpty, reply.first != "{", reply.first != "[" else { return nil }
        return reply
    }

    /// Opens the canvas with everything held so far. The chat line goes last because
    /// appending a message saves the session, and what is saved must already be a recipe.
    private func openStreamedRecipe(with lines: [StreamedRecipeLine]) {
        beginStreamedRecipe()
        var chatText: String? = nil
        for line in lines {
            if case .chat(let text) = line { chatText = text } else { applyStreamedLine(line) }
        }
        if let chatText { applyStreamedLine(.chat(text: chatText)) }
    }

    /// Reports a creation turn that produced nothing usable, with a RETRY that re-sends it.
    private func appendCreationFailure(_ failure: ChatFailure, retryUserText: String?) {
        append(ChatMessage(
            role: .assistant,
            text: failure.message,
            failure: ChatFailureRecord(failure: failure, retry: retryUserText.map {
                ChatFailureRecord.RetryPayload(userText: $0, referencedItem: nil, isNewRecipe: true)
            })
        ))
        llmDebugStatus = "failed"
    }

    /// Parses a standard exploration JSON response and applies it to AppStore state.
    /// Called when the creation streaming path receives non-NDJSON output (exploration phase).
    private func handleExplorationResponse(_ text: String, retryUserText: String?) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = json["assistant_message"] as? String else {
            appendCreationFailure(.classify(.decodeInvalidJSON), retryUserText: retryUserText)
            return
        }
        let sg = json["suggest_generate"] as? Bool
        let mem = json["proposed_memory"] as? String
        nextLLMContext = nil
        let safeMessage = sanitizedAssistantMessage(msg, hasCanvas: hasCanvas)
        append(ChatMessage(role: .assistant, text: safeMessage))
        llmDebugStatus = "succeeded"
        if let memory = mem { proposeMemory(text: memory) }
        if let sg = sg { canGenerateRecipe = sg }
    }

    /// Recursively searches `steps` for a step with `parentId` and appends `newStep` as its sub-step.
    private func appendSubStep(_ newStep: Step, parentId: UUID, in steps: [Step]) -> [Step] {
        return steps.map { step in
            if step.id == parentId {
                var subs = step.subSteps ?? []
                subs.append(newStep)
                return Step(id: step.id, text: step.text, status: step.status, subSteps: subs, notes: step.notes)
            }
            if let subs = step.subSteps, !subs.isEmpty {
                let updated = appendSubStep(newStep, parentId: parentId, in: subs)
                return Step(id: step.id, text: step.text, status: step.status, subSteps: updated, notes: step.notes)
            }
            return step
        }
    }

    // MARK: - Debug simulation

    func simulateValidPatch() {
        let recipe = uiState.recipe
        let patchSet = PatchSet(
            baseRecipeId: recipe.id,
            baseRecipeVersion: recipe.version,
            patches: [
                .addIngredient(groupId: Self.ingredientGroupId, afterId: Self.ingredientFlourId, text: "1 tsp yeast"),
                .updateIngredient(id: Self.ingredientSaltId, text: "2 tsp salt"),
                .removeIngredient(id: Self.ingredientWaterId),

                .addStep(parentId: nil, afterId: Self.stepMixId, text: "Knead dough for 5 minutes", preassignedId: nil),
                .updateStep(id: Self.stepBakeId, text: "Bake at 350°F for 30 min"),

                .addNoteSection(afterId: nil, header: nil, items: ["From UI"]),
            ]
        )
        send(.patchReceived(patchSet))
    }

    func simulateInvalidPatch() {
        let recipe = uiState.recipe
        let patchSet = PatchSet(
            baseRecipeId: recipe.id,
            baseRecipeVersion: recipe.version,
            patches: [.updateIngredient(id: UUID(), text: "ghost ingredient")]
        )
        send(.patchReceived(patchSet))
    }
}
