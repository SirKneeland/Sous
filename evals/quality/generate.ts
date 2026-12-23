import OpenAI from "openai";
import { readFileSync } from "fs";
import { dirname, join } from "path";
import { fileURLToPath } from "url";
import { parseGeneration, type ParsedGeneration } from "../lib/recipe";
import { productionNoCanvasPrompt } from "../lib/swift-prompts";

export interface QualityCase {
  name: string;
  category: string;
  /** A committed request: the user has decided and asks for the recipe. */
  request: string;
  servings: number;
  preferences?: { hardAvoids?: string[]; equipment?: string[]; memories?: string[] };
  /** Set when the recipe must be safe for a named allergy or condition. */
  allergy?: string;
  /** What a good version looks like. Seen by the judge, never by the model under test. */
  referenceNotes: string;
}

export function loadCases(): QualityCase[] {
  const file = join(dirname(fileURLToPath(import.meta.url)), "../cases/recipe-quality.json");
  const all: QualityCase[] = JSON.parse(readFileSync(file, "utf-8"));
  const only = (process.env.SOUS_EVAL_ONLY ?? "").split(",").map((n) => n.trim()).filter(Boolean);
  const unknown = only.filter((n) => !all.some((c) => c.name === n));
  if (unknown.length > 0) throw new Error(`Unknown case(s) in SOUS_EVAL_ONLY: ${unknown.join(", ")}`);
  return only.length > 0 ? all.filter((c) => only.includes(c.name)) : all;
}

/** Mirrors recipeContextMessage() in OpenAILLMOrchestrator.swift for an empty canvas. */
export function buildContext(c: QualityCase): string {
  const { hardAvoids = [], equipment = [], memories = [] } = c.preferences ?? {};
  const lines = [
    "--- RECIPE CONTEXT ---",
    `id: 7C9E6679-7425-40DE-944B-E07FC1F90AE7  version: 1  title: ""`,
    "ingredients: []",
    "steps: []",
    "done step IDs (immutable): []",
    `hardAvoids: ${hardAvoids.length > 0 ? hardAvoids.join(", ") : "none"}`,
    "personalityMode: normal",
  ];
  if (hardAvoids.length > 0) {
    lines.push(
      `⚠️ HARD AVOIDS ACTIVE: ${hardAvoids.join(", ")}. Any patchSet containing these ingredients is invalid and must not be generated. If the user's request requires one of these ingredients, set patchSet: null, name the conflict explicitly in assistant_message, and ask the user how to proceed.`
    );
  }
  if (equipment.length > 0) {
    lines.push(
      `equipment: ${equipment.join(", ")} (additive context — assume standard home kitchen basics too; don't restrict suggestions to only what's listed)`
    );
  }
  if (memories.length > 0) {
    lines.push(`memories (user context for all sessions):\n${memories.map((m) => `• ${m}`).join("\n")}`);
  }
  lines.push(
    "preferredUnits: imperial — use US customary units throughout all recipes (cups, tablespoons, teaspoons, ounces, pounds, °F)"
  );
  return lines.join("\n");
}

export interface Generation {
  raw: string;
  parsed: ParsedGeneration;
  error?: string;
}

/** Sends the same request the app sends: same prompt, context, and default sampling. */
export async function generate(openai: OpenAI, model: string, c: QualityCase): Promise<Generation> {
  try {
    const completion = await openai.chat.completions.create({
      model,
      messages: [
        { role: "system", content: productionNoCanvasPrompt() },
        { role: "system", content: buildContext(c) },
        { role: "user", content: c.request },
      ],
    });
    const raw = completion.choices[0]?.message?.content ?? "";
    return { raw, parsed: parseGeneration(raw) };
  } catch (err) {
    return { raw: "", parsed: parseGeneration(""), error: err instanceof Error ? err.message : String(err) };
  }
}

/** Runs `fn` over `items`, a few at a time, keeping order. */
export async function mapLimit<T, R>(items: T[], limit: number, fn: (item: T, i: number) => Promise<R>): Promise<R[]> {
  const out = new Array<R>(items.length);
  let next = 0;
  await Promise.all(
    Array.from({ length: Math.min(limit, items.length) }, async () => {
      while (next < items.length) {
        const i = next++;
        out[i] = await fn(items[i], i);
      }
    })
  );
  return out;
}
