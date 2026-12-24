import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// The Issue navigator's filter-options items (P-046, L-117): the macOS
/// IDE's menu (`IssueNavigatorModel.menuEntries`) — section titles,
/// Deprecation checked while it filters, the tokens' items checked while
/// they apply, then Clear Recents.
struct IssueFilterMenuItems: View {
    var model: WorkspaceShellModel

    var body: some View {
        ForEach(Array(model.issueFilterMenu.enumerated()), id: \.offset) { pair in
            switch pair.element {
            case .header(let title): Button(tr(title)) {}.disabled(true)
            case .separator: Divider()
            case .item(let title, let tag, let checked):
                Button(tr((checked ? "✓ " : "") + title)) { model.chooseIssueFilter(tag: tag) }
                    .disabled(!model.issueFilter.isEnabled(tag: tag))
            }
        }
    }
}
