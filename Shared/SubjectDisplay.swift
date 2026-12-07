import Foundation

/// Presentation only: the original subject remains available in the app and accessibility labels.
enum SubjectDisplay {
    static func name(_ subject: String) -> String {
        let cleaned = subject.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let key = cleaned.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "lv_LV"))
        if key.contains("kriev") && key.contains("val") { return "Krievu valoda" }
        if key.contains("angl") && key.contains("val") { return "Angļu valoda" }
        if key.contains("vacu") && key.contains("val") { return "Vācu valoda" }
        if key.contains("valod") && key.contains("kultur") && key.contains("izpa") {
            return "Valoda un kultūra"
        }
        // Keep unknown names intact rather than inventing ambiguous word fragments.
        return cleaned
    }
    /// For one-line rows (week view): drops a trailing "(1.l.)" note and shortens long later words,
    /// "Programmas izstrādes process" → "Programmas izst. proc.". The first word stays whole.
    static func short(_ subject: String) -> String {
        let base = name(subject).replacingOccurrences(of: #"\s*\([^()]*\)\s*$"#, with: "", options: .regularExpression)
        guard base.count > 16 else { return base }
        let words = base.split(separator: " ").map(String.init)
        let rest = words.dropFirst().map { word -> String in
            let bare = word.hasSuffix(".") ? String(word.dropLast()) : word
            return bare.count > 5 ? String(bare.prefix(4)) + "." : word
        }
        return ([words[0]] + rest).joined(separator: " ")
    }
}
