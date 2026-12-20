import SwiftUI
import WebKit
import CoreLocation
#if canImport(GooglePlaces)
import GooglePlaces
#endif

/// Tab A of Dual-Engine Search: Embedded Google Maps Explorer (Reviews, Business Status, Street View, Pin Drop).
/// - Bug #97 (v1.0.31) Fix:
///   1. Includes a native SwiftUI top search bar that navigates directly to Google Maps search results inside the
///      embedded `WKWebView` without touching mobile web's app-hijack banners.
///   2. Blocks ALL external Google Maps app launches (`comgooglemaps://`, `googlemaps://`, `maps://`, `apps.apple.com`,
///      `target="_blank"` popups, and Universal Link handoffs on tapped links) by intercepting in `WKNavigationDelegate`
///      & `WKUIDelegate` and using Desktop Safari UA so clicking the search box NEVER jumps out to the Google Maps app!
public struct EmbeddedGoogleMapSearchView: View {
    public let initialCenter: CLLocationCoordinate2D
    public let theme: ThemeManager
    public let confirmButtonTitle: String?
    public var onSelectDestination: @MainActor (String, CLLocationCoordinate2D) -> Void

    @State private var searchInput: String = ""
    @State private var submittedSearchURL: URL?
    @State private var currentWebTitle: String = ""
    @State private var detectedPinCoordinate: CLLocationCoordinate2D?

    public init(
        initialCenter: CLLocationCoordinate2D,
        theme: ThemeManager,
        confirmButtonTitle: String? = nil,
        onSelectDestination: @escaping @MainActor (String, CLLocationCoordinate2D) -> Void
    ) {
        self.initialCenter = initialCenter
        self.theme = theme
        self.confirmButtonTitle = confirmButtonTitle
        self.onSelectDestination = onSelectDestination
    }

    public var body: some View {
        VStack(spacing: 8) {
            // Native in-sheet search bar so users can search Google Maps instantaneously with zero app redirect!
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(theme.tr("在 Google 地圖搜尋店家、景點或地址", "Search places or addresses on Google Maps"), text: $searchInput)
                        .autocorrectionDisabled()
                        .writingToolsBehavior(.disabled)
                        .submitLabel(.search)
                        .onSubmit {
                            submitEmbeddedSearch()
                        }
                    if !searchInput.isEmpty {
                        Button {
                            searchInput = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))

                Button(theme.tr("搜尋", "Search")) {
                    submitEmbeddedSearch()
                }
                .font(.subheadline.bold())
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(theme.routeGlowColor, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.black)
                .buttonStyle(.plain)
            }

            ZStack(alignment: .bottom) {
                GoogleMapsInteractiveWebView(
                    initialCenter: initialCenter,
                    languageCode: theme.appLanguage.googleMapsHlCode,
                    requestedURL: submittedSearchURL,
                    onDetectedPlace: { title, coord in
                        currentWebTitle = title
                        detectedPinCoordinate = coord
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                if let coord = detectedPinCoordinate {
                    let effectiveTitle = currentWebTitle.isEmpty
                        ? theme.tr("Google 地圖目前選點", "Selected Google Maps Pin")
                        : currentWebTitle
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(effectiveTitle)
                                .font(.subheadline.bold())
                                .lineLimit(1)
                            Text(String(
                                format: theme.tr(
                                    "%.5f, %.5f • 可看評論與街景後直導",
                                    "%.5f, %.5f • Reviews & Street View",
                                    "%.5f, %.5f • 口コミ・ストリートビュー対応"
                                ),
                                coord.latitude,
                                coord.longitude
                            ))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            onSelectDestination(effectiveTitle, coord)
                        } label: {
                            Label(
                                confirmButtonTitle ?? theme.tr("路線預覽", "Preview"),
                                systemImage: "arrow.triangle.turn.up.right.circle.fill"
                            )
                                .font(.subheadline.bold())
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(theme.routeGlowColor, in: Capsule())
                                .foregroundStyle(.black)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(14)
                    .shLiquidGlass(theme, cornerRadius: 22, prominent: true)
                    .padding(12)
                }
            }
        }
    }

    private func submitEmbeddedSearch() {
        let trimmed = searchInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if GoogleMapsLinkParser.containsGoogleMapsLink(trimmed) {
            Task {
                if let resolved = await GoogleMapsLinkParser.resolveSharedInput(trimmed) {
                    currentWebTitle = resolved.title
                    detectedPinCoordinate = resolved.coordinate
                    let hl = theme.appLanguage.googleMapsHlCode
                    let urlStr = String(
                        format: "https://www.google.com/maps/place/%.6f,%.6f/@%.6f,%.6f,17z?hl=%@",
                        resolved.coordinate.latitude, resolved.coordinate.longitude,
                        resolved.coordinate.latitude, resolved.coordinate.longitude,
                        hl
                    )
                    submittedSearchURL = URL(string: urlStr)
                }
            }
            return
        }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed
        let hl = theme.appLanguage.googleMapsHlCode
        let urlStr = String(
            format: "https://www.google.com/maps/search/%@/@%.5f,%.5f,15z?hl=%@",
            encoded,
            initialCenter.latitude,
            initialCenter.longitude,
            hl
        )
        if let url = URL(string: urlStr) {
            submittedSearchURL = url
        }
    }
}

private struct GoogleMapsInteractiveWebView: UIViewRepresentable {
    let initialCenter: CLLocationCoordinate2D
    let languageCode: String
    let requestedURL: URL?
    var onDetectedPlace: @MainActor (String, CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDetectedPlace: onDetectedPlace)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true

