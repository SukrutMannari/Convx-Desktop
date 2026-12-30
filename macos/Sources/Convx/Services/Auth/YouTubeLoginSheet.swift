import SwiftUI
import WebKit

// MARK: - Native macOS YouTube Music Login Sheet (Ported from Convx LoginScreen.kt)

public struct YouTubeLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSignedIn: (String, String?, String?) -> Void

    @State private var statusText = "Sign in with your Google account to sync your YouTube Music library, liked songs, playlists, and recommendations."
    @State private var isCapturing = false

    public init(onSignedIn: @escaping (String, String?, String?) -> Void) {
        self.onSignedIn = onSignedIn
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sign in to YouTube Music")
                        .font(.headline)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if isCapturing {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.trailing, 8)
                }
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)

            Divider()

            YouTubeLoginWebView(
                onStatus: { statusText = $0 },
                onSessionCaptured: { cookie, visitorData, dataSyncId in
                    isCapturing = true
                    statusText = "Account connected! Syncing library..."
                    onSignedIn(cookie, visitorData, dataSyncId)
                    dismiss()
                }
            )
        }
        .frame(width: 560, height: 680)
    }
}

private struct YouTubeLoginWebView: NSViewRepresentable {
    let onStatus: (String) -> Void
    let onSessionCaptured: (String, String?, String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onStatus: onStatus, onSessionCaptured: onSessionCaptured)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"

        if let url = URL(string: "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true&continue=https%3A%2F%2Fmusic.youtube.com%2F") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onStatus: (String) -> Void
        let onSessionCaptured: (String, String?, String?) -> Void
        private var captured = false

        init(onStatus: @escaping (String) -> Void, onSessionCaptured: @escaping (String, String?, String?) -> Void) {
            self.onStatus = onStatus
            self.onSessionCaptured = onSessionCaptured
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !captured, let url = webView.url, url.host?.contains("music.youtube.com") == true else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.captured else { return }
                // Only keep youtube.com cookies (never mix .google.com duplicates!) and sort music.youtube.com last so it wins deduplication
                let ytCookies = cookies
                    .filter { $0.domain.hasSuffix("youtube.com") }
                    .sorted { a, b in
                        let aMusic = a.domain.contains("music.youtube.com") ? 1 : 0
                        let bMusic = b.domain.contains("music.youtube.com") ? 1 : 0
                        return aMusic < bMusic
                    }
                let rawHeader = ytCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                let cookieHeader = YouTubeAuthSigner.sanitizeCookieString(rawHeader)
                guard YouTubeAuthSigner.hasAccountSession(cookieHeader) else { return }
                self.captured = true

                // Extract VISITOR_DATA and DATASYNC_ID from window.yt.config_ (matching Convx LoginScreen.kt)
                let js = "JSON.stringify({v: (window.yt && window.yt.config_ && window.yt.config_.VISITOR_DATA) || '', d: (window.yt && window.yt.config_ && window.yt.config_.DATASYNC_ID) || ''})"
                webView.evaluateJavaScript(js) { result, _ in
                    var visitorData: String?
                    var dataSyncId: String?
                    if let str = result as? String,
                       let data = str.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
                        if let v = obj["v"], !v.isEmpty { visitorData = v }
                        if let d = obj["d"], !d.isEmpty { dataSyncId = d }
                    }
                    DispatchQueue.main.async {
                        self.onSessionCaptured(cookieHeader, visitorData, dataSyncId)
                    }
                }
            }
        }
    }
}
