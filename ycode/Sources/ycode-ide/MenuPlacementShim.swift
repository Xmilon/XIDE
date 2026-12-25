import SwiftUI

// OpenViews' menu placement and row height (beta 7 round 3) are not
// SwiftUI API: on Apple's SwiftUI (the macOS comparison build of this
// target) they do nothing.
#if os(macOS)
enum MenuPlacement { case below, above }

extension View {
    func menuPlacement(_ placement: MenuPlacement) -> some View { self }
    func menuRowHeight(_ height: CGFloat?) -> some View { self }
}
#endif
