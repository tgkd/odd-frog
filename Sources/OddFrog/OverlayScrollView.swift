import AppKit

/// Rows span the full width, so a scroll bar that takes its own space would cut them off.
final class OverlayScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
}
