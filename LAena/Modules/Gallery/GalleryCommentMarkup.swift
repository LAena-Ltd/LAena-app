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

    private static let syntax = try! NSRegularExpression(pattern: #"""
        (?m)^[ \t]{0,3}(?<fence>`{3,}|~{3,})[^\n]*\n[\s\S]*?(?:^[ \t]{0,3}\k<fence>[ \t]*(?=\n|$)|\z)|(?<ticks>`+)[^`]*?\k<ticks>(?!`)|(?<!\\)(?:\\\[(?<bracket>[\s\S]*?)\\\]|(?<!\$)\$\$(?<double>[\s\S]*?)\$\$|\\\((?<paren>[^\n]*?)\\\)|(?<!\$)\$(?![\s$])(?<single>[^$\n]+?)(?<![\s\\])\$(?![\d$]))
        """#)

    static func parse(_ source: String) -> [Block] {
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var markdown = ""
        var formulas: [(marker: String, formula: Formula)] = []
        var cursor = source.startIndex
        for match in syntax.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            guard let matchRange = Range(match.range, in: source) else { continue }
            for (name, display) in [("bracket", true), ("double", true), ("paren", false), ("single", false)] {
                guard let content = Range(match.range(withName: name), in: source) else { continue }
                let latex = source[content].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !latex.isEmpty else { break }
                let marker = "MATH\(nonce)X\(formulas.count)Z"
                markdown += source[cursor..<matchRange.lowerBound]
                markdown += display ? "\n\n\(marker)\n\n" : marker
                formulas.append((marker, Formula(latex: latex, original: String(source[matchRange]), display: display)))
                cursor = matchRange.upperBound
                break
            }
        }
        markdown += source[cursor...]
        guard let parsed = try? AttributedString(markdown: markdown), !parsed.characters.isEmpty else {
            return [block(AttributedString(source), intent: nil, formulas: [])]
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
