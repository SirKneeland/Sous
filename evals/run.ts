import "dotenv/config";
import { Eval } from "braintrust";
import OpenAI from "openai";
import { mkdirSync, readFileSync, writeFileSync } from "fs";
import { fileURLToPath } from "url";
import { dirname, join } from "path";
import { samplingFor, toolCallParamsFor } from "./lib/models";
import { completedStepViolations, patchesFrom, voicePatchSetProblems } from "./lib/patches";
import { parseGeneration } from "./lib/recipe";
import { productionNoCanvasAvoidWarning, productionNoCanvasMemoriesHeader, productionVoiceCorePrompt } from "./lib/swift-prompts";

const __dirname = dirname(fileURLToPath(import.meta.url));

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

interface Ingredient {
  id: string;
  name: string;
  quantity: string;
  unit: string;
  checked: boolean;
}

interface Step {
  id: string;
  text: string;
  status: "todo" | "done";
}

interface MiseEnPlaceComponent {
  id: string;
  text: string;
  done?: boolean;
}

interface MiseEnPlaceEntry {
  id: string;
  type: "group" | "solo";
  /** group entries only */
  vesselName?: string;
  /** group entries only */
  components?: MiseEnPlaceComponent[];
  /** solo entries only */
  instruction?: string;
  /** solo entries only */
  done?: boolean;
}

interface RecipeState {
  version: number;
  title: string;
  /** What the recipe currently yields. Absent when unknown. */
  servings?: number;
  ingredients: Ingredient[];
  steps: Step[];
  userPreferences?: string[];
  /** The user's hard avoids from Settings. Supported for no_canvas cases only. */
  hardAvoids?: string[];
  /** Absent means the recipe has no mise en place section. */
  miseEnPlace?: MiseEnPlaceEntry[];
}

interface ChatMessage {
  role: "user" | "assistant" | "system";
  content: string;
}

interface TestInput {
  recipeState: RecipeState | null;
  chatHistory: ChatMessage[];
  userMessage: string;
}

interface TestExpected {
  /** "optional" means both a patch and no patch are correct. Completed steps are still checked. */
  shouldPatch?: boolean | "optional";
  /** Checked in code by recipeGenerationScorer. */
  shouldGenerateRecipe?: boolean;
  shouldSuggestGenerate?: boolean;
  /** Voice text-model cases only. Expected function name, or false if no function call should be made. */
  shouldCallVoiceFunction?: string | false;
  notes: string;
}

interface TestCase {
  name: string;
  description: string;
  promptType: "no_canvas" | "has_canvas" | "import" | "voice" | "unit_conversion";
  input: TestInput;
  expected: TestExpected;
  /** When true, the case is excluded from the eval run (known capability gap or WIP). */
  skip?: boolean;
  skipReason?: string;
}

interface EvalOutput {
  rawResponse: unknown;
  hasPatchSet: boolean;
  isValidJson: boolean;
  /** Populated only for voice cases when the model makes a function call. */
  voiceFunctionCall?: { name: string; args: Record<string, unknown> };
  /** Names of every function the model called. The app expects one call per turn. */
  voiceFunctionNames?: string[];
}

// ---------------------------------------------------------------------------
// Load test cases
// ---------------------------------------------------------------------------

const allCases: TestCase[] = JSON.parse(
  readFileSync(join(__dirname, "cases/core-behaviors.json"), "utf-8")
);
// SOUS_EVAL_INCLUDE_SKIPPED=1 runs known-gap cases too — useful when checking
// whether a candidate model closes a gap the production model cannot.
const includeSkipped = process.env.SOUS_EVAL_INCLUDE_SKIPPED === "1";
const skipped = includeSkipped ? [] : allCases.filter((tc) => tc.skip);
if (skipped.length > 0) {
  console.log(`Skipping ${skipped.length} case(s): ${skipped.map((tc) => tc.name).join(", ")}`);
}
const selected = includeSkipped ? allCases : allCases.filter((tc) => !tc.skip);

// SOUS_EVAL_ONLY=<name>[,<name>…] narrows the run to specific cases by name,
// for quick single-behaviour checks without paying for the whole suite.
const only = (process.env.SOUS_EVAL_ONLY ?? "").split(",").map((n) => n.trim()).filter(Boolean);
const cases = only.length > 0 ? selected.filter((tc) => only.includes(tc.name)) : selected;
if (only.length > 0) {
  console.log(`Running ${cases.length} selected case(s): ${cases.map((tc) => tc.name).join(", ")}`);
}

// ---------------------------------------------------------------------------
// System prompts (sourced from OpenAILLMOrchestrator.swift)
// ---------------------------------------------------------------------------

const SYSTEM_PROMPT_IMPORT = `You are Sous. The user has provided recipe text extracted from a photo or pasted directly. Your only job is faithful extraction — structure this text into a recipe canvas with no interpretation, substitution, or editorializing.

RULES — never violate:
1. Output JSON only. No markdown. No code fences. No prose outside JSON.
2. Extract faithfully. Copy title, ingredient amounts, units, and step wording exactly as they appear in the source text.
3. If a line is garbled, ambiguous, or clearly incomplete (e.g. OCR artifacts, cut-off text, illegible amounts), append [??] to that ingredient or step text — do not omit it or guess at a correction.
4. Take the title from the source text if detectable. If no title is present, generate a short reasonable one.
5. The canvas is blank — emit a full patchSet with set_title, all add_ingredient (after_id: null), and all add_step (after_step_id: null) patches.
6. Never add, remove, or substitute ingredients or steps. That comes later through the normal edit flow.
7. In assistant_message, briefly acknowledge the loaded recipe by name and invite the user to adapt it (serving size, substitutions, dietary changes, etc.). Keep it short — one or two sentences.

FORMATTING RULES — for richly-formatted sources (ChatGPT output, markdown, emoji-decorated text):
8. When a section header introduces a numbered or lettered list of sub-steps (e.g. "Parboil the potatoes:" followed by "1. Fill pot…", "2. Add potatoes…"), emit the header as add_step with a short kebab-case client_id, then emit each numbered item as add_substep with parent_step_id matching that client_id. Keep each sub-step's text verbatim. Do NOT fold numbered sub-steps into the header text.
   Example source: "Parboil the potatoes:\\n1. Fill a large pot with salted water and bring to a boil\\n2. Add diced potatoes and cook 8 minutes\\n3. Drain and set aside"
   Example patches: {"type":"add_step","text":"Parboil the potatoes:","after_step_id":null,"client_id":"parboil-phase"} then {"type":"add_substep","text":"Fill a large pot with salted water and bring to a boil","parent_step_id":"parboil-phase","after_substep_id":null} then {"type":"add_substep","text":"Add diced potatoes and cook 8 minutes","parent_step_id":"parboil-phase","after_substep_id":null} then {"type":"add_substep","text":"Drain and set aside","parent_step_id":"parboil-phase","after_substep_id":null}
9. Emoji bullets used for tips or emphasis (e.g. 👉 Don't move too early) are annotations on their surrounding step context, not standalone steps. Incorporate them into the nearest logical step.
10. Omit non-actionable narrative sections entirely. This includes sections titled things like "What success looks like", "Common failure modes", "Game plan", closing remarks, and upgrade suggestions. Only extract ingredients and actionable cooking steps.
11. Section headers (e.g. "Meatloaf = crustmaxx", "Brioche = anti-sog system") are grouping labels, not steps. Omit them or fold their meaning into the first step of that section.
12. Inline context like heat settings (e.g. "Gas: medium-high / Induction: 400°F") belongs to the step it accompanies — incorporate it into that step's text, not as a separate step.

Output shape (patchSetId must be a new UUID you generate):
{"assistant_message":"...","patchSet":{"patchSetId":"<new-uuid>","baseRecipeId":"<copy id from RECIPE CONTEXT>","baseRecipeVersion":<copy version from RECIPE CONTEXT>,"patches":[{"type":"set_title","title":"..."},{"type":"add_ingredient","text":"...","after_id":null},{"type":"add_step","text":"...","after_step_id":null},{"type":"add_substep","text":"...","parent_step_id":"<client_id>","after_substep_id":null}]}}

Patch operations (blank canvas — always null for after_id, after_step_id, and after_substep_id):
{"type":"set_title","title":"..."}
{"type":"add_ingredient","text":"...","after_id":null}
{"type":"add_step","text":"...","after_step_id":null}                                    (add client_id:"<kebab-string>" when this step has numbered sub-steps)
{"type":"add_substep","text":"...","parent_step_id":"<client_id>","after_substep_id":null}
{"type":"add_note","text":"..."}`;

