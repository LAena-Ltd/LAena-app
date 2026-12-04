import SwiftUI
import WebKit

/// 공식 웹 로그인 화면을 그대로 띄워서 로그인합니다.
/// 아이디·비밀번호·캡차·2단계 인증은 사용자가 직접 입력하고,
/// 로그인 뒤 웹 클라이언트가 API에 보내는 토큰과 클라이언트 정보를 가로채 저장합니다.
struct DALoginView: View {
    let onLogin: (DASession) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var checking = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            DALoginWebView { session in
                guard !checking else { return }
                checking = true
                Task { await verify(session) }
            }
            .ignoresSafeArea(edges: .bottom)
            .overlay {
                if checking {
                    ProgressView("계정 확인 중…")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .navigationTitle("디스코드 로그인")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소") { dismiss() }
                }
            }
            .alert("로그인 실패", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("확인", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
        }
    }

    /// 가로챈 토큰이 진짜인지 `/users/@me`로 확인
    private func verify(_ session: DASession) async {
        do {
            let _: DAUser = try await DARest(session: session).get("/users/@me")
            session.save()
            onLogin(session)
            dismiss()
        } catch {
            problem = error.localizedDescription
            checking = false
        }
    }
}

private struct DALoginWebView: UIViewRepresentable {
    let onCapture: (DASession) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCapture: onCapture) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 매번 새로 로그인 (이 웹뷰의 쿠키는 남기지 않음. 토큰은 키체인에 따로 저장)
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.userContentController.add(context.coordinator, name: "laenaDA")
        config.userContentController.addUserScript(
            WKUserScript(source: Self.captureScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))

        let web = WKWebView(frame: .zero, configuration: config)
        web.load(URLRequest(url: URL(string: "https://discord.com/login")!))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "laenaDA")
    }

    /// 웹 클라이언트가 API 요청에 붙이는 헤더(Authorization, X-Super-Properties)를 읽어 앱으로 보냄.
    /// 디스코드는 페이지가 뜬 뒤 window.localStorage를 지우므로, 시작할 때 참조를 미리 잡아 둠.
    private static let captureScript = """
    (function () {
      const post = (k, v) => { try { window.webkit.messageHandlers.laenaDA.postMessage({ k: k, v: String(v) }); } catch (e) {} };
      let ls = null;
      try { ls = window.localStorage; } catch (e) {}
      const watch = (name, value) => {
        if (!name || !value) return;
        const n = String(name).toLowerCase();
        if (n === 'authorization') post('token', value);
        if (n === 'x-super-properties') post('props', value);
      };
      const origSet = XMLHttpRequest.prototype.setRequestHeader;
      XMLHttpRequest.prototype.setRequestHeader = function (name, value) {
        try { watch(name, value); } catch (e) {}
        return origSet.apply(this, arguments);
      };
      const origFetch = window.fetch;
      window.fetch = function (input, init) {
        try {
          const h = (init && init.headers) || (input && input.headers);
          if (h) {
            if (typeof h.forEach === 'function' && !(Array.isArray(h))) { h.forEach((v, k) => watch(k, v)); }
            else if (Array.isArray(h)) { h.forEach((p) => watch(p[0], p[1])); }
            else { Object.keys(h).forEach((k) => watch(k, h[k])); }
          }
        } catch (e) {}
        return origFetch.apply(this, arguments);
      };
      setInterval(function () {
        try { const t = ls && ls.getItem('token'); if (t) post('token', JSON.parse(t)); } catch (e) {}
      }, 1000);
      post('ua', navigator.userAgent);
    })();
    """

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let onCapture: (DASession) -> Void
        private var token: String?
        private var props: String?
        private var userAgent: String?
        private var fired = false
        private var pending: DispatchWorkItem?

        init(onCapture: @escaping (DASession) -> Void) { self.onCapture = onCapture }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let key = body["k"] as? String, let value = body["v"] as? String, !value.isEmpty else { return }
            switch key {
            case "token":
                // 로그인 전 요청에는 Authorization이 없거나 "undefined"일 수 있음
                guard value != "undefined", value != "null", value.count > 20 else { return }
                token = value
            case "props": props = value
            case "ua": userAgent = value
            default: return
            }
            scheduleFire()
        }

        /// 토큰을 받은 뒤 클라이언트 정보 헤더까지 오도록 잠깐 기다렸다 넘김
        private func scheduleFire() {
            guard !fired, token != nil else { return }
            pending?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.fire() }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (props == nil ? 2.5 : 0.3), execute: work)
        }

        private func fire() {
            guard !fired, let token else { return }
            fired = true
            onCapture(DASession(token: token, superProperties: props,
                                userAgent: userAgent ?? DASession.fallbackUserAgent))
        }
    }
}
