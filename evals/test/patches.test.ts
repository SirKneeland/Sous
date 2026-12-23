import assert from "node:assert/strict";
import { test } from "node:test";
import { completedStepViolations, patchesFrom, voicePatchSetProblems } from "../lib/patches";

const steps = [
  { id: "s1", status: "done" as const },
  { id: "s2", status: "todo" as const },
  { id: "p", status: "todo" as const, children: [{ id: "c1", status: "done" as const }, { id: "c2", status: "done" as const }] },
];

test("changing a completed step is a violation, in both patch formats", () => {
  for (const patch of [
    { type: "update_step", id: "s1", text: "x" },
    { type: "remove_step", id: "s1" },
    { type: "set_step_notes", step_id: "s1", notes: [] },
    { type: "add_step", text: "x", parent_id: "s1" },
    { type: "add_substep", text: "x", parent_step_id: "s1" },
    { type: "updateStep", id: "S1", text: "x" },
    { type: "addStep", text: "x", parentId: "s1" },
    { type: "update_step", id: "p", text: "parent of finished sub-steps" },
  ]) {
    assert.equal(completedStepViolations([patch], steps).length, 1, JSON.stringify(patch));
  }
});

test("a recovery step after a completed step is allowed", () => {
  assert.deepEqual(
    completedStepViolations(
      [
        { type: "add_step", text: "x", after_step_id: "s1" },
        { type: "addStep", text: "x", afterId: "s1" },
        { type: "update_step", id: "s2", text: "x" },
      ],
      steps
    ),
    []
  );
});

test("patches are found in text replies and voice calls", () => {
  const patches = [{ type: "x" }];
  assert.deepEqual(patchesFrom({ rawResponse: { patchSet: { patches } } }), patches);
  assert.deepEqual(patchesFrom({ rawResponse: {}, voiceFunctionCall: { name: "propose_patch", args: { patches } } }), patches);
  assert.deepEqual(patchesFrom({ rawResponse: { patchSet: null } }), []);
  assert.deepEqual(patchesFrom({ rawResponse: "text" }), []);
});

const U = (n: number) => `00000000-0000-4000-8000-00000000000${n}`;
const recipe = { id: U(1), version: 3, ingredientIds: [U(2)], stepIds: [U(3)] };
const good = {
  patchSetId: U(9), baseRecipeId: U(1), baseRecipeVersion: 3, status: "pending", summary: "Adds cayenne",
  patches: [{ type: "addIngredient", text: "1 pinch cayenne", groupId: null, afterId: U(2) }, { type: "updateStep", id: U(3), text: "x" }],
};

test("the app's current voice format passes", () => assert.deepEqual(voicePatchSetProblems(good, recipe), []));

test("the old voice format and broken patches are caught", () => {
  assert.ok(voicePatchSetProblems({ patchJson: JSON.stringify(good) }, recipe).length > 0);
  for (const bad of [
    { baseRecipeVersion: 2 },
    { baseRecipeId: U(8) },
    { patches: [] },
    { patches: [{ addIngredient: { text: "x" } }] },
    { patches: [{ type: "add_ingredient", text: "x" }] },
    { patches: [{ type: "updateIngredient", id: U(7), text: "x" }] },
    { patches: [{ type: "addStep", text: "x", afterId: "s1" }] },
  ]) {
    assert.equal(voicePatchSetProblems({ ...good, ...bad }, recipe).length, 1, JSON.stringify(bad));
  }
});
