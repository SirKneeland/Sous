import Foundation

/// Finds the foods a saved memory says someone cannot or does not eat, so the app can offer
/// to put them on the avoid list.
///
/// New recipes are checked against that list (`HardAvoidCheck`), never against memories,
/// which are free text. "You are allergic to peanuts" protects nobody until it is on the list.
///
/// Dislikes ("You hate olives") are left out on purpose: a hard avoid refuses whole recipes.
/// A wrong guess is cheap, because nothing is added until the user says yes.
public enum AvoidSuggestion {

    /// The foods `memory` rules out that `hardAvoids` does not cover yet, as the memory words them.
    public static func foods(in memory: String, notCoveredBy hardAvoids: [String] = []) -> [String] {
        let line = words(in: memory)
        var found: [[Word]] = []
        for index in line.indices {
            let previous = index > 0 ? line[index - 1].key : ""
            switch line[index].key {
            case "allergic", "allergy", "intolerant", "intolerance", "sensitive", "sensitivity":
                guard !isNegated(at: index, in: line) else { continue }
                // "allergic to peanuts", "allergic reaction to peanuts", "a peanut allergy"
                let next = line[(index + 1)...].drop { $0.key == "reaction" }
                if next.first?.key == "to" {
                    found += list(from: next.startIndex + 1, in: line)
                } else {
                    found += list(endingBefore: index, in: line)
                }
            case "celiac", "coeliac":
                if !isNegated(at: index, in: line) { found.append([Word(text: "gluten", key: "gluten")]) }
            case "avoid", "avoiding":
                if !isNegated(at: index, in: line) { found += list(from: index + 1, in: line) }
            case "eat" where ["dont", "doesnt", "cant", "cannot", "wont", "not", "never", "longer"].contains(previous):
                found += list(from: index + 1, in: line)
            // Only with "can't": "You don't have a stand mixer" is not about food.
            case "have" where isCannot(before: index, in: line),
                 "tolerate" where isCannot(before: index, in: line),
                 "digest" where isCannot(before: index, in: line):
                found += list(from: index + 1, in: line)
            case "free" where index > 1 && HardAvoidCheck.isKnownFamily(previous)
                && ["are", "is", "be", "eat", "cook", "bake", "go", "stay", "need", "strictly", "fully", "completely"]
                    .contains(line[index - 2].key):
                found.append([line[index - 1]])
            default:
                continue
            }
        }

        var seen: Set<[String]> = []
        return found
            .filter { seen.insert($0.map(\.key)).inserted }
            .map { $0.map(\.text).joined(separator: " ") }
            .filter { !HardAvoidCheck.covers($0, hardAvoids: hardAvoids) }
    }

    // MARK: - Reading the sentence

    private struct Word {
        /// As written, lowercased. This is what goes on the avoid list.
        let text: String
        /// Singular and without accents or apostrophes, for comparing.
        let key: String
    }

    /// Commas, "&" and "/" become "and". Anything that ends a thought becomes ".".
    private static func words(in text: String) -> [Word] {
        var result: [Word] = []
        var current = ""
        func finish() {
            if let key = HardAvoidCheck.words(in: current).first { result.append(Word(text: current, key: key)) }
            current = ""
        }
        for character in text.lowercased() {
            if character.isLetter || character.isNumber || character == "'" || character == "’" {
                current.append(character)
                continue
            }
            finish()
            if ",&/".contains(character) { result.append(Word(text: "and", key: "and")) }
            if ".;:()!?—–".contains(character) { result.append(Word(text: ".", key: ".")) }
        }
        finish()
        return result
    }

    /// "You are not allergic to nuts", "You used to avoid dairy".
    private static func isNegated(at index: Int, in line: [Word]) -> Bool {
        line[..<index].reversed().prefix(4).prefix { ![".", "and", "but"].contains($0.key) }
            .contains { ["not", "no", "never", "isnt", "arent", "dont", "doesnt", "longer", "used"].contains($0.key) }
    }

    private static func isCannot(before index: Int, in line: [Word]) -> Bool {
        guard index > 0 else { return false }
        if ["cant", "cannot"].contains(line[index - 1].key) { return true }
        return index > 1 && line[index - 1].key == "not" && line[index - 2].key == "can"
    }

    private static func list(from start: Int, in line: [Word]) -> [[Word]] {
        guard start < line.count else { return [] }
        return foods(from: line[start...].prefix { !endsList.contains($0.key) })
    }

    private static func list(endingBefore end: Int, in line: [Word]) -> [[Word]] {
        let backwards = line[..<end].reversed().prefix { !endsList.contains($0.key) && !["a", "an", "the", "with"].contains($0.key) }
        return foods(from: Array(backwards.reversed())[...])
    }

    private static func foods(from list: ArraySlice<Word>) -> [[Word]] {
        list.split { ["and", "or"].contains($0.key) }.compactMap { item in
            var food = item.drop { padding.contains($0.key) }
            // "spicy food" is a kind of food, not a food called "spicy".
            guard food.last?.key != "food" else { return nil }
            while let last = food.last, padding.contains(last.key) { food.removeLast() }
            guard (1...3).contains(food.count), !food.contains(where: { notAFood.contains($0.key) }) else { return nil }
            return Array(food)
        }
    }

    private static func set(_ text: String) -> Set<String> { Set(text.split(separator: " ").map(String.init)) }

    /// Words that end a list of foods.
    private static let endsList = set("""
        . because since but except unless when whenever if for due at in on so during while after before \
        you your youre i im my he she they his her their is are be has have who which that as like though \
        although even eat avoid hate love like dont doesnt cant cannot can do other rather where from to until not
        """)

    /// Words around a food that are not part of its name.
    private static let padding = set("""
        a an the all any most some certain both every anything everything of kind type very highly extremely \
        severe severely mild mildly serious seriously deadly strict strictly completely totally entirely \
        altogether food containing contain with product eating consuming having also too now anymore \
        alway usually generally mostly
        """)

    /// Words that show the phrase is not one food: "spicy food", "using the microwave", "it".
    private static let notAFood = set("""
        food dish recipe meal ingredient step breakfast lunch dinner snack leftover out late much many lot \
        enough too it them this these those free seasonal pollen dust pet cat dog latex \
        using cooking making buying baking frying grilling boiling washing doing spending wasting turning \
        heating going adding standing measuring microwave oven stove grill
        """)
}
