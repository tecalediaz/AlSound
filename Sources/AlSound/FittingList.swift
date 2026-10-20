import AppKit
import SwiftUI

/// Keep one scroll container while the list grows and shrinks. Replacing a
/// plain view with a ScrollView when showing system processes causes the
/// MenuBarExtra window to keep the expanded layout after collapsing again.
struct FittingList<Content: View>: View {
    private let estimatedHeight: CGFloat
    private let content: Content

    init(estimatedHeight: CGFloat, @ViewBuilder content: () -> Content) {
        self.estimatedHeight = estimatedHeight
        self.content = content()
    }

    /// 螢幕可用高度扣掉面板其餘部分（系統輸出區、分頁列、footer）的概略值。
    private var capHeight: CGFloat {
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 900
        return max(240, screenHeight - 280)
    }

    var body: some View {
        ScrollView {
            content
        }
        .frame(height: min(estimatedHeight, capHeight))
    }
}
