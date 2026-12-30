import SwiftUI
import WebKit

// MARK: - Native macOS Non-Premium Spotify Login Sheet (Genuine Safari UA + Popup OAuth + Auto Cookie Polling)

public struct SpotifyLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onConnected: (_ spDc: String, _ spKey: String?, _ token: SpotifyInternalToken?) -> Void

    @State private var statusText = "Sign in with Email/Password or 6-digit login code (Free or Premium). If Google/Apple login blocks embedded sign-in, click 'Paste sp_dc'."
    @State private var currentURLText = "accounts.spotify.com"
    @State private var isPageLoading = true
    @State private var pageError: String?
    @State private var showManualCookie = false
    @State private var manualSpDc = ""
    @State private var isCapturing = false
    @StateObject private var controller = SpotifyWebController()

    private let spotifyGreen = Color(red: 0.114, green: 0.725, blue: 0.329)

    public init(onConnected: @escaping (_ spDc: String, _ spKey: String?, _ token: SpotifyInternalToken?) -> Void) {
        self.onConnected = onConnected
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(spotifyGreen)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect Spotify (Free or Premium)")
                        .font(.headline)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer()

                if isCapturing || isPageLoading {
                    ProgressView().controlSize(.small)
                }

                Button(showManualCookie ? "Web Sign-In" : "Paste sp_dc") {
                    showManualCookie.toggle()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Cancel") {
                    controller.stop()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)

            if !showManualCookie {
                // Mini Browser Controls Bar (Back, Reload, URL, Open Web Player / Capture)
                HStack(spacing: 8) {
                    Button { controller.goBack() } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .help("Back")

                    Button { controller.reload() } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .help("Reload")

                    Text(currentURLText)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer()

                    Button("I'm Logged In — Capture Now") {
                        controller.forceCaptureNow()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(spotifyGreen)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.04))
            }

            if let err = pageError, !showManualCookie {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(err).font(.caption)
                    Spacer()
                    Button("Retry") {
                        pageError = nil
                        controller.reload()
                    }
                    .controlSize(.mini)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.14))
            }

            Divider()

            if showManualCookie {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Connect with Spotify sp_dc Cookie")
                        .font(.title3.bold())
                    Text("Works with any Free (non-premium) or Premium Spotify account, including Google/Apple/Facebook accounts:")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Open **open.spotify.com** in Safari or Chrome and sign in.")
                        Text("2. Open Web Inspector / DevTools → Storage (or Application) → Cookies → `https://open.spotify.com`.")
                        Text("3. Copy the value of **`sp_dc`** and paste it below.")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    TextField("Paste sp_dc cookie value here...", text: $manualSpDc)
                        .textFieldStyle(.roundedBorder)

                    HStack {
                        Button("Open open.spotify.com in Browser") {
                            if let url = URL(string: "https://open.spotify.com/") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.bordered)

                        Spacer()

                        Button("Connect") {
                            let clean = manualSpDc.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty else { return }
                            onConnected(clean, nil, nil)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(spotifyGreen)
                        .disabled(manualSpDc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Spacer()
                }
                .padding(24)
            } else {
                SpotifyLoginWebView(
                    controller: controller,
                    onStatus: { statusText = $0 },
                    onURLChange: { currentURLText = $0 },
                    onLoadingChange: { isPageLoading = $0 },
                    onError: { pageError = $0 },
                    onCaptured: { spDc, spKey, token in
                        isCapturing = true
                        statusText = "Connected! Loading your Spotify library..."
                        onConnected(spDc, spKey, token)
                        dismiss()
                    }
                )
            }
        }
        .frame(width: 680, height: 740)
    }
}

@MainActor
private final class SpotifyWebController: ObservableObject {
    weak var webView: WKWebView?
    var onForceCapture: (() -> Void)?

    func goBack() { webView?.goBack() }
    func reload() { webView?.reload() }
    func stop() { webView?.stopLoading() }
    func forceCaptureNow() { onForceCapture?() }
}

