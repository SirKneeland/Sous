# Sous evals

Two separate suites. Both call live models, so both cost money.

**Paid runs are on hold until Sous moves to a new text model** (decided 2026-12-24). That migration needs both suites and a new baseline below. `npm test` is free and still expected.

| | Behavior suite | Recipe quality suite |
|---|---|---|
| Question | Does Sous follow the rules? | Are the recipes any good? |
| Command | `npm run eval` | `npm run eval:quality` |
| Cases | `cases/core-behaviors.json` (38) | `cases/recipe-quality.json` (15) |
| Judge | `gpt-5.4-mini` | `gpt-6.2-sol` |
| Braintrust project | `sous` | `sous-recipe-quality` |

## Setup

```
cd evals
npm ci
cp .env.example .env    # then fill in both keys
```

`npm test` checks the scoring code itself. It is free and needs no keys.

Every run also saves its results in `evals/results/`, which is not committed.

## Options

- `SOUS_EVAL_MODEL=<model>` tests a different model. The default is the production model, `gpt-5.4-mini`.
- `SOUS_EVAL_ONLY=<name>,<name>` runs only those cases.
- `SOUS_EVAL_INCLUDE_SKIPPED=1` includes skipped cases (behavior suite only).

## Behavior suite

| Score | Type | What it means |
|---|---|---|
| `schemaScorer` | code | The response has the expected shape: a patch or no patch, the right voice function |
| `completedStepsUntouched` | code | No patch changes a completed step. Only runs when a case has one |
| `recipeGeneration` | code | A full recipe was, or was not, generated as expected. Only runs when `shouldGenerateRecipe` is set |
| `behaviorScorer` | judge | The response does what the case's notes ask for |

The judge sees the full recipe, the chat history, and saved preferences.

`shouldPatch` can be `true`, `false`, or `"optional"`. Use `"optional"` when both a patch and a plain reply are correct. Completed steps are still checked.

**Voice cases** are named `voice-text-*`. They send the app's voice prompt and tools to the *text* model. They do not test the realtime voice model, audio, or interruptions. Test those on a device.

## Recipe quality suite

Each case is a request where the user has already committed. The generation prompt is read directly from the app's Swift source, and the request uses the app's default sampling, so two runs will differ somewhat.

**Code checks:** every ingredient is used, every ingredient used is listed, quantities are present, and servings match. Matching names to free text is imperfect, so an uncertain match is marked "to review" and does not count as a failure.

**Judge scores, 1 to 5, each with a reason:** culinary correctness, seasoning and proportions, realistic times and temperatures, clarity of steps, and fit to the request. **Food safety** and **allergy** are separate pass/fail results and are never averaged in.

A case that produces no recipe has no scores. Read "Full recipes generated" next to the averages.

The judge is fixed in `quality/judge.ts` and cannot be changed from the command line. The runner refuses to score a model as strong as the judge. `gpt-6.2-sol` has no dated version to pin, so OpenAI could still update it.

Each case's `referenceNotes` go only to the judge. If the judge and the notes disagree about cooking, check the notes too.

## Comparing two models

```
npm run eval:compare -- gpt-5.4-mini gpt-6-luna
```

This saves two files in a new folder under `evals/results/`:

- `side-by-side.html`: every recipe pair, with model names hidden and A/B order random per case. Open it in a browser. It also prints.
- `ANSWER-KEY.md`: which model was which, plus the judge's scores. Open it after you have picked.

Add `--no-judge` to skip scoring. That is required when either model is as strong as the judge.

## Baseline

`gpt-5.4-mini` with generation prompt v9 (title line first), 2026-12-24. Expect scores to move between runs: compare averages of several runs, not single ones.

**Behavior** (one run, judge `gpt-5.4-mini`)

| Score | Before, 34 cases | Now, same 34 cases | Now, all 38 cases |
|---|---|---|---|
| `behaviorScorer` | 87.50% | 86.91% | 88.29% |
| `schemaScorer` | 94.12% | 94.12% | 94.74% |
| `completedStepsUntouched` | 100% | 100% | 100% |
| `recipeGeneration` | 100% | 100% | 100% |

Four cases were added on 2026-12-24: `commit-single-message`, `commit-single-message-hard-avoid`, `commit-hard-avoid-no-safe-version` and `commit-memory-allergy`. The `ndjson-recipe-creation` notes were updated to expect the title line first.

**Recipe quality** (three runs of 15 cases each, judge `gpt-6.2-sol`, medium effort, rubric v1)

| Measure | Before (prompt v8) | Now (prompt v9) |
|---|---|---|
| Full recipes generated | **36 of 45** | **45 of 45** |
| Culinary correctness | 4.61 / 5 | 4.38 / 5 |
| Seasoning and proportions | 3.61 / 5 | 3.76 / 5 |
| Realistic times and temperatures | 4.08 / 5 | 4.07 / 5 |
| Clarity of steps | 3.69 / 5 | 4.04 / 5 |
| Fit to the request | 4.33 / 5 | 4.56 / 5 |
| Overall average | 4.07 / 5 | 4.16 / 5 |
| Food safety | 32 of 36 pass | 35 of 45 pass |
| Allergy | 36 of 36 pass | 44 of 45 pass |
| Servings match | 36 of 36 pass | 45 of 45 pass |

The "before" averages leave out the 9 missing recipes, which included most of the celiac and nut allergy attempts, so its allergy score looks better than it was. See "Avoided ingredients in new recipes" in `docs/KnownIssues.md` for how often the model still lists them. The app now refuses those recipes, which these evals do not measure.
