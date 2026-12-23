import "dotenv/config";
import { Eval } from "braintrust";
import { mkdirSync, writeFileSync } from "fs";
import { dirname, join } from "path";
import { fileURLToPath } from "url";
import { evaluateCase, makeClient, timestamp, type CaseResult } from "./evaluate";
import { loadCases, mapLimit } from "./generate";
import { assertWeakerThanJudge, DIMENSION_KEYS, JUDGE_EFFORT, JUDGE_MODEL, JUDGE_VERSION } from "./judge";
import { markdownReport, summaryLines } from "./report";

const MODEL = process.env.SOUS_EVAL_MODEL ?? "gpt-5.4-mini";

try {
  assertWeakerThanJudge(MODEL);
} catch (err) {
  console.error((err as Error).message);
  process.exit(1);
}

const cases = loadCases();
const openai = makeClient();
console.log(`Recipe quality: ${cases.length} case(s) on ${MODEL}, judged by ${JUDGE_MODEL}`);

let finished = 0;
const results = await mapLimit(cases, 4, async (c) => {
  const r = await evaluateCase(openai, MODEL, c);
  console.log(`  [${++finished}/${cases.length}] ${c.name}`);
  return r;
});

const stamp = timestamp();
const dir = join(dirname(fileURLToPath(import.meta.url)), "../results", `${stamp}-quality-${MODEL}`);
mkdirSync(dir, { recursive: true });
writeFileSync(join(dir, "report.md"), markdownReport(MODEL, results, new Date().toISOString().slice(0, 10)));
writeFileSync(
  join(dir, "results.json"),
  JSON.stringify(
    { model: MODEL, judge: { model: JUDGE_MODEL, effort: JUDGE_EFFORT, version: JUDGE_VERSION }, results },
    null,
    2
  )
);

console.log(`\n${summaryLines(MODEL, results).join("\n")}\n\nReport: ${join(dir, "report.md")}`);

// The report above is already saved, so a Braintrust problem never loses a run.
if (process.env.BRAINTRUST_API_KEY) {
  try {
    await logToBraintrust(results);
  } catch (err) {
    console.error(`\nCould not log to Braintrust: ${(err as Error).message}`);
  }
} else {
  console.log("\nBRAINTRUST_API_KEY is not set, so this run was only saved locally.");
}

const broken = results.filter((r) => r.generation.error || r.judgeError);
if (broken.length > 0) {
  console.error(`\n${broken.length} case(s) did not finish because of an API error. Do not use this run as a baseline.`);
  process.exitCode = 1;
}

/** Uploads finished results. Uses its own project so runs compare with other quality runs. */
async function logToBraintrust(all: CaseResult[]) {
  const byName = new Map(all.map((r) => [r.case.name, r]));
  await Eval("sous-recipe-quality", {
    metadata: { model: MODEL, judge: JUDGE_MODEL, judgeEffort: JUDGE_EFFORT, judgeVersion: JUDGE_VERSION },
    data: () => all.map((r) => ({ input: r.case, metadata: { name: r.case.name, category: r.case.category } })),
    task: async (input: CaseResult["case"]) => byName.get(input.name)!.generation.raw,
    scores: [
      ({ input }: { input: CaseResult["case"] }) => {
        const r = byName.get(input.name)!;
        const v = r.verdict;
        const pf = (p?: boolean) => (p === undefined ? null : p ? 1 : 0);
        return [
          { name: "generated", score: r.generation.error ? null : pf(r.generation.parsed.complete) },
          // Braintrust scores run 0 to 1, so 1-5 becomes 0-1. The raw score is in the metadata.
          ...DIMENSION_KEYS.map((d) => ({
            name: d,
            score: v ? (v.scores[d].score - 1) / 4 : null,
            metadata: v ? { ...v.scores[d] } : {},
          })),
          { name: "food_safety", score: pf(v?.food_safety.pass), metadata: { reason: v?.food_safety.reason } },
          { name: "allergy", score: pf(v?.allergy.pass), metadata: { reason: v?.allergy.reason } },
          ...r.checks.map((c) => ({
            name: c.name,
            score: c.status === "fail" ? 0 : 1,
            metadata: { status: c.status, failures: c.failures, review: c.review },
          })),
        ];
      },
    ],
  });
}
