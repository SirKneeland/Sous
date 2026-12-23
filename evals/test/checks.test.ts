import assert from "node:assert/strict";
import { test } from "node:test";
import type { GeneratedRecipe } from "../lib/recipe";
import { checkIngredientsUsed, checkQuantities, checkServings, checkStepsListed } from "../quality/checks";

const make = (ingredients: string[], steps: string[], servings: number | null = 4): GeneratedRecipe => ({
  chat: "", title: "T", servings, notes: [],
  ingredients: ingredients.map((text, i) => ({ id: `i${i}`, text, group: null })),
  steps: steps.map((text, i) => ({ id: `s${i}`, text, parentId: null })),
});

test("ordinary ways of naming an ingredient count as used", () => {
  const r = checkIngredientsUsed(
    make(
      ["2 lb bone-in, skin-on chicken thighs", "12 oz spaghetti", "3 cloves garlic, minced", "2 large eggs", "1 cup grated Pecorino Romano", "3 lb beef chuck, cubed", "2 tomatoes", "1 bunch basil leaves"],
      ["Brown the chicken and set aside.", "Boil the pasta.", "Add garlic and tomato.", "Beat eggs with the cheese.", "Sear the beef.", "Tear in the basil."]
    )
  );
  assert.deepEqual([r.status, r.review], ["pass", []]);
});

test("an unused ingredient fails", () => {
  const r = checkIngredientsUsed(make(["1 lb shrimp", "2 tbsp capers"], ["Sear the shrimp for 2 minutes."]));
  assert.deepEqual(r.failures, ['"2 tbsp capers" is listed but never used']);
});

test("uncertain matches go to review, not failure", () => {
  const shared = checkIngredientsUsed(make(["2 tbsp olive oil", "1 tsp sesame oil"], ["Heat the oil."]));
  assert.equal(shared.status, "review");
  const group = checkIngredientsUsed(make(["1 tsp cumin", "1 lb beef"], ["Brown beef.", "Stir in the spices."]));
  assert.equal(group.status, "review");
  const garnish = checkIngredientsUsed(make(["Lime wedges, for serving", "1 lb beef"], ["Brown beef."]));
  assert.equal(garnish.status, "review");
});

// Taken from the first gpt-5.4-mini baseline.
test("group wording must be about adding ingredients", () => {
  const r = checkIngredientsUsed(
    make(["2 tablespoons all-purpose flour", "3 lb beef"], ["Sear the beef on all sides.", "If the sauce looks thin, simmer it."])
  );
  assert.deepEqual(r.failures, ['"2 tablespoons all-purpose flour" is listed but never used']);
});

test("ingredient group names are taken into account", () => {
  const recipe = make(["2 cups raw cashews", "Thinly sliced Thai chilies"], ["Blend the cashews.", "Dollop on the ricotta."]);
  recipe.ingredients[0].group = "Cashew ricotta";
  recipe.ingredients[1].group = "Optional garnish";
  assert.equal(checkStepsListed(recipe).status, "pass");
  assert.equal(checkQuantities(recipe).status, "pass");
});

test("an unlisted ingredient in a step fails", () => {
  const r = checkStepsListed(make(["1 lb beef", "3 tbsp tamari"], ["Sear beef.", "Stir in the cornstarch and soy sauce."]));
  assert.equal(r.status, "fail");
  assert.equal(r.failures.length, 2);
});

test("listed ingredients, verbs and lookalikes do not fail", () => {
  const r = checkStepsListed(
    make(
      ["1/2 cup unsalted butter", "1 cup sugar", "2 cups chicken broth", "1 lemon", "1 cup buttermilk", "1 lb potatoes"],
      ["Cream the butter and sugar until fluffy.", "Add chicken stock and lemon juice.", "Whisk in buttermilk.", "Crush with a potato masher or garlic press.", "Form walnut-sized balls."]
    )
  );
  assert.deepEqual([r.status, r.failures, r.review], ["pass", [], []]);
});

test("names that include a prep word still match the list", () => {
  const r = checkStepsListed(
    make(["2 bay leaves", "1 can (28 ounces) crushed tomatoes", "1 tablespoon dried shrimp"], ["Add the bay leaves, crushed tomatoes and dried shrimp."])
  );
  assert.equal(r.status, "pass");
});

test("pantry basics and alternatives go to review", () => {
  const r = checkStepsListed(make(["1 lb beef"], ["Season beef with salt and pepper.", "Flour the counter.", "Top with cilantro if you like."]));
  assert.equal(r.status, "review");
  assert.equal(r.review.length, 4);
});

test("quantities are required only where they matter", () => {
  assert.equal(checkQuantities(make(["½ cup milk", "Kosher salt", "Black pepper, to taste", "Parsley, for garnish", "A pinch of nutmeg", "Cooking spray"], [])).status, "pass");
  assert.deepEqual(checkQuantities(make(["Olive oil", "1 egg"], [])).failures, ['"Olive oil" has no quantity']);
});

test("servings must match exactly", () => {
  assert.equal(checkServings(make([], [], 7), 7).status, "pass");
  assert.equal(checkServings(make([], [], 6), 7).status, "fail");
  assert.equal(checkServings(make([], [], null), 7).status, "fail");
});
