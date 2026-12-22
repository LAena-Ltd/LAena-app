import SwiftUI
import WebKit

struct AIReferenceView: View {
    let references: AIReferences

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let html = references.suggestions, !html.isEmpty {
                AISearchSuggestions(html: html)
                    .frame(height: 86)
            }
            if !references.sources.isEmpty {
                DisclosureGroup("Google 검색 출처 \(references.sources.count)개") {
                    ForEach(references.sources, id: \.url) { source in
                        Link(destination: source.url) {
                            Label(source.title, systemImage: "arrow.up.right.square").lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                    }
                }
            }
        }.font(.footnote).frame(maxWidth: 370, alignment: .leading)
    }
}

/// 검색 API의 추천 검색어 위젯. 정적 HTML만 표시하고 직접 누른 HTTPS 링크는 외부 브라우저로 연다.
private struct AISearchSuggestions: UIViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        guard context.coordinator.last != html else { return }
        context.coordinator.last = html
        let head = """
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:;">
        <style>body{margin:0}</style>
        """
        web.loadHTMLString(head + html, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var last = ""
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url, url.scheme == "https" {
                UIApplication.shared.open(url)
            }
            decisionHandler(action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }
    }
}
