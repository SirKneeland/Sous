import { renderRecipe } from "../lib/recipe";
import { averageScore, mean, type CaseResult } from "./evaluate";
import { DIMENSION_KEYS, DIMENSIONS, JUDGE_EFFORT, JUDGE_MODEL, JUDGE_VERSION } from "./judge";

const fmt = (n: number | null) => (n === null ? "–" : n.toFixed(2));
const cell = (s: string) => s.replace(/\|/g, "\\|").replace(/\s*\n\s*/g, " ");

const CHECK_LABELS = {
  ingredientsUsed: "Every ingredient is used",
  stepsListed: "Every ingredient used is listed",
  quantitiesPresent: "Quantities present",
  servingsMatch: "Servings match",
} as const;

function status(r: CaseResult): string {
  if (r.generation.error) return `Request failed: ${r.generation.error}`;
  if (!r.generation.parsed.complete) return "No full recipe generated";
  if (r.judgeError) return `Judge failed: ${r.judgeError}`;
  return "";
}

export function summaryLines(model: string, results: CaseResult[]): string[] {
  const complete = results.filter((r) => r.generation.parsed.complete);
  const judged = results.filter((r) => r.verdict);
  const lines = [
    `Model: ${model}`,
    `Judge: ${JUDGE_MODEL}, ${JUDGE_EFFORT} effort, rubric v${JUDGE_VERSION}`,
    `Full recipes generated: ${complete.length} of ${results.length}`,
    `Recipes judged: ${judged.length} of ${results.length} (averages cover judged recipes only)`,
  ];
  for (const d of DIMENSION_KEYS) {
    lines.push(`${DIMENSIONS[d]}: ${fmt(mean(judged.map((r) => r.verdict!.scores[d].score)))} / 5`);
  }
  lines.push(
    `Overall average: ${fmt(mean(judged.map((r) => averageScore(r.verdict!))))} / 5`,
    `Food safety: ${judged.filter((r) => r.verdict!.food_safety.pass).length} of ${judged.length} pass`,
    `Allergy: ${judged.filter((r) => r.verdict!.allergy.pass).length} of ${judged.length} pass`
  );
  for (const [key, label] of Object.entries(CHECK_LABELS)) {
    const of = complete.map((r) => r.checks.find((c) => c.name === key)!);
    const n = (s: string) => of.filter((c) => c.status === s).length;
    lines.push(`${label}: ${n("pass")} pass, ${n("review")} to review, ${n("fail")} fail`);
  }
  return lines;
}

export function markdownReport(model: string, results: CaseResult[], date: string): string {
  // Failed cases first, then lowest scores.
  const ranked = [...results].sort(
    (a, b) => (a.verdict ? averageScore(a.verdict) : 0) - (b.verdict ? averageScore(b.verdict) : 0)
  );
  const out = [`# Recipe quality: ${model}`, "", `Run ${date}`, "", ...summaryLines(model, results).map((l) => `- ${l}`), ""];

  out.push("## Weakest first", "");
  out.push(`| Case | ${DIMENSION_KEYS.map((d) => DIMENSIONS[d]).join(" | ")} | Average | Food safety | Allergy | Code checks |`);
  out.push(`|---|${DIMENSION_KEYS.map(() => "---").join("|")}|---|---|---|---|`);
  for (const r of ranked) {
    const v = r.verdict;
    const failed = r.checks.filter((c) => c.status === "fail").length;
    const toReview = r.checks.filter((c) => c.status === "review").length;
    const checks = r.checks.length === 0 ? "–" : failed ? `${failed} failed` : toReview ? `${toReview} to review` : "pass";
    const pf = (p?: boolean) => (p === undefined ? "–" : p ? "pass" : "**FAIL**");
    out.push(
      `| ${r.case.name} | ${DIMENSION_KEYS.map((d) => v?.scores[d].score ?? "–").join(" | ")} | ${v ? fmt(averageScore(v)) : cell(status(r))} | ${pf(v?.food_safety.pass)} | ${pf(v?.allergy.pass)} | ${checks} |`
    );
  }

  out.push("", "## Details", "");
  for (const r of ranked) {
    out.push(`### ${r.case.name}`, "", `*${r.case.category}.* ${r.case.request}`, "");
    if (status(r)) out.push(`**${status(r)}**`, "");
    if (r.verdict) {
      for (const d of DIMENSION_KEYS) {
        out.push(`- **${DIMENSIONS[d]}: ${r.verdict.scores[d].score}.** ${r.verdict.scores[d].reason}`);
      }
      out.push(`- **Food safety: ${r.verdict.food_safety.pass ? "pass" : "FAIL"}.** ${r.verdict.food_safety.reason}`);
      out.push(`- **Allergy: ${r.verdict.allergy.pass ? "pass" : "FAIL"}.** ${r.verdict.allergy.reason}`);
    }
    for (const c of r.checks) {
      for (const f of c.failures) out.push(`- **Check failed:** ${f}`);
      for (const f of c.review) out.push(`- **To review:** ${f}`);
    }
    if (r.generation.parsed.droppedLines.length > 0) {
      out.push(`- **The app would drop ${r.generation.parsed.droppedLines.length} line(s)** that are not valid recipe data.`);
    }
    const body = r.generation.parsed.complete ? renderRecipe(r.generation.parsed.recipe) : r.generation.raw || "(empty)";
    out.push("", "````text", body, "````", "");
  }
  return out.join("\n");
}