        // Inject lightweight script to prevent JS redirects to comgooglemaps:// and notify SPA URL changes
        let blockAppJumpJS = """
        (function() {
            const origOpen = window.open;
            window.open = function(url) {
                if (typeof url === 'string' && /^https?:\\/\\//i.test(url) && !/apps\\.apple\\.com|itunes\\.apple\\.com/i.test(url)) {
                    window.location.assign(url);
                }
                return null;
            };
        })();
        """
        let userScript = WKUserScript(source: blockAppJumpJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        cfg.userContentController.addUserScript(userScript)

        let webView = WKWebView(frame: .zero, configuration: cfg)
        // Bug #97 (v1.0.31): Use Desktop Safari UA so Google Maps renders its real in-page search box
        // instead of the mobile-web trap that hijacks taps to open the external Google Maps iOS app!
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        let urlStr = String(
            format: "https://www.google.com/maps/@%.5f,%.5f,16z?hl=%@",
            initialCenter.latitude,
            initialCenter.longitude,
            languageCode
        )
        if let url = URL(string: urlStr) {
            webView.load(URLRequest(url: url))
        }
        context.coordinator.observeURLChanges(of: webView)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onDetectedPlace = onDetectedPlace
        if let reqURL = requestedURL, reqURL != context.coordinator.lastLoadedRequestedURL {
            context.coordinator.lastLoadedRequestedURL = reqURL
            uiView.load(URLRequest(url: reqURL))
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var onDetectedPlace: @MainActor (String, CLLocationCoordinate2D) -> Void
        var lastLoadedRequestedURL: URL?
        private var urlObservation: NSKeyValueObservation?
        private var resolveTask: Task<Void, Never>?

        init(onDetectedPlace: @escaping @MainActor (String, CLLocationCoordinate2D) -> Void) {
            self.onDetectedPlace = onDetectedPlace
        }

        func teardown() {
            urlObservation?.invalidate()
            urlObservation = nil
            resolveTask?.cancel()
            resolveTask = nil
        }

        private static func isBlockedExternalAppURL(_ url: URL) -> Bool {
            let scheme = (url.scheme ?? "").lowercased()
            if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
                return true // Blocks comgooglemaps://, googlemaps://, maps://, itms-apps://, intent://, etc.
            }
            let host = (url.host ?? "").lowercased()
            if host.contains("apps.apple.com") || host.contains("itunes.apple.com") || host.contains("play.google.com") {
                return true
            }
            return false
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else {
                return .allow
            }
            if Self.isBlockedExternalAppURL(url) {
                return .cancel
            }
            // Intercept target="_blank" OR user-activated links to Google Maps domains and load them
            // programmatically in the same WKWebView so iOS Universal Links NEVER hand off to the Google Maps app!
            let host = (url.host ?? "").lowercased()
            let isGoogleMapsWeb = host.contains("google.com") || host.contains("goo.gl")
            if navigationAction.targetFrame == nil ||
               (navigationAction.navigationType == .linkActivated && isGoogleMapsWeb) {
                webView.load(navigationAction.request)
                return .cancel
            }
            return .allow
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url, !Self.isBlockedExternalAppURL(url) {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func observeURLChanges(of webView: WKWebView) {
            urlObservation = webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    guard let self, let urlStr = wv.url?.absoluteString else { return }
                    self.resolveTask?.cancel()
                    self.resolveTask = Task { @MainActor [weak self] in
                        // For live WKWebView URL bar changes, parse coordinates directly without re-fetching HTML
                        guard let resolved = await GoogleMapsLinkParser.resolveSharedInput(urlStr, allowNetworkFetch: false),
                              !Task.isCancelled else { return }
                        self?.onDetectedPlace(resolved.title, resolved.coordinate)
                    }
                }
            }
        }
    }
}
