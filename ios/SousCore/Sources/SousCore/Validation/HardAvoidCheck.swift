import Foundation

/// Decides whether an ingredient line breaks one of the user's hard avoids.
///
/// Used on newly generated recipes, where the prompt alone was not reliable: it put
/// Worcestershire sauce, which contains anchovies, in "fish-free" salads.
///
/// Stricter than a text search in one way and looser in another:
/// - It knows what common foods contain, so mayonnaise breaks "eggs" and crab "shellfish".
/// - It accepts a line that says it is free of the avoided food ("gluten-free tamari").
///
/// It lists foods that *normally* contain something. It cannot vouch for one that only
/// sometimes does, such as stock for someone avoiding gluten, and it never sees allergies
/// saved as memories, which are free text (see `AvoidSuggestion`).
public enum HardAvoidCheck {

    /// The first hard avoid `ingredient` breaks, as the user typed it, or nil when none.
    public static func violation(in ingredient: String, hardAvoids: [String]) -> String? {
        let alternatives = split(words(in: ingredient, separators: "/", separatorWord: "or"), on: "or")
        for avoid in hardAvoids {
            for food in foods(in: avoid) {
                let families: [Family?] = aliases[food.joined(separator: " ")].map { $0 } ?? [nil]
                // "Butter or dairy-free butter": every alternative has to be safe by itself.
                for family in families
                where alternatives.contains(where: { breaks($0, food: food, family: family) }) {
                    return avoid.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return nil
    }

    /// Whether the list already protects against `food`: "nuts" covers "peanuts", but
    /// "peanuts" does not cover "nuts".
    static func covers(_ food: String, hardAvoids: [String]) -> Bool {
        let listed = hardAvoids.flatMap(foods(in:))
        return foods(in: food).allSatisfy { wanted in
            if listed.contains(wanted) { return true }
            guard let families = aliases[wanted.joined(separator: " ")] else {
                return violation(in: food, hardAvoids: hardAvoids) != nil
            }
            return families.allSatisfy { family in
                listed.contains { aliases[$0.joined(separator: " ")]?.contains(family) == true }
            }
        }
    }

    /// Whether `food`, a singular lowercase word, names a whole family such as gluten or dairy.
    static func isKnownFamily(_ food: String) -> Bool { aliases[food] != nil }

    // MARK: - Matching

    private static func breaks(_ line: [String], food: [String], family: Family?) -> Bool {
        for name in [food] + (family?.freeNames ?? []) {
            for start in positions(of: name, in: line) {
                let end = start + name.count
                if end < line.count, line[end] == "free" { return false }
                if start > 0, ["non", "no", "without"].contains(line[start - 1]) { return false }
            }
        }
        if let family, !family.plantLabels.isDisjoint(with: line) { return false }

        var line = line
        for phrase in family?.harmless ?? [] {
            for start in positions(of: phrase, in: line) {
                line.replaceSubrange(start..<(start + phrase.count),
                                     with: Array(repeating: "_", count: phrase.count))
            }
        }
        return ([food] + (family?.sources ?? [])).contains { source in
            positions(of: source, in: line).contains { start in
                let end = start + source.count
                return !(end < line.count && line[end] == "free")
            }
        }
    }

    private static func positions(of phrase: [String], in line: [String]) -> [Int] {
        guard !phrase.isEmpty, phrase.count <= line.count else { return [] }
        return (0...(line.count - phrase.count)).filter { Array(line[$0..<($0 + phrase.count)]) == phrase }
    }

    // MARK: - Reading text

    /// The foods named by one entry of the avoid list: "No eggs and dairy" is egg, dairy.
    private static func foods(in avoid: String) -> [[String]] {
        split(words(in: avoid, separators: ",;&/", separatorWord: "and"), on: "and").compactMap { entry in
            let named = entry.filter { !filler.contains($0) }
            let food = named.filter { !["celiac", "coeliac", "disease"].contains($0) }
            if !food.isEmpty { return food }
            return named.contains("celiac") || named.contains("coeliac") ? ["gluten"] : nil
        }
    }

    /// Lowercase singular words without accents. A separator that sits before a letter
    /// becomes `separatorWord`, so "milk/cream" splits and "1/2 cup" does not.
    static func words(in text: String, separators: String = "", separatorWord: String = "") -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
        var result: [String] = []
        var current = ""
        func finish() {
            if !current.isEmpty { result.append(singular(current)) }
            current = ""
        }
        var index = folded.startIndex
        while index < folded.endIndex {
            let character = folded[index]
            let next = folded.index(after: index)
            if character.isASCII, character.isLetter || character.isNumber {
                current.append(character)
            } else if character != "'" && character != "’" {
                finish()
                if separators.contains(character),
                   let following = folded[next...].first(where: { $0 != " " }), following.isLetter {
                    result.append(separatorWord)
                }
            }
            index = next
        }
        finish()
        return result
    }

    private static func split(_ words: [String], on separator: String) -> [[String]] {
        words.split(separator: separator).map(Array.init)
    }

    private static func singular(_ word: String) -> String {
        if word.count > 4, word.hasSuffix("ies") { return word.dropLast(3) + "y" }
        if ["oes", "ches", "shes", "xes", "sses"].contains(where: word.hasSuffix) { return String(word.dropLast(2)) }
        if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
        return word
    }

    /// Words around a food in an avoid list that say nothing about which food it is.
    private static let filler = Set(phrase(
        "no any all product allergy allergic allergen free to intolerance intolerant anything with "
        + "containing food in it strictly severe strict"
    ))

    // MARK: - What foods contain

    private struct Family: Equatable, Sendable {
        /// Foods that normally contain the avoided thing.
        let sources: [[String]]
        /// Phrases that contain a source word but are fine ("coconut milk" for dairy).
        let harmless: [[String]]
        /// Names that clear a line when followed by "free".
        let freeNames: [[String]]
        /// Labels that clear a line by themselves.
        let plantLabels: Set<String>

        init(sources: [String], harmless: [String], freeNames: [String], plantLabels: [String]) {
            self.sources = sources.map(HardAvoidCheck.phrase)
            self.harmless = harmless.map(HardAvoidCheck.phrase)
            self.freeNames = freeNames.map(HardAvoidCheck.phrase)
            self.plantLabels = Set(plantLabels)
        }
    }

    private static func phrase(_ text: String) -> [String] {
        words(in: text)
    }

    /// How people write an avoid, and which foods it covers. Anything else is matched as typed.
    private static let aliases: [String: [Family]] = [
        "gluten": [gluten],
        "wheat": [gluten],
        "dairy": [dairy],
        "milk": [dairy],
        "lactose": [dairy],
        "egg": [egg],
        "peanut": [peanut],
        "tree nut": [treeNut],
        "nut": [treeNut, peanut],
        "pine nut": [pineNut],
        "shellfish": [shellfish],
        "fish": [fish],
        "seafood": [fish, shellfish],
        "soy": [soy],
        "soya": [soy],
        "sesame": [sesame],
        "pork": [pork],
    ]

    private static let gluten = Family(
        sources: [
            "wheat", "barley", "rye", "semolina", "farro", "bulgur", "couscous", "seitan", "spelt",
            "flour", "bread", "breadcrumb", "panko", "crouton", "baguette", "brioche", "pita",
            "naan", "pasta", "spaghetti", "macaroni", "lasagna", "fettuccine", "linguine", "penne",
            "fusilli", "rigatoni", "orzo", "noodle", "ramen", "udon", "soy sauce", "oyster sauce",
            "hoisin", "teriyaki sauce", "shaoxing", "beer", "malt vinegar",
        ],
        harmless: [
            "rice flour", "corn flour", "almond flour", "coconut flour", "chickpea flour",
            "tapioca flour", "potato flour", "cassava flour", "buckwheat flour", "oat flour",
            "rice noodle", "glass noodle", "rice vermicelli", "rice pasta", "corn pasta",
            "lentil pasta", "chickpea pasta", "rice stick noodle", "sweet potato noodle",
            "zucchini noodle", "shirataki noodle", "pasta water", "pasta cooking water",
            "pasta sauce", "ginger beer", "root beer",
        ],
        freeNames: ["gluten", "wheat"],
        plantLabels: []
    )
    private static let dairy = Family(
        sources: [
            "milk", "buttermilk", "butter", "ghee", "cheese", "cream", "creme fraiche",
            "half and half", "yogurt", "whey", "parmesan", "parmigiano", "pecorino", "cheddar",
            "mozzarella", "ricotta", "feta", "gruyere", "mascarpone", "paneer", "gouda",
            "provolone", "monterey jack", "queso",
        ],
        harmless: [
            "coconut milk", "oat milk", "almond milk", "soy milk", "rice milk", "cashew milk",
            "hemp milk", "pea milk", "nut milk", "plant milk", "plant based milk", "coconut cream",
            "cashew cream", "oat cream", "cream of tartar", "cream of coconut", "coconut yogurt",
            "soy yogurt", "almond yogurt", "plant based yogurt", "peanut butter", "almond butter",
            "cashew butter", "sunflower butter", "sunflower seed butter", "seed butter",
            "nut butter", "cocoa butter", "apple butter", "plant based butter", "plant butter",
            "butter bean", "butter lettuce",
        ],
        freeNames: ["dairy", "milk", "lactose"],
        plantLabels: ["vegan"]
    )
    private static let egg = Family(
        sources: [
            "egg", "yolk", "mayonnaise", "mayo", "aioli", "meringue", "hollandaise",
        ],
        harmless: [
            "flax egg", "chia egg", "egg replacer",
        ],
        freeNames: ["egg"],
        plantLabels: ["vegan"]
    )
    private static let peanut = Family(
        sources: [
            "peanut", "satay",
        ],
        harmless: [],
        freeNames: ["peanut", "nut"],
        plantLabels: []
    )
    private static let treeNut = Family(
        sources: [
            "nut", "almond", "cashew", "walnut", "pecan", "pistachio", "hazelnut", "macadamia",
            "pine nut", "praline", "marzipan", "pesto",
        ],
        harmless: [
            "water chestnut",
        ],
        freeNames: ["tree nut", "nut"],
        plantLabels: []
    )
    private static let pineNut = Family(
        sources: [
            "pine nut", "pesto",
        ],
        harmless: [],
        freeNames: ["pine nut", "tree nut", "nut"],
        plantLabels: []
    )
    private static let shellfish = Family(
        sources: [
            "shellfish", "shrimp", "prawn", "crab", "lobster", "crawfish", "crayfish",
            "langoustine", "scallop", "clam", "mussel", "oyster", "squid", "calamari", "octopus",
        ],
        harmless: [
            "oyster mushroom",
        ],
        freeNames: ["shellfish"],
        plantLabels: ["vegan", "vegetarian"]
    )
    private static let fish = Family(
        sources: [
            "fish", "anchovy", "salmon", "tuna", "cod", "halibut", "tilapia", "trout", "sardine",
            "mackerel", "haddock", "snapper", "worcestershire", "dashi", "bonito",
        ],
        harmless: [],
        freeNames: ["fish", "anchovy"],
        plantLabels: ["vegan", "vegetarian"]
    )
    private static let soy = Family(
        sources: [
            "soy", "soya", "soybean", "tofu", "tempeh", "edamame", "miso", "tamari", "teriyaki",
            "hoisin",
        ],
        harmless: [],
        freeNames: ["soy"],
        plantLabels: []
    )
    private static let sesame = Family(
        sources: [
            "sesame", "tahini", "halva", "hummus",
        ],
        harmless: [],
        freeNames: ["sesame"],
        plantLabels: []
    )
    private static let pork = Family(
        sources: [
            "pork", "bacon", "ham", "prosciutto", "pancetta", "guanciale", "chorizo", "lard",
            "salami", "pepperoni", "mortadella",
        ],
        harmless: [
            "turkey bacon", "beef bacon", "chicken bacon", "turkey ham", "mushroom bacon",
            "coconut bacon", "tempeh bacon", "beef chorizo", "chicken chorizo", "soy chorizo",
        ],
        freeNames: ["pork"],
        plantLabels: ["vegan", "vegetarian"]
    )
}
