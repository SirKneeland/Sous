# Sous evals

Two separate suites. Both call live models, so both cost money.

| | Behavior suite | Recipe quality suite |
|---|---|---|
| Question | Does Sous follow the rules? | Are the recipes any good? |
| Command | `npm run eval` | `npm run eval:quality` |
| Cases | `cases/core-behaviors.json` (34) | `cases/recipe-quality.json` (15) |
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

One run of each suite on `gpt-5.4-mini`, 2026-12-23. Both suites changed that day, so older behavior scores are not comparable. One run is a rough guide: expect scores to move between runs.

**Behavior** (34 cases, judge `gpt-5.4-mini`)

| Score | Result |
|---|---|
| `behaviorScorer` | 87.50% |
| `schemaScorer` | 94.12% |
| `completedStepsUntouched` | 100% |
| `recipeGeneration` | 100% |

**Recipe quality** (15 cases, judge `gpt-6.2-sol`, medium effort, rubric v1)

| Measure | Result |
|---|---|
| Full recipes generated | **9 of 15** |
| Culinary correctness | 4.44 / 5 |
| Seasoning and proportions | 3.67 / 5 |
| Realistic times and temperatures | 3.56 / 5 |
| Clarity of steps | 3.56 / 5 |
| Fit to the request | 4.22 / 5 |
| Overall average | 3.89 / 5 |
| Food safety | 9 of 9 pass |
| Allergy | 9 of 9 pass |
| Servings match | 9 of 9 pass |

The averages cover only the 9 recipes that were generated. The celiac and nut allergy cases produced no recipe, so this run says nothing about allergy safety.
