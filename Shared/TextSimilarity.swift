import Foundation

/// Lightweight string similarity utilities to suppress OCR jitter and flicker
/// without allocating large buffers inside the 50 MB Broadcast Upload Extension.
public enum TextSimilarity {
    /// Normalizes text for comparison by collapsing whitespace, lowercasing,
    /// and stripping minor punctuation noise.
    public static func normalize(_ text: String) -> String {
        let filtered = text.unicodeScalars.filter { scalar in
            !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(filtered))
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return cleaned
    }

    /// Returns a similarity ratio in `[0.0, 1.0]` where `1.0` means identical.
    /// Uses O(min(m, n)) space Levenshtein distance for typical subtitle lengths,
    /// and falls back to character-bigram Dice coefficient for very long blocks.
    public static func similarity(_ lhs: String, _ rhs: String) -> Double {
        let a = normalize(lhs)
        let b = normalize(rhs)

        if a == b { return 1.0 }
        if a.isEmpty || b.isEmpty { return 0.0 }

        let aChars = Array(a)
        let bChars = Array(b)
        let maxLen = max(aChars.count, bChars.count)

        // For long text (> 240 chars), use fast O(n) bigram Dice coefficient
        if maxLen > 240 {
            return bigramDiceSimilarity(aChars, bChars)
        }

        let distance = levenshteinDistance(aChars, bChars)
        return max(0.0, 1.0 - (Double(distance) / Double(maxLen)))
    }

    /// Returns true if two strings are at least `threshold` similar (e.g. 0.90 = <10% diff).
    public static func isSimilar(_ lhs: String, _ rhs: String, threshold: Double) -> Bool {
        if threshold <= 0 { return false }
        if threshold >= 1.0 { return normalize(lhs) == normalize(rhs) }
        return similarity(lhs, rhs) >= threshold
    }

    private static func levenshteinDistance(_ s: [Character], _ t: [Character]) -> Int {
        let shorter = s.count <= t.count ? s : t
        let longer = s.count <= t.count ? t : s

        let m = shorter.count
        let n = longer.count
        if m == 0 { return n }

        var previous = Array(0...m)
        var current = Array(repeating: 0, count: m + 1)

        for i in 1...n {
            current[0] = i
            let longChar = longer[i - 1]
            for j in 1...m {
                let cost = (longChar == shorter[j - 1]) ? 0 : 1
                current[j] = min(
                    previous[j] + 1,      // deletion
                    current[j - 1] + 1,   // insertion
                    previous[j - 1] + cost // substitution
                )
            }
            swap(&previous, &current)
        }
        return previous[m]
    }

    private static func bigramDiceSimilarity(_ a: [Character], _ b: [Character]) -> Double {
        guard a.count >= 2, b.count >= 2 else { return a == b ? 1.0 : 0.0 }
        var counts: [String: Int] = [:]
        counts.reserveCapacity(a.count)
        for i in 0..<(a.count - 1) {
            let gram = String([a[i], a[i + 1]])
            counts[gram, default: 0] += 1
        }
        var overlap = 0
        for i in 0..<(b.count - 1) {
            let gram = String([b[i], b[i + 1]])
            if let c = counts[gram], c > 0 {
                overlap += 1
                counts[gram] = c - 1
            }
        }
        let total = (a.count - 1) + (b.count - 1)
        return (2.0 * Double(overlap)) / Double(total)
    }
}
