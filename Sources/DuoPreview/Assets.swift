import Foundation
import WebKit

/// Finds the bundled model and serves the demo page. Nothing else in the bundle is reachable from a website.
final class Assets: NSObject, WKURLSchemeHandler {
    static let scheme = "duo"
    static let demoAddress = "duo://demo"
    static let demoURL = URL(string: demoAddress)!

    let root: URL
    func file(for model: Model) -> URL {
        root.appendingPathComponent("model/local/" + (model == .duo ? "iPhone_Duo_Render.usdc" : "iPhone_13.usdz"))
    }

    init(root: URL) { self.root = root }

    static func locate() throws -> Assets {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let root = [Bundle.main.resourceURL, project].compactMap({ $0 }).first(where: {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("ui/demo.html").path)
        }) else { throw PreviewError("The app is missing its resources. Rebuild it with scripts/build.") }
        return Assets(root: root)
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, Self.isDemo(url),
              let data = try? Data(contentsOf: root.appendingPathComponent("ui/demo.html")) else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }
        task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: data.count, textEncodingName: "utf-8"))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    static func isDemo(_ url: URL) -> Bool { url.scheme == scheme && url.host == "demo" && ["", "/"].contains(url.path) }
}

struct PreviewError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
