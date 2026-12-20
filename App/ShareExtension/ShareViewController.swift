import UIKit
import UniformTypeIdentifiers

/// System Share Extension ("用 Shiori 導航") — requires ZERO App Group entitlement.
/// Extracts shared Google Maps / LINE URL or text and opens `shiori://share?text=...` in Shiori.
@MainActor
public final class ShareViewController: UIViewController {
    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        extractSharedContentAndRoute()
    }

    private func extractSharedContentAndRoute() {
        guard let item = extensionContext?.inputItems.first as? NSExtensionItem,
              let providers = item.attachments else {
            extensionContext?.completeRequest(returningItems: nil)
            return
        }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.url.identifier) { [weak self] data, _ in
                    let extracted: String
                    if let url = data as? URL {
                        extracted = url.absoluteString
                    } else if let str = data as? String {
                        extracted = str
                    } else if let rawData = data as? Data, let str = String(data: rawData, encoding: .utf8) {
                        extracted = str
                    } else {
                        extracted = ""
                    }
                    Task { @MainActor [weak self] in
                        self?.openMainApp(withSharedText: extracted)
                    }
                }
                return
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) { [weak self] data, _ in
                    let extracted = (data as? String) ?? ""
                    Task { @MainActor [weak self] in
                        self?.openMainApp(withSharedText: extracted)
                    }
                }
                return
            }
        }
        extensionContext?.completeRequest(returningItems: nil)
    }

    private func openMainApp(withSharedText text: String) {
        var comps = URLComponents()
        comps.scheme = "shiori-osm"
        comps.host = "share"
        comps.queryItems = [URLQueryItem(name: "text", value: text)]
        guard let deepURL = comps.url else {
            extensionContext?.completeRequest(returningItems: nil)
            return
        }

        if let context = extensionContext {
            context.open(deepURL) { [weak self] opened in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if !opened {
                        self.openViaModernResponderChain(deepURL)
                    }
                    self.extensionContext?.completeRequest(returningItems: nil)
                }
            }
        } else {
            openViaModernResponderChain(deepURL)
            extensionContext?.completeRequest(returningItems: nil)
        }
    }

    private func openViaModernResponderChain(_ url: URL) {
        let modernSel = NSSelectorFromString("openURL:options:completionHandler:")
        typealias OpenURLIMP = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void

        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: modernSel),
               let imp = current.method(for: modernSel) {
                let fn = unsafeBitCast(imp, to: OpenURLIMP.self)
                fn(current, modernSel, url as NSURL, NSDictionary(), nil)
                return
            }
            responder = current.next
        }
    }
}