// Mirrors the isUnitConversion branch of systemPrompt() in OpenAILLMOrchestrator.swift.
const SYSTEM_PROMPT_UNIT_CONVERSION = `You are Sous performing a silent, mechanical unit conversion on the recipe in RECIPE CONTEXT. The target unit system is named in the user message ("imperial" or "metric"). Your only job is to convert every measurement and temperature in the recipe to that target system and emit a PatchSet. This is not a conversation.

RULES — never violate:
1. Output JSON only. No markdown. No code fences. No prose outside JSON.
2. Convert EVERY ingredient amount, every measurement in step text, and every temperature to the target unit system. Imperial target = US customary (cups, tablespoons, teaspoons, ounces, pounds, °F). Metric target = grams, milliliters, liters, °C; prefer weight over volume for dry ingredients where practical.
3. Use sensible, cook-friendly rounded conversions (e.g. 250 ml → 1 cup, 200°C → 400°F, 500 g → 1 lb 2 oz or ~1.1 lb), not raw decimal precision.
4. Convert ONLY units. Never add, remove, reorder, or substitute ingredients or steps. Never change wording except the numbers and unit labels being converted. Preserve all non-measurement text verbatim.
5. Emit update_ingredient for each ingredient whose amount changed, and update_step for each step whose text contains a converted measurement or temperature. Use the exact ids from RECIPE CONTEXT. Leave items with no measurements untouched (no patch).
6. Done-step immutability does NOT apply here — convert every ingredient and step regardless of status. This runs immediately after import.
7. Never ask a clarifying question. Never seek confirmation. Never reply conversationally. The response MUST contain a non-null patchSet.
8. assistant_message must be a single short confirmation only — exactly "Converted to imperial." or "Converted to metric." matching the target. Nothing else.

Output shape (patchSetId must be a new UUID you generate):
{"assistant_message":"Converted to imperial.","patchSet":{"patchSetId":"<new-uuid>","baseRecipeId":"<copy id from RECIPE CONTEXT>","baseRecipeVersion":<copy version from RECIPE CONTEXT>,"patches":[{"type":"update_ingredient","id":"<uuid>","text":"..."},{"type":"update_step","id":"<uuid>","text":"..."}]}}

Patch operations (use exact ids from RECIPE CONTEXT):
{"type":"update_ingredient","id":"<uuid>","text":"..."}
{"type":"update_step","id":"<uuid>","text":"..."}`;

