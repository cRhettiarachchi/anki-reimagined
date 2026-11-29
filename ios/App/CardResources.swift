import Foundation
import UniformTypeIdentifiers
import WebKit

// A card can read the active profile's flat media directory and the bundled
// reviewer assets. The collection database and other profiles are outside it.
final class CardResources: NSObject, WKURLSchemeHandler {
    static let page = URL(string: "anki-card://review/_anki/index.html")!
    let media: URL
    private let assets = Bundle.main.resourceURL!.appendingPathComponent("Reviewer")
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(media: URL) { self.media = media }

    func mediaFile(_ name: String) -> URL? {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\"), name != ".", name != ".." else { return nil }
        let url = media.appendingPathComponent(name).resolvingSymlinksInPath()
        guard url.deletingLastPathComponent().standardizedFileURL.path == media.resolvingSymlinksInPath().standardizedFileURL.path else { return nil }
        return url
    }

    private func file(_ url: URL) -> URL? {
        guard url.host == "review",
              let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath.removingPercentEncoding,
              path.hasPrefix("/") else { return nil }
        if path.hasPrefix("/_anki/") {
            let parts = path.dropFirst(7).split(separator: "/")
            guard !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else { return nil }
            return parts.reduce(assets) { $0.appendingPathComponent(String($1)) }
        }
        return mediaFile(String(path.dropFirst()))
    }

    @MainActor func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let file = file(url) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let key = ObjectIdentifier(task)
        let range = task.request.value(forHTTPHeaderField: "Range")
        requests[key] = Task {
            defer { requests.removeValue(forKey: key) }
            do {
                let data = try await Task.detached { try Data(contentsOf: file, options: .mappedIfSafe) }.value
                guard !Task.isCancelled else { return }
                let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                var headers = ["Content-Type": type, "Accept-Ranges": "bytes", "Access-Control-Allow-Origin": "*"]
                var bounds = 0..<data.count
                var status = 200
                if let range, range.hasPrefix("bytes=") {
                    let parts = range.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                    if parts.count == 2, let start = Int(parts[0]), start >= 0, start < data.count,
                       let end = parts[1].isEmpty ? data.count - 1 : Int(parts[1]), end >= start {
                        bounds = start..<(min(end, data.count - 1) + 1)
                        headers["Content-Range"] = "bytes \(bounds.lowerBound)-\(bounds.upperBound - 1)/\(data.count)"
                        status = 206
                    } else if parts.count == 2, parts[0].isEmpty, let suffix = Int(parts[1]), suffix > 0, !data.isEmpty {
                        bounds = max(0, data.count - suffix)..<data.count
                        headers["Content-Range"] = "bytes \(bounds.lowerBound)-\(data.count - 1)/\(data.count)"
                        status = 206
                    } else {
                        bounds = 0..<0
                        headers["Content-Range"] = "bytes */\(data.count)"
                        status = 416
                    }
                }
                headers["Content-Length"] = String(bounds.count)
                task.didReceive(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
                if task.request.httpMethod != "HEAD", !bounds.isEmpty { task.didReceive(data[bounds]) }
                task.didFinish()
            } catch {
                if !Task.isCancelled { task.didFailWithError(error) }
            }
        }
    }

    @MainActor func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        requests.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}
