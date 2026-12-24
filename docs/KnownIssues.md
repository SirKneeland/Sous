# Known Issues

Running log of deferred bugs, flaky tests, and cleanup items. Add an entry any time a task flags something without fixing it. This is not a roadmap — no feature ideas here.

---

## VoiceTests.test_error_decodesWithPayload fails

- **Area:** `ios/SousCore/Sources/SousCore/` — WIP Voice / RealtimeAPITypes.swift
- **Type:** Pre-existing bug
- **Flagged:** 2026-06-08

The error-event decoder in `RealtimeAPITypes.swift` reads from a nested `error` container, but the test feeds flat JSON. The test fails as written. Deferred until the real Realtime API error-event shape is confirmed and the Voice feature moves out of WIP status. Do not delete the test — it documents the intended decode contract.

---

## AppStoreTests.test_cancellation_preventsStateUpdates is flaky

- **Area:** `ios/SousApp/SousAppTests/AppStoreTests.swift`
- **Type:** Flaky test
- **Flagged:** 2026-06-08

Timing-sensitive test that fails occasionally in parallel CI runs but passes reliably in isolation. Root cause is the `drainMain()` yield count being insufficient when async hops are added to the send path. Known fix: bump the yield count in `drainMain()` (currently ≥10 after M18 streaming hops). If `sendWithLLM` gains additional suspension points in a future milestone, bump again. Candidate for replacement with a deterministic wait mechanism.

---

## AppStoreTests.test_noPatches_doesNotBlockFutureSends is flaky

- **Area:** `ios/SousApp/SousAppTests/AppStoreTests.swift`
- **Type:** Flaky test
- **Flagged:** 2026-09-20

`test_m21g_import_noConversionPrompt_whenUnitsMatch` joined them on 2026-09-24 — failed
once in a full run during the shared-button migration, then passed in isolation and on a
clean re-run. That change touched a view and a DEBUG-only branch, not the import send path,
so it is the same timing sensitivity in a third test rather than a new fault.

Failed once in a full `xcodebuild test` run while landing the in-app bug report sheet,
then passed in isolation and on a re-run of the full suite. That change does not touch
the `AppStore` send path, so this is the same `drainMain()` timing sensitivity as
`test_cancellation_preventsStateUpdates` above, surfacing in a second test. Same known
fix applies; the better fix is replacing `drainMain()`'s fixed yield count with a
deterministic wait, which would retire both entries at once.

---

## ChatRetryTests: two tests are flaky under a loaded simulator

- **Area:** `ios/SousApp/SousAppTests/ChatRetryTests.swift`
- **Type:** Flaky test
- **Flagged:** 2026-10-27

`test_capReached_isAWallWithNoRetry` and `test_retry_removesFailureBubbleAndResendsSameText`
fail intermittently in full-suite runs and pass on re-run with no code change — observed
failing together, then separately, then not at all across three consecutive runs of the same
binary. Same family as the two `AppStoreTests` flakes above: a timing-sensitive drain rather
than a logic fault, and it shows up after a long session when the simulator is loaded.

Not investigated beyond confirming it is not deterministic. If it starts failing *reliably*,
that is a real regression and not this. Same candidate fix as the others: replace the yield-count
drain with a deterministic wait.

---

## Unused UIStateMachine transition: recipeOnly + patchReceived → patchProposed

- **Area:** `ios/SousApp/SousApp/UIStateMachine/UIStateMachine.swift`
- **Type:** Cleanup
- **Flagged:** 2026-06-08

This transition was left in place during unit-conversion work to avoid touching patch review code. It is now unreachable: the import flow bypasses patch review entirely by calling `PatchApplier.apply()` directly and setting `uiState = .recipeOnly` inline. The transition is dead code. Safe to remove in a housekeeping pass, but doing so requires verifying no other call site fires `patchReceived` from a `recipeOnly` state.

---

## PhotoSendCoordinator: userPrefs and nextLLMContext not wired

- **Area:** `ios/SousApp/SousApp/Attachment/PhotoSendCoordinator.swift:139–140`
- **Type:** Cleanup / incomplete wiring
- **Flagged:** 2026-06-08

Two `// TODO: Prompt 5` comments mark hardcoded stubs: `userPrefs` is always an empty `LLMUserPrefs(hardAvoids: [])` and `nextLLMContext` is always `nil` in the multimodal path. This means user preferences (hard avoids, serving size, etc.) and cross-turn rejection context are silently dropped for photo-based requests. Deferred during multimodal wiring; should be connected at the same time user prefs are plumbed more broadly.

---

## Memory proposal toast z-order vs. scroll-reveal nav bar (regressed twice)

- **Area:** `ios/SousApp/SousApp/Views/ChatSheetView.swift` — `transcript` / `mainChatView`
- **Type:** Recurring visual bug — check manually after any chat sheet view hierarchy refactor
- **Flagged:** 2026-06-11

The memory proposal toast has clipped behind the scroll-reveal nav bar gradient twice. Root cause each time: declaration order in the overlay chain. The fix is that the toast overlay must be declared **after** the nav bar overlay, and both must be in the same stacking context. Currently, the nav gradient overlay sits on the `ScrollViewReader` returned by `transcript`, and the toast overlay follows it on the same view — ensuring the toast renders on top. If the chat sheet view hierarchy is ever restructured, verify this order is preserved.

No UI test coverage exists for this. After any refactor of `ChatSheetView`, manually trigger a memory proposal and confirm the "REMEMBERING THIS" header is fully visible with no clipping from the gradient.

---

## RESET RECIPE / RESTORE ORIGINAL RECIPE hidden behind the Talk to Sous bar (regressed twice)

- **Area:** `ios/SousApp/SousApp/WindowButtonHost.swift` (`BottomZoneView` height report) → `ContentView.bottomZoneHeight` → `RecipeCanvasView` `.contentMargins(.bottom, …)`
- **Type:** Recurring visual bug — check manually after touching the bottom bar or the canvas's safe-area handling
- **Flagged:** 2026-06-09, fixed again 2026-11-10

