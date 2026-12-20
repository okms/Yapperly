import Foundation

public enum OfflineTransform: Sendable {
    public struct Config: Sendable, Equatable, Codable {
        public var spokenFormatting: Bool
        public var selfCorrections: Bool
        public var normalizeSpacing: Bool
        public init(spokenFormatting: Bool = false, selfCorrections: Bool = false, normalizeSpacing: Bool = true) {
            self.spokenFormatting = spokenFormatting
            self.selfCorrections = selfCorrections
            self.normalizeSpacing = normalizeSpacing
        }
        public var isActive: Bool { spokenFormatting || selfCorrections }
    }

    public static func apply(_ input: String, config: Config) -> String {
        guard config.isActive, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return input }
        var result = input
        if config.selfCorrections { result = applySelfCorrections(result) }
        if config.spokenFormatting { result = applySpokenFormatting(result) }
        if config.normalizeSpacing { result = normalizeSpacing(result) }
        return result
    }

    // MARK: - Self corrections

    private static func applySelfCorrections(_ input: String) -> String {
        var text = input
        while true {
            // Scratch that first, then replacement markers.
            if let new = applyScratchThat(text) { text = new; continue }
            if let new = applyReplacementMarker(text, phrases: [["no", "wait"], ["actually", "make", "that"], ["i", "mean"]]) {
                text = new; continue
            }
            break
        }
        return text
    }

    private static func isWordChar(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_"
    }

    /// Returns range of a phrase (words separated by whitespace) with word boundaries, or nil.
    private static func findPhrase(_ text: String, _ words: [String]) -> Range<String.Index>? {
        let chars = Array(text)
        var startIdx = 0
        while startIdx < chars.count {
            // Try match at startIdx
            var pos = startIdx
            var matched = true
            var endIdx = pos
            for (wi, word) in words.enumerated() {
                if wi > 0 {
                    // Require at least one whitespace between words
                    guard pos < chars.count, chars[pos].isWhitespace else { matched = false; break }
                    while pos < chars.count, chars[pos].isWhitespace { pos += 1 }
                }
                // Match word case-insensitively
                let wChars = Array(word)
                guard pos + wChars.count <= chars.count else { matched = false; break }
                for k in 0..<wChars.count {
                    if String(chars[pos + k]).lowercased() != String(wChars[k]).lowercased() { matched = false; break }
                }
                if !matched { break }
                pos += wChars.count
                endIdx = pos
            }
            if matched {
                // Boundaries
                let beforeOK = startIdx == 0 || !isWordChar(chars[startIdx - 1])
                let afterOK = endIdx >= chars.count || !isWordChar(chars[endIdx])
                if beforeOK && afterOK {
                    return text.index(text.startIndex, offsetBy: startIdx)..<text.index(text.startIndex, offsetBy: endIdx)
                }
            }
            startIdx += 1
        }
        return nil
    }

    private static func lastBoundaryBefore(_ text: String, _ index: String.Index) -> (index: String.Index, char: Character)? {
        var i = index
        while i > text.startIndex {
            i = text.index(before: i)
            let c = text[i]
            if c == "." || c == "?" || c == "!" || c == "\n" || c == ";" || c == "," || c == "—" {
                return (i, c)
            }
        }
        return nil
    }

    private static func lastSentenceBoundaryBefore(_ text: String, _ index: String.Index) -> (index: String.Index, char: Character)? {
        var i = index
        while i > text.startIndex {
            i = text.index(before: i)
            let c = text[i]
            if c == "." || c == "?" || c == "!" || c == "\n" || c == ";" {
                return (i, c)
            }
        }
        return nil
    }

    private static func applyScratchThat(_ text: String) -> String? {
        guard let range = findPhrase(text, ["scratch", "that"]) else { return nil }
        // Trailing optional , or . after marker
        var end = range.upperBound
        if end < text.endIndex, (text[end] == "," || text[end] == ".") { end = text.index(after: end) }
        if let boundary = lastBoundaryBefore(text, range.lowerBound) {
            let keepBoundary = boundary.char == "." || boundary.char == "?" || boundary.char == "!" || boundary.char == "\n"
            var prefixEnd = boundary.index
            if keepBoundary { prefixEnd = text.index(after: boundary.index) }
            // Remove segment between boundary (or after it) and marker, plus marker+trailing punct.
            // Keep text up to prefixEnd, then text from end.
            let prefix = String(text[..<prefixEnd])
            let suffix = String(text[end...])
            // If prefix ends with space, trim? Keep suffix handling: if prefix non-empty and suffix non-empty, ensure single space separation if needed.
            // Simpler: trim trailing whitespace of prefix if suffix starts with whitespace? We'll join by trimming.
            let trimmedPrefix = prefix.trimmingCharacters(in: .whitespaces)
            let trimmedSuffix = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
            // Preserve boundary char in prefix if kept: trimmedPrefix already includes it.
            if trimmedPrefix.isEmpty { return trimmedSuffix }
            if trimmedSuffix.isEmpty { return trimmedPrefix }
            // If prefix ends with . ? ! or \n, need space between? Use space unless prefix ends with \n.
            if trimmedPrefix.hasSuffix("\n") { return trimmedPrefix + trimmedSuffix }
            return trimmedPrefix + " " + trimmedSuffix
        } else {
            // Only one clause: remove it cleanly; keep suffix after marker if any (unlikely)
            let suffix = String(text[end...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return suffix
        }
    }

    private static func applyReplacementMarker(_ text: String, phrases: [[String]]) -> String? {
        for words in phrases {
            guard let range = findPhrase(text, words) else { continue }
            // Preceded by whitespace/comma/period/boundary or start
            if range.lowerBound > text.startIndex {
                let prev = text[text.index(before: range.lowerBound)]
                guard prev.isWhitespace || prev == "," || prev == "." || prev == "?" || prev == "!" || prev == ";" || prev == "\n" else { continue }
            }
            // Followed by whitespace then replacement text
            guard range.upperBound < text.endIndex, text[range.upperBound].isWhitespace else { continue }
            // Find replacement end: next sentence boundary . ? ! \n, or end
            var replStart = range.upperBound
            while replStart < text.endIndex, text[replStart].isWhitespace { replStart = text.index(after: replStart) }
            var replEnd = replStart
            while replEnd < text.endIndex {
                let c = text[replEnd]
                if c == "." || c == "?" || c == "!" || c == "\n" { break }
                replEnd = text.index(after: replEnd)
            }
            let replacementRaw = String(text[replStart..<replEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !replacementRaw.isEmpty else { continue }
            // Preceding clause: back to the previous sentence boundary
            // (`.`, `?`, `!`, `\n`, `;`). A comma directly before the marker
            // is just a separator, not a clause boundary.
            guard let boundary = lastSentenceBoundaryBefore(text, range.lowerBound) else {
                let suffix = String(text[replEnd...])
                if replacementRaw.isEmpty { return nil }
                return replacementRaw + suffix
            }
            let keepBoundary = boundary.char == "." || boundary.char == "?" || boundary.char == "!" || boundary.char == "\n"
            let clauseStart = text.index(after: boundary.index)
            let preceding = String(text[clauseStart..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            // Prefix up to boundary
            var prefixEnd = boundary.index
            if keepBoundary { prefixEnd = text.index(after: boundary.index) }
            let prefix = String(text[..<prefixEnd])
            let suffix = String(text[replEnd...]) // includes trailing boundary char if any
            // Decide replacement
            let replWords = replacementRaw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let precWords = preceding.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            var newClause: String
            if replWords.count < precWords.count {
                let keepCount = precWords.count - replWords.count
                let kept = precWords.prefix(keepCount)
                newClause = (kept + replWords).joined(separator: " ")
            } else {
                newClause = replacementRaw
            }
            // Compose: prefix + (space if needed) + newClause + suffix
            // If boundary is , ; or — (not kept), prefix ends before it, so just join with space / or directly if newClause at start.
            // If prefix is empty, just newClause + suffix.
            if prefix.isEmpty { return newClause + suffix }
            // Trim trailing whitespace of prefix
            let trimmedPrefix = prefix.trimmingCharacters(in: .whitespaces)
            if trimmedPrefix.isEmpty { return newClause + suffix }
            if trimmedPrefix.hasSuffix("\n") { return trimmedPrefix + newClause + suffix }
            // If prefix ends with sentence delimiter, add space
            return trimmedPrefix + " " + newClause + suffix
        }
        return nil
    }

    // MARK: - Spoken formatting

    private static let formattingRules: [(words: [String], kind: String)] = [
        (["new", "paragraph"], "paragraph"),
        (["new", "line"], "newline"),
        (["newline"], "newline"),
        (["bullet", "point"], "bullet"),
        (["question", "mark"], "question"),
        (["exclamation", "mark"], "exclamation"),
        (["exclamation", "point"], "exclamation"),
        (["full", "stop"], "period"),
        (["period"], "period"),
        (["comma"], "comma"),
        (["semicolon"], "semicolon"),
        (["semi", "colon"], "semicolon"),
        (["colon"], "colon"),
        (["em", "dash"], "dash"),
        (["dash"], "dash"),
        (["open", "quote"], "openQuote"),
        (["close", "quote"], "closeQuote"),
    ]

    private static func applySpokenFormatting(_ input: String) -> String {
        var text = input
        // Longest phrase first
        let sorted = formattingRules.sorted {
            if $0.words.count != $1.words.count { return $0.words.count > $1.words.count }
            return $0.words.joined(separator: " ").count > $1.words.joined(separator: " ").count
        }
        for rule in sorted {
            while let range = findPhrase(text, rule.words) {
                var replacement = ""
                var deleteBeforeSpace = false
                var deleteAfterSpace = false
                switch rule.kind {
                case "paragraph": replacement = "\n\n"; deleteBeforeSpace = true
                case "newline": replacement = "\n"; deleteBeforeSpace = true
                case "bullet":
                    // At start of text/line?
                    let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : nil
                    if range.lowerBound == text.startIndex || before == "\n" {
                        replacement = "- "
                    } else {
                        replacement = "\n- "; deleteBeforeSpace = true
                    }
                case "question": replacement = "?"; deleteBeforeSpace = true
                case "exclamation": replacement = "!"; deleteBeforeSpace = true
                case "period": replacement = "."; deleteBeforeSpace = true
                case "comma": replacement = ","; deleteBeforeSpace = true
                case "semicolon": replacement = ";"; deleteBeforeSpace = true
                case "colon": replacement = ":"; deleteBeforeSpace = true
                case "dash": replacement = " — "; deleteBeforeSpace = true
                case "openQuote": replacement = "\""; deleteAfterSpace = true
                case "closeQuote": replacement = "\""; deleteBeforeSpace = true
                default: replacement = ""
                }
                var start = range.lowerBound
                if deleteBeforeSpace {
                    while start > text.startIndex {
                        let prev = text.index(before: start)
                        if text[prev].isWhitespace && text[prev] != "\n" { start = prev } else { break }
                    }
                }
                var end = range.upperBound
                if deleteAfterSpace {
                    while end < text.endIndex, text[end].isWhitespace, text[end] != "\n" { end = text.index(after: end) }
                }
                text.replaceSubrange(start..<end, with: replacement)
            }
        }
        return text
    }

    // MARK: - Normalization

    private static func normalizeSpacing(_ input: String) -> String {
        var text = input
        // Collapse horizontal spaces
        var collapsed = ""
        var prevSpace = false
        for ch in text {
            if ch == " " || ch == "\t" {
                if !prevSpace { collapsed.append(" ") }
                prevSpace = true
            } else {
                collapsed.append(ch); prevSpace = false
            }
        }
        text = collapsed
        // Remove spaces before punctuation (except quotes handled below)
        var noSpaceBefore = ""
        let punct: Set<Character> = [".", ",", "?", "!", ";", ":"]
        for (idx, ch) in text.enumerated() {
            if ch == " " && idx + 1 < text.count {
                let next = text[text.index(text.startIndex, offsetBy: idx + 1)]
                if punct.contains(next) { continue }
            }
            noSpaceBefore.append(ch)
        }
        text = noSpaceBefore
        // Quotes: remove space after opening quote, and space before closing quote
        // Single pass
        var quoteFixed = ""
        let chars = Array(text)
        for i in 0..<chars.count {
            let ch = chars[i]
            if ch == " " {
                // Space before a quote preceded by alphanumeric/punct -> closing quote
                if i + 1 < chars.count, chars[i + 1] == "\"", i > 0, chars[i - 1] != "\n", chars[i - 1] != " " {
                    continue // skip space
                }
                // Space after a quote followed by alphanumeric -> opening quote
                if i > 0, chars[i - 1] == "\"", i + 1 < chars.count, chars[i + 1].isLetter || chars[i + 1].isNumber {
                    continue
                }
                quoteFixed.append(ch)
            } else {
                quoteFixed.append(ch)
            }
        }
        text = quoteFixed
        // Remove spaces after newline
        var afterNL = ""
        var prevWasNL = false
        for ch in text {
            if ch == "\n" { afterNL.append(ch); prevWasNL = true }
            else if ch == " " && prevWasNL { /* skip */ }
            else { afterNL.append(ch); prevWasNL = false }
        }
        text = afterNL
        // Trim each line
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        text = lines.joined(separator: "\n")
        // Capitalize
        var result = ""
        var needCap = true
        let resultChars = Array(text)
        for (idx, ch) in resultChars.enumerated() {
            if ch.isLetter && needCap {
                result.append(ch.uppercased())
                needCap = false
            } else {
                result.append(ch)
                if ch == "\n" { needCap = true }
                else if (ch == "." || ch == "?" || ch == "!") && idx + 1 < resultChars.count && resultChars[idx + 1] == " " {
                    needCap = true
                }
            }
        }
        return result
    }
}
