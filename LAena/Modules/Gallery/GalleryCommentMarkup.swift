import Foundation

/// Markdown의 코드 구간 밖에서만 LaTeX를 분리하고, 나머지 서식은 Foundation으로 파싱합니다.
struct GalleryCommentMarkup {
    enum Span {
        case text(AttributedString)
        case formula(Formula)
    }

    struct Formula {
        var latex: String
        var original: String
        var display: Bool
    }

    struct Block {
        var spans: [Span]
        var header: Bool
        var code: Bool
        var quote: Bool
        var marker: String?
        var indent: Int
    }

    private static let codePattern = #"""
        ^[ \t]{0,3}(?<fence>`{3,}|~{3,})[^\n]*\n[\s\S]*?(?:^[ \t]{0,3}\k<fence>[ \t]*(?=\r?$)|\z)|(?<ticks>`+)[^`]*?\k<ticks>(?!`)
        """#

    private static let mathFencePattern = #"""
        ^[ \t]{0,3}(?<mathFence>`{3,}|~{3,})[ \t]*(?i:math|latex|tex)[ \t]*\r?\n(?<fenced>[\s\S]*?)^[ \t]{0,3}\k<mathFence>[ \t]*(?=\r?$)
        """#
    private static let mathPattern = #"""
        (?<!\\)(?:(?<bracketSlash>\\{1,2})\[(?<bracket>[\s\S]*?)\k<bracketSlash>\]|(?<!\$)\$\$(?<double>[\s\S]*?)\$\$|(?<parenSlash>\\{1,2})\((?<paren>(?:[^\r\n]|\r?\n(?!\r?\n))*?)\k<parenSlash>\)|(?<environment>\\begin\{(?<environmentName>align\*?|aligned|gather\*?|gathered|equation\*?|split|cases|[bBpPvV]?matrix)\}[\s\S]*?\\end\{\k<environmentName>\})|(?<!\$)\$(?![\s$])(?<single>[^$\n]+?)(?<![\s\\])\$(?![\d$]))
        """#

    private static let syntax = try! NSRegularExpression(pattern: "(?m)" + [mathFencePattern, codePattern, mathPattern].joined(separator: "|"))
    private static let strong = try! NSRegularExpression(pattern: "(?m)" + codePattern + #"|(?<strong>(?<![\\*])(?<stars>\*{2,3})(?![*\s])[^\r\n]+?(?<![\\*\s])\k<stars>(?!\*))"#)

    static func parse(_ source: String) -> [Block] {
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var markdown = ""
        var formulas: [(marker: String, formula: Formula)] = []
        var cursor = source.startIndex
        for match in syntax.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            guard let matchRange = Range(match.range, in: source) else { continue }
            for name in ["fenced", "bracket", "double", "environment", "paren", "single"] {
                guard let content = Range(match.range(withName: name), in: source) else { continue }
                let latex = normalizedMath(String(source[content]), fenced: name == "fenced")
                guard !latex.isEmpty else { break }
                let display = name != "paren" && name != "single"
                let marker = "MATH\(nonce)X\(formulas.count)Z"
                markdown += source[cursor..<matchRange.lowerBound]
                markdown += display ? "\n\n\(marker)\n\n" : marker
                formulas.append((marker, Formula(latex: latex, original: String(source[matchRange]), display: display)))
                cursor = matchRange.upperBound
                break
            }
        }
        markdown += source[cursor...]
        let (localizedMarkdown, boundary) = koreanEmphasis(in: markdown)
        guard var parsed = try? AttributedString(markdown: localizedMarkdown), !parsed.characters.isEmpty else {
            return [block(AttributedString(source), intent: nil, formulas: [])]
        }
        if let boundary {
            while let range = parsed.range(of: boundary) { parsed.removeSubrange(range) }
        }

        var blocks: [Block] = []
        var start = parsed.startIndex
        var intent = parsed.runs.first?.presentationIntent
        for run in parsed.runs where run.presentationIntent != intent {
            blocks.append(block(AttributedString(parsed[start..<run.range.lowerBound]), intent: intent, formulas: formulas))
            start = run.range.lowerBound
            intent = run.presentationIntent
        }
        blocks.append(block(AttributedString(parsed[start...]), intent: intent, formulas: formulas))
        return blocks
    }

    private static func koreanEmphasis(in source: String) -> (String, String?) {
        // 바깥쪽에 구두점을 잠시 넣으면 CommonMark가 한글 조사에 붙은 강조 범위를 인식합니다.
        var boundary = "⸹⸼⸹"
        while source.contains(boundary) { boundary += "⸼" }
        var text = ""
        var cursor = source.startIndex
        for match in strong.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            guard let range = Range(match.range(withName: "strong"), in: source) else { continue }
            let left = source[..<range.lowerBound].last.map(isHangul) == true
            let right = source[range.upperBound...].first.map(isHangul) == true
            guard left || right else { continue }
            text += source[cursor..<range.lowerBound]
            if left { text += boundary }
            text += source[range]
            if right { text += boundary }
            cursor = range.upperBound
        }
        guard cursor != source.startIndex else { return (source, nil) }
        return (text + source[cursor...], boundary)
    }

    private static func isHangul(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first?.value else { return false }
        return (0xAC00...0xD7A3).contains(scalar) || (0x1100...0x11FF).contains(scalar)
    }

    private static func normalizedMath(_ source: String, fenced: Bool) -> String {
        var latex = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if fenced {
            for (open, close) in [(#"\["#, #"\]"#), (#"\("#, #"\)"#), ("$$", "$$"), ("$", "$")] {
                guard latex.hasPrefix(open), latex.hasSuffix(close), latex.count >= open.count + close.count else { continue }
                latex = String(latex.dropFirst(open.count).dropLast(close.count))
                break
            }
        }
        for (name, alias) in [("align", "aligned"), ("align*", "aligned"), ("gather*", "gather"), ("gathered", "gather")] {
            latex = latex.replacingOccurrences(of: "\\begin{\(name)}", with: "\\begin{\(alias)}")
                .replacingOccurrences(of: "\\end{\(name)}", with: "\\end{\(alias)}")
        }
        for name in ["equation", "equation*"] {
            latex = latex.replacingOccurrences(of: "\\begin{\(name)}", with: "")
                .replacingOccurrences(of: "\\end{\(name)}", with: "")
        }
        return latex.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func block(_ text: AttributedString, intent: PresentationIntent?,
                              formulas: [(marker: String, formula: Formula)]) -> Block {
        let components = intent?.components ?? []
        var marker: String?
        var indent = 0
        var header = false
        var code = false
        var quote = false
        for (index, component) in components.enumerated() {
            switch component.kind {
            case .header: header = true
            case .codeBlock: code = true
            case .blockQuote: quote = true
            case .listItem(let ordinal):
                indent += 1
                if marker == nil, let list = components.dropFirst(index + 1).first {
                    if case .orderedList = list.kind { marker = "\(ordinal)." } else { marker = "•" }
                }
            default: break
            }
        }

        var spans: [Span] = []
        var start = text.startIndex
        for (marker, formula) in formulas {
            guard let range = text.range(of: marker), range.lowerBound >= start else { continue }
            if start < range.lowerBound { spans.append(.text(AttributedString(text[start..<range.lowerBound]))) }
            spans.append(.formula(formula))
            start = range.upperBound
        }
        if start < text.endIndex { spans.append(.text(AttributedString(text[start...]))) }
        return Block(spans: spans, header: header, code: code, quote: quote,
                     marker: marker, indent: max(0, indent - 1))
    }
}
