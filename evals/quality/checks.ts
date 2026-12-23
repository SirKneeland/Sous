import type { GeneratedRecipe } from "../lib/recipe";

/**
 * Code-based recipe checks. Matching ingredient names to free text is
 * imperfect, so each check has three outcomes:
 *   fail   - confident something is wrong
 *   review - the match is uncertain, so a person should look
 *   pass   - fine
 * Only "fail" counts against a recipe.
 */
export interface CheckResult {
  name: "ingredientsUsed" | "stepsListed" | "quantitiesPresent" | "servingsMatch";
  status: "pass" | "fail" | "review";
  failures: string[];
  review: string[];
}

// ---------------------------------------------------------------------------
// Words
// ---------------------------------------------------------------------------

const words = (s: string) => new Set(s.trim().split(/\s+/));

const UNITS = words(`
  cup tablespoon tbsp teaspoon tsp ounce oz pound lb gram g kilogram kg milliliter ml liter l pint quart
  clove can jar bottle package packet bag box bunch sprig stalk head piece slice stick pinch dash handful
  inch cm fillet filet knob wedge ear rib sheet strip cube half quarter batch loaf drop splash glug fl mug scoop
`);

// Describes an ingredient without identifying it.
const DESCRIPTORS = words(`
  a an the of and or to for in with into about approximately plus more extra additional divided total each per at
  fresh freshly dried dry ground whole large medium small big baby thin thinly thick finely coarsely roughly
  chopped diced minced sliced grated shredded crushed crumbled peeled deveined trimmed halved quartered cubed cut
  melted softened cold warm hot cool room temperature lukewarm chilled frozen thawed cooked uncooked raw toasted
  boneless bonele skinless skinles bone skin on off unsalted salted low sodium reduced fat full lean certified gluten free nut
  dairy egg-free vegan vegetarian kosher sea table fine coarse flaky fleur extra-virgin virgin pure good quality
  packed lightly loosely heaping level optional taste needed serving garnish greasing brushing dusting pan such as like
  your favorite preferred store bought homemade plain all purpose all-purpose unbleached instant active rapid rise
  drained rinsed patted washed stemmed seeded cored torn picked separated beaten if you using use desired substitute
  traditional classic thai italian french style standard regular weight mild sharp ripe firm tender flat stem leaf leave top end
  very just only not no old day overnight size sized long short grain part tail count jumbo bite one two three four five six
  crosswise lengthwise against intact attached removed reserved leftover similar
`);

// Real words that are too generic to prove a match alone.
const WEAK = words(`
  oil sauce powder paste stock broth juice zest seed vinegar sugar cheese milk cream water wine
  red white green black yellow brown dark light sweet hot sour bean pepper salt mix seasoning spice herb
  root skin fat flour noodle
`);

// Other names a step may use for a listed ingredient.
const ALIASES: Record<string, string> = {
  spaghetti: "pasta noodle", macaroni: "pasta noodle", penne: "pasta", fusilli: "pasta", rigatoni: "pasta",
  linguine: "pasta noodle", fettuccine: "pasta noodle", cavatappi: "pasta", farfalle: "pasta", rotini: "pasta",
  orecchiette: "pasta", gemelli: "pasta", trofie: "pasta", elbow: "pasta macaroni", shell: "pasta", lasagna: "noodle sheet pasta",
  chuck: "beef meat", steak: "beef meat", flank: "beef steak meat", sirloin: "beef steak meat", beef: "meat roast",
  roast: "beef meat rib", shoulder: "pork meat butt roast", butt: "pork meat shoulder roast", pork: "meat",
  bacon: "lardon", lardon: "bacon", guanciale: "pork", pancetta: "pork", chicken: "meat", turkey: "meat",
  scallion: "onion", cilantro: "coriander", stock: "broth", broth: "stock", shrimp: "prawn", prawn: "shrimp",
  parmesan: "cheese parmigiano", parmigiano: "cheese parmesan", pecorino: "cheese romano", cheddar: "cheese",
  mozzarella: "cheese", ricotta: "cheese", gruyere: "cheese", gouda: "cheese", tamari: "aminos",
  yolk: "egg", egg: "yolk white", bun: "roll", roll: "bun", garbanzo: "chickpea", chickpea: "garbanzo",
  barbecue: "bbq", bbq: "barbecue", lemon: "juice zest", lime: "juice zest", orange: "juice zest", makrut: "lime", bittersweet: "chocolate", semisweet: "chocolate", cocoa: "cacao", chili: "chile", chile: "chili",
  arborio: "rice", jasmine: "rice", basmati: "rice", cremini: "mushroom", portobello: "mushroom",
};

