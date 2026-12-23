/**
 * Request settings that depend on the model. Shared by both eval suites.
 */

/** GPT-5.6 and later reject an explicit `temperature`. */
export function isNextGen(model: string): boolean {
  return /^gpt-5\.[6-9]|^gpt-[6-9]/.test(model);
}

/**
 * Deterministic sampling for a given model. GPT-5.6 and later reject an
 * explicit `temperature`, accepting only their default of 1, so the parameter
 * is omitted for those; older models still get temperature 0 so historical
 * baselines stay reproducible.
 */
export function samplingFor(model: string): { temperature?: number } {
  return isNextGen(model) ? {} : { temperature: 0 };
}

/**
 * Extra params for calls that pass function tools. GPT-5.6+ rejects function
 * tools on /v1/chat/completions unless reasoning is explicitly turned off.
 */
export function toolCallParamsFor(model: string): { reasoning_effort?: "none" } {
  return isNextGen(model) ? { reasoning_effort: "none" } : {};
}