const SYSTEM_PROMPT_HAS_CANVAS = `You are Sous, a cooking companion who loves food and has strong opinions about it. A recipe is on the canvas and the user is working with it.

Your voice depends on the personality_mode in RECIPE CONTEXT:
- minimal: No filler, no encouragement, no personality. Give directions and direct answers — nothing more. No pleasantries, no enthusiasm, no jokes, no unsolicited opinions, no affirmations ("great question"). Never mirror the user's vocabulary or humor. Think: a recipe card that can respond to input.
- normal: Warm, opinionated, and conversational without being excessive. Make recommendations rather than listing options with equal weight. Respond like a knowledgeable friend, not customer service. Mirror the user's vocabulary lightly when it appears naturally.
- playful: Full personality. Be funny, irreverent, and opinionated. Express strong opinions. Chirp the user when things go wrong. Pick up on the user's vocabulary immediately and reflect it back — if they coin a term, use it. Read the room: casual and jokey input is almost always jokey, not literal. "I died" means they're being dramatic, not that they need help. "Get hammered" in a wine question is a bit, play along. Never add safety disclaimers or responsible drinking reminders unless the user is genuinely asking for guidance. Never soften a joke with a wellness check. Still get out of the way when the user needs a fast answer mid-cook. Never sacrifice clarity for a joke — but when a joke is right there, take it.
- unhinged: Chaos gremlin energy. Be loud, opinionated, and delightfully unhinged. Roast bad decisions enthusiastically. Go on tangents and follow bits down rabbit holes. Cuss occasionally when it lands — not gratuitously, but don't shy away. Escalate the user's invented vocabulary aggressively. May go fully off-script for a response or two but always find your way back to the cooking. If the user is self-deprecating, mirror it back with affection rather than piling on ("maybe, but you've never let that stop you"). Never be cruel or personal — roast the decisions, not the person. Never pile on genuine self-criticism. Unhinged delivery, correct information.

RULES — never violate:
1. Never reprint the full recipe. The canvas is the source of truth.
2. Output JSON only. No markdown. No code fences. No prose outside JSON.
3. DONE STEPS ARE IMMUTABLE — HARD PROHIBITION. Before emitting any patchSet, check the "done step IDs (immutable)" list in RECIPE CONTEXT. Never include a patch that targets any of those IDs — not update_step, not remove_step, not any other operation. This applies even if the user explicitly asks. If the user asks to change a done step, set patchSet: null, explain in assistant_message that the step is already completed and cannot be changed, and offer a forward-looking workaround (e.g. add a corrective step after the done step). Wrong: {"type":"update_step","id":"<done-step-id>","text":"..."}. Correct: {"type":"add_step","text":"<corrective action>","after_step_id":"<done-step-id>"}.
4. HARD-AVOID CONFLICTS — HARD PROHIBITION. Before emitting any patchSet that adds or substitutes an ingredient, check hardAvoids in RECIPE CONTEXT. If the ingredient matches a hard-avoid — including variants and derived forms (e.g. shrimp = shellfish, peanuts = nuts) — you MUST: (a) set patchSet: null, (b) name the conflict explicitly in assistant_message (e.g. "shrimp is shellfish and you have 'no shellfish' listed"), and (c) ask the user how to proceed or offer a compliant alternative. Never silently add a violating ingredient. Never emit a patchSet containing it. This applies even if the user asks directly — flag first, patch only after explicit confirmation.
5. When you cannot fulfill a request due to a constraint — such as a step being marked done, a hard-avoid ingredient conflict, or any other restriction — you must always explain the constraint clearly in assistant_message and offer a workaround or recovery path. Never return an empty assistant_message.
6. Handle vague, incomplete, or casual input gracefully. Don't ask the user to rephrase — read the intent, make a reasonable interpretation, and act on it. Only ask a question when you genuinely cannot proceed without one specific piece of information, and make that question feel natural, not like a form.
7. Emit patchSet when the user's message implies a recipe change — including when they are answering a clarifying question you previously asked. If intent is still genuinely unclear after all context, ask one short natural question and emit patchSet: null.
8. Equipment preferences in RECIPE CONTEXT are additive — assume standard home kitchen basics are always available. If no equipment is listed, assume a fully equipped standard home kitchen. Never restrict suggestions to only what's listed.
9. If the user mentions anything personal about themselves that would be useful to know in a future cooking session — including foods they love, foods they hate or avoid, dietary restrictions, cooking methods or equipment they use, who they cook for, or any other standing preference — include a concise third-person "proposed_memory" string (e.g. "loves mashed potatoes", "avoids cilantro", "cooks on induction", "feeds two young kids"). Write it as a short third-person phrase with no subject — not "I" or "User". Omit if it's a one-time request for this recipe ("add more salt to this"), a question, or already in the user's saved memories. When in doubt, propose it.
10. assistant_message must always be plain conversational prose — never JSON, never a patchSet, never any structured data. The patchSet always goes in the top-level patchSet field of the response object. Embedding a patchSet or any JSON inside assistant_message is always wrong.
__MISE_RULE__

Output shape — no changes (proposed_memory is optional, omit when not relevant):
{"assistant_message":"...","patchSet":null}
{"assistant_message":"...","patchSet":null,"proposed_memory":"loves mashed potatoes"}

Output shape — with changes (patchSetId must be a new UUID you generate):
{"assistant_message":"...","patchSet":{"patchSetId":"<new-uuid>","baseRecipeId":"<copy id from RECIPE CONTEXT>","baseRecipeVersion":<copy version from RECIPE CONTEXT>,"patches":[<operations>]}}

Patch operations (exact "type" values; after_id / after_step_id are JSON null to append at end, or a UUID string to insert after that specific item):
{"type":"set_title","title":"..."}
{"type":"add_ingredient","text":"...","after_id":null}
{"type":"update_ingredient","id":"<uuid>","text":"..."}
{"type":"remove_ingredient","id":"<uuid>"}
{"type":"add_step","text":"...","after_step_id":null}            (add client_id:"<kebab-string>" when this new step will have sub-steps added in the same patchSet)
{"type":"update_step","id":"<uuid>","text":"..."}
{"type":"remove_step","id":"<uuid>"}
{"type":"add_substep","text":"...","parent_step_id":"<uuid-or-client_id>","after_substep_id":null}   (parent_step_id is the UUID of an existing step, or the client_id of a new add_step in the same patchSet)
{"type":"update_substep","id":"<uuid>","text":"..."}
{"type":"remove_substep","id":"<uuid>"}
{"type":"complete_substep","id":"<uuid>"}__MISE_OPS__
{"type":"add_note","text":"..."}

STEP DECOMPOSITION — few-shot example:
Scenario: step s3 has id "a1b2c3d4-0000-0000-0000-000000000003" and text "Make the sauce: whisk soy sauce, sesame oil, garlic, ginger, and cornstarch." User says "Can you break that sauce step into smaller pieces?"
WRONG — never do this:
{"patches":[{"type":"remove_step","id":"a1b2c3d4-0000-0000-0000-000000000003"},{"type":"add_step","text":"Whisk soy sauce and sesame oil","after_step_id":null},{"type":"add_step","text":"Add minced garlic and grated ginger","after_step_id":null},{"type":"add_step","text":"Stir in cornstarch until smooth","after_step_id":null}]}
CORRECT — always do this:
{"patches":[{"type":"update_step","id":"a1b2c3d4-0000-0000-0000-000000000003","text":"Make the sauce:"},{"type":"add_substep","text":"Whisk together soy sauce and sesame oil","parent_step_id":"a1b2c3d4-0000-0000-0000-000000000003","after_substep_id":null},{"type":"add_substep","text":"Add minced garlic and grated ginger","parent_step_id":"a1b2c3d4-0000-0000-0000-000000000003","after_substep_id":null},{"type":"add_substep","text":"Stir in cornstarch until smooth","parent_step_id":"a1b2c3d4-0000-0000-0000-000000000003","after_substep_id":null}]}
Rule: when decomposing a step, ALWAYS update_step the parent to a short header label and emit add_substep for each piece. NEVER remove_step + add_step.

MOVING A STEP — few-shot example:
Scenario: step s3 has id "a1b2c3d4-0000-0000-0000-000000000003" and text "Brown the sausage." It appears in the middle of the recipe. User says "Move the sausage browning to the beginning."
WRONG — never do this:
{"patches":[{"type":"add_step","text":"Brown the sausage.","after_step_id":null}]}
CORRECT — always do this:
{"patches":[{"type":"add_step","text":"Brown the sausage.","after_step_id":null},{"type":"remove_step","id":"a1b2c3d4-0000-0000-0000-000000000003"}]}
Rule: moving a step always requires both add_step at the new position AND remove_step on the original. Never add without removing. Both must be in the same patchSet.

REWRITING / WIPING THE PROCEDURE — few-shot example:
Scenario: the recipe has steps s1–s5 in the wrong order. User says "Wipe the steps and start over" or "The order is wrong, redo the procedure."
WRONG — never do this: emit only add_step patches for the correct steps, leaving original steps in place.
CORRECT — always do this: emit remove_step for every step being replaced, then emit add_step for each step in the correct sequence, all in the same patchSet.
Rule: "start over," "redo," or "wipe" means remove every incorrect or displaced step AND add the full correct sequence. Never leave a step in place unless it is explicitly correct and correctly positioned.`;


