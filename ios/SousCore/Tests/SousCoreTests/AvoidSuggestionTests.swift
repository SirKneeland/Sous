import Testing
@testable import SousCore

struct AvoidSuggestionTests {

    @Test("Finds the foods in the ways people state an allergy or an avoid", arguments: [
        ("You are allergic to peanuts", ["peanuts"]),
        ("You're allergic to tree nuts, shellfish and eggs", ["tree nuts", "shellfish", "eggs"]),
        ("You have a severe peanut allergy", ["peanut"]),
        ("You have peanut and shellfish allergies", ["peanut", "shellfish"]),
        ("You have an allergy to kiwi", ["kiwi"]),
        ("You get an allergic reaction to sesame", ["sesame"]),
        ("Your son is allergic to nuts", ["nuts"]),
        ("You cook for two kids and one has a dairy allergy", ["dairy"]),
        ("You are lactose intolerant", ["lactose"]),
        ("You have celiac disease", ["gluten"]),
        ("You are gluten-free", ["gluten"]),
        ("You avoid cilantro", ["cilantro"]),
        ("I avoid garlic.", ["garlic"]),
        ("You avoid eating pork because of your diet", ["pork"]),
        ("You avoid all kinds of dairy products", ["dairy"]),
        ("You avoid gluten, and your daughter can't have eggs", ["gluten", "eggs"]),
        ("You don’t eat pork or shellfish", ["pork", "shellfish"]),
        ("You no longer eat veal", ["veal"]),
        ("You can not have soy", ["soy"]),
        ("You avoid crème fraîche", ["crème fraîche"]),
        ("You don't eat anything containing fish", ["fish"]),
    ])
    func finds(memory: String, foods: [String]) {
        #expect(AvoidSuggestion.foods(in: memory) == foods)
    }

    @Test("Stays quiet about everything else", arguments: [
        "You love peanuts",
        "You hate mushrooms",
        "You cook on induction",
        "You don't have a stand mixer",
        "You are not allergic to peanuts",
        "You are no longer allergic to eggs",
        "You used to avoid dairy",
        "You have no food allergies",
        "You have seasonal allergies",
        "You avoid spicy food",
        "You avoid using the microwave",
        "You avoid frying",
        "You avoid recipes with too many steps",
        "You don't eat breakfast",
        "You don't eat out much",
        "You love gluten-free pasta",
        "You prefer hands-free cooking",
        "You have free time on weekends",
        "You are allergic",
        "avoid",
        "",
    ])
    func ignores(memory: String) {
        #expect(AvoidSuggestion.foods(in: memory).isEmpty)
    }

    @Test("Leaves out foods the list already covers", arguments: [
        ("You are allergic to peanuts", ["Peanuts"], []),
        ("You are allergic to peanuts", ["nuts"], []),
        ("You are allergic to nuts", ["peanuts"], ["nuts"]),
        ("You are allergic to nuts", ["tree nuts"], ["nuts"]),
        ("You are allergic to nuts", ["tree nuts", "peanuts"], []),
        ("You are allergic to shrimp", ["seafood"], []),
        ("You are allergic to shellfish", ["shrimp"], ["shellfish"]),
        ("You are lactose intolerant", ["dairy"], []),
        ("You have celiac disease", ["wheat"], []),
        ("You avoid cilantro and dill", ["cilantro"], ["dill"]),
    ])
    func alreadyCovered(memory: String, avoids: [String], left: [String]) {
        #expect(AvoidSuggestion.foods(in: memory, notCoveredBy: avoids) == left)
    }

    @Test("What it suggests is something the recipe check understands", arguments: [
        ("You have a severe peanut allergy", "1/4 cup chopped roasted peanuts"),
        ("You are allergic to eggs", "1/2 cup mayonnaise"),
        ("You have celiac disease", "1/2 cup breadcrumbs"),
        ("You are lactose intolerant", "1/2 cup shaved Pecorino Romano"),
        ("You avoid cilantro", "2 tbsp chopped cilantro"),
    ])
    func protects(memory: String, ingredient: String) {
        let avoids = AvoidSuggestion.foods(in: memory)
        #expect(HardAvoidCheck.violation(in: ingredient, hardAvoids: avoids) != nil)
    }
}
