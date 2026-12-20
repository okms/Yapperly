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
        if config.spokenFormatting { result = applySpokenFormatting(result) }
        if config.selfCorrections { result = applySelfCorrections(result) }
        if config.normalizeSpacing {
            result = normalizeSpacing(result, trimLeadingLineWhitespace: result != input)
        }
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

    /// Returns range of a phrase (words separated by whitespace) with word boundaries, starting at `from`, or nil.
    private static func findPhrase(_ text: String, _ words: [String], from startLimit: String.Index? = nil) -> Range<String.Index>? {
        let chars = Array(text)
        var startIdx = startLimit.map { text.distance(from: text.startIndex, to: $0) } ?? 0
        while startIdx < chars.count {
            var pos = startIdx
            var matched = true
            var endIdx = pos
            for (wi, word) in words.enumerated() {
                if wi > 0 {
                    guard pos < chars.count, chars[pos].isWhitespace else { matched = false; break }
                    while pos < chars.count, chars[pos].isWhitespace { pos += 1 }
                }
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
            if c == "." || c == "?" || c == "!" || c.isNewline || c == ";" || c == "," || c == "—" {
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
            if c == "." || c == "?" || c == "!" || c.isNewline || c == ";" {
                return (i, c)
            }
        }
        return nil
    }

    private static func isHorizontalWhitespace(_ c: Character) -> Bool {
        c.isWhitespace && !c.isNewline
    }

    /// Steps backward past whitespace and a single immediately-preceding separator (`,`, `.`, `?`, `!`, `;`, `—`)
    /// so markers like `Wrong thing, scratch that` or `Bob. Actually make that Alice` target the preceding clause.
    private static func clauseEndBeforeMarker(_ text: String, _ markerStart: String.Index) -> String.Index {
        var i = markerStart
        while i > text.startIndex {
            let prev = text.index(before: i)
            if isHorizontalWhitespace(text[prev]) { i = prev } else { break }
        }
        if i > text.startIndex {
            let prev = text.index(before: i)
            let c = text[prev]
            if c == "," || c == "." || c == "?" || c == "!" || c == ";" || c == "—" {
                i = prev
                while i > text.startIndex {
                    let p = text.index(before: i)
                    if isHorizontalWhitespace(text[p]) { i = p } else { break }
                }
            }
        }
        return i
    }

    private static func applyScratchThat(_ text: String) -> String? {
        guard let range = findPhrase(text, ["scratch", "that"]) else { return nil }
        var end = range.upperBound
        if end < text.endIndex, (text[end] == "," || text[end] == ".") { end = text.index(after: end) }
        let searchLimit = clauseEndBeforeMarker(text, range.lowerBound)
        if let boundary = lastBoundaryBefore(text, searchLimit) {
            let keepBoundary = boundary.char == "." || boundary.char == "?" || boundary.char == "!" || boundary.char.isNewline
            var prefixEnd = boundary.index
            if keepBoundary { prefixEnd = text.index(after: boundary.index) }
            let prefix = String(text[..<prefixEnd])
            let suffix = String(text[end...])
            let trimmedPrefix = prefix.trimmingCharacters(in: .whitespaces)
            let trimmedSuffix = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedPrefix.isEmpty { return trimmedSuffix }
            if trimmedSuffix.isEmpty { return trimmedPrefix }
            if trimmedPrefix.last?.isNewline == true { return trimmedPrefix + trimmedSuffix }
            return trimmedPrefix + " " + trimmedSuffix
        } else {
            return String(text[end...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func applyReplacementMarker(_ text: String, phrases: [[String]]) -> String? {
        for words in phrases {
            var searchStart = text.startIndex
            while let range = findPhrase(text, words, from: searchStart) {
                searchStart = range.upperBound
                if range.lowerBound > text.startIndex {
                    let prev = text[text.index(before: range.lowerBound)]
                    guard prev.isWhitespace || prev == "," || prev == "." || prev == "?" || prev == "!" || prev == ";" || prev.isNewline else { continue }
                }
                var replStart = range.upperBound
                if replStart < text.endIndex, text[replStart] == "," {
                    replStart = text.index(after: replStart)
                }
                guard replStart < text.endIndex, isHorizontalWhitespace(text[replStart]) else { continue }
                while replStart < text.endIndex, isHorizontalWhitespace(text[replStart]) { replStart = text.index(after: replStart) }
                var replEnd = replStart
                while replEnd < text.endIndex {
                    let c = text[replEnd]
                    if c == "." || c == "?" || c == "!" || c.isNewline { break }
                    replEnd = text.index(after: replEnd)
                }
                let replacementRaw = String(text[replStart..<replEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !replacementRaw.isEmpty else { continue }

                let clauseEnd = clauseEndBeforeMarker(text, range.lowerBound)
                let boundary = lastSentenceBoundaryBefore(text, clauseEnd)
                let clauseStart: String.Index
                let prefix: String
                if let boundary {
                    let keepBoundary = boundary.char == "." || boundary.char == "?" || boundary.char == "!" || boundary.char.isNewline
                    clauseStart = text.index(after: boundary.index)
                    let prefixEnd = keepBoundary ? text.index(after: boundary.index) : boundary.index
                    prefix = String(text[..<prefixEnd])
                } else {
                    clauseStart = text.startIndex
                    prefix = ""
                }
                let preceding = String(text[clauseStart..<clauseEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
                let suffix = String(text[replEnd...])

                let replWords = replacementRaw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                let precWords = preceding.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                let newClause: String
                if !precWords.isEmpty && replWords.count < precWords.count {
                    let keepCount = precWords.count - replWords.count
                    let kept = precWords.prefix(keepCount)
                    newClause = (kept + replWords).joined(separator: " ")
                } else {
                    newClause = replacementRaw
                }

                let trimmedPrefix = prefix.trimmingCharacters(in: .whitespaces)
                if trimmedPrefix.isEmpty { return newClause + suffix }
                if trimmedPrefix.last?.isNewline == true { return trimmedPrefix + newClause + suffix }
                return trimmedPrefix + " " + newClause + suffix
            }
        }
        return nil
    }

    // MARK: - Spoken formatting

    private static let periodNounPreceders: Set<String> = [
        "a", "the", "this", "that", "one", "each", "every", "per",
        "time", "grace", "waiting", "trial", "billing", "pay", "notice", "probation",
        "study", "class", "free", "short", "long", "brief", "extended",
        "certain", "specific", "given", "same", "entire", "whole",
    ]

    private static func previousWord(in text: String, before index: String.Index) -> String? {
        var end = index
        while end > text.startIndex {
            let prev = text.index(before: end)
            if text[prev].isWhitespace { end = prev } else { break }
        }
        var start = end
        while start > text.startIndex {
            let prev = text.index(before: start)
            if isWordChar(text[prev]) { start = prev } else { break }
        }
        guard start < end else { return nil }
        return String(text[start..<end]).lowercased()
    }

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
        let sorted = formattingRules.sorted {
            let lhsBreak = $0.kind == "paragraph" || $0.kind == "newline"
            let rhsBreak = $1.kind == "paragraph" || $1.kind == "newline"
            if lhsBreak != rhsBreak { return lhsBreak }
            if $0.words.count != $1.words.count { return $0.words.count > $1.words.count }
            return $0.words.joined(separator: " ").count > $1.words.joined(separator: " ").count
        }
        for rule in sorted {
            var searchStart = text.startIndex
            while let range = findPhrase(text, rule.words, from: searchStart) {
                if rule.words == ["period"],
                   let prev = previousWord(in: text, before: range.lowerBound),
                   periodNounPreceders.contains(prev) {
                    searchStart = range.upperBound
                    continue
                }
                var replacement = ""
                var deleteBeforeSpace = false
                var deleteAfterSpace = false
                switch rule.kind {
                case "paragraph": replacement = "\n\n"; deleteBeforeSpace = true
                case "newline": replacement = "\n"; deleteBeforeSpace = true
                case "bullet":
                    var checkStart = range.lowerBound
                    while checkStart > text.startIndex {
                        let prev = text.index(before: checkStart)
                        if isHorizontalWhitespace(text[prev]) { checkStart = prev } else { break }
                    }
                    let before = checkStart > text.startIndex ? text[text.index(before: checkStart)] : nil
                    if checkStart == text.startIndex || before?.isNewline == true {
                        replacement = "- "; deleteBeforeSpace = true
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
                        if isHorizontalWhitespace(text[prev]) { start = prev } else { break }
                    }
                }
                var end = range.upperBound
                if deleteAfterSpace {
                    while end < text.endIndex, isHorizontalWhitespace(text[end]) { end = text.index(after: end) }
                }
                let startOffset = text.distance(from: text.startIndex, to: start)
                text.replaceSubrange(start..<end, with: replacement)
                searchStart = text.index(
                    text.startIndex,
                    offsetBy: startOffset + replacement.count,
                    limitedBy: text.endIndex
                ) ?? text.endIndex
            }
        }
        return text
    }

    // MARK: - Normalization

    private static func normalizeSpacing(_ input: String, trimLeadingLineWhitespace: Bool = true) -> String {
        var text = input
        if trimLeadingLineWhitespace {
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
        }
        // Remove spaces before punctuation
        var noSpaceBefore = ""
        let punct: Set<Character> = [".", ",", "?", "!", ";", ":"]
        let textChars = Array(text)
        for i in 0..<textChars.count {
            let ch = textChars[i]
            if ch == " " && i + 1 < textChars.count && punct.contains(textChars[i + 1]) {
                continue
            }
            noSpaceBefore.append(ch)
        }
        text = noSpaceBefore
        if trimLeadingLineWhitespace {
            // Normalize CRLF/CR line breaks and trim spaces on each line
            let normalizedBreaks = text.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let lines = normalizedBreaks.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            text = lines.joined(separator: "\n")
        }
        // Capitalize sentence starts and line starts (preserving camelCase brands like "iPhone")
        var result = ""
        var needCap = true
        let resultChars = Array(text)
        for (idx, ch) in resultChars.enumerated() {
            if ch.isLetter && needCap {
                let isCamelBrand = ch.isLowercase && idx + 1 < resultChars.count && resultChars[idx + 1].isUppercase
                result.append(isCamelBrand ? String(ch) : ch.uppercased())
                needCap = false
            } else {
                result.append(ch)
                if ch.isNewline { needCap = true }
                else if (ch == "." || ch == "?" || ch == "!") && idx + 1 < resultChars.count && resultChars[idx + 1] == " " {
                    needCap = true
                }
            }
        }
        return result
    }
}