private struct SpotifyLoginWebView: NSViewRepresentable {
    let controller: SpotifyWebController
    let onStatus: (String) -> Void
    let onURLChange: (String) -> Void
    let onLoadingChange: (Bool) -> Void
    let onError: (String?) -> Void
    let onCaptured: (String, String?, SpotifyInternalToken?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onStatus: onStatus,
            onURLChange: onURLChange,
            onLoadingChange: onLoadingChange,
            onError: onError,
            onCaptured: onCaptured
        )
    }

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = SpotifyWebStore.dataStore
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let uc = WKUserContentController()
        uc.add(context.coordinator, name: "convxSpotifyToken")
        uc.addUserScript(WKUserScript(
            source: SpotifyTokenHarvester.tokenHookJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        config.userContentController = uc

        let webView = WKWebView(frame: container.bounds, configuration: config)
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.customUserAgent = SpotifyWebStore.safariUserAgent
        container.addSubview(webView)

        context.coordinator.container = container
        context.coordinator.webView = webView
        controller.webView = webView
        controller.onForceCapture = { [weak coord = context.coordinator] in
            coord?.forceCaptureNow()
        }
        context.coordinator.startCookiePoller()

        if let url = URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F") {
            webView.load(URLRequest(url: url))
        }
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let onStatus: (String) -> Void
        let onURLChange: (String) -> Void
        let onLoadingChange: (Bool) -> Void
        let onError: (String?) -> Void
        let onCaptured: (String, String?, SpotifyInternalToken?) -> Void

        weak var container: NSView?
        weak var webView: WKWebView?
        private var popupWebView: WKWebView?
        private var pollTimer: Timer?

        private var capturedToken: SpotifyInternalToken?
        private var capturedSpDc: String?
        private var capturedSpKey: String?
        private var redirectedToOpen = false
        private var finished = false

        init(
            onStatus: @escaping (String) -> Void,
            onURLChange: @escaping (String) -> Void,
            onLoadingChange: @escaping (Bool) -> Void,
            onError: @escaping (String?) -> Void,
            onCaptured: @escaping (String, String?, SpotifyInternalToken?) -> Void
        ) {
            self.onStatus = onStatus
            self.onURLChange = onURLChange
            self.onLoadingChange = onLoadingChange
            self.onError = onError
            self.onCaptured = onCaptured
        }

        deinit {
            pollTimer?.invalidate()
        }

        func startCookiePoller() {
            pollTimer?.invalidate()
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.checkCookies(forceRedirectIfLoggedIn: true)
            }
        }

        func forceCaptureNow() {
            checkCookies(forceRedirectIfLoggedIn: true, userForced: true)
        }

        // MARK: - WKUIDelegate (Popup Support for Google / Apple / Facebook OAuth)

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard let container else { return nil }
            let popup = WKWebView(frame: container.bounds, configuration: configuration)
            popup.autoresizingMask = [.width, .height]
            popup.uiDelegate = self
            popup.navigationDelegate = self
            popup.customUserAgent = SpotifyWebStore.safariUserAgent
            container.addSubview(popup)
            self.popupWebView = popup
            return popup
        }

        func webViewDidClose(_ webView: WKWebView) {
            if webView === popupWebView {
                webView.removeFromSuperview()
                popupWebView = nil
                checkCookies(forceRedirectIfLoggedIn: true)
            }
        }

        // MARK: - WKScriptMessageHandler (Live /api/token Interception)

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !finished, let body = message.body as? String,
                  let token = SpotifyTokenHarvester.parseTokenPayload(body) else { return }
            capturedToken = token
            DispatchQueue.main.async { self.onStatus("Captured Spotify access token! Finishing...") }
            checkCookies(forceRedirectIfLoggedIn: false)
        }

        // MARK: - WKNavigationDelegate

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            guard webView === self.webView else { return }
            DispatchQueue.main.async {
                self.onLoadingChange(true)
                self.onError(nil)
                if let urlStr = webView.url?.absoluteString { self.onURLChange(urlStr) }
            }
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            guard webView === self.webView else { return }
            if let urlStr = webView.url?.absoluteString {
                DispatchQueue.main.async { self.onURLChange(urlStr) }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if webView === self.webView {
                DispatchQueue.main.async {
                    self.onLoadingChange(false)
                    if let urlStr = webView.url?.absoluteString { self.onURLChange(urlStr) }
                }
            }
            if webView.url?.host?.contains("open.spotify.com") == true {
                DispatchQueue.main.async { self.onStatus("Signed in! Waiting for Spotify web player token...") }
                webView.evaluateJavaScript(SpotifyTokenHarvester.tokenHookJS, completionHandler: nil)
            }
            checkCookies(forceRedirectIfLoggedIn: true)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            guard webView === self.webView else { return }
            DispatchQueue.main.async {
                self.onLoadingChange(false)
                self.onError(error.localizedDescription)
            }
        }

        // MARK: - Cookie Detection & Auto-Redirect to open.spotify.com

        private func checkCookies(forceRedirectIfLoggedIn: Bool, userForced: Bool = false) {
            guard !finished, let wv = webView else { return }
            wv.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.finished else { return }
                let spotifyCookies = cookies.filter { $0.domain.contains("spotify.com") }
                if let dc = spotifyCookies.first(where: { $0.name == "sp_dc" })?.value, !dc.isEmpty {
                    self.capturedSpDc = dc
                }
                if let key = spotifyCookies.first(where: { $0.name == "sp_key" })?.value, !key.isEmpty {
                    self.capturedSpKey = key
                }

                guard let spDc = self.capturedSpDc else {
                    if userForced {
                        DispatchQueue.main.async {
                            self.onStatus("No Spotify login cookie found yet — finish signing in first, or use 'Paste sp_dc'.")
                        }
                    }
                    return
                }

                // If we ALREADY captured both sp_dc AND the live /api/token, finish immediately!
                if let tok = self.capturedToken {
                    self.complete(spDc: spDc, spKey: self.capturedSpKey, token: tok)
                    return
                }

                let currentHost = wv.url?.host ?? ""
                // If user landed on accounts.spotify.com/status (or anywhere besides open.spotify.com) WITH sp_dc set,
                // navigate directly to open.spotify.com so the foreground WebView boots /api/token cleanly!
                if forceRedirectIfLoggedIn && !currentHost.contains("open.spotify.com") && !self.redirectedToOpen {
                    self.redirectedToOpen = true
                    DispatchQueue.main.async {
                        self.onStatus("Login detected! Opening Spotify Web Player to capture session token...")
                        self.popupWebView?.removeFromSuperview()
                        self.popupWebView = nil
                        wv.load(URLRequest(url: URL(string: "https://open.spotify.com/")!))
                    }
                    return
                }

                // If user clicked "I'm Logged In — Capture Now" or we've been on open.spotify.com for >4s, finish with sp_dc!
                if userForced {
                    self.complete(spDc: spDc, spKey: self.capturedSpKey, token: self.capturedToken)
                } else if currentHost.contains("open.spotify.com") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak self] in
                        guard let self, !self.finished, let dc = self.capturedSpDc else { return }
                        self.complete(spDc: dc, spKey: self.capturedSpKey, token: self.capturedToken)
                    }
                }
            }
        }

        private func complete(spDc: String, spKey: String?, token: SpotifyInternalToken?) {
            guard !finished else { return }
            finished = true
            pollTimer?.invalidate()
            pollTimer = nil
            webView?.configuration.userContentController.removeScriptMessageHandler(forName: "convxSpotifyToken")
            DispatchQueue.main.async {
                self.onCaptured(spDc, spKey, token)
            }
        }
    }
}
