import "dotenv/config";
import { mkdirSync, writeFileSync } from "fs";
import { dirname, join } from "path";
import { fileURLToPath } from "url";
import { answerKey, shufflePairs, sideBySideHtml } from "./compare-doc";
import { evaluateCase, makeClient, timestamp } from "./evaluate";
import { loadCases, mapLimit } from "./generate";
import { assertWeakerThanJudge } from "./judge";

const args = process.argv.slice(2);
const useJudge = !args.includes("--no-judge");
const models = args.filter((a) => !a.startsWith("--"));
if (models.length !== 2 || models[0] === models[1]) {
  console.error("Usage: npm run eval:compare -- <modelA> <modelB> [--no-judge]");
  process.exit(1);
}
if (useJudge) {
  try {
    models.forEach(assertWeakerThanJudge);
  } catch (err) {
    console.error((err as Error).message);
    process.exit(1);
  }
}

const cases = loadCases();
const openai = makeClient();
console.log(`Comparing two models on ${cases.length} case(s)`);

let finished = 0;
const pairs = await mapLimit(cases, 3, async (c) => {
  const pair = await Promise.all(models.map((m) => evaluateCase(openai, m, c, useJudge)));
  console.log(`  [${++finished}/${cases.length}] ${c.name}`);
  return pair;
});

const shuffled = shufflePairs(pairs.map((p) => p[0]), pairs.map((p) => p[1]));
// Neither the folder nor the document name gives the models away.
const dir = join(dirname(fileURLToPath(import.meta.url)), "../results", `${timestamp()}-compare`);
mkdirSync(dir, { recursive: true });
writeFileSync(join(dir, "side-by-side.html"), sideBySideHtml(shuffled));
writeFileSync(join(dir, "ANSWER-KEY.md"), answerKey(shuffled, [models[0], models[1]]));

console.log(`\nRead this first: ${join(dir, "side-by-side.html")}\nThen open:       ${join(dir, "ANSWER-KEY.md")}`);
const failed = pairs.flat().filter((r) => r.generation.error || r.judgeError).length;
if (failed > 0) {
  console.error(`\n${failed} result(s) hit an API error, so this comparison is incomplete.`);
  process.exitCode = 1;
}
