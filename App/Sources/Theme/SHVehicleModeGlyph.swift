import SwiftUI
import ShioriMapCoreSwift

/// Shared symbol-only vehicle mode glyph (v3.5.24).
/// Never renders vehicle category name text ("汽車／大型重機／白牌機車");
/// differentiates `.bigBike` (`≥250cc`) and `.scooter` (`<250cc`) solely via a compact displacement badge beneath the symbol.
public struct SHVehicleModeGlyph: View {
    public enum Style: Sendable {
        case orb          // 主地圖右側圓形按鈕（約 46pt）
        case segmented    // 路線預覽／停車場／車輛管理 分段膠囊
        case toolbar      // 搜尋頁右上工具列精簡膠囊
        case drawerItem   // 主地圖展開車種選單圓鈕／膠囊
        case badge        // 卡片／列表方塊圖示（如車輛管理、停車場詳情、車款目錄）
    }

    public let mode: SHVehicleMode
    public let style: Style
    public var iconSize: CGFloat?

    public init(mode: SHVehicleMode, style: Style = .segmented, iconSize: CGFloat? = nil) {
        self.mode = mode
        self.style = style
        self.iconSize = iconSize
    }

    private var displacementCaption: String? {
        switch mode {
        case .car:
            return nil
        case .bigBike:
            return "≥250cc"
        case .scooter:
            return "<250cc"
        }
    }

    private var symbolWeight: Font.Weight {
        switch style {
        case .orb, .drawerItem:
            return .medium
        case .segmented, .toolbar, .badge:
            return .semibold
        }
    }

    private var resolvedSymbolSize: CGFloat {
        let hasCaption = (displacementCaption != nil)
        if let explicit = iconSize {
            return hasCaption ? max(11.0, explicit * 0.86) : explicit
        }
        switch style {
        case .orb, .drawerItem:
            return hasCaption ? 16.5 : 19.0
        case .segmented:
            return hasCaption ? 15.5 : 17.5
        case .toolbar:
            return hasCaption ? 13.5 : 15.5
        case .badge:
            return hasCaption ? 16.0 : 18.5
        }
    }

    private var resolvedCaptionSize: CGFloat {
        if let explicit = iconSize {
            return min(9.0, max(7.5, explicit * 0.42))
        }
        switch style {
        case .orb, .drawerItem:
            return 7.5
        case .segmented:
            return 8.5
        case .toolbar:
            return 7.5
        case .badge:
            return 8.0
        }
    }

    private var verticalSpacing: CGFloat {
        switch style {
        case .toolbar:
            return 0.5
        case .segmented:
            return 1.5
        case .orb, .drawerItem, .badge:
            return 1.0
        }
    }

    public var body: some View {
        VStack(spacing: verticalSpacing) {
            Image(systemName: mode.sfSymbolName)
                .font(.system(size: resolvedSymbolSize, weight: symbolWeight))
                .contentTransition(.symbolEffect(.replace))

            if let caption = displacementCaption {
                Text(caption)
                    .font(.system(size: resolvedCaptionSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .opacity(0.88)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mode.displayName)
    }
}
