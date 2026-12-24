import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { parseGeneration, renderRecipe } from "../lib/recipe";
import {
  productionNoCanvasAvoidWarning,
  productionNoCanvasMemoriesHeader,
  productionNoCanvasPrompt,
  productionVoiceCorePrompt,
  resolveSwiftLiteral,
} from "../lib/swift-prompts";

test("prompts are read from the app's Swift source", () => {
  const p = productionNoCanvasPrompt();
  assert.match(p, /^You are Sous, a cooking companion/);
  assert.match(p, /\n {3}Line 1: \{"type":"meta"/);
  assert.match(p, /scrambling when you add them to the pasta"\}$/);
  assert.doesNotMatch(p, /\\\(|"""/);
  const v = productionVoiceCorePrompt("ABC", 7);
  assert.match(v, /baseRecipeId: "ABC"/);
  assert.match(v, /baseRecipeVersion: 7 /);
  assert.match(v, /do NOT wrap them in a JSON string/);
  assert.throws(() => resolveSwiftLiteral("x \\(newThing) y"), /Unknown interpolation/);
});

const lines = [
  { type: "chat", text: "Here you go" },
  { type: "meta", title: "Toast", servings: 2 },
  { type: "ingredient_group", header: "Base" },
  { type: "ingredient", id: "ing-1", text: "2 slices bread" },
  { type: "ingredient", id: "ing-2", text: "1 tbsp butter" },
  { type: "step", id: "step-1", parentId: null, text: "Make it" },
  { type: "step", id: "step-2", parentId: "step-1", text: "Toast the bread" },
  { type: "note", id: "note-1", title: "Tips", body: "Eat hot" },
];
const raw = lines.map((l) => JSON.stringify(l)).join("\n");

test("a full recipe parses and renders", () => {
  const g = parseGeneration(raw);
  assert.equal(g.complete, true);
  assert.equal(g.recipe.servings, 2);
  assert.match(renderRecipe(g.recipe), /Base:\n- 2 slices bread/);
  assert.match(renderRecipe(g.recipe), /1\. Make it\n {3}1\.1\. Toast the bread/);
});

test("responses the app would not show as a recipe are not complete", () => {
  const fenced = parseGeneration("```\n" + raw + "\n```");
  assert.deepEqual([fenced.complete, fenced.attempted], [false, true]);
  const partial = parseGeneration(raw.split("\n").slice(0, 4).join("\n"));
  assert.deepEqual([partial.complete, partial.attempted], [false, true]);
  const chatOnly = parseGeneration('{"assistant_message":"What are you in the mood for?","patchSet":null}');
  assert.deepEqual([chatOnly.complete, chatOnly.attempted], [false, false]);
});

test("the behavior suite's copy of the generation prompt matches the app", () => {
  const source = readFileSync(join(dirname(fileURLToPath(import.meta.url)), "../run.ts"), "utf-8");
  const copy = source.match(/const SYSTEM_PROMPT_NO_CANVAS = `([^`]*)`;/)?.[1];
  assert.equal(copy, productionNoCanvasPrompt());
});

test("the hard-avoid warning sent before a recipe exists is read from the app", () => {
  const warning = productionNoCanvasAvoidWarning(["gluten", "peanuts"]);
  assert.match(warning, /^⚠️ HARD AVOIDS ACTIVE: gluten, peanuts\. /);
  assert.match(warning, /generate the safe version/);
  assert.doesNotMatch(warning, /patchSet|ask the user/);
  assert.match(productionNoCanvasMemoriesHeader(), /^memories \(.*hard avoid\):$/);
});
