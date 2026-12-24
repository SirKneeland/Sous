import { readFileSync } from "fs";
import { dirname, join } from "path";
import { fileURLToPath } from "url";

/**
 * Reads prompts straight out of the app's Swift source, so an eval that uses
 * them always tests what ships. Read-only: nothing here writes to /ios.
 *
 * Every function throws if the Swift no longer looks the way it expects. A loud
 * failure is the point: silently testing a stale prompt is the bug this avoids.
 */

const IOS = join(dirname(fileURLToPath(import.meta.url)), "../../ios");
const ORCHESTRATOR = join(IOS, "SousCore/Sources/SousCore/LLM/OpenAILLMOrchestrator.swift");
const VOICE_PROMPT = join(IOS, "SousApp/SousApp/Voice/VoiceSystemPrompt.swift");

/** Returns the body of the first Swift `"""` literal after `opener` whose text starts with `startsWith`. */
export function extractSwiftLiteral(source: string, opener: string, startsWith: string): string {
  let from = 0;
  for (;;) {
    const at = source.indexOf(opener, from);
    if (at === -1) throw new Error(`Swift prompt not found: ${opener.trim()} … "${startsWith}"`);
    const bodyStart = source.indexOf("\n", at) + 1;
    const close = /\n([ \t]*)"""/g;
    close.lastIndex = bodyStart - 1;
    const end = close.exec(source);
    if (!end) throw new Error(`Unterminated Swift string literal after ${opener.trim()}`);
    const indent = end[1];
    const body = source
      .slice(bodyStart, end.index)
      .split("\n")
      .map((line) => (line.startsWith(indent) ? line.slice(indent.length) : line))
      .join("\n");
    if (body.startsWith(startsWith)) return body;
    from = close.lastIndex;
  }
}

/** Fills `\(name)` interpolations and basic escapes. Throws on any interpolation it was not given. */
export function resolveSwiftLiteral(body: string, values: Record<string, string> = {}): string {
  return body.replace(/\\(?:\(([^()]*(?:\([^()]*\)[^()]*)*)\)|(.))/g, (_m, name, escaped) => {
    if (name !== undefined) {
      if (!(name in values)) throw new Error(`Unknown interpolation in Swift prompt: ${name}`);
      return values[name];
    }
    const map: Record<string, string> = { n: "\n", t: "\t", '"': '"', "\\": "\\" };
    if (!(escaped in map)) throw new Error(`Unknown escape in Swift prompt: \\${escaped}`);
    return map[escaped];
  });
}

/** The production prompt used while there is no recipe yet, including recipe generation. */
export function productionNoCanvasPrompt(): string {
  return resolveSwiftLiteral(
    extractSwiftLiteral(
      readFileSync(ORCHESTRATOR, "utf-8"),
      'return """',
      "You are Sous, a cooking companion who loves food and has strong opinions about it. No recipe canvas exists yet"
    )
  );
}

/** The warning the app adds to the recipe context when the user has hard avoids and there is no recipe yet. */
export function productionNoCanvasAvoidWarning(hardAvoids: string[]): string {
  const source = readFileSync(ORCHESTRATOR, "utf-8");
  const found = [...source.matchAll(/lines\.append\("(⚠️ HARD AVOIDS ACTIVE: [^\n]*)"\)\n/g)]
    .map((m) => m[1])
    .filter((text) => text.includes("No recipe may contain"));
  if (found.length !== 1) throw new Error(`Expected one no-canvas hard-avoid warning in Swift, found ${found.length}`);
  return resolveSwiftLiteral(found[0], { avoidsWarning: hardAvoids.join(", ") });
}

/** The line that introduces saved memories in the recipe context when there is no recipe yet. */
export function productionNoCanvasMemoriesHeader(): string {
  const found = readFileSync(ORCHESTRATOR, "utf-8").match(/: "(memories \(user context for all sessions;[^"]*)"/);
  if (!found) throw new Error("No-canvas memories header not found in Swift");
  return resolveSwiftLiteral(found[1]);
}

/** The core of the production voice prompt, with the recipe id and version filled in. */
export function productionVoiceCorePrompt(recipeId: string, recipeVersion: number): string {
  return resolveSwiftLiteral(
    extractSwiftLiteral(
      readFileSync(VOICE_PROMPT, "utf-8"),
      'let core = """',
      "You are Sous, a voice cooking assistant."
    ),
    { "recipe.id.uuidString": recipeId, "recipe.version": String(recipeVersion) }
  );
}
