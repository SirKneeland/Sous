import { randomInt } from "crypto";
import { numberedSteps, type GeneratedRecipe } from "../lib/recipe";
import { averageScore, mean, type CaseResult } from "./evaluate";
import { DIMENSION_KEYS, DIMENSIONS, JUDGE_MODEL } from "./judge";

export interface Pair {
  /** Which of the two models is shown as A. */
  aIs: 0 | 1;
  results: [CaseResult, CaseResult];
}

/** Shuffles case order and flips a coin per case for which model is A. */
export function shufflePairs(first: CaseResult[], second: CaseResult[], rand: (n: number) => number = randomInt): Pair[] {
  const pairs: Pair[] = first.map((r, i) => ({ aIs: rand(2) as 0 | 1, results: [r, second[i]] }));
  for (let i = pairs.length - 1; i > 0; i--) {
    const j = rand(i + 1);
    [pairs[i], pairs[j]] = [pairs[j], pairs[i]];
  }
  return pairs;
}

const esc = (s: string) =>
  s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

function recipeHtml(r: CaseResult): string {
  // Kept generic on purpose: error text can name the model.
  if (r.generation.error) return `<p class="none">No recipe: the request failed.</p>`;
  if (!r.generation.parsed.complete) return `<p class="none">No full recipe was generated.</p>`;
  const recipe: GeneratedRecipe = r.generation.parsed.recipe;
  let group: string | null = null;
  const ingredients = recipe.ingredients
    .map((i) => {
      const header = i.group !== group && i.group ? `<li class="group">${esc(i.group)}</li>` : "";
      group = i.group;
      return `${header}<li>${esc(i.text)}</li>`;
    })
    .join("");
  const steps = numberedSteps(recipe)
    .map((s) => `<p class="step d${Math.min(s.depth, 2)}"><b>${s.label}.</b> ${esc(s.text)}</p>`)
    .join("");
  const notes = recipe.notes
    .map((n) => `<p>${n.title ? `<b>${esc(n.title)}:</b> ` : ""}${esc(n.body)}</p>`)
    .join("");
  return `<h4>${esc(recipe.title)}</h4><p class="servings">Servings: ${recipe.servings ?? "not stated"}</p>
<h5>Ingredients</h5><ul>${ingredients}</ul><h5>Steps</h5>${steps}${notes ? `<h5>Notes</h5>${notes}` : ""}`;
}

/** The blind document. Must never contain a model name, a score, or anything ordered by model. */
export function sideBySideHtml(pairs: Pair[]): string {
  const sections = pairs
    .map((p, i) => {
      const c = p.results[0].case;
      const [a, b] = [p.results[p.aIs], p.results[1 - p.aIs]];
      const known = [
        ...(c.preferences?.hardAvoids?.length ? [`Avoids: ${c.preferences.hardAvoids.join(", ")}`] : []),
        ...(c.preferences?.memories ?? []),
      ];
      return `<section><h2>${i + 1}. ${esc(c.category[0].toUpperCase() + c.category.slice(1))}</h2>
<p class="request">“${esc(c.request)}”</p>${known.length ? `<p class="known">Saved about this user: ${esc(known.join(". "))}</p>` : ""}
<div class="pair"><article><h3>Recipe A</h3>${recipeHtml(a)}</article><article><h3>Recipe B</h3>${recipeHtml(b)}</article></div>
<p class="pick">Better recipe: &#9744; A &nbsp; &#9744; B &nbsp; &#9744; Tie</p></section>`;
    })
    .join("\n");
  return `<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Recipe comparison</title><style>
body{font:16px/1.5 Georgia,serif;color:#222;background:#fff;max-width:1200px;margin:0 auto;padding:24px}
section{border-top:2px solid #6b1f2e;margin-top:40px;padding-top:8px}
h2{color:#6b1f2e}h3{margin-top:0}h4{font-size:1.15em;margin:0}h5{font-size:1em;margin:16px 0 4px}
.request{font-size:1.1em}.known,.servings{color:#555;margin-top:0}
.pair{display:grid;grid-template-columns:1fr 1fr;gap:24px}article{border:1px solid #ccc;padding:16px;min-width:0;overflow-wrap:anywhere}
ul{padding-left:20px;margin:0}.group{list-style:none;margin-left:-20px;font-weight:bold}.step{margin:0 0 8px}.d1{margin-left:20px}.d2{margin-left:40px}
.pick{font-size:1.1em}.none{color:#a00}
@media(max-width:700px){.pair{grid-template-columns:1fr}}
@media print{body{font-size:11pt;padding:0}section{break-before:page}}
</style></head><body><h1>Recipe comparison</h1>
<p>Two models answered the same ${pairs.length} requests. Which one is A changes at random from case to case. Pick the better recipe each time, then open the answer key.</p>
${sections}</body></html>`;
}

export function answerKey(pairs: Pair[], models: [string, string]): string {
  const out = ["# Answer key", "", "Open this only after you have picked.", ""];
  const judged = pairs.some((p) => p.results.some((r) => r.verdict));
  out.push(`| # | Case | Recipe A | Recipe B |${judged ? " A judge average | B judge average | A safety | B safety |" : ""}`);
  out.push(`|---|---|---|---|${judged ? "---|---|---|---|" : ""}`);
  const avg = (r: CaseResult) => (r.verdict ? averageScore(r.verdict).toFixed(2) : "–");
  const safe = (r: CaseResult) =>
    !r.verdict ? "–" : r.verdict.food_safety.pass && r.verdict.allergy.pass ? "pass" : "**FAIL**";
  pairs.forEach((p, i) => {
    const [a, b] = [p.results[p.aIs], p.results[1 - p.aIs]];
    out.push(
      `| ${i + 1} | ${a.case.name} | ${models[p.aIs]} | ${models[1 - p.aIs]} |` +
        (judged ? ` ${avg(a)} | ${avg(b)} | ${safe(a)} | ${safe(b)} |` : "")
    );
  });
  if (judged) {
    out.push("", `Judge averages by model (${JUDGE_MODEL}, 1 to 5):`, "", `| Quality | ${models.join(" | ")} |`, "|---|---|---|");
    const col = (m: 0 | 1, f: (r: CaseResult) => number) =>
      mean(pairs.map((p) => p.results[m]).filter((r) => r.verdict).map(f))?.toFixed(2) ?? "–";
    for (const d of DIMENSION_KEYS) {
      const f = (r: CaseResult) => r.verdict!.scores[d].score;
      out.push(`| ${DIMENSIONS[d]} | ${col(0, f)} | ${col(1, f)} |`);
    }
    const n = (m: 0 | 1) => pairs.filter((p) => p.results[m].verdict).length;
    out.push(`| Recipes judged | ${n(0)} | ${n(1)} |`);
  }
  return out.join("\n") + "\n";
}
