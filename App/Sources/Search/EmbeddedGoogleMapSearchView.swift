import SwiftUI
import WebKit
import CoreLocation
#if canImport(UIKit)
import UIKit
#endif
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
    private static let safeSearchPathAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/?#&%")
        return set
    }()

    public static func makeSearchURL(
        query: String,
        near center: CLLocationCoordinate2D,
        languageCode: String
    ) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: safeSearchPathAllowed) ?? trimmed
        let urlStr = String(
            format: "https://www.google.com/maps/search/%@/@%.5f,%.5f,15z?hl=%@",
            encoded,
            center.latitude,
            center.longitude,
            languageCode
        )
        return URL(string: urlStr)
    }

    public static func makePlaceURL(
        coordinate: CLLocationCoordinate2D,
        languageCode: String
    ) -> URL? {
        let urlStr = String(
            format: "https://www.google.com/maps/place/%.6f,%.6f/@%.6f,%.6f,17z?hl=%@",
            coordinate.latitude, coordinate.longitude,
            coordinate.latitude, coordinate.longitude,
            languageCode
        )
        return URL(string: urlStr)
    }

    public let initialCenter: CLLocationCoordinate2D
    public let theme: ThemeManager
    public let confirmButtonTitle: String?
    public var onSelectDestination: @MainActor (String, CLLocationCoordinate2D) -> Void

    private let externalSearchInput: Binding<String>?
    private let externalLastSubmittedQuery: Binding<String>?
    private let externalLastSubmittedURL: Binding<URL?>?
    @State private var localSearchInput: String = ""
    @State private var localLastSubmittedQuery: String = ""
    @State private var localLastSubmittedURL: URL?

    public init(
        initialCenter: CLLocationCoordinate2D,
        theme: ThemeManager,
        searchInput: Binding<String>,
        lastSubmittedQuery: Binding<String>? = nil,
        lastSubmittedURL: Binding<URL?>? = nil,
        confirmButtonTitle: String? = nil,
        onSelectDestination: @escaping @MainActor (String, CLLocationCoordinate2D) -> Void
    ) {
        self.initialCenter = initialCenter
        self.theme = theme
        self.confirmButtonTitle = confirmButtonTitle
        self.onSelectDestination = onSelectDestination
        self.externalSearchInput = searchInput
        self.externalLastSubmittedQuery = lastSubmittedQuery
        self.externalLastSubmittedURL = lastSubmittedURL
    }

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
        self.externalSearchInput = nil
        self.externalLastSubmittedQuery = nil
        self.externalLastSubmittedURL = nil
    }

    public var body: some View {
        EmbeddedGoogleMapSearchContentView(
            initialCenter: initialCenter,
            theme: theme,
            confirmButtonTitle: confirmButtonTitle,
            searchInput: externalSearchInput ?? $localSearchInput,
            lastSubmittedQuery: externalLastSubmittedQuery ?? $localLastSubmittedQuery,
            lastSubmittedURL: externalLastSubmittedURL ?? $localLastSubmittedURL,
            onSelectDestination: onSelectDestination
        )
    }
}

private struct EmbeddedGoogleMapSearchContentView: View {
    let initialCenter: CLLocationCoordinate2D
    let theme: ThemeManager
    let confirmButtonTitle: String?
    @Binding var searchInput: String
    @Binding var lastSubmittedQuery: String
    @Binding var lastSubmittedURL: URL?
    var onSelectDestination: @MainActor (String, CLLocationCoordinate2D) -> Void

    @Environment(\.shRequestGlassDrawerDetent) private var requestGlassDrawerDetent
    @State private var currentWebTitle: String = ""
    @State private var detectedPinCoordinate: CLLocationCoordinate2D?
    @State private var isAwaitingPinSelection: Bool = false
    @State private var isWebLoading: Bool = true
    @State private var isResolvingLink: Bool = false
    @State private var hasAttemptedAutoResolve: Bool = false
    @State private var linkResolveTask: Task<Void, Never>?
    @State private var webErrorMessage: String?
    @State private var linkResolveError: String?
    @State private var canGoBack: Bool = false
    @State private var manualSubmitTrigger: Int = 0
    @State private var goBackTrigger: Int = 0
    @State private var reloadTrigger: Int = 0
    @FocusState private var isSearchFocused: Bool

