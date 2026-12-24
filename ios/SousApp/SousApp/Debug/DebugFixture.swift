#if DEBUG
import Foundation
import SousCore

/// Debug-only UI fixtures for unattended simulator verification.
///
/// The problem this solves: every screen in Sous sits behind Sign in with Apple, and
/// almost every screen worth looking at needs a recipe on the canvas — which normally
/// costs a live LLM call. That makes it impossible to check a colour or a label in the
/// Simulator without a backend, an OpenAI key, and real spend.
///
/// A fixture supplies both halves offline: `AuthState.debugSignInOffline` fakes the
/// session without touching the network, and `AppStore.applyDebugFixture` puts a canned
/// recipe (and optionally a pending patch) straight into `uiState`.
///
/// Nothing here is a substitute for the real paths. It never fakes `PatchValidationResult`
/// — the validator runs for real against the fixture recipe, so an invalid fixture shows
/// up as an invalid patch rather than a green button that lies. Compiled out of Release.
///
/// Usage:
///   -sous-fixture canvas                  recipe on the canvas
///   -sous-fixture review                  recipe + pending patch, on the review screen
///   -sous-fixture explore                 no canvas, generate pill showing
///   -sous-fixture paywall                 the subscription wall
///   -sous-fixture capReached              the 100-a-month hard stop
///   -sous-fixture memoryToast             the memory proposal toast, over the chat
///   -sous-fixture avoidOffer              the offer to add a memory's allergies to the avoid list
///   -sous-fixture importLoading           the import sheet's loading crawl
///   -sous-fixture photoFailed             the photo sheet's "could not attach" state
///   -sous-fixture miseEnPlace             a recipe with no mise en place, so the
///                                         MISE EN PLACE trigger and its modal are reachable
///   -sous-fixture attachPreparing         the composer's attachment strip, mid-preparation
///   -sous-fixture attachFailed            the composer's attachment strip, after a failure
///   -sous-fixture chatRetry               a failed chat turn with its RETRY control
///   -sous-fixture chatWall                a failed chat turn that hit the recipe cap
///   -sous-fixture recipeFailed            the model stopping after the title, through the
///                                         real send path; RETRY then gets a full recipe
///   -sous-fixture recipeAvoided           the same, for a recipe that lists a hard avoid
///   -sous-fixture-entitlement byok        entitlement to fake (default: subscriber)
enum DebugFixture {

    enum Kind: String {
        /// A recipe on the canvas, with an `originalRecipe` that differs so the
        /// RESTORE ORIGINAL RECIPE button is reachable.
        case canvas
        /// The same recipe with a pending PatchSet, landing on the change-review screen.
        case review
        /// No canvas, mid-exploration, with the generate pill showing.
        case explore
        /// The subscription wall, over a canvas.
        case paywall
        /// The 100-recipes-a-month hard stop, over a canvas.
        case capReached
        /// A memory proposal toast over the chat. Normally needs a live model turn.
        case memoryToast
        /// The offer that follows a saved allergy, in the same place as the memory toast.
        case avoidOffer
        /// The import sheet, open on its loading crawl. Reaching this for real means
        /// catching the gap between sending a recipe and the model answering, which on
        /// a fast failure is under a second — too short to look at, let alone check in
        /// two appearances. Uses the conversion stage, which is the one the sheet is
        /// designed to open straight into.
        case importLoading
        /// The photo acquisition sheet on its failure state. Unreachable for real
        /// without a corrupt image — it needs JPEG encoding to fail, which cannot be
        /// provoked from the UI.
        case photoFailed
        /// The canvas recipe with its mise en place section stripped, so the
        /// MISE EN PLACE trigger appears. The confirmation modal only offers itself
        /// once — a "don't show again" tick writes to AppStorage — so this fixture
        /// clears that flag too, and the modal is one tap away every launch.
        case miseEnPlace
        /// The attachment strip while an image is being prepared. Real preparation
        /// takes a few hundred milliseconds, so the state cannot be photographed.
        case attachPreparing
        /// The attachment strip after preparation failed. Needs a corrupt image to
        /// reach for real, which cannot be provoked from the UI.
        case attachFailed
        /// A chat turn that failed transiently, showing its RETRY control. Reaching
        /// this for real means killing the network mid-call, which cannot be timed
        /// reliably and leaves nothing to photograph in light *and* dark.
        case chatRetry
        /// A chat turn that hit the recipe cap (proxy 402) — the wall case, which
        /// must show a route to billing and no RETRY. Reaching it for real needs a
        /// genuinely capped account.
        case chatWall
        /// A committed request whose reply stopped after the title. Unlike `chatRetry`,
        /// which draws the bubble, this runs the real send and parse path, so it shows
        /// what the app does with that reply. The model only does it some of the time.
        case recipeFailed
        /// The same path, with a complete recipe that lists an ingredient on the avoid list.
        case recipeAvoided
    }

