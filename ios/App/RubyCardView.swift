import SwiftUI
import WebKit

struct RubyCardView: View {
    let html: String
    @ScaledMetric(relativeTo: .title2) private var fontSize: CGFloat = 22
    @State private var height: CGFloat = 1

    var body: some View {
        RubyDocument(html: html, fontSize: fontSize, height: $height)
            .id(fontSize)
            .frame(height: height)
    }
}

private struct RubyDocument: UIViewRepresentable {
    let html: String
    let fontSize: CGFloat
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let controller = configuration.userContentController
        controller.add(context.coordinator, contentWorld: .defaultClient, name: "cardHeight")
        // Measure the content itself so the outer study page can scroll and
        // reflow when an iPad window changes width.
        controller.addUserScript(WKUserScript(source: """
            new ResizeObserver(() => {
                window.webkit.messageHandlers.cardHeight.postMessage(document.body.offsetHeight);
            }).observe(document.body);
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.loadHTMLString("""
            <!doctype html><html><head>
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
            <style>
            body { margin: 0; display: flow-root; font: \(fontSize)px/1.6 -apple-system, sans-serif;
                   color: #111515; text-align: center; overflow-wrap: anywhere; }
            ruby { ruby-position: over; } rt { font-size: .55em; } rp { display: none; }
            pre { white-space: pre-wrap; }
            </style></head><body>\(html)</body></html>
            """, baseURL: nil)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKScriptMessageHandler {
        @Binding private var height: CGFloat
        init(height: Binding<CGFloat>) { _height = height }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let measured = message.body as? NSNumber else { return }
            let value = max(1, CGFloat(measured.doubleValue))
            if value != height { height = value }
        }
    }
}
