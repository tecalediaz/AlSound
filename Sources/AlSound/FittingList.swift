import AppKit
import SwiftUI

/// Keep the viewport height stable when toggling system processes. MenuBarExtra
/// does not reliably shrink its window after the scroll content gets shorter.
struct FittingList<Content: View>: View {
    private let resetToken: Bool
    private let content: Content

    init(resetToken: Bool, @ViewBuilder content: () -> Content) {
        self.resetToken = resetToken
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
        .id(resetToken)
        .frame(height: min(7 * 68, capHeight))
    }
}
