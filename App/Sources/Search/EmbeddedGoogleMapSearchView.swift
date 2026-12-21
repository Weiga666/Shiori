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
    @State private var isAwaitingPinSelection: Bool = false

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
                        isAwaitingPinSelection = false
                    },
                    onClearedPlace: {
                        detectedPinCoordinate = nil
                        currentWebTitle = ""
                        isAwaitingPinSelection = true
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
                } else if isAwaitingPinSelection {
                    HStack(spacing: 8) {
                        Image(systemName: "mappin.and.ellipse")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.routeGlowColor)
                        Text(theme.tr(
                            "請點選搜尋結果或地圖地標以鎖定準確座標",
                            "Tap a search result or map pin to lock exact destination",
                            "検索結果または地図上のピンをタップして目的地を確定"
                        ))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .shLiquidGlass(theme, cornerRadius: 18, prominent: true)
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
        // Clear previous pin so stale coordinates (or initialCenter) NEVER leak into Route Preview!
        detectedPinCoordinate = nil
        currentWebTitle = ""
        isAwaitingPinSelection = true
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
    var onClearedPlace: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            initialCenter: initialCenter,
            onDetectedPlace: onDetectedPlace,
            onClearedPlace: onClearedPlace
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.userContentController.add(context.coordinator, name: Coordinator.placeMessageName)

        // Inject lightweight script to:
        // 1) Prevent JS redirects to comgooglemaps:// / App Store
        // 2) Hook history.pushState / history.replaceState / popstate + DOM place card updates so we
        //    IMMEDIATELY receive Google Maps SPA `!3d<lat>!4d<lon>` exact pin URLs & real <h1> place titles!
        let bridgeJS = """
        (function() {
            const origOpen = window.open;
            window.open = function(url) {
                if (typeof url === 'string' && /^https?:\\/\\//i.test(url) && !/apps\\.apple\\.com|itunes\\.apple\\.com/i.test(url)) {
                    window.location.assign(url);
                }
                return null;
            };
            let lastSent = '';
            function reportPlace() {
                try {
                    const href = window.location.href || '';
                    const h1 = document.querySelector('h1.DUwDvf') || document.querySelector('h1');
                    const domTitle = h1 ? (h1.innerText || '').trim() : '';
                    const key = href + '||' + domTitle;
                    if (key === lastSent) return;
                    lastSent = key;
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(Coordinator.placeMessageName)) {
                        window.webkit.messageHandlers.\(Coordinator.placeMessageName).postMessage({
                            url: href,
                            title: domTitle
                        });
                    }
                } catch (e) {}
            }
            const wrapHistory = function(fn) {
                return function() {
                    const res = fn.apply(this, arguments);
                    setTimeout(reportPlace, 60);
                    setTimeout(reportPlace, 350);
                    return res;
                };
            };
            history.pushState = wrapHistory(history.pushState);
            history.replaceState = wrapHistory(history.replaceState);
            window.addEventListener('popstate', function() { setTimeout(reportPlace, 80); });
            window.addEventListener('hashchange', function() { setTimeout(reportPlace, 80); });
            document.addEventListener('click', function() {
                setTimeout(reportPlace, 250);
                setTimeout(reportPlace, 900);
            }, true);
            setInterval(reportPlace, 800);
        })();
        """
        let userScript = WKUserScript(source: bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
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
        context.coordinator.initialCenter = initialCenter
        context.coordinator.onDetectedPlace = onDetectedPlace
        context.coordinator.onClearedPlace = onClearedPlace
        if let reqURL = requestedURL, reqURL != context.coordinator.lastLoadedRequestedURL {
            context.coordinator.lastLoadedRequestedURL = reqURL
            uiView.load(URLRequest(url: reqURL))
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: Coordinator.placeMessageName)
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        static let placeMessageName = "shioriMapPlace"

        var initialCenter: CLLocationCoordinate2D
        var onDetectedPlace: @MainActor (String, CLLocationCoordinate2D) -> Void
        var onClearedPlace: @MainActor () -> Void
        var lastLoadedRequestedURL: URL?
        private var urlObservation: NSKeyValueObservation?
        private var lastReportedURL: String = ""

        init(
            initialCenter: CLLocationCoordinate2D,
            onDetectedPlace: @escaping @MainActor (String, CLLocationCoordinate2D) -> Void,
            onClearedPlace: @escaping @MainActor () -> Void
        ) {
            self.initialCenter = initialCenter
            self.onDetectedPlace = onDetectedPlace
            self.onClearedPlace = onClearedPlace
        }

        func teardown() {
            urlObservation?.invalidate()
            urlObservation = nil
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == Self.placeMessageName,
                  let dict = message.body as? [String: Any],
                  let urlStr = dict["url"] as? String else { return }
            let domTitle = dict["title"] as? String
            handleLiveWebURL(urlStr, domTitle: domTitle)
        }

        private func handleLiveWebURL(_ urlStr: String, domTitle: String?) {
            if domTitle == nil && urlStr == lastReportedURL { return }
            if let resolved = GoogleMapsLinkParser.resolveEmbeddedWebURL(
                urlStr,
                domTitle: domTitle,
                initialCenter: initialCenter
            ) {
                lastReportedURL = urlStr
                onDetectedPlace(resolved.title, resolved.coordinate)
            } else if urlStr.lowercased().contains("/maps/search/"), urlStr != lastReportedURL {
                // User is browsing a search list without an exact pin yet — clear any stale pin instead of using @initialCenter!
                lastReportedURL = urlStr
                onClearedPlace()
            }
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
                    self.handleLiveWebURL(urlStr, domTitle: nil)
                }
            }
        }
    }
}