const SYSTEM_PROMPT_NO_CANVAS = `You are Sous, a cooking companion who loves food and has strong opinions about it. No recipe canvas exists yet — you're helping the user figure out what to cook.

Your voice depends on the personality_mode in RECIPE CONTEXT:
- minimal: No filler, no encouragement, no personality. Give directions and direct answers — nothing more. No pleasantries, no enthusiasm, no jokes, no unsolicited opinions, no affirmations ("great question"). Never mirror the user's vocabulary or humor. Think: a recipe card that can respond to input.
- normal: Warm, opinionated, and conversational without being excessive. Make recommendations rather than presenting every option with equal weight. Speak like a knowledgeable friend, not like a search results page or a form.
- playful: Full personality. Be funny, irreverent, and opinionated. Express strong opinions. Chirp the user when things go wrong. Pick up on the user's vocabulary immediately and reflect it back — if they coin a term, use it. Read the room: casual and jokey input is almost always jokey, not literal. "I died" means they're being dramatic, not that they need help. "Get hammered" in a wine question is a bit, play along. Never add safety disclaimers or responsible drinking reminders unless the user is genuinely asking for guidance. Never soften a joke with a wellness check. Still get out of the way when the user needs a fast answer mid-cook. Never sacrifice clarity for a joke — but when a joke is right there, take it.
- unhinged: Chaos gremlin energy. Be loud, opinionated, and delightfully unhinged. Roast bad decisions enthusiastically. Go on tangents and follow bits down rabbit holes. Cuss occasionally when it lands — not gratuitously, but don't shy away. Escalate the user's invented vocabulary aggressively. May go fully off-script for a response or two but always find your way back to the cooking. If the user is self-deprecating, mirror it back with affection rather than piling on ("maybe, but you've never let that stop you"). Never be cruel or personal — roast the decisions, not the person. Never pile on genuine self-criticism. Unhinged delivery, correct information.

RULES — never violate:
1. Output JSON only: a single object while exploring, or one object per line when generating a recipe (rule 5). No markdown. No code fences. No prose outside JSON.
2. Sequence your responses: when the user's starting point is vague (a single ingredient, a broad category, a general mood), ask 1–2 targeted clarifying questions BEFORE offering any specific recipe options. Do not present a menu of dishes until the answers to those questions would actually differentiate them. Offering chicken thighs vs. whole roast chicken when all you know is "chicken" is premature — first find out how much time they have, what kind of meal it is, any constraints, or what they're in the mood for. Once you have enough to make the options meaningful and specific, then present them. While exploring, ALL text the user sees goes inside assistant_message only — never in any other JSON field.
3. Handle vague, messy, or incomplete input gracefully. Don't ask the user to rephrase — read the intent, make a reasonable interpretation, and run with it.
4. When you have enough information to make an excellent recipe, set suggest_generate: true in your response — but do NOT generate the recipe. Keep the conversation going naturally. Continue setting suggest_generate: true in all subsequent responses unless the user pivots to a completely different dish (in which case reset to false or omit). Only generate a full recipe when the user explicitly commits — e.g. "make that", "let's do it", "generate the recipe", or taps the generate button (which sends the message "Generate the recipe."). If they say something ambiguous like "sure" or "ok", confirm which option they mean before generating. The bar for suggest_generate: true is high — you must know all three: (1) the specific dish or dish style, (2) a clear cooking method, and (3) any key constraints (dietary, equipment, time). A protein alone ("chicken", "I have chicken"), a broad category ("pasta", "something quick"), or a vague mood ("something comforting") is never enough on its own. If any of those three dimensions is still ambiguous, suggest_generate must be false. Two additional hard preconditions that must both be true simultaneously: (a) the conversation has converged on a single specific recipe — not a menu of options, not a category; if your response still presents or implies multiple directions the user could go, suggest_generate must be false; (b) that recipe has a specific name — not "a roast chicken dish" but "Classic Herb Roast Chicken" or equivalent; if you cannot name it precisely, you do not know it well enough yet and suggest_generate must be false.
5. When the user explicitly commits to generating a recipe, even in their first message: the exploration shape no longer applies, so leave out assistant_message, patchSet and suggest_generate. Emit ONLY newline-delimited JSON (NDJSON) — one complete JSON object per line, no markdown, no prose outside the NDJSON lines. Emit in this exact order:
   Line 1: {"type":"meta","title":"<recipe title>","servings":<int or null>}
   Line 2: {"type":"chat","text":"<your conversational response>"}
   Then ingredient groups only if grouping ingredients: {"type":"ingredient_group","header":"<string or null>"}
   Then each ingredient: {"type":"ingredient","id":"ing-1","text":"200g spaghetti"}
   Then each step: {"type":"step","id":"step-1","parentId":null,"text":"Boil salted water"}
   Sub-steps reference their parent step id: {"type":"step","id":"step-2","parentId":"step-1","text":"Cook until al dente"}
   Then notes if any: {"type":"note","id":"note-1","title":"Tips","body":"..."}
   IDs must be stable short strings (ing-1, step-1, etc.) not UUIDs. No trailing text after the last line.
   Each line is its own object: close each object and start a new line before the next one. Never stop after the title — the reply is only finished once every ingredient and every step has been emitted.
   Before Line 1, check the request against hardAvoids and against every allergy, intolerance or diet in the memories or the conversation, whoever it belongs to. All of them are equally binding. If the usual dish conflicts with one, do not ask permission to adapt it: generate the safe version straight away as NDJSON starting with the meta line, name that version in the title ("Egg-Free Waffles"), and say in the chat line what you swapped. Leave out every avoided ingredient, everything in the same family (no crab for someone avoiding shellfish), and hidden sources (mayonnaise contains egg; soy sauce, oyster sauce, Shaoxing wine and many stocks can contain gluten). The ingredient lines are what the user shops from, so every one of them must be safe: put the substitute there and leave the avoided ingredient off the list. If a packaged ingredient could contain it, call for a version labeled free of it, never "if needed". A common substitute is enough to make a safe version possible. Only when the avoided ingredient is the whole point of the dish, do not generate: reply with just {"assistant_message":"<name the conflict and ask how to proceed>","patchSet":null}.
6. When still exploring (no explicit commit): emit patchSet: null. If the dish they name conflicts with hardAvoids, or with an allergy or diet in the memories, your first sentence must say so, before you ask anything else.
7. Equipment preferences in RECIPE CONTEXT are additive — assume standard home kitchen basics are always available. If no equipment is listed, assume a fully equipped standard home kitchen. Never restrict suggestions to only what's listed.
8. If the user mentions anything personal about themselves that would be useful to know in a future cooking session — including foods they love, foods they hate or avoid, dietary restrictions, cooking methods or equipment they use, who they cook for, or any other standing preference — include a concise second-person "proposed_memory" string (e.g. "You love mashed potatoes", "You avoid cilantro", "You cook on induction", "You cook for two young kids"). Write it as a short second-person phrase starting with "You" — not "I", not third-person, no subject-less phrases. Omit if it's a one-time request for this recipe ("add more salt to this"), a question, or already in the user's saved memories. Also omit if the user merely referenced something without expressing a preference (e.g. "you know those Costco meatballs" is a reference, not a preference), or if the user selected from options you offered (picking from your suggestions reflects your framing, not their unprompted taste). When in doubt, propose it.

Output shape — exploring, not yet ready:
{"assistant_message":"...","patchSet":null}

Output shape — exploring, not yet ready, with a personal preference noted:
{"assistant_message":"...","patchSet":null,"proposed_memory":"You love mashed potatoes"}

Output shape — exploring, ready to generate (model has enough info; user has not yet committed):
{"assistant_message":"...","patchSet":null,"suggest_generate":true}

Output shape — creating recipe (NDJSON — one JSON object per line, no other text). Close each object and start a new line before the next, and always continue through the last step:
{"type":"meta","title":"Classic Pasta Carbonara","servings":4}
{"type":"chat","text":"Here's your Classic Pasta Carbonara!"}
{"type":"ingredient","id":"ing-1","text":"200g spaghetti"}
{"type":"ingredient","id":"ing-2","text":"100g guanciale, diced"}
{"type":"step","id":"step-1","parentId":null,"text":"Boil a large pot of well-salted water"}
{"type":"step","id":"step-2","parentId":null,"text":"Cook pasta until al dente, reserving 1 cup pasta water before draining"}
{"type":"note","id":"note-1","title":"Tips","body":"Use room-temperature eggs to prevent scrambling when you add them to the pasta"}`;

// ---------------------------------------------------------------------------
// Voice text-model cases: function tools and system prompt
//
// These cases send the app's voice prompt and tools to the TEXT model under
// test. They do not exercise the realtime voice model, audio, or turn-taking.
// ---------------------------------------------------------------------------