    init(
        initialCenter: CLLocationCoordinate2D,
        theme: ThemeManager,
        confirmButtonTitle: String?,
        searchInput: Binding<String>,
        lastSubmittedQuery: Binding<String>,
        lastSubmittedURL: Binding<URL?>,
        onSelectDestination: @escaping @MainActor (String, CLLocationCoordinate2D) -> Void
    ) {
        self.initialCenter = initialCenter
        self.theme = theme
        self.confirmButtonTitle = confirmButtonTitle
        self._searchInput = searchInput
        self._lastSubmittedQuery = lastSubmittedQuery
        self._lastSubmittedURL = lastSubmittedURL
        self.onSelectDestination = onSelectDestination
    }

    var body: some View {
        let trimmedInput = searchInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let needsInitialLinkResolve = !hasAttemptedAutoResolve
            && !trimmedInput.isEmpty
            && trimmedInput != lastSubmittedQuery
            && (GoogleMapsLinkParser.containsGoogleMapsLink(trimmedInput)
                || GoogleMapsLinkParser.looksLikeCoordinatePair(trimmedInput))
        let deferInitialLoad = isResolvingLink || needsInitialLinkResolve

        VStack(spacing: 8) {
            // Native in-sheet search bar + WebView Back button so users search Google Maps without leaving Shiori
            HStack(spacing: 8) {
                if canGoBack {
                    Button {
                        dismissKeyboard()
                        goBackTrigger &+= 1
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.bold())
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .background(Color.secondary.opacity(0.14), in: Circle())
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.tr("返回上一頁", "Back", "前のページへ"))
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(
                        theme.tr("在 Google 地圖搜尋店家、景點或地址", "Search places or addresses on Google Maps", "Googleマップで施設・住所を検索"),
                        text: $searchInput
                    )
                    .focused($isSearchFocused)
                    .autocorrectionDisabled()
                    .writingToolsBehavior(.disabled)
                    .submitLabel(.search)
                    .onSubmit {
                        submitEmbeddedSearch(isManualSubmit: true)
                    }
                    if !searchInput.isEmpty {
                        Button {
                            searchInput = ""
                            lastSubmittedQuery = ""
                            lastSubmittedURL = nil
                            linkResolveError = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("清除搜尋字詞", "Clear Search", "検索語をクリア"))
                    }
                }
                .padding(.leading, 10)
                .padding(.trailing, searchInput.isEmpty ? 10 : 2)
                .frame(minHeight: SHLayout.minTouchTarget)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isSearchFocused ? Color.blue.opacity(0.55) : Color.primary.opacity(0.08),
                            lineWidth: isSearchFocused ? 1.2 : 0.6
                        )
                )

