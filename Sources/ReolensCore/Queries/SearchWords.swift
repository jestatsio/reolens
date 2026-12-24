import Foundation

/// How a search compares words: in the API, in its clients and in the app.
public enum SearchWords {
    /// The whole words of a text, without case and accents.
    public static func split(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    /// The same words without a final "s", so "dogs" finds "dog" and "dog" finds "dogs".
    public static func set(_ text: String) -> Set<String> {
        // An "s" alone, as in "dog's", would leave an empty word that no text has.
        Set(split(text).map { $0.hasSuffix("s") ? String($0.dropLast()) : $0 }).subtracting([""])
    }
}