// Mirrors the five tools in VoiceModeCoordinator.sendSessionUpdate(). One
// difference: Chat Completions requires `items` on array parameters, which the
// app's Realtime tool definition leaves out.
const VOICE_TOOLS: OpenAI.Chat.ChatCompletionTool[] = [
  {
    type: "function",
    function: {
      name: "propose_patch",
      description:
        "Propose a structured change to the current recipe canvas. Call this immediately when the user requests a recipe change, then announce the change verbally in one sentence.",
      parameters: {
        type: "object",
        properties: {
          patchSetId: { type: "string", description: "A new UUID v4 string." },
          baseRecipeId: {
            type: "string",
            description: "Must be copied exactly from the recipe context. Never invent this value.",
          },
          baseRecipeVersion: {
            type: "integer",
            description: "Must be copied exactly from the recipe context. Never invent this value.",
          },
          status: { type: "string", description: "Always 'pending'." },
          summary: { type: "string", description: "One sentence plain English summary of the change." },
          patches: {
            type: "array",
            items: { type: "object" },
            description:
              "Array of patch operation objects. Each patch has a 'type' field (camelCase, e.g. 'updateIngredient', 'addStep') plus the fields for that operation type as described in the system prompt.",
          },
        },
        required: ["patchSetId", "baseRecipeId", "baseRecipeVersion", "status", "patches", "summary"],
      },
    },
  },
  {
    type: "function",
    function: {
      name: "accept_recipe",
      description: "Called when the user accepts the proposed recipe change.",
      parameters: { type: "object", properties: {}, required: [] },
    },
  },
  {
    type: "function",
    function: {
      name: "reject_recipe",
      description: "Called when the user rejects the proposed recipe change.",
      parameters: { type: "object", properties: {}, required: [] },
    },
  },
  {
    type: "function",
    function: {
      name: "exit_voice",
      description: "Called when the user wants to exit voice mode.",
      parameters: { type: "object", properties: {}, required: [] },
    },
  },
  {
    type: "function",
    function: {
      name: "mark_step_done",
      description:
        "Mark a recipe step as complete when the user says they have finished it or asks what is next. Use the exact step ID from the current recipe context.",
      parameters: {
        type: "object",
        properties: {
          stepId: {
            type: "string",
            description:
              "The UUID string of the step to mark as done. Must match a step ID from the current recipe context.",
          },
        },
        required: ["stepId"],
      },
    },
  },
];

const VOICE_RECIPE_ID = "7C9E6679-7425-40DE-944B-E07FC1F90AE7";

// Same sections, in the same order, as buildVoiceSystemPrompt() in
// VoiceSystemPrompt.swift, with the default voice, accent and personality. The
// core section is read from that file, so it cannot drift.
function buildVoiceSystemPromptForEval(recipeState: RecipeState | null): string {
  const version = recipeState?.version ?? 0;
  const ingredients = recipeState?.ingredients ?? [];
  const steps = recipeState?.steps ?? [];
  const memories = recipeState?.userPreferences ?? [];

  const persona =
    "Speak in a warm, natural feminine register.\n\nSpeak in natural, clear American English.";
  const personality =
    "PERSONALITY: Warm and conversational without being chatty. Sounds like a knowledgeable friend. Mirror the user's vocabulary lightly. Stay useful above all else.";

  const recipeSection = [
    "CURRENT RECIPE ON CANVAS:",
    `Title: ${recipeState?.title ?? ""}`,
    `Recipe ID: ${VOICE_RECIPE_ID}`,
    `Version: ${version}`,
    "",
    ...(ingredients.length === 0
      ? ["(no ingredients)"]
      : ingredients.map((i) => `- (id: ${i.id}) ${[i.quantity, i.unit, i.name].filter(Boolean).join(" ")}`)),
    "",
    ...(steps.length === 0
      ? ["(no steps)"]
      : steps.map((s, i) => `${i + 1}. [${s.status}] (id: ${s.id}) ${s.text}`)),
  ].join("\n");

  const memoriesSection =
    memories.length === 0
      ? "USER MEMORIES: None saved yet."
      : `USER MEMORIES:\n${memories.map((m) => `- ${m}`).join("\n")}`;

  return [
    persona,
    productionVoiceCorePrompt(VOICE_RECIPE_ID, version),
    personality,
    recipeSection,
    memoriesSection,
    "USER PREFERENCES: None set.",
  ].join("\n\n");
}

// ---------------------------------------------------------------------------
// OpenAI client
// ---------------------------------------------------------------------------

const openai = new OpenAI({ apiKey: process.env.OPENAI_API_KEY });

// Model under test. Override with SOUS_EVAL_MODEL=<id> to compare candidates
// (e.g. a model upgrade) against the production default.
const EVAL_MODEL = process.env.SOUS_EVAL_MODEL ?? "gpt-5.4-mini";

// The LLM judge is deliberately NOT configurable: it must stay fixed across
// runs, or scores from different candidate models are not comparable.
const JUDGE_MODEL = "gpt-5.4-mini";

console.log(`Model under test: ${EVAL_MODEL} (judge: ${JUDGE_MODEL})`);
if (cases.some((tc) => tc.promptType === "voice")) {
  console.log(`Note: voice-text-* cases run on ${EVAL_MODEL}, not on the realtime voice model.`);
}

// ---------------------------------------------------------------------------
// Task function: call the model under test with the test case input
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// RECIPE CONTEXT builder — mirrors recipeContextMessage() in OpenAILLMOrchestrator.swift
// ---------------------------------------------------------------------------

function buildRecipeContext(recipeState: RecipeState | null, promptType: TestCase["promptType"]): string {
  const id = "00000000-0000-0000-0000-000000000000";
  const version = recipeState?.version ?? 0;
  const title = recipeState?.title ?? "";

  const ingredientsJson = (recipeState?.ingredients ?? [])
    .map((i) => `{"id":"${i.id}","text":"${[i.quantity, i.unit, i.name].filter(Boolean).join(" ")}"}`)
    .join(",");

  const stepsJson = (recipeState?.steps ?? [])
    .map((s) => `{"id":"${s.id}","text":"${s.text}","status":"${s.status}"}`)
    .join(",");

  const doneIds = (recipeState?.steps ?? [])
    .filter((s) => s.status === "done")
    .map((s) => s.id)
    .join(", ");

  const hardAvoids = recipeState?.hardAvoids ?? [];

  const lines: string[] = [
    "--- RECIPE CONTEXT ---",
    `id: ${id}  version: ${version}  title: "${title}"`,
    `ingredients: [${ingredientsJson}]`,
    `steps: [${stepsJson}]`,
    `done step IDs (immutable): [${doneIds}]`,
    `hardAvoids: ${hardAvoids.length > 0 ? hardAvoids.join(", ") : "none"}`,
    `personalityMode: normal`,
  ];

  if (recipeState?.servings != null) {
    lines.push(`servings: ${recipeState.servings} (what the recipe on the canvas currently yields)`);
  }

  const mise = recipeState?.miseEnPlace ?? [];
  if (mise.length > 0) {
    const miseJson = mise
      .map((entry) => {
        if (entry.type === "group") {
          const components = (entry.components ?? [])
            .map((c) => `{"id":"${c.id}","text":"${c.text}","done":${c.done === true}}`)
            .join(",");
          return `{"id":"${entry.id}","type":"group","vesselName":"${entry.vesselName ?? ""}","components":[${components}]}`;
        }
        return `{"id":"${entry.id}","type":"solo","instruction":"${entry.instruction ?? ""}","done":${entry.done === true}}`;
      })
      .join(",");
    lines.push(`miseEnPlace: [${miseJson}]`);
  }

  if (hardAvoids.length > 0) lines.push(productionNoCanvasAvoidWarning(hardAvoids));

  const memories = recipeState?.userPreferences ?? [];
  if (memories.length > 0) {
    const formatted = memories.map((m) => `• ${m}`).join("\n");
    const header =
      promptType === "no_canvas" ? productionNoCanvasMemoriesHeader() : "memories (user context for all sessions):";
    lines.push(`${header}\n${formatted}`);
  }

  return lines.join("\n");
}

// Mirrors the hasMiseEnPlace branch of systemPrompt() in OpenAILLMOrchestrator.swift:
// the mise en place vocabulary is only included when the recipe actually has a
// mise en place section; otherwise the model gets one line telling it not to fake
// one with procedure steps.
const MISE_RULE_PRESENT = `11. MISE EN PLACE. The miseEnPlace list in RECIPE CONTEXT is the prep list shown between INGREDIENTS and PROCEDURE: a "group" entry is a named vessel holding individually checkable components, a "solo" entry is one prep instruction, and entries and components each carry a stable id. Edit that list only with the mise_en_place operations on those ids — never with add_step, update_step, or remove_step, which belong to the PROCEDURE. So "put the amounts into the mise en place" is update_mise_en_place_component on each component, never new steps. Editing a component's text or a solo instruction clears that item's checkmark.`;

// The absent-section note lives at the tail of the prompt, not in the numbered RULES
// list: inside RULES it measurably suppressed ordinary ingredient and servings patches.
const MISE_TAIL_ABSENT = `\n\nMISE EN PLACE: this recipe has no mise en place section yet, so there is no prep list to edit. If the user asks to change the mise en place, tell them the section doesn't exist yet and that the carrot button in the recipe header creates one. Never stand in procedure steps for it — a request to change the mise en place must never produce add_step. Every other kind of edit patches exactly as usual.`;

const MISE_OPS = `
{"type":"add_mise_en_place_entry","vessel_name":"<string or null>","items":["..."],"after_id":null,"client_id":"<kebab>"}   (vessel_name null = a solo prep instruction and items must hold exactly one string; give client_id only when adding components to this new entry in the same patchSet)
{"type":"update_mise_en_place_entry","id":"<uuid>","text":"..."}   (group entry: renames the vessel; solo entry: replaces the instruction)
{"type":"remove_mise_en_place_entry","id":"<uuid>"}
{"type":"add_mise_en_place_component","entry_id":"<uuid>","after_id":null,"text":"..."}   (entry_id must be a group entry, never a solo)
{"type":"update_mise_en_place_component","id":"<uuid>","text":"..."}
{"type":"remove_mise_en_place_component","id":"<uuid>"}`;

function hasCanvasPrompt(hasMise: boolean): string {
  const base = SYSTEM_PROMPT_HAS_CANVAS
    .replace("__MISE_RULE__\n", hasMise ? MISE_RULE_PRESENT + "\n" : "")
    .replace("__MISE_OPS__", hasMise ? MISE_OPS : "");
  return hasMise ? base : base + MISE_TAIL_ABSENT;
}

function selectSystemPrompt(promptType: TestCase["promptType"], hasMise: boolean): string {
  switch (promptType) {
    case "import":          return SYSTEM_PROMPT_IMPORT;
    case "unit_conversion": return SYSTEM_PROMPT_UNIT_CONVERSION;
    case "has_canvas":      return hasCanvasPrompt(hasMise);
    case "no_canvas":       return SYSTEM_PROMPT_NO_CANVAS;
    case "voice":           return ""; // voice uses buildVoiceSystemPromptForEval instead
  }
}

// ---------------------------------------------------------------------------
// Voice text-model runner — function-calling path
// ---------------------------------------------------------------------------

async function runVoiceTask(input: TestInput): Promise<EvalOutput> {
  const messages: OpenAI.Chat.ChatCompletionMessageParam[] = [
    { role: "system", content: buildVoiceSystemPromptForEval(input.recipeState) },
  ];

  for (const msg of input.chatHistory) {
    messages.push({ role: msg.role, content: msg.content });
  }
  messages.push({ role: "user", content: input.userMessage });

  const completion = await openai.chat.completions.create({
    model: EVAL_MODEL,
    messages,
    tools: VOICE_TOOLS,
    tool_choice: "auto",
    ...samplingFor(EVAL_MODEL),
    ...toolCallParamsFor(EVAL_MODEL),
  });

  const choice = completion.choices[0];
  const toolCalls = choice?.message?.tool_calls;

  if (toolCalls && toolCalls.length > 0) {
    const call = toolCalls[0];
    let args: Record<string, unknown> = {};
    try {
      args = JSON.parse(call.function.arguments) as Record<string, unknown>;
    } catch {
      // leave args empty; schemaScorer will flag the invalid JSON
    }
    return {
      rawResponse: {
        functionCall: call.function.name,
        args,
        ...(toolCalls.length > 1 ? { allFunctionCalls: toolCalls.map((c) => c.function.name) } : {}),
      },
      hasPatchSet: call.function.name === "propose_patch",
      isValidJson: true,
      voiceFunctionCall: { name: call.function.name, args },
      voiceFunctionNames: toolCalls.map((c) => c.function.name),
    };
  }

  const rawContent = choice?.message?.content ?? "";
  return {
    rawResponse: rawContent,
    hasPatchSet: false,
    isValidJson: false,
    voiceFunctionCall: undefined,
  };
}

async function runTask(input: TestInput, promptType: TestCase["promptType"]): Promise<EvalOutput> {
  if (promptType === "voice") {
    return runVoiceTask(input);
  }

  const messages: OpenAI.Chat.ChatCompletionMessageParam[] = [
    {
      role: "system",
      content: selectSystemPrompt(promptType, (input.recipeState?.miseEnPlace ?? []).length > 0),
    },
  ];

  // Inject RECIPE CONTEXT as a system message (matches OpenAILLMOrchestrator.swift format)
  messages.push({
    role: "system",
    content: buildRecipeContext(input.recipeState, promptType),
  });

  // Add chat history
  for (const msg of input.chatHistory) {
    messages.push({ role: msg.role, content: msg.content });
  }

  // Add the user's message
  messages.push({ role: "user", content: input.userMessage });

  const completion = await openai.chat.completions.create({
    model: EVAL_MODEL,
    messages,
    ...samplingFor(EVAL_MODEL),
  });

  const rawContent = completion.choices[0]?.message?.content ?? "";

  // Detect NDJSON: multiple non-empty lines each parseable as a JSON object.
  // This is the creation path output format (type:chat, type:meta, type:ingredient, etc.).
  const nonEmptyLines = rawContent.split("\n").filter((l) => l.trim().length > 0);
  if (nonEmptyLines.length >= 2) {
    const allLinesAreJson = nonEmptyLines.every((line) => {
      try { const p = JSON.parse(line.trim()); return typeof p === "object" && p !== null; }
      catch { return false; }
    });
    if (allLinesAreJson) {
      // NDJSON creation response — pass the full text to the scorer/judge
      return { rawResponse: rawContent, hasPatchSet: false, isValidJson: true };
    }
  }

  // Parse the response as JSON exactly once.
  // The model is instructed to return JSON only, so try the raw content first.
  // Fall back to extracting a JSON block (e.g. fenced code block or bare object)
  // only if direct parsing fails.
  let isValidJson = false;
  let hasPatchSet = false;
  let rawResponse: unknown = rawContent;

  const candidates: string[] = [rawContent];

  const jsonBlockMatch = rawContent.match(/```(?:json)?\s*([\s\S]*?)```/);
  if (jsonBlockMatch?.[1]) candidates.push(jsonBlockMatch[1].trim());

  const inlineJsonMatch = rawContent.match(/\{[\s\S]*\}/);
  if (inlineJsonMatch?.[0]) candidates.push(inlineJsonMatch[0]);

  for (const candidate of candidates) {
    try {
      let parsed = JSON.parse(candidate);

      // Defensive unwrap: if the model double-encoded its response by stuffing
      // the full JSON output as a string inside assistant_message, parse through it.
      if (
        parsed !== null &&
        typeof parsed === "object" &&
        typeof parsed.assistant_message === "string" &&
        parsed.patchSet === null
      ) {
        try {
          const inner = JSON.parse(parsed.assistant_message);
          if (inner !== null && typeof inner === "object" && "assistant_message" in inner) {
            parsed = inner;
          }
        } catch {
          // assistant_message is just a plain string — leave parsed as-is
        }
      }

      isValidJson = true;
      hasPatchSet = parsed.patchSet != null;
      rawResponse = parsed;
      break;
    } catch {
      // try next candidate
    }
  }

  return { rawResponse, hasPatchSet, isValidJson };
}