At the bottom-most scroll position the last button (or the lower half of it) sat under the bar. Root cause the second time: the canvas ignores the bottom safe area and the bar's background paints under the home indicator, but `BottomZoneView` measured only the part *above* the indicator, so the list reserved ~34pt too little. Fix: the height-reporting `GeometryReader` is now `.ignoresSafeArea(edges: .bottom)`, so it reports the bar's full painted footprint. Do not "fix" this by adding padding to the Reset row — that hides the cause and breaks on devices with a different inset.

**Guarded by** `SousAppUITests/BottomBarClearanceUITests` — launches `-sous-fixture canvas`, scrolls to the end, and asserts RESET RECIPE and RESTORE ORIGINAL RECIPE end above the top of the Talk to Sous button (checked: it fails with the fix removed, by 21pt). Run it with `xcodebuild test -scheme SousApp -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:SousAppUITests/BottomBarClearanceUITests`. It relies on three accessibility identifiers (`resetRecipeButton`, `restoreOriginalRecipeButton`, `talkToSousButton`) — keep them if those views are rebuilt. For a by-eye check: scroll to the bottom, let it settle (the first frame after a fling is mid-bounce), and look in light and dark.

---

## AppStoreProxyRoutingTests.testRecipeCreationRecordsUsageForByokToo is flaky

- **Area:** `ios/SousApp/SousAppTests/AppStoreProxyRoutingTests.swift`
- **Type:** Flaky test
- **Flagged:** 2026-11-10

Failed once (`"0" is not equal to "1"` — the BYOK usage count) in a serial run of the unit suite plus the UI test, then passed in isolation twice and in an earlier full run. The change being landed was view-only and does not touch recipe creation or usage recording, so this is the same async-timing sensitivity as the `drainMain()` family above rather than a new fault. If it starts failing reliably, that is a real regression and not this.

---

## OpenAIClient: json_schema response format not wired

- **Area:** `ios/SousApp/SousApp/Networking/OpenAIClient.swift:76`
- **Type:** Cleanup
- **Flagged:** 2026-06-08

A `// TODO` marks the response format field as stubbed — `json_schema(name:)` is not yet wired because the full schema definition was not available at the time. Currently falls back to unstructured JSON output, which works because the two-pass decoder handles malformed output. Low urgency but worth formalizing when the schema stabilizes.

---

## Eval suite: `patch-removes-ingredient` is prompt-sensitive

- **Area:** `evals/cases/core-behaviors.json`, `evals/run.ts`
- **Type:** Flaky eval / prompt fragility
- **Flagged:** 2026-09-07 (updated same day)