/** "Whisk in the spices" style wording that covers several ingredients at once. */
const COLLECTIVE =
  /\b(add|stir|whisk|mix|combine|toss|fold|blend|sprinkle|rub|coat|season|top|garnish|serve)\b[^.;]*\b(ingredients|sauce|marinade|dressing|rub|topping|filling|spices?|spice mix|seasonings?|aromatics|herbs|vegetables|veggies|garnish(?:es)?|toppings|everything|the rest)\b/i;

const NON_FINAL = /\b(optional|if desired|if you like|to serve|for serving|for garnish|garnish|for greasing)\b/i;

export function singular(word: string): string {
  if (word.length <= 3 || /(ss|us|is)$/.test(word)) return word;
  if (/ies$/.test(word)) return word.slice(0, -3) + "y";
  if (/(ch|sh|x|to)es$/.test(word)) return word.slice(0, -2);
  if (/leaves$/.test(word)) return word.slice(0, -3) + "f";
  if (/halves$/.test(word)) return word.slice(0, -3) + "f";
  if (/s$/.test(word)) return word.slice(0, -1);
  return word;
}

export function tokenize(text: string): string[] {
  return text
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/['’]s\b/g, "")
    .split(/[^a-z]+/)
    .filter(Boolean)
    .map(singular);
}

const isCore = (t: string) => t.length > 1 && !UNITS.has(t) && !DESCRIPTORS.has(t);

interface IngredientWords {
  text: string;
  /** Identifying words from the name itself. */
  core: string[];
  /** Every identifying word, including parentheses, prep notes and aliases. */
  all: Set<string>;
}

function ingredientWords(text: string): IngredientWords {
  const name = text.replace(/\([^)]*\)/g, " ").split(/,|;| - | – | — /)[0];
  let core = tokenize(name).filter(isCore);
  if (core.length === 0) core = tokenize(text).filter(isCore);
  // "whole cloves", "ground pepper": when only stop words are left, keep the last one.
  if (core.length === 0) core = tokenize(name).slice(-1);
  const all = new Set([...core, ...tokenize(text).filter(isCore)]);
  for (const t of [...all]) for (const alias of (ALIASES[t] ?? "").split(" ").filter(Boolean)) all.add(alias);
  return { text, core, all };
}

const result = (name: CheckResult["name"], failures: string[], review: string[]): CheckResult => ({
  name,
  status: failures.length > 0 ? "fail" : review.length > 0 ? "review" : "pass",
  failures,
  review,
});

// ---------------------------------------------------------------------------
// 1. Every listed ingredient is used in a step
// ---------------------------------------------------------------------------

export function checkIngredientsUsed(recipe: GeneratedRecipe): CheckResult {
  const failures: string[] = [];
  const review: string[] = [];
  const steps = recipe.steps.map((s) => new Set(tokenize(s.text)));
  const stepWords = new Set(steps.flatMap((s) => [...s]));
  const noteWords = new Set(recipe.notes.flatMap((n) => tokenize(n.body)));
  const listed = recipe.ingredients.map((i) => ingredientWords(i.text));

  for (const ing of listed) {
    if (steps.some((s) => ing.core.every((t) => s.has(t)))) continue;

    const present = ing.core.filter((t) => stepWords.has(t));
    const others = listed.filter((o) => o !== ing);
    const unique = present.filter((t) => !others.some((o) => o.all.has(t)));
    if (unique.length > 0) continue;

    const aliases = [...ing.all].filter((t) => !ing.core.includes(t) && stepWords.has(t));
    if (aliases.some((t) => !others.some((o) => o.all.has(t)))) continue;

    if (present.length > 0 || aliases.length > 0) {
      review.push(`"${ing.text}": steps mention "${present[0] ?? aliases[0]}", which could be another ingredient`);
    } else if (NON_FINAL.test(ing.text)) {
      review.push(`"${ing.text}": optional or for serving, and no step mentions it`);
    } else if (ing.core.some((t) => noteWords.has(t))) {
      review.push(`"${ing.text}": only mentioned in the notes`);
    } else if (recipe.steps.some((s) => COLLECTIVE.test(s.text))) {
      review.push(`"${ing.text}": not named in a step, but a step uses group wording that may cover it`);
    } else {
      failures.push(`"${ing.text}" is listed but never used`);
    }
  }
  return result("ingredientsUsed", failures, review);
}

