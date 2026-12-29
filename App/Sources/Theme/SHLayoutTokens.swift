import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Single source of truth for Apple HIG Layout metrics, concentric corner radii,
/// responsive portrait/landscape/iPad breakpoints, and 44x44 pt minimum touch targets.
/// Shared by SwiftUI HUD/overlays AND `ShioriMapLibreView` camera insets so map framing
/// always stays pixel-aligned with the UI across iPhone SE, standard iPhone, Pro Max, and iPad.
public enum SHLayout {
    // MARK: - Apple HIG Floors & Spacing Grid (4 / 8 / 12 / 16 pt)

    public static let minTouchTarget: CGFloat = 44
    public static let minReadableFontPt: CGFloat = 11

    public static let spacingXS: CGFloat = 4
    public static let spacingSM: CGFloat = 8
    public static let spacingMD: CGFloat = 12
    public static let spacingLG: CGFloat = 16

    // MARK: - Responsive Viewport & Size-Class Helpers

    /// Unified landscape detection combining SwiftUI `UserInterfaceSizeClass` with viewport aspect ratio.
    /// Correctly handles iPhone SE/mini, Pro Max, and iPad Split View / Slide Over without false positives.
    public static func isLandscape(
        viewport: CGSize,
        verticalSizeClass: UserInterfaceSizeClass? = nil,
        horizontalSizeClass: UserInterfaceSizeClass? = nil
    ) -> Bool {
        if verticalSizeClass == .compact {
            return true
        }
        if horizontalSizeClass == .regular && verticalSizeClass == .regular {
            // iPad full-screen / Split View stays vertical below 0.92; unfolded near-square dual displays
            // (>= 680pt wide and >= 0.92 aspect ratio) switch to split-sidebar HUD clear of the center fold.
            return viewport.width >= 680 && viewport.width >= viewport.height * 0.92
        }
        return viewport.width > viewport.height * 1.12 && viewport.width >= 480
    }

    /// True on short portrait viewports (< 720pt height, e.g. iPhone SE 375×667 or compact outer displays).
    public static func isShortPortrait(viewport: CGSize) -> Bool {
        viewport.height >= viewport.width && viewport.height < 720
    }

    /// Pure geometric detector for ultra-short portrait viewports (e.g. ~1.455:1 outer foldable displays),
    /// strictly excluding iPhone SE (375×667 = 1.78:1), standard/Pro/Pro Max iPhones, and iPads.
    public static func isUltraShortPortrait(viewport: CGSize) -> Bool {
        viewport.height >= viewport.width &&
            (viewport.height < 640 || (viewport.height < 720 && viewport.height / max(1, viewport.width) < 1.68))
    }

    /// True on narrow viewports like iPhone SE (375pt), 12/13 mini (375pt), or iPad Slide Over (~320pt).
    public static func isNarrowViewport(_ width: CGFloat) -> Bool {
        width < 385
    }

    /// True on short landscape viewports like iPhone SE/mini (375pt height) or standard iPhone (390-402pt height).
    public static func isShortLandscape(_ height: CGFloat) -> Bool {
        height < 430
    }

    /// True on iPad regular-width portrait/landscape canvases where cards should cap their width for readability.
    public static func isRegularCanvas(
        viewport: CGSize,
        horizontalSizeClass: UserInterfaceSizeClass?
    ) -> Bool {
        horizontalSizeClass == .regular && viewport.width >= 660
    }

    // MARK: - Unified Outer Margins & Sidebar Widths

    public static func hudHorizontalMargin(isLandscape: Bool, viewportWidth: CGFloat) -> CGFloat {
        if isLandscape { return 12 }
        return isNarrowViewport(viewportWidth) ? 10 : 12
    }

    public static func hudTopMargin(isLandscape: Bool, isUltraShortPortrait: Bool = false) -> CGFloat {
        if isUltraShortPortrait { return 4 }
        return isLandscape ? 12 : 8
    }

    public static func hudBottomMargin(
        isLandscape: Bool,
        bottomSafeInset: CGFloat,
        isUltraShortPortrait: Bool = false
    ) -> CGFloat {
        if isUltraShortPortrait { return 6 }
        if isLandscape { return 12 }
        // Give extra breathing room above the Home Indicator / curved bottom corners
        return bottomSafeInset > 0 ? 10 : 14
    }

    /// Maximum width for floating portrait cards (keeps iPad portrait / wide Split View readable & balanced).
    public static let portraitMaxFloatingWidth: CGFloat = 480