    /// A few saved memories, so the Memories screen has something in it. Normally these
    /// accumulate from real model turns.
    static func memories() -> [MemoryItem] {
        [
            MemoryItem(text: "You cook on induction", firstPersonText: "I cook on induction"),
            MemoryItem(text: "You avoid cilantro", firstPersonText: "I avoid cilantro"),
            MemoryItem(text: "You cook for two, most nights",
                       firstPersonText: "I cook for two, most nights"),
        ]
    }

    /// Canned usage for the cap-reached screen. Reaching it for real needs a paid
    /// account that has actually spent 100 recipes, which no test account will have.
    static func cappedUsage() -> UsageSummary {
        UsageSummary(recipesUsed: 100, recipeCap: 100, billingPeriod: "2026-09",
                     resetsInDays: 6, entitlement: "subscriber",
                     trialRecipesUsed: nil, trialRecipeCap: nil, trialDaysRemaining: nil)
    }

    // MARK: Launch flags

    /// The fixture requested at launch, or nil when none was.
    static func requested(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Kind? {
        value(for: "SOUS_FIXTURE", flag: "-sous-fixture", environment, arguments)
            .flatMap(Kind.init(rawValue:))
    }

    /// Entitlement to fake. Defaults to `.subscriber` — full access, no billing walls.
    static func entitlement(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Entitlement {
        value(for: "SOUS_FIXTURE_ENTITLEMENT", flag: "-sous-fixture-entitlement", environment, arguments)
            .flatMap(Entitlement.init(rawValue:)) ?? .subscriber
    }

    private static func value(
        for envKey: String,
        flag: String,
        _ environment: [String: String],
        _ arguments: [String]
    ) -> String? {
        if let raw = environment[envKey] {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let flagIndex = arguments.firstIndex(of: flag) else { return nil }
        let valueIndex = arguments.index(after: flagIndex)
        guard valueIndex < arguments.endIndex else { return nil }
        let candidate = arguments[valueIndex]
        // A following token that is itself a flag belongs to someone else.
        guard !candidate.hasPrefix("-") else { return nil }
        return candidate
    }

    // MARK: Fixture data

    // Stable ids so a patch can target the recipe it was built against.
    private static let recipeId = UUID(uuidString: "F1000000-0000-0000-0000-0000000000A1")!
    private static let groupId  = UUID(uuidString: "F1000000-0000-0000-0000-0000000000B1")!
    private static let ingChickenId = UUID(uuidString: "F1000000-0000-0000-0000-0000000000C1")!
    private static let ingPaprikaId = UUID(uuidString: "F1000000-0000-0000-0000-0000000000C2")!
    private static let ingPankoId   = UUID(uuidString: "F1000000-0000-0000-0000-0000000000C3")!
    private static let stepPrepId   = UUID(uuidString: "F1000000-0000-0000-0000-0000000000D1")!
    private static let stepDredgeId = UUID(uuidString: "F1000000-0000-0000-0000-0000000000D2")!
    private static let stepBakeId   = UUID(uuidString: "F1000000-0000-0000-0000-0000000000D3")!
    private static let stepRestId   = UUID(uuidString: "F1000000-0000-0000-0000-0000000000D4")!
    private static let mepGroupId     = UUID(uuidString: "F1000000-0000-0000-0000-0000000000E1")!
    private static let mepCompPankoId = UUID(uuidString: "F1000000-0000-0000-0000-0000000000E2")!
    private static let mepCompSpiceId = UUID(uuidString: "F1000000-0000-0000-0000-0000000000E3")!
    private static let mepSoloId      = UUID(uuidString: "F1000000-0000-0000-0000-0000000000E4")!
    private static let stepSubEggId   = UUID(uuidString: "F1000000-0000-0000-0000-0000000000D5")!
    private static let stepSubPressId = UUID(uuidString: "F1000000-0000-0000-0000-0000000000D6")!

    /// The canvas recipe. Deliberately exercises the things worth looking at: a servings
    /// value (servings picker), a step with a duration phrase (inline timer affordance →
    /// duration picker), a ranged duration (duration picker), a step already marked done
    /// (immutability styling), and a mise en place section carrying all three row shapes —
    /// group header, group component, and solo — so every checklist row is on one screen.
    static func recipe() -> Recipe {
        Recipe(
            id: recipeId,
            version: 3,
            title: "Crispy Baked Chicken Cutlets",
            ingredients: [
                // A named group, so the ingredient group header renders — it is the one
                // header with its own letter-spacing, and nothing else exercises it.
                IngredientGroup(id: groupId, header: "For the cutlets", items: [
                    Ingredient(id: ingChickenId, text: "4 chicken cutlets, pounded thin"),
                    Ingredient(id: ingPaprikaId, text: "2 tsp smoked paprika"),
                    Ingredient(id: ingPankoId,   text: "1 cup panko breadcrumbs"),
                ]),
            ],
            steps: [
                Step(id: stepPrepId,   text: "Heat the oven to 425°F and line a sheet pan", status: .done),
                // Carries sub-steps, so the nesting indent is on screen — the only thing
                // that shows whether a sub-step and a prep task line up.
                Step(id: stepDredgeId, text: "Dredge the cutlets in panko and paprika",     status: .todo,
                     subSteps: [
                        Step(id: stepSubEggId,   text: "Dip in beaten egg first", status: .todo),
                        Step(id: stepSubPressId, text: "Press the panko on firmly", status: .todo),
                     ]),
                Step(id: stepBakeId,   text: "Bake for 18 minutes until golden",            status: .todo),
                // A range, deliberately: a single duration starts the timer straight away,
                // whereas a range is what opens DurationPickerSheet.
                Step(id: stepRestId,   text: "Rest 5 to 10 minutes before slicing",          status: .todo),
            ],
            miseEnPlace: [
                MiseEnPlaceEntry(id: mepGroupId, content: .group(
                    vesselName: "Breading station",
                    components: [
                        MiseEnPlaceComponent(id: mepCompPankoId,   text: "1 cup panko", isDone: true),
                        MiseEnPlaceComponent(id: mepCompSpiceId,   text: "2 tsp smoked paprika"),
                    ]
                )),
                MiseEnPlaceEntry(id: mepSoloId, content: .solo(
                    instruction: "Line a sheet pan with parchment", isDone: false
                )),
            ],
            servings: 4
        )
    }

    /// A prior version of the recipe, so `originalRecipe` differs from the current one and
    /// the RESTORE ORIGINAL RECIPE button appears.
    static func originalRecipe() -> Recipe {
        var original = recipe()
        original.version = 1
        original.title = "Baked Chicken Cutlets"
        return original
    }

    /// A pending patch against `recipe()`: one ingredient edited, one step added. Enough
    /// for the review screen to show both a removed and an added diff row.
    static func patchSet() -> PatchSet {
        PatchSet(
            baseRecipeId: recipeId,
            baseRecipeVersion: 3,
            patches: [
                .updateIngredient(id: ingPaprikaId, text: "1 tbsp smoked paprika"),
                .addStep(parentId: nil, afterId: stepDredgeId,
                         text: "Spray the tops lightly with oil so the panko browns",
                         preassignedId: nil),
            ],
            summary: "Spicier, and a step to help the crust brown"
        )
    }
}

/// Canned replies for `-sous-fixture recipeFailed` and `recipeAvoided`, streamed in small pieces like the real
/// thing. `titleOnly` is copied from the 2026-12-23 quality baseline, where the model ran the
/// chat and title together and stopped. Every reply after that is a complete recipe.
final class DebugCannedRecipeClient: StreamingLLMClient {
    private let firstReply: String
    private var callCount = 0

    init(firstReply: String) { self.firstReply = firstReply }

    static let titleOnly =
        #"{"type":"chat","text":"Here’s a solid weeknight one-pot ground turkey chili.","type":"meta","title":"One-Pot Ground Turkey Chili with Beans","servings":6}"#

    static let avoidedIngredient = """
    {"type":"meta","title":"Fish-Free Caesar Salad","servings":4}
    {"type":"chat","text":"All the Caesar punch, none of the fish."}
    {"type":"ingredient","id":"ing-1","text":"2 large romaine hearts, chopped"}
    {"type":"ingredient","id":"ing-2","text":"1 teaspoon Worcestershire sauce"}
    {"type":"step","id":"step-1","parentId":null,"text":"Whisk the dressing and toss"}
    """

    private static let fullRecipe = """
    {"type":"meta","title":"One-Pot Ground Turkey Chili with Beans","servings":6}
    {"type":"chat","text":"Here’s a solid weeknight one-pot ground turkey chili."}
    {"type":"ingredient","id":"ing-1","text":"2 lb ground turkey"}
    {"type":"ingredient","id":"ing-2","text":"3 tablespoons chili powder"}
    {"type":"ingredient","id":"ing-3","text":"2 cans (15 oz) kidney beans, drained"}
    {"type":"ingredient","id":"ing-4","text":"1 can (28 oz) crushed tomatoes"}
    {"type":"step","id":"step-1","parentId":null,"text":"Brown the turkey, then stir in the chili powder"}
    {"type":"step","id":"step-2","parentId":null,"text":"Add the tomatoes and beans and simmer 25 minutes"}
    """

    func send(_ request: LLMClientRequest) async throws -> LLMRawResponse {
        throw LLMError.network
    }

    func stream(_ request: LLMClientRequest) -> AsyncThrowingStream<String, Error> {
        callCount += 1
        let reply = callCount == 1 ? firstReply : Self.fullRecipe
        return AsyncThrowingStream { continuation in
            let task = Task {
                var rest = Substring(reply)
                while !rest.isEmpty, !Task.isCancelled {
                    continuation.yield(String(rest.prefix(12)))
                    rest = rest.dropFirst(12)
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif
