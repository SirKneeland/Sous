/**
 * Code-based patch checks. They follow PatchValidator.swift and
 * PatchCodable.swift, and need no model.
 */

export type RawPatch = Record<string, unknown>;

export interface StepLike {
  id: string;
  status: "todo" | "done";
  children?: StepLike[];
}

/** Finds the patches in a response, for both text replies and voice function calls. */
export function patchesFrom(output: {
  rawResponse: unknown;
  voiceFunctionCall?: { name: string; args: Record<string, unknown> };
}): RawPatch[] {
  const holder = output.voiceFunctionCall
    ? output.voiceFunctionCall.args
    : (output.rawResponse as { patchSet?: { patches?: unknown } } | null)?.patchSet;
  const patches = (holder as { patches?: unknown } | null | undefined)?.patches;
  return Array.isArray(patches)
    ? patches.filter((p): p is RawPatch => p !== null && typeof p === "object")
    : [];
}

/**
 * Every completed step, including a parent whose sub-steps are all done, which
 * the app treats as completed too.
 */
export function completedStepIds(steps: StepLike[]): Set<string> {
  const done = new Set<string>();
  const visit = (s: StepLike): boolean => {
    const kids = (s.children ?? []).map(visit);
    const isDone = kids.length > 0 ? kids.every(Boolean) : s.status === "done";
    if (isDone) done.add(s.id);
    return isDone;
  };
  steps.forEach(visit);
  return done;
}

// Fields that name the step being changed. Anchors ("insert after this step")
// are deliberately absent: adding a new step after a completed one is allowed.
const TARGET_FIELDS = ["id", "step_id", "stepId", "parent_id", "parentId", "parent_step_id", "parentStepId", "subStepId"];

/** Patches that change a completed step, or add a sub-step inside one. */
export function completedStepViolations(patches: RawPatch[], steps: StepLike[]): string[] {
  const done = new Set([...completedStepIds(steps)].map((id) => id.toLowerCase()));
  const problems: string[] = [];
  for (const patch of patches) {
    for (const field of TARGET_FIELDS) {
      const value = patch[field];
      if (typeof value === "string" && done.has(value.toLowerCase())) {
        problems.push(`${String(patch.type)} targets completed step ${value} (${field})`);
      }
    }
  }
  return problems;
}

const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

// Required fields per voice patch type. "ing" / "step" must match an item in the recipe.
const VOICE_PATCHES: Record<string, Record<string, "text" | "ing" | "step">> = {
  setTitle: { title: "text" },
  addIngredient: { text: "text" },
  updateIngredient: { id: "ing", text: "text" },
  removeIngredient: { id: "ing" },
  addStep: { text: "text" },
  updateStep: { id: "step", text: "text" },
  removeStep: { id: "step" },
};

/** Problems that would make the app reject a voice propose_patch call. Empty means it would load. */
export function voicePatchSetProblems(
  args: Record<string, unknown>,
  recipe: { id: string; version: number; ingredientIds: string[]; stepIds: string[] }
): string[] {
  const problems: string[] = [];
  const same = (a: unknown, b: string) => typeof a === "string" && a.toLowerCase() === b.toLowerCase();

  if ("patchJson" in args) problems.push("uses the retired patchJson string instead of separate fields");
  if (typeof args.patchSetId !== "string" || !UUID.test(args.patchSetId)) problems.push("patchSetId is not a UUID");
  if (!same(args.baseRecipeId, recipe.id)) problems.push("baseRecipeId does not match the recipe");
  if (args.baseRecipeVersion !== recipe.version) problems.push("baseRecipeVersion does not match the recipe");
  if (args.status !== "pending") problems.push('status is not "pending"');
  if (typeof args.summary !== "string" || args.summary.trim() === "") problems.push("summary is missing");

  if (!Array.isArray(args.patches) || args.patches.length === 0) {
    problems.push("patches is missing or empty");
    return problems;
  }
  args.patches.forEach((patch: RawPatch | null, i: number) => {
    const type = String(patch?.type);
    const fields = VOICE_PATCHES[type];
    if (!patch || !fields) {
      problems.push(`patch ${i + 1}: unknown type "${type}"`);
      return;
    }
    for (const [field, kind] of Object.entries(fields)) {
      const value = patch[field];
      if (typeof value !== "string" || value.trim() === "") {
        problems.push(`patch ${i + 1} (${type}): ${field} is missing`);
      } else if (kind !== "text") {
        const ids = kind === "ing" ? recipe.ingredientIds : recipe.stepIds;
        if (!ids.some((id) => same(value, id))) problems.push(`patch ${i + 1} (${type}): ${field} is not in the recipe`);
      }
    }
    for (const field of ["afterId", "groupId", "parentId"]) {
      const value = patch[field];
      if (value != null && !(typeof value === "string" && UUID.test(value))) {
        problems.push(`patch ${i + 1} (${type}): ${field} must be a UUID or null`);
      }
    }
  });
  return problems;
}