While adding the mise en place patch operations, `patch-removes-ingredient` and
`patch-rescales-servings` were measured repeatedly under identical and
near-identical prompts. Both sat on a knife edge: the model sometimes answers with a
clarifying question instead of a patchSet ("which substitute do you want?", "what does
it currently serve?"), which scores 0 on `schemaScorer`.

`patch-rescales-servings` has since been rewritten and is stable (10/10 runs). Its root
cause was concrete: the case declared `servings: 4` but neither the eval runner nor
`OpenAILLMOrchestrator` serialised the recipe's own yield into RECIPE CONTEXT, so the
model never saw it and asking "what does it currently serve?" was reasonable. Both now
emit a `servings:` line, and the case uses a dish that scales cleanly (sheet-pan thighs
rather than one whole chicken, which forced a "second bird or bigger bird?" judgement).

`patch-removes-ingredient` remains mildly flaky (roughly 4 of 5 runs pass) — the model
occasionally asks which substitute the user wants instead of picking one. If it becomes
noisy enough to obscure real regressions, the same treatment applies: remove the
ambiguity from the case rather than lean harder on the prompt.

Two lessons from that investigation, worth keeping for future prompt work:

1. Anything added inside the numbered RULES list competes with rule 7 ("emit patchSet
   when the user's message implies a recipe change") and can suppress patching
   suite-wide. Prefer the tail of the prompt for narrow, conditional guidance.
2. A context line reporting an *absent* section ("miseEnPlace: none …") also suppressed
   patching, apparently by drawing attention to what the context lacks. RECIPE CONTEXT
   now omits the mise en place line entirely when there is no section, matching how
   `notes` is handled.

Run-to-run variance on the suite as a whole is roughly ±5 points on `schemaScorer` even
with an unchanged prompt. Judge one prompt change against several runs, not one.

---

## Eval prompts in `evals/run.ts` have drifted from `OpenAILLMOrchestrator.swift`

- **Area:** `evals/run.ts`
- **Type:** Maintenance
- **Flagged:** 2026-09-07

`SYSTEM_PROMPT_HAS_CANVAS` in the eval runner is a hand-copied mirror of the Swift
prompt and is now several changes behind: it still lists `add_substep` /
`update_substep` / `complete_substep` / `add_note` instead of the current step-tree and
note-section operations, and it still asks for third-person `proposed_memory` while the
Swift prompt (and the `proposed-memory-second-person` case) require second person —
which is why that case fails on both the current and the pre-change prompt. The mise en
place work mirrored only its own additions rather than resyncing the whole prompt, to
avoid moving many cases at once. A deliberate resync pass is worth scheduling.

**Update 2026-12-23:** the voice cases and the recipe quality suite now read their prompts from
the Swift source, so they cannot drift. The canvas, import, unit conversion and exploration
prompts in `evals/run.ts` are still hand-copied, and the canvas and import copies are still stale.

---

## Avoided ingredients in new recipes: fixed for the avoid list, with known gaps

- **Area:** `HardAvoidCheck.swift`, `AvoidSuggestion.swift`, `streamCreationRecipe` in `AppStore.swift`, generation prompt in `OpenAILLMOrchestrator.swift`
- **Type:** Safety bug in the shipped app
- **Flagged:** 2026-12-24. **Fixed:** 2026-12-24 (was a release blocker)

No prompt wording was reliable enough by itself. Twelve allergy and diet requests, repeated on
`gpt-5.4-mini`, counting recipes that listed an avoided ingredient or one not marked safe:

- **Shipped prompt (v8):** 46 of 91.
- **Current prompt (v9):** 7 of 180, plus Worcestershire sauce, which contains anchovies, in 9 of 15
  Caesar salads with fish as a hard avoid.

The app now protects the user in two steps:

1. Every ingredient line of a new recipe is checked against the avoid list before the recipe opens,
   including common foods that contain the avoided one. A recipe that fails is not opened, saved or
   counted. The user sees which ingredient broke which avoid, with RETRY.
2. Memories are free text and are not checked. When a saved memory states an allergy or an avoid, chat
   offers to add the food to the avoid list. This includes memories saved before the offer existed.

**Known gaps:**

- **Allergies that never reach the list.** The user taps SKIP, words it in a way the app does not
  recognize, or mentions it only in the message that asks for the recipe. Only the prompt protects them.
  Dislikes ("You hate olives") and whole diets ("You are vegan") are not offered.
- **Foods the check has no family for** are matched as typed. "Red meat" does not catch beef.
- **Foods that only sometimes contain the avoided one.** Broth is not refused for gluten, for example.
- **Steps, notes and garbled ingredient lines** are not checked. Steps often name an avoided food to
  warn about it.
- **Imported recipes** are not checked. They are the user's own.
- **Repeated refusals.** See the next entry.

---

## Edits to a recipe use a cruder avoid check than new recipes do

- **Area:** `hardAvoidMatch` in `ios/SousCore/Sources/SousCore/Validation/PatchValidator.swift`
- **Type:** Bug, already in the shipped app
- **Flagged:** 2026-12-24

Edits are checked with a plain text match. It misses hidden sources, so an edit can add mayonnaise for
someone who avoids eggs. It also rejects safe foods: "gluten-free tamari" contains the word "gluten".
Likely fix: use `HardAvoidCheck` there too. Not done yet because it changes how edits behave, and steps
and notes need separate thought, since they name avoided foods for good reasons.

---

## The avoid list offer is not in the Figma library

- **Area:** `AvoidOfferToast` in `ChatSheetView.swift`, `design/figma-components.js`
- **Type:** Cleanup
- **Flagged:** 2026-12-24

It reuses the memory toast's look and existing tokens. Add it beside Memory Toast the next time the
Figma plugin is run.

---

## Prompt fixes waiting for the model migration

- **Area:** generation prompt in `OpenAILLMOrchestrator.swift`, `evals/`
- **Type:** Deferred by decision
- **Flagged:** 2026-12-24

Paid eval runs are on hold until Sous moves to a new model, since a new model needs a fresh baseline
anyway. Do these together with that migration:

- **Name common hidden sources** such as Worcestershire sauce for fish. RETRY sends the same request, so
  a fish-free Caesar is refused about 60% of the time today.
- **Food safety flags on four recipes** (own entry below).
- **Group headers and sub-steps** (own entry below), if the fix touches the prompt.

---

## Recipe generation sometimes returned no recipe (fixed)

- **Area:** generation prompt in `OpenAILLMOrchestrator.swift`, `ios/SousApp/SousApp/AppStore.swift`
- **Type:** Bug
- **Flagged:** 2026-12-23. **Fixed:** 2026-12-24 (prompt v9 and the app)

9 of 45 quality attempts returned no recipe on prompt v8. Two causes:

- Two rules described every reply as one JSON object, while the recipe rule asked for one object
  per line. The model ran the chat and title lines together and often stopped there. The title line
  now comes first. With that order there were no merged lines in any later test.
- The hard-avoid warning was written for editing a recipe and told the model to stop and ask. A new
  recipe now has its own wording.

After the fix: 45 of 45. The app also no longer opens, saves or counts a recipe without an ingredient
and a step. It shows the failure message with RETRY instead.

Still open: about 1 recipe in 15 has a malformed ingredient line (for example
`{"type":"ing-3","text":"1/4 cup milk"}`), which the app silently drops.

---

## Food safety flags on four recipes

- **Area:** generated recipe content
- **Type:** Quality issue
- **Flagged:** 2026-12-24

The quality judge repeatedly flags the same four recipes: prime rib left out for three hours or more,
barely cooked bean sprouts in pad thai, parchment under a broiler, and pulled pork chilled or held
unsafely. It passed 32 of 36 recipes before the missing-recipe fix and 35 of 45 after. Two more sets of
three runs on close variants of the new prompt each passed 39 of 45. The new prompt says nothing about
these steps, but a small drop cannot be ruled out.

---

## AppStoreProxyRoutingTests.testRecipeCreationRecordsUsageForByokToo is flaky

- **Area:** `ios/SousApp/SousAppTests/AppStoreProxyRoutingTests.swift`
- **Type:** Flaky test
- **Flagged:** 2026-12-24

Fails in roughly 2 of 5 cold starts, before and after the missing-recipe fix. Same `drainMain()`
timing problem as the `AppStoreTests` entries above, and the same fix applies.

---

## Streamed recipes lose ingredient group headers and sub-step nesting

- **Area:** `ios/SousApp/SousApp/Streaming/StreamedRecipeLine.swift`, `ios/SousApp/SousApp/AppStore.swift`
- **Type:** Bug (found by reading the code, not yet reproduced on a device)
- **Flagged:** 2026-12-23

Two mismatches between the generation prompt and the app's parser:

1. The prompt tells the model to emit `ingredient_group`. The parser only accepts
   `ingredientGroup`, so group headers such as "For the sauce" are dropped.
2. The prompt tells the model to use short ids such as `step-1`. The app only links a sub-step
   to its parent when the id is a UUID, so sub-steps appear as ordinary top-level steps.

---

## Import diagnostic export captures OCR text but not the source photo

- **Area:** `ios/SousApp/SousApp/Debug/ImportDebugRecord.swift`, `ios/SousApp/SousApp/Debug/DebugDiagnosticExport.swift`
- **Type:** Deferred improvement
- **Flagged:** 2026-09-20

Section 7 of the 5-tap diagnostic export ("Last Import Attempt") records the OCR text read
from a photo import, plus the photo's pixel dimensions and approximate JPEG byte size — but
not the photo itself. That is enough to tell what Vision *read*, and not enough to tell why
it read it wrongly: a blurry, cropped, skewed, or badly-lit page produces plausible-looking
OCR text with no indication that the image was the problem.

Deferred deliberately on 2026-09-20 to keep the first version small. The agreed shape when
it is picked up: do **not** embed the image in the Markdown (it bloats the file and makes it
unpasteable). Instead pass two items to the share sheet — the `.md` file and a JPEG of the
source photo — so the photo travels alongside the dump and can be dropped from the share when
it isn't wanted. `ImportDebugRecord` would need to retain the `UIImage` (or encoded JPEG
data) rather than only its description, and `DebugDiagnosticExporter.export()` would need to
write the second file and add it to `activityItems`. Debug builds only, as now.

---

## Buttons are hand-built on every screen — no shared SwiftUI button

- **Area:** `ios/SousApp/SousApp/` — ~40 call sites across Views, Billing, Import
- **Type:** Cleanup / consistency
- **Flagged:** 2026-09-20 (surfaced while building the Figma Button component)

There is no shared button view. Each screen assembles its own from `Font.sousButton`
plus ad-hoc padding, fills and borders, which has produced five styles and three
inconsistencies. The Figma **Button** component is the agreed target shape: Primary
(burgundy fill), Inverse (ink fill, flips in dark mode), Secondary (ink border),
Secondary Accent (burgundy border), Text (burgundy label only).

Two of the three inconsistencies were fixed on **2026-09-24**, ahead of the extraction,
because they were visible defects rather than structural debt:

1. ~~**Label colour on burgundy.**~~ Fixed. START (`AdjustTimerSheet`,
   `DurationPickerSheet`), SET (`ServingsPickerSheet`) and the generate pill
   (`ChatSheetView`) now use `Color.white` (`text/onInverse`) instead of the flipping
   background colour that turned the label near-black in dark mode. A fifth site this
   entry had missed — the **OG badge** in `SettingsView` — had the same defect and was
   fixed with it; at 11pt it measured 3.89:1 in dark mode, and the Figma **Badge**
   component already specified `text/onInverse`.
2. ~~**ALL CAPS rule.**~~ Fixed. "Make this recipe" → "MAKE THIS RECIPE", "Reset Recipe" →
   "RESET RECIPE", "Restore Original Recipe" → "RESTORE ORIGINAL RECIPE".
3. **Letter-spacing — mostly closed.** Three of the four came off with the Billing
   migration (`CapReachedView` ×2, `PaywallView`). `SettingsView.swift:183` remains — it
   is the OG badge's caption, not a button, so it belongs with whatever settles the badge.

**The extraction is under way (2026-09-24).** `SousButton` / `SousButtonLabel` in
`Views/SousButton.swift` carry the five Figma styles, with two sizing conventions (a fixed
52pt for full-width CTAs, or hug-the-label with vertical padding) and a busy state the
Figma component does not yet model.

Migrated so far — Billing and Import's full-width buttons:

| Site | Style | Verified |
|---|---|---|
| `PaywallView` CTA | Primary | fill and bounds byte-identical; only the label moved (kerning) |
| `CapReachedView` MESSAGE JOHN | Primary | same |
| `CapReachedView` SHARE SOUS | Secondary (inside a `ShareLink`) | same |
| `RecipeImportSheet` IMPORT RECIPE | Inverse enabled / Secondary disabled | disabled pixel-identical; enabled shrank 0.33pt per edge |
| `ChatSheetView` TALK TO A RECIPE | Inverse | shrank 0.33pt per edge; icon weight normalised to semibold |
| `ChatSheetView` MAKE THIS RECIPE | Primary | shrank 0.33pt per edge; icon normalised from 11pt regular to 14pt semibold at 8pt spacing |
| `RecipeCanvasView` RESET RECIPE | Secondary Accent, Primary while pressed | **pixel-identical** |
| `RecipeCanvasView` RESTORE ORIGINAL RECIPE | Secondary Accent | **pixel-identical** |
| `HistoryDrawer` NEW RECIPE | Primary | bounds identical; icon normalised from 16pt to 14pt semibold |
| `SettingsView` SAVE KEY | Inverse, compact | disabled fill verified back at `#9A9590` (see the dimming note) |
| `RecipeImportSheet` loading CANCEL | Secondary Accent, compact | renders as before |
| `RecipeImportSheet` TRY AGAIN | Secondary Accent, compact | renders as before |
| `RecipeImportSheet` error CANCEL | Text | deliberate redesign — see the note below |

That last one is worth knowing. The old button stroked an ink border *over* an ink fill,
and SwiftUI centres a stroke on the path edge — so half of it sat outside the frame and made
the button imperceptibly larger than its stated size. The border was invisible (same colour
as the fill) and is now gone, which is why the button is exactly 353 x 45 rather than a
third of a point more. Deliberate.

The chat sheet followed the same day. **Its "11 sites" turned out to be 2 buttons** —
`TALK TO A RECIPE` (Inverse) and the `MAKE THIS RECIPE` pill (Primary). Of the other nine,
three are section labels that merely borrow the button type token (`SOUS`, `SOUS SAYS...`,
`REMEMBERING THIS`), five are memory-toast actions, and one is an inline `CLOSE`.

**A correction to the count.** "About 40 call sites" counted every use of
`Font.sousButton`. Classified by whether they actually draw a button shape, the 37 uses
outside `SousButton.swift` itself split as **21 shaped buttons and 16 bare labels**. Only
the first group is migration work; the second is text that happens to share a type token,
and moving it under a button view would be wrong.

**The migration is done.** 13 shaped buttons moved onto `SousButton` / `SousButtonLabel`.
Everything that remains is either a deliberate exception or work for a different component —
see "What is left, and why it is not button work" at the end of this entry.

An earlier draft of this entry said "9 shaped buttons still to migrate". That figure was
wrong twice over: two of the nine were mislabelled (see the mise en place modal below) and
one is bar work rather than button work. The honest remaining count for *this* extraction is
zero.

**A width option was added** once four real callers needed it: `fillsWidth: false` with a
`horizontalPadding`, alongside the existing fixed-height / hug-the-label sizing.

**Chrome lives outside the button, and must stay there.** SwiftUI's `.disabled()` dims a
button's *label*. When the fill briefly sat inside the label, a disabled SAVE KEY rendered at
`#C6C2BC` instead of the `#9A9590` the Figma Inverse Disabled style specifies — the style
already encodes the disabled look, so the dimming doubled up on it. `SousButton` now applies
sizing, fill and border as a modifier outside the `Button`, which is what the original
hand-built code did by accident of ordering. `PaywallView`'s CTA had the same latent fault
(its burgundy fill would have washed out mid-purchase) and was moved onto `SousButton` too.

Caught only because the disabled state was on screen and got diffed. Worth remembering when
migrating anything with a disabled appearance.

`MemoriesView`'s CANCEL and SAVE are **not** migration work: they are `ToolbarItem`
buttons, so iOS draws them, the same way the Apple sign-in button is Apple's.

### What is left, and why it is not button work

**TALK TO SOUS is the left half of a two-part bar, not a button.** In `WindowButtonHost` it
sits beside a 60pt mic button in the same burgundy, separated by a 1pt white-at-25% divider —
one control that has been split, not two that happen to be adjacent. Three things make a
shared button the wrong home for it:

- The divider belongs to neither half. It only reads as a divider because both sides share a
  fill, and a button component has no notion of the sliver between it and its neighbour.
- The mic half is a fixed-width icon square, so it would be an Icon Button. Migrating only
  the left half would leave the seam between them owned by nobody.
- The mic half disappears during the trial and at the soft wall (`voiceEnabled`), and when it
  goes, TALK TO SOUS expands to full width and the divider vanishes. That is bar-level layout
  logic, not button state.

The design system already reads it this way: the Figma **Bottom Bar** component has exactly
two variants, Voice Yes and Voice No, which is precisely that distinction. The bar is modelled
as one component; the Swift side has not caught up.

**The work this implies** is a `SousBottomBar` view matching that component — taking
`voiceEnabled` and the two actions — not a `SousButton` call. Not blocking anything, and worth
doing whenever the bottom zone is next opened up.

**The mise en place confirmation modal's CANCEL / OK** (`RecipeCanvasView` ~1255) is a paired
row inside one shared bordered container, the same shape as the picker sheets. The container
with its divider is the component; the halves are parts of it. Staying bespoke.

**`TexturePreviewView`'s BACK** is the paper-texture tuning tool, which `TOKEN-DECISIONS.md`
puts out of scope as a developer surface rather than product UI.

### Adjacent, not part of this

Two of the 16 bare labels are worth a separate look, since a label using the *button* type
token is usually either a mislabelled button or the wrong token: `ChatSheetView`'s section
headers, and `SettingsView.swift:183` (the OG badge caption that still carries letter-spacing).

**A third, found 2026-09-27** while building the Figma Timer Banner: the running banner's
label (`TimerBannerStack.swift`) uses `.sousButton` but is not a button label at all — it is
the recipe step the timer belongs to, in sentence case straight from the recipe. It showed up
because the Figma `Sous/Button` style encodes ALL CAPS (nearly every real button label is
written in capitals), so the component rendered the step shouting, and wide enough to
truncate when the real bar does not. The component overrides the case and keeps the style,
since the view genuinely does use `.sousButton` — but the honest fix is that this label wants
a 14pt semibold sentence-case role, which `sousHeading3` already is. Grouped with the other
two rather than changed alone.

Two clusters are expected **not** to fit, and should stay bespoke unless a reason appears:

- **The picker sheets** (`AdjustTimerSheet`, `DurationPickerSheet`, `ServingsPickerSheet`)
  put two buttons inside one shared bordered container with a divider — the container is the
  component, not the buttons.
- **The review bar** is two half-width halves with a hairline between them, which the Figma
  **Review Bar** component already models separately.

`RecipeImportSheet`'s error-screen CANCEL still uses a muted border with a muted label, which
is not one of the five styles, so it was left alone.

**Settled 2026-09-25.** Seeing it beside the migrated TRY AGAIN made the problem plain: grey
border and grey label is how the app draws a *disabled* control, so a live escape hatch was
wearing the disabled costume — on the one screen where something has already gone wrong and
the user most needs a way out. It is now **Text style** (burgundy label, no border), matching
how Cancel and Reject read everywhere else in Sous, and the two actions **stack vertically**
rather than sitting side by side: a bordered button next to a bare label read as lopsided,
and stacking puts the recovery path first with the way out beneath it.

Also note only Inverse and Secondary have a disabled appearance in code; Primary,
Secondary Accent and Text have none, so the Figma component deliberately omits them.

---

## ~~The same checklist row is implemented three times~~ — done 2026-09-24

- **Area:** `ios/SousApp/SousApp/Views/RecipeCanvasView.swift`,
  `ios/SousApp/SousApp/Views/SousChecklistRow.swift`
- **Type:** Cleanup / consistency — **resolved**

`SousChecklistRow` and `SousChecklistText` now carry the shared part: the checkbox nudged
2pt down, 12pt from `sousBody` text that mutes and strikes when done and bolds when
current. Five call sites use them (ingredients, leaf steps, mise en place solo, group
header and component). Verified as a pixel-for-pixel no-op on the canvas — 0 of 3,017,412
pixels changed.

**The extraction is deliberately narrower than this entry originally proposed.** Only the
*appearance* is shared. Swipe actions, list-row insets, the timer-highlight fill and the
drain-and-collapse animation genuinely differ per section and stayed at the call sites;
folding them in would have meant one view with about a dozen flags, which is harder to
read than the callers it replaced. The rows agree on how they look and disagree on how
they behave, and only the first half is worth centralising.

**The indent mismatch was mis-diagnosed here.** The original note compared *declared*
values — 16pt per level for sub-steps, 20pt for nested prep tasks. The rendered gap was
bigger: the prep task's indent was a spacer *inside* the row's `HStack`, so it also picked
up the 12pt item spacing, putting its checkbox at 52pt against the sub-step's 36pt. Making
both declare 20 would have left them 12pt apart. `SousChecklistRow` applies the indent as
leading padding instead, and both now measure 39.7pt on device against 19.7pt for a
top-level row.

Group header letter-spacing is fixed too: the ingredient group header now uses `kerning(1.2)`
like every other header.

---

## No destructive colour token; voice bar uses raw white-opacity literals

- **Area:** `ios/SousApp/SousApp/Views/AdjustTimerSheet.swift:158`, `Voice/VoiceBarView.swift`
- **Type:** Cleanup
- **Flagged:** 2026-09-20

"Delete Timer" is drawn with SwiftUI's system red at 80% opacity. Sous has no red in
its palette, so there is nothing in `design/tokens.json` for it, and
`design/check-tokens.py` does not catch it — the check only rejects hand-built hex
values, not system colours. Decide on a `status/destructive` token when a second
destructive action appears (account deletion is the likely trigger).

The voice bar similarly uses `Color.white.opacity(0.08 / 0.15 / 0.2)` directly for its
button fills, borders and waveform. Only the 0.2 border is tokenised
(`voice/exitBorder`); the rest are literals.

**A third site, found 2026-09-27** while building the Figma Timer Banner: the pencil on a
running timer banner (`TimerBannerStack.swift`) is bordered with `Color.white.opacity(0.5)`.
Measured on device it renders `#C5969F` in light mode — white at 50% over `#8B2E3F`.

**A fourth site, 2026-09-27** — and it widened the diagnosis. `PhotoAcquisitionSheet`'s
failure state uses `Color.white` and `Color.white.opacity(0.7)` for its labels, and a bespoke
white button instead of `SousButton`'s Text style. It has to: the sheet is **always black**
(it sits on Apple's camera chrome and ignores the app's light/dark setting), so a mode-aware
accent resolves to the light-mode burgundy and measures **2.56:1** on black. White measures
21:1. The voice bar solved this the same way long ago.

These are one gap, not four bugs: **Sous has no colour family, and no button style, for
chrome on an always-dark surface.**
Every control that sits on a burgundy or black fill has to invent its own border, label and
fill opacity, so each one picks a different number. The Figma **Icon Button → On Accent** variant records the
0.5 as a literal for exactly this reason, and its component notes say so rather than
inventing a token in Figma that the app does not have. Worth deciding a small
`accent/chromeBorder` family when the voice bar is next opened up.

---

## The camera overlay button is positioned against Apple's furniture, and exists twice

- **Area:** `ios/SousApp/SousApp/Acquisition/PhotoAcquisitionSheet.swift`,
  `ios/SousApp/SousApp/Import/RecipeImportSheet.swift`
- **Type:** Fragility / duplication
- **Flagged:** 2026-09-27

The button that switches from the camera to the photo library is placed a fixed 30pt from the
left and 80pt up from the bottom — measured against a control bar that **Apple owns** and can
change between devices and iOS releases. On the operator's phone it lands cleanly in the
shutter row. On a device with a taller or shorter control bar it could ride into the shutter
or slip behind the close button. There is no way to ask `UIImagePickerController` where its
controls are, so any fix is a heuristic; the cheap mitigation is to check it on a couple of
device sizes whenever this area is touched.

**It also exists twice**, written out identically in both files. One component in Figma, two
copies in the app. Worth collapsing into a small shared view the next time either sheet is
opened — the Figma **Camera Overlay Button** is the agreed shape.

Measured 2026-09-27 from a device photo: 50.2pt across against Apple's 46.7pt close button,
so it is slightly larger than its neighbours, and much lighter (`#585858` against `#1E1E1E`).

---

## Dark-mode contrast on burgundy buttons is 4.47:1, just under AA

- **Area:** `ios/SousApp/SousApp/Views/SousTheme.swift` — `sousTerracotta` dark value
- **Type:** Accessibility
- **Flagged:** 2026-09-20

White on the dark-mode burgundy (`#C45068`) measures 4.47:1, marginally below the
4.5:1 WCAG AA threshold for normal text; 14pt semibold does not qualify as large text.
It is still the best of the options — cream is 3.88:1 and the near-black alternative
3.89:1 — so white was chosen deliberately. Fixing it properly means lightening the
dark-mode burgundy, which changes the nav bar, CTAs and voice bar together. Worth a
deliberate pass rather than a spot fix.

Disabled filled buttons (cream on `#9A9590`) sit at about 2.6:1. WCAG exempts disabled
controls, so this is recorded for awareness, not as a defect.


---

## ~~The SOUS wordmark is set at four different trackings~~ — settled 2026-09-25

- **Area:** `ios/SousApp/SousApp/` — `HistoryDrawer.swift:51`, `ChatSheetView.swift:105`,
  `ContentView.swift:94`, `Auth/SignInView.swift:28`, `Billing/PaywallView.swift:70`
- **Type:** Cleanup / consistency
- **Flagged:** 2026-09-24 (surfaced while building the Figma Sign In and Paywall screens)

The app draws its own name five times, at three different letter-spacings:

| Where | Kerning |
|---|---|
| History drawer header | none |
| Chat blank state | none |
| Loading state (`ContentView`) | 2 |
| Sign in | 2 |
| Paywall | 3 |

The Figma **Wordmark** component uses none, matching the two oldest sites, and the Sign In and
Paywall screens were built from it — so those two screens currently show less tracking than the
code does. Nothing is broken; the logotype is just inconsistent in a way you notice when the
screens sit side by side.

**Settled at 2**, by looking at the three renderings side by side: 0 crowds the capitals at
34pt, 3 reads like a luxury-brand mark rather than a cooking app, and 2 is what the first two
screens a new user meets already used.

All five sites now read `SousType.wordmarkTracking` (`SousTheme.swift`), so there is one value
rather than five independent ones — the drift is not just fixed but prevented. The Figma
**Wordmark** component tracks 2 to match, and the plugin's self-check asserts it.

Three screens moved: the history drawer and chat blank state gained tracking, the paywall lost
a point. Verified as confined to the wordmark — every pixel that changed on those three screens
falls inside the wordmark's own band. The paywall's **PRO** keeps its own tracking of 3; it is a
section-header label, not the wordmark.

---

## ~~The bottom bar is hand-built; Figma already models it as one component~~ — done 2026-09-25

- **Area:** `ios/SousApp/SousApp/WindowButtonHost.swift` — the TALK TO SOUS / mic row
- **Type:** Cleanup / consistency
- **Flagged:** 2026-09-25 (surfaced while closing out the shared-button extraction)

TALK TO SOUS and the mic button are drawn inline as two `Button`s with a hand-placed 1pt
white-at-25% divider between them, sharing one burgundy fill. They are one control split in
two, not two buttons side by side — which is why the shared `SousButton` was the wrong home
for them and they were left alone.

The Figma **Bottom Bar** component already models this correctly, with Voice Yes / Voice No
variants matching the `voiceEnabled` branch that hides the mic during the trial and at the
soft wall. When the mic goes, TALK TO SOUS expands to full width and the divider disappears —
bar-level layout, not button state.

**Done.** `Views/SousBottomBar.swift` takes `voiceEnabled` and the two actions, matching the
Figma component's Voice Yes / Voice No variants. Verified as a pixel-for-pixel no-op in both
states — 0 of 3,017,412 pixels changed either way.

`BottomZoneView` keeps what is genuinely its own: the timer banners above, the ThumbDrop
chevron below, the drag offset and the height reporting. The bar is the visual unit; the zone
is the assembly around it.

Two things moved with it:

- **TALK TO SOUS is now a `SousButtonLabel(.primary)`.** It was recorded as "not button work",
  and that was right as far as it went — it is not a *standalone* button. It is button work
  inside bar work, and extracting the bar is what made it reachable.
- **`HapticOnPressStyle` moved out of `WindowButtonHost`**, where it was private, and lives
  with the bar. Its two buttons are the only things that use it.

The divider is still `Color.white.opacity(0.25)`, part of the untokenised white-opacity set
recorded under the destructive-colour entry. Left raw deliberately: it belongs to the seam
between the two halves rather than to either of them, and tokenising it would mean deciding
what that seam *is* before there is a second one.

---

## ~~Memory toast labels went near-black on burgundy in dark mode~~ — fixed 2026-09-25

- **Area:** `ios/SousApp/SousApp/Views/ChatSheetView.swift` — `MemoryProposalToast`
- **Type:** Bug — **resolved**
- **Flagged:** 2026-09-25 (surfaced while building the Figma Memory Toast component)

The toast sits on `Color.sousTerracotta`, which does not invert. Four of its labels used
`Color.sousBackground`, which does — so in dark mode the header, the proposed memory text,
SKIP and the edit-mode CANCEL all rendered at `#1A1A1A` on `#C45068`: 3.89:1, below AA, and
inconsistent within a single control, since SAVE and EDIT beside them were already white.

All four are now `Color.white`. Verified on device in dark mode: the toast contains only
burgundy and white.

**This is the fourth instance of one mistake.** The same defect was fixed on 2026-09-24 for
START / SET / the generate pill, then again for the OG badge, and now here. The rule is
simple and worth stating plainly: **anything drawn on `sousTerracotta` must use
`Color.white`, never `Color.sousBackground`**, because the burgundy is fixed across modes
and `sousBackground` flips. `SousButtonStyle.primary` now encodes this for buttons; the
toast and the badge are hand-drawn surfaces that each had to learn it separately.

Remaining hand-drawn burgundy surfaces worth checking if they gain labels: the voice bar
(already uses its own blush palette) and the timer banner (already white).

**A second toast bug surfaced the same day, from the same screenshot.** The hamburger is a
44pt burgundy square drawn in an outer overlay (`HistoryDrawer`), so it sits *above* the
toast. Because it is the same burgundy, the overlap was invisible — it silently painted over
the first 44pt of every line, so "REMEMBERING THIS" arrived as "EMBERING THIS" and
"You cook on induction" lost its "You". The toast now starts 68pt from the left (16 + the
hamburger's 44 + 8 of air) instead of 16.

Covering the hamburger instead would have looked fine and stolen its tap, since tapping the
toast opens Memories. Worth remembering for anything else that renders at the top-left: the
hamburger is above the chat sheet and shares its colour, so an overlap shows as missing
content rather than as an overlap.

**A third toast inconsistency, settled the same day.** The two states used different layout
idioms for the same row: Proposed spread three actions across equal thirds, Editing huddled
two to the left on a 12pt stack. Tapping EDIT reshuffled the furniture, and the tap targets
shrank in the mode where the thumb is furthest away. Editing now uses the same three columns,
so **SAVE holds its exact position** (measured: x 112.0–145.7pt in both) and CANCEL inherits
the slot SKIP vacated. The empty middle is EDIT's own slot, spent.

Vertical position still shifts between the states, because the text field is taller than the
two lines it replaces. Left as is — padding the field to match would be contorting the layout
to hide a genuine mode change.

---

## The navigation bar's type is not tokenised, and the token check cannot see it

- **Area:** `ios/SousApp/SousApp/SousAppApp.swift:55` and `:68`, `design/check-tokens.py`
- **Type:** Cleanup / gap in enforcement
- **Flagged:** 2026-09-26 (surfaced while building the Memories screen in Figma)

`configureNavigationBar()` sets two type sizes with raw UIKit values:

- the title — `UIFont.systemFont(ofSize: 16, weight: .semibold)`
- the bar buttons — `UIFont.systemFont(ofSize: 14, weight: .semibold)`

Neither is a Sous type token, and **`check-tokens.py` does not catch them**: its `RAW_FONT`
pattern is `\.system\(size:`, which matches the SwiftUI form but not `UIFont.systemFont(ofSize:)`.
So the one place the app sets type outside the token system is also the one place the guard
is blind.

This surfaced the wrong way round: the Figma screens drew their nav title with `Sous/Button`
(14pt) because that was the closest existing style, and it rendered 2pt small against the app.
Memories, Memories Empty and Preferences now draw it at a literal 16pt semibold, matching what
ships — correct, but unbound to any style, which is exactly the problem restated in Figma.

Two things to do, in either order:

1. **Widen the check** to catch `UIFont.systemFont(ofSize:)` as well. One line; it would have
   caught this years-equivalent earlier.
2. **Give the nav bar its type roles** — a 16pt semibold title and a 14pt semibold bar button
   in `tokens.json` and `SousTheme.swift`, applied through `UIFont` in
   `configureNavigationBar()`. Then the Figma screens can bind to a style instead of a
   literal, and the check has something to enforce.

Worth noting the bar-button size (14 semibold) is identical to `Sous/Button`, so that one may
already have a home.

---

## BYOK users get no prompt to add their API key (2026-09-27)

The first-launch callout that pointed at the settings gear and said *"Start here — add your
API key in Settings"* has not rendered since `6445196 BIG UI OVERHAUL: nav bar is dead, long
live sidebar`. That overhaul moved the gear out of the nav bar and into the chat sheet header,
and the callout's call site in `ContentView` went with the nav bar. Nothing replaced it.

The view itself survived as orphaned code for three commits — it compiled, it was never
constructed. Found while starting surface 6 of the design system migration, which had assumed
the screen still shipped. **Deleted 2026-09-27** by the operator's decision, along with its
`GearButtonFrameKey` preference and the `contentRoot` coordinate space that existed only to
serve it. Surface 6 was dropped from `design/MIGRATION-PLAN.md` rather than drawn, because
drawing a screen no user can reach is the thing that plan explicitly forbids.

**What is now true:** a bring-your-own-key user who signs in with no key saved gets no nudge
at all. `store.hasAPIKey` still exists but is only read and written inside `SettingsView` — no
onboarding path consults it. The user has to find Settings unaided.

How much this matters depends on how BYOK is reached. Since Project 3, every non-BYOK user
routes through the Sous proxy and never needs a key, so this affects only accounts with
`entitlement == .byok`. If BYOK is only ever entered deliberately — by someone who went
looking for it — the absence of a nudge may be fine. If an account can arrive at `.byok`
without having chosen it, this is a dead end with no error message.

**That question is unanswered and is the reason this is logged rather than closed.** Deciding
it needs product input, not code reading. If a nudge is wanted again, it should point at the
gear's current home in the chat sheet header, not be restored from the deleted view.

---

## ChatSheetView's fullscreen header branch is unreachable (2026-09-27)

Found while deleting the API key callout, and left in place rather than fixed, because it is
adjacent to that work rather than part of it.

`chatHeader` in `Views/ChatSheetView.swift` has two branches. The `!isFullscreen` branch —
"SOUS SAYS..." and a CLOSE button — is what ships. The `isFullscreen` branch — the "SOUS"
wordmark and a row of three `SousIconButton`s for new / recents / settings — never renders,
because `mainChatView` only includes `chatHeader` at all when `!isFullscreen`:

```
if !isFullscreen {
    chatHeader
    SousRule()
}
```

So the fullscreen chat draws no header of its own. What the user sees at the top of that
screen is the hamburger overlay from `ContentView`, and the new / recents / settings controls
live in the history drawer instead. Same root cause as the deleted callout: the nav-bar
overhaul in `6445196` moved this furniture and left the old branch behind.

**Why it matters more than ordinary dead code.** It is not obviously dead — it is a live-looking
branch of a view that does render, guarded by a flag that is genuinely set elsewhere. Reading
`chatHeader` alone gives no hint that half of it is unreachable. The gear button in that branch
carried a `GeometryReader` feeding the callout's preference key right up until today, which is
how it was found at all.

Deleting it is a small, safe change. Not done here only because the operator's decision covered
the callout, not this.

## A fixture that launches with the chat already open renders it off-screen

- **Area:** `ios/SousApp/SousApp/ContentView.swift` — `chatOverlayOffset`
- **Type:** Pre-existing bug, surfaced by Milestone 30
- **Flagged:** 2026-09-29

The chat overlay drawn *over a canvas* starts at `chatOverlayOffset = screen height` and only
animates to 0 inside `.onChange(of: isChatOpen)`. A fixture (or a restored session) that is
already in `.chatOpen` at launch never produces that change, so the scrim dims the canvas and
the chat itself stays below the screen. The `chatRetry` / `chatWall` fixtures work around it by
being canvasless, which lands them on the fullscreen chat instead — the same workaround
`memoryToast`, `photoFailed` and the attachment fixtures already use.

Fix when touched: set the offset on appear when `isChatOpen` is already true. Left alone here
because it is shared launch-animation code outside the milestone's scope.