// ---------------------------------------------------------------------------
// 2. Every ingredient used in a step is listed
// ---------------------------------------------------------------------------

// Known ingredients to look for in steps. Longer names win, so "peanut butter"
// is not also read as "butter".
const LEXICON = `
  olive oil|vegetable oil|canola oil|neutral oil|sesame oil|coconut oil|peanut oil|avocado oil|truffle oil|oil
  peanut butter|almond butter|cocoa butter|butter|ghee|lard|shortening|margarine
  coconut milk|coconut cream|almond milk|oat milk|soy milk|buttermilk|condensed milk|evaporated milk|milk
  heavy cream|sour cream|cream cheese|ice cream|whipped cream|cream|creme fraiche|half and half|yogurt|mascarpone
  parmesan|pecorino|mozzarella|cheddar|ricotta|feta|gruyere|provolone|goat cheese|blue cheese|nutritional yeast
  egg yolk|egg white|egg noodle|egg
  almond flour|bread flour|rice flour|flour tortilla|corn tortilla|flour|cornstarch|cornmeal|baking powder|baking soda|yeast|gelatin
  brown sugar|powdered sugar|palm sugar|sugar|honey|maple syrup|corn syrup|agave|molasses
  vanilla|cocoa powder|cocoa|chocolate chip|chocolate|espresso powder
  almond|walnut|pecan|cashew|pistachio|hazelnut|pine nut|peanut|sunflower seed|pumpkin seed|sesame seed|tahini|macadamia
  soy sauce|tamari|coconut aminos|fish sauce|oyster sauce|hoisin|worcestershire|hot sauce|sriracha|ketchup|mustard|mayonnaise|mayo|barbecue sauce|bbq sauce|liquid smoke
  red wine vinegar|white wine vinegar|apple cider vinegar|rice vinegar|balsamic vinegar|vinegar|red wine|white wine|shaoxing wine|sherry|brandy|cognac|beer
  chicken stock|chicken broth|beef stock|beef broth|vegetable stock|vegetable broth|broth|stock|bouillon
  tomato paste|tomato sauce|marinara|crushed tomato|diced tomato|cherry tomato|sun dried tomato|tomato
  garlic powder|onion powder|garlic chive|garlic|shallot|scallion|green onion|pearl onion|onion|leek|chive
  ginger|lemongrass|galangal|tamarind|curry paste|miso|harissa|chili crisp
  lemon juice|lemon zest|lemon|lime juice|lime zest|lime leaf|lime|orange juice|orange zest|orange
  bell pepper|jalapeno|serrano|thai chile|red pepper flake|chili flake|chili powder|cayenne|paprika|cumin|coriander|turmeric|cinnamon|nutmeg|allspice|cardamom|star anise|fennel seed|mustard powder|dry mustard|curry powder|garam masala
  thai basil|basil|oregano|thyme|rosemary|sage|parsley|cilantro|dill|mint|tarragon|bay leaf|italian seasoning
  chicken|turkey|beef|pork|lamb|veal|duck|bacon|pancetta|guanciale|prosciutto|sausage|ham|anchovy
  shrimp|salmon|tuna|cod|crab|lobster|scallop|mussel|clam|dried shrimp
  tofu|tempeh|seitan|lentil|chickpea|black bean|kidney bean|pinto bean|cannellini bean|edamame
  bean sprout|green bean|snow pea|pea|broccoli|cauliflower|carrot|celery|spinach|kale|arugula|lettuce|cabbage|coleslaw|zucchini|eggplant|mushroom|sweet potato|potato|corn|cucumber|asparagus|bamboo shoot|preserved radish|radish|avocado|olive|caper|pickle
  rice noodle|jasmine rice|rice|couscous|quinoa|orzo|breadcrumb|panko|bun|tortilla|oat
  raisin|date|cranberry|apple|banana|pineapple|mango
`
  .split(/[|\n]/)
  .map((t) => tokenize(t))
  .filter((t) => t.length > 0)
  .sort((a, b) => b.length - a.length);

// Pantry basics recipes often leave off the list. Worth a look, never a failure.
const PANTRY = [["salt"], ["pepper"], ["cooking", "spray"]];

const NOT_FOOD_AFTER = words(
  "cooker press masher mill grinder sized size spinner knife peeler steamer pan dish color colored shaped tray crisper slicer pot"
);
// "Butter the pan", "flour the surface", "oil a baking dish".
const VERBS = words("butter flour oil salt pepper cream sugar");
const VERB_OBJECTS = words("the a an your both each together it them lightly generously");
const HEDGE =
  /\b(optional(?:ly)?|if desired|if you like|if you have|instead|swap|substitute|without|no|not|never|avoid|skip|such as|or|like|as though|consistency)\b/i;

