import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit

/// Bug #116 / #118 (v1.0.48): Native UIKit `UIDocumentPickerViewController(..., asCopy: true)` wrapper.
/// SwiftUI's `.fileImporter` opens files in-place (`asCopy: false`), which on iOS 18/26 frequently ignores taps
/// or blocks selection for custom/dynamic extensions (`.svoice`, `.smap`, `.spack`, `.vvm`, `.sbak`) inside `.sheet` / `Form`.
/// `asCopy: true` with `[.item]` unconditionally allows selecting ANY file and copies it safely into app sandbox!
public struct SHDocumentPickerSheet: UIViewControllerRepresentable {
    public let contentTypes: [UTType]
    public let onPick: (URL) -> Void
    public let onCancel: () -> Void

    public init(
        contentTypes: [UTType] = [.item],
        onPick: @escaping (URL) -> Void,
        onCancel: @escaping () -> Void = {}
    ) {
        self.contentTypes = contentTypes
        self.onPick = onPick
        self.onCancel = onCancel
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        return picker
    }

    public func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onCancel = onCancel
    }

    public final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: (URL) -> Void
        var onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                onPick(first)
            } else {
                onCancel()
            }
        }

        public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
#endif
