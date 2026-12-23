import OpenAI from "openai";
import { runChecks, type CheckResult } from "./checks";
import { generate, type Generation, type QualityCase } from "./generate";
import { DIMENSION_KEYS, judge, type Verdict } from "./judge";

export interface CaseResult {
  case: QualityCase;
  generation: Generation;
  /** Empty when no full recipe came back. */
  checks: CheckResult[];
  verdict?: Verdict;
  judgeError?: string;
}

export function makeClient(): OpenAI {
  if (!process.env.OPENAI_API_KEY) {
    console.error("OPENAI_API_KEY is missing. Copy .env.example to .env and fill it in.");
    process.exit(1);
  }
  return new OpenAI({ maxRetries: 4, timeout: 5 * 60 * 1000 });
}

export async function evaluateCase(openai: OpenAI, model: string, c: QualityCase, useJudge = true): Promise<CaseResult> {
  const generation = await generate(openai, model, c);
  const { recipe, complete } = generation.parsed;
  if (!complete) return { case: c, generation, checks: [] };
  const result: CaseResult = { case: c, generation, checks: runChecks(recipe, c.servings) };
  if (useJudge) {
    try {
      result.verdict = await judge(openai, c, recipe);
    } catch (err) {
      result.judgeError = err instanceof Error ? err.message : String(err);
    }
  }
  return result;
}

export function averageScore(v: Verdict): number {
  return DIMENSION_KEYS.reduce((sum, d) => sum + v.scores[d].score, 0) / DIMENSION_KEYS.length;
}

export const mean = (xs: number[]): number | null =>
  xs.length === 0 ? null : xs.reduce((a, b) => a + b, 0) / xs.length;

export const timestamp = () => new Date().toISOString().replace(/[:.]/g, "-");