    /// Unified landscape HUD left telemetry column width (used by BOTH NavigationHUDView & ShioriMapLibreView).
    public static func landscapeHudSidebarWidth(usableWidth: CGFloat, uiScale: CGFloat = 1.0) -> CGFloat {
        let safeUsable = max(320, usableWidth)
        let clampedScale = min(1.12, max(0.92, uiScale))
        let ratio = min(0.45, 0.41 * clampedScale)
        return min(392, max(280, safeUsable * ratio))
    }

    /// Unified landscape Route Preview & Live Stop Editor left sidebar width (used by BOTH SwiftUI & MapLibre).
    public static func landscapePreviewSidebarWidth(usableWidth: CGFloat) -> CGFloat {
        let safeUsable = max(320, usableWidth)
        return min(372, max(280, safeUsable * 0.42))
    }

    /// Unified landscape Glass Drawer panel width (used by Search / CCTV / Settings).
    public static func landscapeDrawerWidth(viewportWidth: CGFloat) -> CGFloat {
        min(420, max(320, viewportWidth * 0.46))
    }

    /// Remaining open map viewport width to the right of the landscape HUD telemetry sidebar.
    public static func landscapeRightViewportWidth(
        totalWidth: CGFloat,
        horizontalMargin: CGFloat,
        uiScale: CGFloat = 1.0
    ) -> CGFloat {
        let usable = max(320, totalWidth - horizontalMargin * 2)
        let sidebar = landscapeHudSidebarWidth(usableWidth: usable, uiScale: uiScale)
        return max(160, usable - sidebar - 10)
    }

    /// Req #4 (v3.2.0): Safe bottom clearance for floating toasts & map status pills so they NEVER overlap
    /// `TopUnifiedNavAndSpeedBannerCard`, `DeveloperDebugStatusPillView`, or bottom HUD cards.
    public static func hudOverlayBottomClearance(
        isLandscape: Bool,
        isActiveNavigation: Bool,
        isBottomExpanded: Bool,
        bottomSafeInset: CGFloat,
        isUltraShortPortrait: Bool = false
    ) -> CGFloat {
        if isLandscape {
            return 16
        }
        let safePad: CGFloat = bottomSafeInset > 0 ? 12 : 18
        if isActiveNavigation {
            let collapsedH: CGFloat = isUltraShortPortrait ? 96 : 138
            return (isBottomExpanded ? 196 : collapsedH) + safePad
        }
        return 74 + safePad
    }

    /// Adaptive Junction Real-View height keeping 375–430pt landscape sidebars and ultra-short outer displays inside viewport height.
    public static func junctionPhotoHeight(
        isLandscape: Bool,
        isShortViewport: Bool,
        isUltraShortViewport: Bool = false
    ) -> CGFloat {
        if isLandscape {
            return isShortViewport ? 84 : 106
        }
        if isUltraShortViewport {
            return 98
        }
        return isShortViewport ? 136 : 158
    }

    // MARK: - Concentric Corner Radius System

    /// Primary floating HUD / preview card radius (unified across Top Banner, Bottom ETA Card, Preview Sheet, Stop Editor).
    public static func primaryCardRadius(compact: Bool) -> CGFloat {
        compact ? 22 : 28
    }

    /// Secondary floating action sheet / place card radius.
    public static func secondaryCardRadius(compact: Bool) -> CGFloat {
        compact ? 20 : 26
    }

    /// Tactical junction / schematic overlay radius.
    public static func junctionCardRadius(compact: Bool) -> CGFloat {
        compact ? 20 : 24
    }

    /// Portrait bottom drawer top corner radius & landscape side drawer corner radius.
    public static let drawerTopRadius: CGFloat = 34
    public static let drawerSideRadius: CGFloat = 26

    /// Apple HIG Concentric Corner Formula: `innerRadius = max(minRadius, outerRadius - insetPadding)`.
    public static func concentricRadius(
        outer: CGFloat,
        padding: CGFloat,
        minRadius: CGFloat = 8
    ) -> CGFloat {
        max(minRadius, outer - padding)
    }
}

// MARK: - Apple HIG 44x44 pt Minimum Touch Target Helpers

public extension View {
    /// Guarantees Apple HIG 44x44 pt minimum hit area while preserving compact visual styling.
    func shMinimumTouchTarget(
        minWidth: CGFloat = SHLayout.minTouchTarget,
        minHeight: CGFloat = SHLayout.minTouchTarget
    ) -> some View {
        self
            .frame(minWidth: minWidth, minHeight: minHeight)
            .contentShape(Rectangle())
    }
}
