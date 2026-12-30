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

/// Filters out iOS status-bar artifacts (clock, battery, signal badges) and prevents
/// self-echo feedback loops when the floating PiP subtitle window overlaps the screen.
public enum OCRTextFilter {
    private static let statusBarTokens: Set<String> = [
        "5g", "4g", "3g", "lte", "wi-fi", "wifi", "vpn", "sos"
    ]

    /// Filters raw Vision OCR lines by removing status bar artifacts, pure numeric/symbol noise,
    /// and duplicate adjacent lines.
    public static func filterRecognizedLines(_ lines: [String]) -> String {
        var kept: [String] = []
        kept.reserveCapacity(lines.count)

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !isNoiseLine(line) else { continue }
            if kept.last == line { continue }
            kept.append(line)
        }
        return kept.joined(separator: "\n")
    }

    /// Removes lines from incoming OCR text that echo our own recently displayed PiP
    /// translated subtitles or status prompts.
    public static func stripSelfEcho(from rawText: String, recentPiPOutputs: [String]) -> String {
        let lines = rawText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !isNoiseLine($0) }

        guard !lines.isEmpty else { return "" }

        let normalizedOutputs = recentPiPOutputs
            .flatMap { $0.components(separatedBy: .newlines) }
            .map { TextSimilarity.normalize($0) }
            .filter { $0.count >= 2 }

        guard !normalizedOutputs.isEmpty else {
            return lines.joined(separator: "\n")
        }

        let filtered = lines.filter { line in
            let normLine = TextSimilarity.normalize(line)
            guard normLine.count >= 2 else { return false }

            for output in normalizedOutputs {
                if normLine == output { return false }
                if normLine.count >= 4, output.contains(normLine) { return false }
                if output.count >= 4, normLine.contains(output) { return false }
                if TextSimilarity.similarity(normLine, output) >= 0.72 { return false }
            }
            return true
        }

        return filtered.joined(separator: "\n")
    }

    /// Detects common iOS status-bar artifacts and unreadable single-glyph OCR noise.
    public static func isNoiseLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }

        let lowered = trimmed.lowercased()
        if statusBarTokens.contains(lowered) { return true }

        // Must contain at least one letter (Latin/CJK/Kana/Hangul/Cyrillic/etc.)
        let letterScalars = trimmed.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        if letterScalars.isEmpty {
            // Pure numbers, timestamps ("3:24", "00:04"), battery ("64%"), or punctuation ("...")
            return true
        }

        // Single stray ASCII letter with symbols/digits (e.g., "3:24 A", "644'", "A |")
        let hasNonASCII = trimmed.unicodeScalars.contains { !$0.isASCII }
        if !hasNonASCII {
            if letterScalars.count <= 1 { return true }
            // Clock-like pattern with a stray trailing icon hallucination (e.g., "3:24 A", "3:22 1t")
            if trimmed.range(of: #"^\d{1,2}:\d{2}(\s*[^\s]{1,3})?$"#, options: .regularExpression) != nil {
                return true
            }
        }

        return false
    }
}
