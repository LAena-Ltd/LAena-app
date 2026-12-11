import SwiftUI
import UIKit

/// 코드 편집기: 고정폭 글꼴, 자동 고침·스마트 따옴표 끔, 줄바꿈하면 들여쓰기를 이어 줌 (':'로 끝나면 4칸 더)
struct PythonCodeEditor: UIViewRepresentable {
    @Binding var text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.spellCheckingType = .no
        view.inlinePredictionType = .no
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
        view.delegate = context.coordinator
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text { view.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: PythonCodeEditor

        init(parent: PythonCodeEditor) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            // 하드웨어 키보드 Tab → 공백 4칸
            if text == "\t" {
                textView.replace(range, with: "    ")
                return false
            }
            guard text == "\n", let current = textView.text as NSString? else { return true }
            let lineRange = current.lineRange(for: NSRange(location: range.location, length: 0))
            let line = current.substring(with: NSRange(location: lineRange.location,
                                                       length: range.location - lineRange.location))
            var indent = String(line.prefix { $0 == " " || $0 == "\t" })
            if line.trimmingCharacters(in: .whitespaces).hasSuffix(":") { indent += "    " }
            guard !indent.isEmpty else { return true }
            textView.replace(range, with: "\n" + indent)
            return false
        }
    }
}

private extension UITextView {
    /// 되돌리기가 되도록 UITextInput으로 바꿈
    func replace(_ range: NSRange, with text: String) {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let textRange = textRange(from: start, to: end) else { return }
        replace(textRange, withText: text)
    }
}

/// 실행 결과 콘솔 (stdout 기본색 · stderr 주황 · LAena 안내 회색)
struct PythonConsoleView: View {
    @Bindable var runtime: PythonRuntime

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let activity = runtime.activity {
                    ProgressView().controlSize(.small)
                    Text(activity.title).lineLimit(1)
                    if let started = runtime.startedAt {
                        Text(started, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                    }
                } else {
                    Image(systemName: "terminal")
                    Text("콘솔")
                }
                Spacer()
                Toggle(isOn: $runtime.keepAwake) {
                    Label("실행 중 화면 켜 두기", systemImage: "sun.max")
                        .labelStyle(.iconOnly)
                }
                .toggleStyle(.button)
                .accessibilityLabel("실행하는 동안 화면 켜 두기")
                Button {
                    runtime.clearConsole()
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("콘솔 지우기")
            }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(runtime.lines) { line in
                            Text(line.text.isEmpty ? " " : line.text)
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(color(line.kind))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .id(line.id)
                        }
                    }
                    .padding(12)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: runtime.lines.last?.text) {
                    if let last = runtime.lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .background(Color(.secondarySystemBackground))
        }
    }

    private func color(_ kind: PythonRuntime.Line.Kind) -> Color {
        switch kind {
        case .output: .primary
        case .error: .orange
        case .system: .secondary
        }
    }
}