export function checkStepsListed(recipe: GeneratedRecipe): CheckResult {
  // Group names count as listed: a "Cashew ricotta" group makes "the ricotta" a known component.
  const groups = [...new Set(recipe.ingredients.map((i) => i.group).filter((g): g is string => !!g))];
  const listed = [...recipe.ingredients.map((i) => i.text), ...groups].map(ingredientWords);
  const failures = new Map<string, string>();
  const review = new Map<string, string>();

  numbered(recipe).forEach(({ n, text }) => {
    for (const sentence of text.split(/(?<=[.!?;])\s+/)) {
      const tokens = tokenize(sentence);
      const used = new Array(tokens.length).fill(false);
      for (const term of [...LEXICON, ...PANTRY]) {
        for (let i = 0; i + term.length <= tokens.length; i++) {
          if (!term.every((t, k) => tokens[i + k] === t && !used[i + k])) continue;
          for (let k = 0; k < term.length; k++) used[i + k] = true;

          const next = tokens[i + term.length];
          if (next && NOT_FOOD_AFTER.has(next)) continue;
          // Compare identifying words only, so "bay leaf" matches "2 bay leaves".
          const core = term.some(isCore) ? term.filter(isCore) : term;
          if (listed.some((ing) => core.every((t) => ing.all.has(t)))) continue;

          const label = term.join(" ");
          const where = `step ${n} mentions "${label}", which is not on the ingredient list`;
          if (term.length === 1 && VERBS.has(label) && next && VERB_OBJECTS.has(next)) {
            if (label !== "cream") review.set(label, `${where} (used as a verb)`);
          } else if (PANTRY.includes(term)) {
            review.set(label, `${where} (pantry basic)`);
          } else if (HEDGE.test(sentence)) {
            review.set(label, `${where} (may be optional, an alternative or a comparison)`);
          } else if (listed.some((ing) => term.some((t) => ing.all.has(t)))) {
            review.set(label, `${where} by that name`);
          } else if (!failures.has(label)) {
            failures.set(label, where);
          }
        }
      }
    }
  });

  for (const label of failures.keys()) review.delete(label);
  return result("stepsListed", [...failures.values()], [...review.values()]);
}

function numbered(recipe: GeneratedRecipe): { n: number; text: string }[] {
  return recipe.steps.map((s, i) => ({ n: i + 1, text: s.text }));
}

// ---------------------------------------------------------------------------
// 3. Quantities are present where needed
// ---------------------------------------------------------------------------

const HAS_QUANTITY =
  /\d|[¼½¾⅐-⅞]|\b(one|two|three|four|five|six|seven|eight|nine|ten|twelve|half|quarter|dozen|pinch|pinches|dash|handful|splash|drizzle|knob|few|couple|an?)\b/i;
const NO_QUANTITY_NEEDED =
  /\b(to taste|as needed|for (?:serving|garnish|greasing|the pan|brushing|dusting|sprinkling|drizzling|frying|topping|finishing)|to serve|to garnish|garnish|optional|cooking spray|nonstick spray)\b/i;
const FREE_POUR = words("salt pepper water ice spray");

export function checkQuantities(recipe: GeneratedRecipe): CheckResult {
  const failures: string[] = [];
  const review: string[] = [];
  for (const { text, group } of recipe.ingredients) {
    if (HAS_QUANTITY.test(text) || NO_QUANTITY_NEEDED.test(`${group ?? ""} ${text}`)) continue;
    const { core } = ingredientWords(text);
    if (core.every((t) => FREE_POUR.has(t) || t === "black" || t === "white")) continue;
    failures.push(`"${text}" has no quantity`);
  }
  return result("quantitiesPresent", failures, review);
}

// ---------------------------------------------------------------------------
// 4. Servings match the request
// ---------------------------------------------------------------------------

export function checkServings(recipe: GeneratedRecipe, expected: number): CheckResult {
  const ok = recipe.servings === expected;
  return result(
    "servingsMatch",
    ok ? [] : [`asked for ${expected}, recipe says ${recipe.servings ?? "nothing"}`],
    []
  );
}

export function runChecks(recipe: GeneratedRecipe, expectedServings: number): CheckResult[] {
  return [
    checkIngredientsUsed(recipe),
    checkStepsListed(recipe),
    checkQuantities(recipe),
    checkServings(recipe, expectedServings),
  ];
}