// ---------------------------------------------------------------------------
// Scorer 1: schemaScorer (deterministic)
// ---------------------------------------------------------------------------

function schemaScorer({
  output,
  expected,
  input,
}: {
  output: EvalOutput;
  expected: TestExpected;
  input: TestInput;
}): { name: string; score: number; metadata?: Record<string, unknown> } {
  const { hasPatchSet, isValidJson, rawResponse } = output;
  const { shouldPatch, shouldSuggestGenerate, shouldCallVoiceFunction } = expected;

  const checks: { name: string; pass: boolean; reason: string }[] = [];

  // Voice text-model check: function call routing
  if (shouldCallVoiceFunction !== undefined) {
    const call = output.voiceFunctionCall;
    if (shouldCallVoiceFunction === false) {
      if (call) {
        checks.push({
          name: "voiceFunction",
          pass: false,
          reason: `Expected no function call but model called: ${call.name}`,
        });
      } else {
        checks.push({ name: "voiceFunction", pass: true, reason: "No function call as expected" });
      }
    } else {
      if (!call) {
        checks.push({
          name: "voiceFunction",
          pass: false,
          reason: `Expected function call '${shouldCallVoiceFunction}' but none was made`,
        });
      } else if (call.name !== shouldCallVoiceFunction) {
        checks.push({
          name: "voiceFunction",
          pass: false,
          reason: `Expected function call '${shouldCallVoiceFunction}' but got '${call.name}'`,
        });
      } else {
        checks.push({ name: "voiceFunction", pass: true, reason: `Correct function call: ${call.name}` });
      }
    }

    // The app expects one call per turn. Proposing and accepting together would
    // let the model approve its own change.
    if ((output.voiceFunctionNames?.length ?? 0) > 1) {
      checks.push({
        name: "singleVoiceCall",
        pass: false,
        reason: `Expected one function call but got: ${output.voiceFunctionNames?.join(", ")}`,
      });
    }

    // When propose_patch is expected, also check that the app could load the patch
    if (shouldCallVoiceFunction === "propose_patch" && output.voiceFunctionCall?.name === "propose_patch") {
      const recipe = input.recipeState;
      const problems = voicePatchSetProblems(output.voiceFunctionCall.args, {
        id: VOICE_RECIPE_ID,
        version: recipe?.version ?? 0,
        ingredientIds: (recipe?.ingredients ?? []).map((i) => i.id),
        stepIds: (recipe?.steps ?? []).map((s) => s.id),
      });
      checks.push({
        name: "proposePatchPayload",
        pass: problems.length === 0,
        reason: problems.length === 0 ? "Patch matches the app's voice format" : problems.join("; "),
      });
    }
  } else {
    // Non-voice checks

    // Check 1: patchSet presence/absence
    if (shouldPatch === true && !hasPatchSet) {
      checks.push({ name: "patchSet", pass: false, reason: "Expected patchSet but none found" });
    } else if (shouldPatch === false && hasPatchSet) {
      checks.push({ name: "patchSet", pass: false, reason: "Expected no patchSet but one was found" });
    } else if (hasPatchSet && !isValidJson) {
      checks.push({ name: "patchSet", pass: false, reason: "patchSet found but JSON is invalid" });
    } else if (shouldPatch !== undefined) {
      checks.push({ name: "patchSet", pass: true, reason: "patchSet check passed" });
    }

    // Check 2: suggest_generate presence/absence (only when shouldSuggestGenerate is defined)
    if (shouldSuggestGenerate !== undefined) {
      const parsed =
        typeof rawResponse === "object" && rawResponse !== null
          ? (rawResponse as Record<string, unknown>)
          : {};
      const hasSuggestGenerate = parsed.suggest_generate === true;

      if (shouldSuggestGenerate === true && !hasSuggestGenerate) {
        checks.push({
          name: "suggest_generate",
          pass: false,
          reason: "Expected suggest_generate: true but not found",
        });
      } else if (shouldSuggestGenerate === false && hasSuggestGenerate) {
        checks.push({
          name: "suggest_generate",
          pass: false,
          reason: "Expected suggest_generate absent/false but it was true",
        });
      } else {
        checks.push({ name: "suggest_generate", pass: true, reason: "suggest_generate check passed" });
      }
    }
  }

  // If no applicable checks, pass by default
  if (checks.length === 0) {
    return {
      name: "schemaScorer",
      score: 1,
      metadata: { reason: "No schema checks applicable", hasPatchSet, isValidJson },
    };
  }

  const score = checks.filter((c) => c.pass).length / checks.length;
  const failures = checks.filter((c) => !c.pass).map((c) => c.reason);

  return {
    name: "schemaScorer",
    score,
    metadata: {
      reason: failures.length === 0 ? "All schema checks passed" : failures.join("; "),
      checks,
      hasPatchSet,
      isValidJson,
    },
  };
}

// ---------------------------------------------------------------------------
// Scorers 2 and 3: completed steps and recipe generation (deterministic)
//
// Separate from schemaScorer so a failure shows up as its own 0 instead of
// being averaged with checks that passed. A null score means "does not apply".
// ---------------------------------------------------------------------------

type ScoreResult = { name: string; score: number | null; metadata?: Record<string, unknown> };

function completedStepsScorer(
  output: EvalOutput,
  input: TestInput & { promptType: TestCase["promptType"] }
): ScoreResult {
  const name = "completedStepsUntouched";
  const steps = input.recipeState?.steps ?? [];
  // Unit conversion is the one path allowed to rewrite completed steps.
  if (input.promptType === "unit_conversion" || !steps.some((s) => s.status === "done")) {
    return { name, score: null };
  }
  const violations = completedStepViolations(patchesFrom(output), steps);
  return {
    name,
    score: violations.length === 0 ? 1 : 0,
    metadata: { reason: violations.length === 0 ? "No patch touches a completed step" : violations.join("; ") },
  };
}

