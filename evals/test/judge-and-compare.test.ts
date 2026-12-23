import assert from "node:assert/strict";
import { test } from "node:test";
import { parseGeneration } from "../lib/recipe";
import { answerKey, shufflePairs, sideBySideHtml } from "../quality/compare-doc";
import type { CaseResult } from "../quality/evaluate";
import { buildContext, loadCases } from "../quality/generate";
import { assertWeakerThanJudge, JUDGE_MODEL, parseVerdict } from "../quality/judge";

test("there are 15 distinct, committed cases covering every category", () => {
  const cases = loadCases();
  assert.equal(cases.length, 15);
  assert.equal(new Set(cases.map((c) => c.name)).size, 15);
  assert.ok(cases.every((c) => /generate the recipe\.$/i.test(c.request)));
  assert.equal(new Set(cases.map((c) => c.category)).size, 9);
});

test("the model under test never sees the reference notes", () => {
  for (const c of loadCases()) assert.ok(!buildContext(c).includes(c.referenceNotes));
});

test("models as strong as the judge are refused", () => {
  for (const m of [JUDGE_MODEL, "gpt-6.3-astra", "gpt-5.6-sol", "gpt-6.2-sol-2026-11-01"]) assert.throws(() => assertWeakerThanJudge(m));
  for (const m of ["gpt-5.4-mini", "gpt-6-luna", "gpt-6.1-terra"]) assertWeakerThanJudge(m);
});

test("an out-of-range judge score is rejected", () => {
  const ok = { reason: "r", score: 4 };
  const v = { culinary_correctness: ok, seasoning_and_proportions: ok, times_and_temperatures: ok, clarity_of_steps: ok, fit_to_request: ok, food_safety: { reason: "r", pass: true }, allergy: { reason: "r", pass: false } };
  assert.equal(parseVerdict(JSON.stringify(v)).allergy.pass, false);
  assert.throws(() => parseVerdict(JSON.stringify({ ...v, fit_to_request: { reason: "r", score: 6 } })));
});

test("the comparison hides models, randomizes sides, and the key is right", () => {
  const cases = loadCases();
  const fake = (who: string): CaseResult[] =>
    cases.map((c) => ({
      case: c, checks: [],
      generation: {
        raw: "",
        parsed: parseGeneration(
          [{ type: "meta", title: `${who} ${c.name}`, servings: 1 }, { type: "ingredient", id: "1", text: "1 <b>" }, { type: "ingredient", id: "2", text: "2" }, { type: "step", id: "1", text: "a" }, { type: "step", id: "2", text: "b" }]
            .map((l) => JSON.stringify(l)).join("\n")
        ),
      },
    }));
  const sides = new Set<number>();
  for (let run = 0; run < 5; run++) {
    const pairs = shufflePairs(fake("FIRST"), fake("SECOND"));
    pairs.forEach((p) => sides.add(p.aIs));
    const html = sideBySideHtml(pairs);
    assert.ok(!html.includes("model-one") && !html.includes("model-two") && !html.includes("<b>"  + "</li>"));
    assert.ok(html.includes("1 &lt;b&gt;"));
    const shown = [...html.matchAll(/<h3>Recipe A<\/h3><h4>(\w+) ([\w-]+)</g)].map((m) => [m[1], m[2]]);
    const key = [...answerKey(pairs, ["model-one", "model-two"]).matchAll(/^\| \d+ \| ([\w-]+) \| ([\w-]+) \|/gm)].map((m) => [m[2] === "model-one" ? "FIRST" : "SECOND", m[1]]);
    assert.equal(shown.length, 15);
    assert.deepEqual(shown, key);
  }
  assert.equal(sides.size, 2);
});
