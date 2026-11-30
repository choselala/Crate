import Foundation
import FoundationModels

/// Groups subject tags into a handful of themes with the on-device model. Small prompt, one call per search.
enum ThemeMaker {
    @Generable
    struct Draft {
        @Guide(description: "3 to 6 themes that split these results in useful ways for browsing.")
        var themes: [Theme]
    }

    @Generable
    struct Theme {
        @Guide(description: "A short, plain theme name of 1 to 3 words, e.g. 'Jazz', 'World War II', 'Science fiction'.")
        var name: String
        @Guide(description: "Subjects from the given list that belong to this theme, copied exactly.")
        var subjects: [String]
    }

    static func themes(subjects: [String], request: String) async -> [(String, [String])] {
        let session = LanguageModelSession(instructions: """
            You organise search results from the Internet Archive into browsing themes. \
            Use only the subjects you are given. Never invent subjects.
            """)
        let prompt = "Search: \(request)\nSubjects:\n" + subjects.map { "- \($0)" }.joined(separator: "\n")
        guard let draft = try? await session.respond(to: prompt, generating: Draft.self).content else { return [] }
        let allowed = Set(subjects)
        var seen = Set<String>()
        return draft.themes.compactMap { t in
            let name = t.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let subs = t.subjects.map { $0.lowercased() }.filter { allowed.contains($0) }
            guard !name.isEmpty, name.count <= 30, !subs.isEmpty, !seen.contains(name.lowercased()) else { return nil }
            seen.insert(name.lowercased())
            return (name, subs)
        }
        .prefix(6).map { $0 }
    }
}