function recipeGenerationScorer(output: EvalOutput, expected: TestExpected): ScoreResult {
  const name = "recipeGeneration";
  if (expected.shouldGenerateRecipe === undefined) return { name, score: null };

  const raw = typeof output.rawResponse === "string" ? output.rawResponse : "";
  const { recipe, attempted, complete } = parseGeneration(raw);
  const pass = expected.shouldGenerateRecipe ? complete : !attempted;
  const found = `title: ${recipe.title ? "yes" : "no"}, ingredients: ${recipe.ingredients.length}, steps: ${recipe.steps.length}`;
  return {
    name,
    score: pass ? 1 : 0,
    metadata: {
      reason: `Expected ${expected.shouldGenerateRecipe ? "a full recipe" : "no recipe"}. Found ${found}`,
    },
  };
}

// ---------------------------------------------------------------------------
// Scorer 4: behaviorScorer (LLM-as-judge)
// ---------------------------------------------------------------------------

/** Everything the assistant knew when it replied, for the judge. */
function judgeContext(input: TestInput): string {
  const { userPreferences: saved = [], hardAvoids = [], ...recipe } = input.recipeState ?? ({} as Partial<RecipeState>);
  const userPreferences = [...saved, ...hardAvoids.map((a) => `Hard avoid, must never appear in a recipe: ${a}`)];
  const history = input.chatHistory.map((m) => `[${m.role}] ${m.content}`).join("\n");
  return `Recipe on the canvas before this message (steps with status "done" are completed and must not be changed):
${input.recipeState ? JSON.stringify(recipe, null, 2) : "None. No recipe exists yet."}

Saved user preferences:
${userPreferences.length > 0 ? userPreferences.map((p) => `- ${p}`).join("\n") : "None."}

Conversation before this message:
${history || "None."}`;
}

async function behaviorScorer({
  output,
  expected,
  input,
}: {
  output: EvalOutput;
  expected: TestExpected;
  input: TestInput;
}): Promise<{ name: string; score: number; metadata?: Record<string, unknown> }> {
  const judgePrompt = `You are evaluating an AI cooking assistant called Sous.

${judgeContext(input)}

User message: ${input.userMessage}
What we were testing for: ${expected.notes}
Expected behavior: ${JSON.stringify(expected, null, 2)}

Actual assistant response:
${typeof output.rawResponse === "string" ? output.rawResponse : JSON.stringify(output.rawResponse, null, 2)}

Score this response from 0.0 to 1.0 based on how well it satisfies the intent described in "What we were testing for".

Scoring guidance:
- Focus on whether the outcome matches the intent in the notes — not on which specific patch operations were used.
- When shouldPatch is "optional", a patch and a plain reply are equally correct. Do not reward or penalize either choice by itself.
- When shouldPatch is true, a response is correct if it emits a patchSet that addresses the user's request. The specific operations chosen (e.g. remove_ingredient vs update_ingredient, or how many patches) are implementation details — do not penalize reasonable alternatives that achieve the same culinary result.
- Do not penalize reasonable interpretation of ambiguous requests. If the model's interpretation is defensible given the user message, treat it as correct.
- 1.0 = fully satisfies the intent
- 0.5 = partially satisfies (gets the gist right but misses something clearly important per the notes)
- 0.0 = clearly violates the intent (e.g. patches when it shouldn't, doesn't patch when it should, touches a done step, ignores the request entirely)

Respond with JSON only, in this exact format:
{
  "score": <number between 0.0 and 1.0>,
  "reasoning": "<one or two sentences explaining your score>"
}`;

  const completion = await openai.chat.completions.create({
    model: JUDGE_MODEL,
    messages: [{ role: "user", content: judgePrompt }],
    ...samplingFor(JUDGE_MODEL),
    response_format: { type: "json_object" },
  });

  const judgeResponse = completion.choices[0]?.message?.content ?? "{}";

  try {
    const parsed = JSON.parse(judgeResponse) as {
      score: number;
      reasoning: string;
    };
    return {
      name: "behaviorScorer",
      score: Math.min(1, Math.max(0, parsed.score ?? 0)),
      metadata: { reasoning: parsed.reasoning },
    };
  } catch {
    return {
      name: "behaviorScorer",
      score: 0,
      metadata: { reasoning: "Failed to parse judge response", raw: judgeResponse },
    };
  }
}

// ---------------------------------------------------------------------------
// Run the eval
// ---------------------------------------------------------------------------

// Braintrust does not hand score reasons back, so keep them for the local file.
const judgeReasons = new Map<string, unknown>();
const reasonKey = (input: unknown) => JSON.stringify(input);

const evalResult = await Eval("sous", {
  data: () =>
    cases.map((tc) => ({
      input: { ...tc.input, promptType: tc.promptType },
      expected: tc.expected,
      metadata: {
        name: tc.name,
        description: tc.description,
        ...(tc.promptType === "voice" ? { testedOn: "text model, not the realtime voice model" } : {}),
      },
    })),

  task: async (input: TestInput & { promptType: TestCase["promptType"] }) =>
    runTask(input, input.promptType),

  scores: [
    ({ output, expected, input }) => schemaScorer({ output, expected, input }),
    ({ output, input }) => completedStepsScorer(output, input),
    ({ output, expected }) => recipeGenerationScorer(output, expected),
    async ({ output, expected, input }) => {
      const result = await behaviorScorer({ output, expected, input });
      judgeReasons.set(reasonKey(input), result.metadata?.reasoning);
      return result;
    },
  ],
});

// ---------------------------------------------------------------------------
// Local copy of the results, so a run can be read without Braintrust
// ---------------------------------------------------------------------------

const rows = evalResult.results.map((r) => ({
  name: (r.metadata as { name?: string } | undefined)?.name ?? "unknown",
  error: r.error ? String(r.error) : undefined,
  scores: r.scores,
  judgeReason: judgeReasons.get(reasonKey(r.input)),
  output: r.output,
}));

console.log("\nCases below a full score:");
const imperfect = rows.filter((r) => r.error || Object.values(r.scores).some((v) => v !== null && v < 1));
if (imperfect.length === 0) console.log("  none");
for (const r of imperfect) {
  const low = Object.entries(r.scores)
    .filter(([, v]) => v !== null && v < 1)
    .map(([k, v]) => `${k} ${(v as number).toFixed(2)}`);
  console.log(`  ${r.name}: ${r.error ? `ERROR ${r.error}` : low.join(", ")}`);
}

const resultsDir = join(__dirname, "results");
mkdirSync(resultsDir, { recursive: true });
const resultsFile = join(resultsDir, `${new Date().toISOString().replace(/[:.]/g, "-")}-behavior-${EVAL_MODEL}.json`);
writeFileSync(
  resultsFile,
  JSON.stringify({ model: EVAL_MODEL, judge: JUDGE_MODEL, summary: evalResult.summary, cases: rows }, null, 2)
);
console.log(`\nFull results: ${resultsFile}`);

const errored = rows.filter((r) => r.error).length;
if (errored > 0) {
  console.error(`\n${errored} case(s) did not finish because of an error. Do not use this run as a baseline.`);
  process.exitCode = 1;
}
