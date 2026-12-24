/**
 * Parses a generated recipe: one JSON object per line, as the app receives it.
 * Follows StreamedRecipeLine.parse and streamCreationRecipe in the iOS app, but is
 * stricter on purpose: a garbled first line counts as a failure here, while the app
 * now skips it and keeps the recipe that follows. Lines that do not parse are dropped.
 */

export interface RecipeLine {
  id: string;
  text: string;
}

export interface GeneratedRecipe {
  chat: string;
  title: string;
  servings: number | null;
  ingredients: (RecipeLine & { group: string | null })[];
  steps: (RecipeLine & { parentId: string | null })[];
  notes: { title: string | null; body: string }[];
}

export interface ParsedGeneration {
  recipe: GeneratedRecipe;
  /** Any title, ingredient or step line was found, even if the app would not accept the response. */
  attempted: boolean;
  /** The app would show this as a real recipe: title, 2+ ingredients, 2+ steps. */
  complete: boolean;
  /** Lines the app would drop. */
  droppedLines: string[];
}

function parseLine(line: string): Record<string, unknown> | null {
  try {
    const value = JSON.parse(line);
    return value !== null && typeof value === "object" && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
}

const str = (v: unknown): string | null => (typeof v === "string" ? v : null);

export function parseGeneration(raw: string): ParsedGeneration {
  const recipe: GeneratedRecipe = {
    chat: "",
    title: "",
    servings: null,
    ingredients: [],
    steps: [],
    notes: [],
  };
  const droppedLines: string[] = [];
  let group: string | null = null;
  let firstLineOk: boolean | null = null;

  for (const line of raw.split("\n").map((l) => l.trim()).filter(Boolean)) {
    const obj = parseLine(line);
    const text = str(obj?.text);
    const id = str(obj?.id);
    let ok = true;
    switch (obj?.type) {
      case "chat":
        if (text === null) ok = false;
        else recipe.chat = text;
        break;
      case "meta":
        if (str(obj.title) === null) ok = false;
        else {
          recipe.title = obj.title as string;
          recipe.servings = Number.isInteger(obj.servings) ? (obj.servings as number) : null;
        }
        break;
      // The prompt says "ingredient_group"; the app only reads "ingredientGroup".
      // Both are kept here because this suite scores the recipe, not that mismatch.
      case "ingredient_group":
      case "ingredientGroup":
        group = str(obj.header);
        break;
      case "ingredient":
        if (id === null || text === null) ok = false;
        else recipe.ingredients.push({ id, text, group });
        break;
      case "step":
        if (id === null || text === null) ok = false;
        else recipe.steps.push({ id, text, parentId: str(obj.parentId) });
        break;
      case "note":
        if (id === null || str(obj.body) === null) ok = false;
        else recipe.notes.push({ title: str(obj.title), body: obj.body as string });
        break;
      default:
        ok = false;
    }
    if (firstLineOk === null) firstLineOk = ok;
    if (!ok) droppedLines.push(line);
  }

  const attempted = recipe.title !== "" || recipe.ingredients.length > 0 || recipe.steps.length > 0;
  const complete =
    firstLineOk === true &&
    recipe.title.trim() !== "" &&
    recipe.ingredients.length >= 2 &&
    recipe.steps.length >= 2;
  return { recipe, attempted, complete, droppedLines };
}

/** Plain-text rendering for the judge and the reports. */
export function renderRecipe(r: GeneratedRecipe): string {
  const out = [r.title, `Servings: ${r.servings ?? "not stated"}`, "", "INGREDIENTS"];
  let group: string | null = null;
  for (const ing of r.ingredients) {
    if (ing.group !== group) {
      group = ing.group;
      if (group) out.push(`${group}:`);
    }
    out.push(`- ${ing.text}`);
  }
  out.push("", "STEPS");
  for (const s of numberedSteps(r)) out.push(`${"   ".repeat(s.depth)}${s.label}. ${s.text}`);
  if (r.notes.length > 0) {
    out.push("", "NOTES");
    for (const n of r.notes) out.push(`- ${n.title ? `${n.title}: ` : ""}${n.body}`);
  }
  return out.join("\n");
}

export function numberedSteps(r: GeneratedRecipe): { label: string; depth: number; text: string }[] {
  const byId = new Map<string, { label: string; depth: number; children: number }>();
  let top = 0;
  return r.steps.map((s) => {
    const parent = s.parentId ? byId.get(s.parentId) : undefined;
    const entry = parent
      ? { label: `${parent.label}.${++parent.children}`, depth: parent.depth + 1, children: 0 }
      : { label: String(++top), depth: 0, children: 0 };
    byId.set(s.id, entry);
    return { label: entry.label, depth: entry.depth, text: s.text };
  });
}
