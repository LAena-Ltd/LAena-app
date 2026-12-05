import SwiftMath
import SwiftUI
import UIKit

/// AI 응답을 Markdown과 LaTeX 서식이 적용된 네이티브 텍스트로 표시합니다.
struct GalleryCommentText: View {
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var mathSize = 17.0
    private let blocks: [GalleryCommentMarkup.Block]

    init(text: String) {
        blocks = GalleryCommentMarkup.parse(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { index in
                blockView(blocks[index])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: GalleryCommentMarkup.Block) -> some View {
        if block.spans.count == 1, case .formula(let formula) = block.spans[0], formula.display {
            if let (image, _) = render(formula) {
                ScrollView(.horizontal) {
                    Image(uiImage: image).accessibilityLabel(Text(verbatim: formula.latex))
                }
            } else {
                Text(verbatim: formula.original)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if let marker = block.marker { Text(verbatim: marker).foregroundStyle(.secondary) }
                inlineText(block.spans)
                    .font(block.header ? .headline : block.code ? .system(.body, design: .monospaced) : .body)
                    .foregroundStyle(block.quote ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(block.indent) * 14)
        }
    }

    private func inlineText(_ spans: [GalleryCommentMarkup.Span]) -> Text {
        spans.reduce(Text("")) { result, span in
            let next: Text
            switch span {
            case .text(let text):
                next = Text(text)
            case .formula(let formula):
                if let (image, descent) = render(formula) {
                    next = Text(Image(uiImage: image)).baselineOffset(-descent)
                } else {
                    next = Text(verbatim: formula.original)
                }
            }
            return Text("\(result)\(next)")
        }
    }

    private func render(_ formula: GalleryCommentMarkup.Formula) -> (UIImage, CGFloat)? {
        // 매우 긴 식은 원문으로 표시해 작은 화면에서 과도하게 큰 비트맵을 피합니다.
        guard formula.latex.utf8.count <= 512 else { return nil }
        var math = MathImage(latex: formula.latex, fontSize: mathSize,
                             textColor: colorScheme == .dark ? .white : .black,
                             labelMode: formula.display ? .display : .text)
        let (_, image, metrics) = math.asImage()
        guard let image else { return nil }
        return (image, metrics?.descent ?? 0)
    }
}
