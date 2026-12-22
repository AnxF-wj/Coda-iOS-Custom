import Foundation

/// Small `NSRegularExpression` wrapper so parsing code does not depend on
/// Swift Regex (iOS 16+).
struct CompatRegexMatch {
    let range: Range<String.Index>
    let text: String
    /// Capture groups, index 0 is the full match. Missing groups are `nil`.
    let groups: [String?]

    subscript(_ index: Int) -> String? {
        index < groups.count ? groups[index] : nil
    }
}

enum CompatRegex {
    static func firstMatch(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> CompatRegexMatch? {
        matches(pattern, in: text, options: options).first
    }

    static func matches(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [CompatRegexMatch] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: fullRange).compactMap { result in
            guard let range = Range(result.range, in: text) else { return nil }
            var groups: [String?] = []
            groups.reserveCapacity(result.numberOfRanges)
            for index in 0..<result.numberOfRanges {
                let nsRange = result.range(at: index)
                if nsRange.location == NSNotFound {
                    groups.append(nil)
                } else if let groupRange = Range(nsRange, in: text) {
                    groups.append(String(text[groupRange]))
                } else {
                    groups.append(nil)
                }
            }
            return CompatRegexMatch(range: range, text: String(text[range]), groups: groups)
        }
    }
}
