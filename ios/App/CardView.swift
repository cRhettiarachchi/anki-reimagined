import SwiftUI
import WebKit

struct CardView: UIViewRepresentable {
    let face: Face
    let directory: URL
    let library: Library
    let answer: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(coordinator.resources, forURLScheme: "anki-card")
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        config.websiteDataStore = .nonPersistent()
        let platform = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        config.userContentController.addUserScript(WKUserScript(
            source: "document.documentElement.classList.add('\(platform)')",
            injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController.addScriptMessageHandler(coordinator, contentWorld: .page, name: "review")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = coordinator
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.load(URLRequest(url: CardResources.page))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.show(answer, in: view)
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.active = false
        coordinator.audio.stop()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "review", contentWorld: .page)
        view.pauseAllMediaPlayback()
        view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
        let resources: CardResources
        let audio = CardAudio()
        let card: CardView
        var active = true
        private var ready = false
        private var shown: Bool?
        private var requested: Bool

        init(_ card: CardView) {
            self.card = card
            resources = CardResources(media: card.directory)
            requested = card.answer
        }

        func show(_ answer: Bool, in view: WKWebView) {
            requested = answer
            guard active, ready, answer != shown else { return }
            shown = answer
            audio.stop()
            do {
                let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(card.face))
                view.callAsyncJavaScript("return window.showMobileCard(card, answer)", arguments: ["card": payload, "answer": answer],
                                         in: nil, in: .page) { [weak self] result in
                    if case .failure(let error) = result, self?.active == true {
                        self?.card.library.problem = error.localizedDescription
                    }
                }
            } catch { card.library.problem = error.localizedDescription }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            show(requested, in: webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard active else { return }
            audio.stop()
            ready = false
            shown = nil
            webView.reload()
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            if action.targetFrame?.isMainFrame == false || url == CardResources.page {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
                if action.navigationType == .linkActivated, let url, ["https", "http"].contains(url.scheme ?? "") {
                    UIApplication.shared.open(url)
                }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping (Any?, String?) -> Void) {
            guard active, message.frameInfo.isMainFrame, message.frameInfo.request.url?.host == "review",
                  let args = message.body as? [String: Any], let action = args["action"] as? String else {
                replyHandler(nil, "Unavailable"); return
            }
            switch action {
            case "play":
                let clips = (args["side"] as? String == "q" ? card.face.front : card.face.back).clips
                guard let index = args["index"] as? Int, clips.indices.contains(index) else {
                    replyHandler(nil, "No such recording"); return
                }
                audio.play(clips[index], resources: resources, completion: replyHandler)
            case "stop":
                audio.stop()
                replyHandler(true, nil)
            case "answer":
                card.library.answer = true
                replyHandler(true, nil)
            case "compare":
                guard let field = card.face.typing, let typed = args["typed"] as? String else {
                    replyHandler("", nil); return
                }
                Task {
                    do { replyHandler(try await card.library.comparison(field, typed: typed), nil) }
                    catch { replyHandler(nil, error.localizedDescription) }
                }
            default: replyHandler(nil, "Unknown reviewer action")
            }
        }
    }
}
