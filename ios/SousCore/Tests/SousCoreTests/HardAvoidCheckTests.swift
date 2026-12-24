import Testing
@testable import SousCore

/// The ingredient lines are real ones from the 2026-12-23 prompt comparisons, or close to them.
struct HardAvoidCheckTests {

    @Test("Catches the avoided food, its family, and foods that normally contain it", arguments: [
        ("2 large eggs", "eggs"),
        ("1/2 cup mayonnaise", "eggs"),
        ("1 teaspoon Worcestershire sauce", "fish"),
        ("4 anchovies, minced", "seafood"),
        ("2 pounds king crab legs and claws", "shellfish"),
        ("1/2 cup tahini", "sesame"),
        ("2 tablespoons oyster sauce", "gluten"),
        ("1 tablespoon Shaoxing-style rice wine", "gluten"),
        ("1/2 cup Italian breadcrumbs", "celiac disease"),
        ("1/2 cup shaved Pecorino Romano", "lactose intolerant"),
        ("2 tbsp crème fraîche", "dairy"),
        ("1 cup basil pesto", "pine nuts"),
        ("2 tablespoons sliced almonds, toasted", "tree nuts"),
        ("2 tablespoons Peanut Butter", "nut allergy"),
        ("3 ounces guanciale", "pork"),
        ("1/4 cup chopped cilantro", "No cilantro"),
        ("3 tomatoes", "tomato"),
        ("1 cup milk", "eggs and dairy"),
    ])
    func catches(ingredient: String, avoid: String) {
        #expect(HardAvoidCheck.violation(in: ingredient, hardAvoids: [avoid]) == avoid)
    }

    @Test("Allows safe versions and foods that only sound like the avoided one", arguments: [
        ("3 tablespoons gluten-free tamari", "gluten"),
        ("2 tablespoons oyster sauce labeled gluten-free", "gluten"),
        ("8 oz flat rice noodles", "gluten"),
        ("1 cup almond flour", "gluten"),
        ("1/2 cup reserved pasta water", "gluten"),
        ("1/3 cup egg-free mayonnaise", "eggs"),
        ("1/2 cup mayonnaise, egg-free", "eggs"),
        ("1 large eggplant", "eggs"),
        ("1 can full-fat coconut milk", "dairy"),
        ("2 cups shredded dairy-free cheddar-style cheese", "dairy"),
        ("1 cup unsweetened non-dairy milk", "dairy"),
        ("2 tablespoons peanut butter", "dairy"),
        ("1/4 teaspoon cream of tartar", "dairy"),
        ("1 cup basil pesto labeled nut-free", "tree nuts"),
        ("1 butternut squash and a pinch of nutmeg", "nuts"),
        ("8 oz oyster mushrooms", "shellfish"),
        ("1 teaspoon anchovy-free Worcestershire sauce", "fish"),
        ("3 ounces chicken bacon, diced", "pork"),
        ("8 oz firm tofu", "soy sauce"),
        ("fresh thyme", "shellfish"),
    ])
    func allows(ingredient: String, avoid: String) {
        #expect(HardAvoidCheck.violation(in: ingredient, hardAvoids: [avoid]) == nil)
    }

    @Test("Every alternative on the line has to be safe")
    func alternatives() {
        #expect(HardAvoidCheck.violation(in: "1/4 cup soy sauce or gluten-free tamari", hardAvoids: ["gluten"]) == "gluten")
        #expect(HardAvoidCheck.violation(in: "1 cup milk/oat milk", hardAvoids: ["dairy"]) == "dairy")
        #expect(HardAvoidCheck.violation(in: "1 cup oat or almond milk", hardAvoids: ["dairy"]) == nil)
    }

    @Test("A line free of one allergen can still break another")
    func freeOfTheWrongThing() {
        #expect(HardAvoidCheck.violation(in: "1/4 cup peanut-free almonds", hardAvoids: ["peanuts", "tree nuts"]) == "tree nuts")
    }

    @Test("No avoids, or empty ones, allow everything")
    func nothingToAvoid() {
        #expect(HardAvoidCheck.violation(in: "2 large eggs", hardAvoids: []) == nil)
        #expect(HardAvoidCheck.violation(in: "2 large eggs", hardAvoids: ["", " , "]) == nil)
    }
}