                Button {
                    submitEmbeddedSearch(isManualSubmit: true)
                } label: {
                    Text(theme.tr("搜尋", "Search", "検索"))
                        .font(.subheadline.bold())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 14)
                        .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                        .background(theme.routeGlowColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(theme.routeGlowForegroundColor)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.tr("在 Google 地圖搜尋", "Search on Google Maps", "Googleマップで検索"))
            }

            if let linkErr = linkResolveError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(linkErr)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer(minLength: 0)
                }
            }

            ZStack(alignment: .bottom) {
                GoogleMapsInteractiveWebView(
                    initialCenter: initialCenter,
                    languageCode: theme.appLanguage.googleMapsHlCode,
                    requestedURL: lastSubmittedURL,
                    deferInitialLoad: deferInitialLoad,
                    manualSubmitTrigger: manualSubmitTrigger,
                    goBackTrigger: goBackTrigger,
                    reloadTrigger: reloadTrigger,
                    onDetectedPlace: { title, coord in
                        currentWebTitle = title
                        detectedPinCoordinate = coord
                        isAwaitingPinSelection = false
                        linkResolveError = nil
                    },
                    onClearedPlace: {
                        detectedPinCoordinate = nil
                        currentWebTitle = ""
                        isAwaitingPinSelection = true
                    },
                    onNavigationStateChanged: { loading, backAvailable, errorText in
                        isWebLoading = loading
                        canGoBack = backAvailable
                        if let errorText {
                            webErrorMessage = errorText
                        } else if !loading {
                            webErrorMessage = nil
                        }
                    }
                )
                .background(theme.effectiveDarkMapMode ? Color(white: 0.10) : Color(uiColor: .secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                // Subtle top loading bar while WKWebView fetches tiles / place cards
                if isWebLoading {
                    VStack {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(theme.tr("載入 Google 地圖中...", "Loading Google Maps...", "Googleマップ読み込み中..."))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .shAppleMapsCapsuleGlass(theme)
                        .padding(.top, 10)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // Offline / Load Error Overlay with 1-tap Retry
                if let webErr = webErrorMessage {
                    VStack(spacing: 10) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        Text(theme.tr("無法載入 Google 地圖", "Unable to Load Google Maps", "Googleマップを読み込めません"))
                            .font(.subheadline.bold())
                        Text(webErr)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Button {
                            webErrorMessage = nil
                            isWebLoading = true
                            reloadTrigger &+= 1
                        } label: {
                            Label(theme.tr("重新載入", "Retry", "再読み込み"), systemImage: "arrow.clockwise")
                                .font(.subheadline.bold())
                                .padding(.horizontal, 16)
                                .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                                .background(theme.routeGlowColor, in: Capsule())
                                .foregroundStyle(theme.routeGlowForegroundColor)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.tr("重新載入 Google 地圖", "Retry Loading Google Maps", "Googleマップを再読み込み"))
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background((theme.effectiveDarkMapMode ? Color(white: 0.10) : Color(uiColor: .systemBackground)).opacity(0.92))
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                } else if let coord = detectedPinCoordinate {
                    let effectiveTitle = currentWebTitle.isEmpty
                        ? theme.tr("Google 地圖目前選點", "Selected Google Maps Pin", "選択中のGoogleマップ地点")
                        : currentWebTitle
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(effectiveTitle)
                                .font(.subheadline.bold())
                                .lineLimit(2)
                                .layoutPriority(1)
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
                            .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Button {
                            dismissKeyboard()
                            onSelectDestination(effectiveTitle, coord)
                        } label: {
                            Label(
                                confirmButtonTitle ?? theme.tr("路線預覽", "Preview", "プレビュー"),
                                systemImage: "arrow.triangle.turn.up.right.circle.fill"
                            )
                            .font(.subheadline.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 12)
                            .frame(minWidth: SHLayout.minTouchTarget, minHeight: SHLayout.minTouchTarget)
                            .background(theme.routeGlowColor, in: Capsule())
                            .foregroundStyle(theme.routeGlowForegroundColor)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(confirmButtonTitle ?? theme.tr(
                            "預覽前往 \(effectiveTitle) 的路線",
                            "Preview route to \(effectiveTitle)",
                            "\(effectiveTitle) へのルートをプレビュー"
                        ))
                    }
                    .padding(12)
                    .shLiquidGlass(theme, cornerRadius: 22, prominent: true)
                    .padding(10)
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
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .shLiquidGlass(theme, cornerRadius: 18, prominent: true)
                    .padding(10)
                }
            }
        }
        .onChange(of: isSearchFocused) { _, focused in
            if focused {
                requestGlassDrawerDetent(.large)
            }
        }
        .onAppear {
            triggerInitialAutoSearchIfNeeded()
        }
        .onDisappear {
            linkResolveTask?.cancel()
            linkResolveTask = nil
        }
    }

    private func dismissKeyboard() {
        isSearchFocused = false
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    private func triggerInitialAutoSearchIfNeeded() {
        let trimmed = searchInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed == lastSubmittedQuery, let existingURL = lastSubmittedURL {
            hasAttemptedAutoResolve = true
            if existingURL.absoluteString.lowercased().contains("/maps/search/"),
               detectedPinCoordinate == nil {
                isAwaitingPinSelection = true
            }
            return
        }
        submitEmbeddedSearch(isManualSubmit: false)
    }

    private func submitEmbeddedSearch(isManualSubmit: Bool) {
        if isManualSubmit {
            dismissKeyboard()
        }
        linkResolveTask?.cancel()
        linkResolveTask = nil
        linkResolveError = nil
        let trimmed = searchInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if GoogleMapsLinkParser.containsGoogleMapsLink(trimmed) ||
           GoogleMapsLinkParser.looksLikeCoordinatePair(trimmed) {
            isResolvingLink = true
            hasAttemptedAutoResolve = true
            webErrorMessage = nil
            isWebLoading = true
            let hl = theme.appLanguage.googleMapsHlCode
            linkResolveTask = Task {
                let resolved = await GoogleMapsLinkParser.resolveSharedInput(trimmed)
                guard !Task.isCancelled else { return }
                isResolvingLink = false
                if let resolved {
                    currentWebTitle = resolved.title
                    detectedPinCoordinate = resolved.coordinate
                    isAwaitingPinSelection = false
                    linkResolveError = nil
                    webErrorMessage = nil
                    if let placeURL = EmbeddedGoogleMapSearchView.makePlaceURL(
                        coordinate: resolved.coordinate,
                        languageCode: hl
                    ) {
                        lastSubmittedQuery = trimmed
                        lastSubmittedURL = placeURL
                        if isManualSubmit {
                            manualSubmitTrigger &+= 1
                        }
                    }
                } else {
                    isWebLoading = false
                    linkResolveError = theme.tr(
                        "無法解析此 Google 地圖連結，請確認網路連線或改輸入店名／座標。",
                        "Could not resolve this Google Maps link. Check your connection or enter a place name.",
                        "Googleマップリンクを解析できませんでした。通信状況をご確認のうえ再試行してください。"
                    )
                }
            }
            return
        }

        // Clear previous pin so stale coordinates (or initialCenter) NEVER leak into Route Preview!
        isResolvingLink = false
        hasAttemptedAutoResolve = true
        detectedPinCoordinate = nil
        currentWebTitle = ""
        isAwaitingPinSelection = true
        webErrorMessage = nil
        isWebLoading = true
        if let url = EmbeddedGoogleMapSearchView.makeSearchURL(
            query: trimmed,
            near: initialCenter,
            languageCode: theme.appLanguage.googleMapsHlCode
        ) {
            lastSubmittedQuery = trimmed
            lastSubmittedURL = url
            if isManualSubmit {
                manualSubmitTrigger &+= 1
            }
        }
    }
}

private struct GoogleMapsInteractiveWebView: UIViewRepresentable {
    let initialCenter: CLLocationCoordinate2D
    let languageCode: String
    let requestedURL: URL?
    let deferInitialLoad: Bool
    let manualSubmitTrigger: Int
    let goBackTrigger: Int
    let reloadTrigger: Int
    var onDetectedPlace: @MainActor (String, CLLocationCoordinate2D) -> Void
    var onClearedPlace: @MainActor () -> Void
    var onNavigationStateChanged: @MainActor (_ isLoading: Bool, _ canGoBack: Bool, _ errorText: String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            initialCenter: initialCenter,
            onDetectedPlace: onDetectedPlace,
            onClearedPlace: onClearedPlace,
            onNavigationStateChanged: onNavigationStateChanged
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
            const timerId = setInterval(reportPlace, 800);
            window.addEventListener('pagehide', function() { clearInterval(timerId); });
        })();
        """
        let userScript = WKUserScript(source: bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        cfg.userContentController.addUserScript(userScript)

        let webView = WKWebView(frame: .zero, configuration: cfg)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        // Bug #97 (v1.0.31): Use Desktop Safari UA so Google Maps renders its real in-page search box
        // instead of the mobile-web trap that hijacks taps to open the external Google Maps iOS app!
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        let fallbackURLStr = String(
            format: "https://www.google.com/maps/@%.5f,%.5f,16z?hl=%@",
            initialCenter.latitude,
            initialCenter.longitude,
            languageCode
        )
        let fallbackURL = URL(string: fallbackURLStr)
        context.coordinator.initialLoadURL = fallbackURL

        if let reqURL = requestedURL {
            context.coordinator.lastLoadedRequestedURL = reqURL
            webView.load(URLRequest(url: reqURL))
        } else if !deferInitialLoad, let url = fallbackURL {
            context.coordinator.didLoadInitialFallbackURL = true
            webView.load(URLRequest(url: url))
        }
        context.coordinator.observeURLChanges(of: webView)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.initialCenter = initialCenter
        context.coordinator.onDetectedPlace = onDetectedPlace
        context.coordinator.onClearedPlace = onClearedPlace
        context.coordinator.onNavigationStateChanged = onNavigationStateChanged

        let isNewRequestedURL = (requestedURL != nil && requestedURL != context.coordinator.lastLoadedRequestedURL)
        let isManualResubmit = (manualSubmitTrigger != context.coordinator.lastManualSubmitTrigger)
        if isManualResubmit {
            context.coordinator.lastManualSubmitTrigger = manualSubmitTrigger
        }

        if let reqURL = requestedURL, isNewRequestedURL || isManualResubmit {
            context.coordinator.lastLoadedRequestedURL = reqURL
            uiView.load(URLRequest(url: reqURL))
        } else if requestedURL == nil,
                  !deferInitialLoad,
                  !context.coordinator.didLoadInitialFallbackURL,
                  context.coordinator.lastLoadedRequestedURL == nil,
                  uiView.url == nil,
                  let fallbackURL = context.coordinator.initialLoadURL {
            context.coordinator.didLoadInitialFallbackURL = true
            uiView.load(URLRequest(url: fallbackURL))
        }

        if goBackTrigger != context.coordinator.lastGoBackTrigger {
            context.coordinator.lastGoBackTrigger = goBackTrigger
            if uiView.canGoBack {
                uiView.goBack()
            }
        }
        if reloadTrigger != context.coordinator.lastReloadTrigger {
            context.coordinator.lastReloadTrigger = reloadTrigger
            if uiView.url != nil {
                uiView.reload()
            } else if let target = requestedURL ?? context.coordinator.initialLoadURL {
                uiView.load(URLRequest(url: target))
            }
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
        var onNavigationStateChanged: @MainActor (_ isLoading: Bool, _ canGoBack: Bool, _ errorText: String?) -> Void
        var initialLoadURL: URL?
        var didLoadInitialFallbackURL: Bool = false
        var lastLoadedRequestedURL: URL?
        var lastManualSubmitTrigger: Int = 0
        var lastGoBackTrigger: Int = 0
        var lastReloadTrigger: Int = 0
        private var urlObservation: NSKeyValueObservation?
        private var lastReportedURL: String = ""

        init(
            initialCenter: CLLocationCoordinate2D,
            onDetectedPlace: @escaping @MainActor (String, CLLocationCoordinate2D) -> Void,
            onClearedPlace: @escaping @MainActor () -> Void,
            onNavigationStateChanged: @escaping @MainActor (_ isLoading: Bool, _ canGoBack: Bool, _ errorText: String?) -> Void
        ) {
            self.initialCenter = initialCenter
            self.onDetectedPlace = onDetectedPlace
            self.onClearedPlace = onClearedPlace
            self.onNavigationStateChanged = onNavigationStateChanged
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

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            onNavigationStateChanged(true, webView.canGoBack, nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onNavigationStateChanged(false, webView.canGoBack, nil)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            onNavigationStateChanged(false, webView.canGoBack, error.localizedDescription)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            onNavigationStateChanged(false, webView.canGoBack, error.localizedDescription)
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
                    self.onNavigationStateChanged(wv.isLoading, wv.canGoBack, nil)
                    self.handleLiveWebURL(urlStr, domTitle: nil)
                }
            }
        }
    }
}
