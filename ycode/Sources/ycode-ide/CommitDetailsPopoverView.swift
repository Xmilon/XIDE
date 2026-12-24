import Foundation
import SwiftUI
import YcodeIDECore
import YcodeIDEShell

/// The commit details popover's content on the Linux IDE (P-093, P-073;
/// `CommitDetailsPopover`), one to one with the AppKit
/// `CommitDetailsViewController`: 326 × 245; the 286 × 30 "Actions" field
/// with the caret in it; the card (44 × 44 avatar, author, short hash,
/// date, message); the 24-point action rows, the first selected (#007AFF).
struct CommitDetailsPopoverView: View {
    var model: WorkspaceShellModel
    let details: CommitDetailsState
    @Environment(\.colorScheme) private var scheme
    @FocusState private var fieldFocused: Bool

    private func hex(_ v: UInt32) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: 1)
    }

    var body: some View {
        let c = ShellColors(scheme)
        let P = CommitDetailsPopover.self
        let d = details
        VStack(alignment: .leading, spacing: 12) {
            TextField(tr(P.searchPlaceholder), text: Binding(get: { model.sourceControl.commitDetails?.query ?? "" }, set: { model.filterCommitDetails($0) }))
                .textFieldStyle(.roundedBorder)
                .frame(width: CGFloat(P.searchWidth), height: CGFloat(P.searchHeight))
                .focused($fieldFocused)
                .onKeyPress(.downArrow) { model.moveCommitDetailsSelection(1); return .handled }
                .onKeyPress(.upArrow) { model.moveCommitDetailsSelection(-1); return .handled }
                .onKeyPress(.escape) { model.closeCommitDetails(); return .handled }
                .onSubmit { model.performSelectedCommitDetails() }
                .shellTarget("commit details actions")
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "person.crop.circle.fill")
                    .resizable().scaledToFit()
                    .foregroundStyle(c.secondaryLabel)
                    .frame(width: CGFloat(P.avatarSize), height: CGFloat(P.avatarSize))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: d.commit.authorName).font(Font.system(size: 13, weight: .bold)).foregroundStyle(c.label).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(verbatim: d.commit.shortHash).font(Font.system(size: 11, design: .monospaced)).foregroundStyle(c.secondaryLabel)
                            .fixedSize()
                            .accessibilityValue(d.hashAccessibilityValue)
                            .shellTarget("commit details hash")
                    }
                    Text(verbatim: d.date).font(Font.system(size: 11)).foregroundStyle(c.secondaryLabel).lineLimit(1)
                    Text(verbatim: d.commit.subject).font(Font.system(size: 12)).foregroundStyle(c.label).lineLimit(2)
                        .padding(.top, 1)
                }
            }
            .frame(width: CGFloat(P.searchWidth), alignment: .leading)
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                ForEach(Array(d.actions.enumerated()), id: \.offset) { i, a in
                    let selected = i == d.selectedRow
                    Button { model.performCommitDetails(a) } label: {
                        Text(verbatim: tr(d.title(a))).font(Font.system(size: 13)).lineLimit(1)
                            .foregroundStyle(!d.isEnabled(a) ? c.tertiaryLabel : (selected ? Color.white : c.label))
                            .padding(.horizontal, 12)
                            .frame(maxWidth: .infinity, minHeight: CGFloat(P.actionRowHeight), maxHeight: CGFloat(P.actionRowHeight), alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 5).fill(selected ? hex(P.selectedRow) : Color.clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .shellTarget("commit details \(a.rawValue)")
                }
            }
            .padding(.horizontal, CGFloat(P.inset) - 12)
        }
        .padding(.top, 12)
        .padding(.bottom, 8)
        .padding(.horizontal, 12)
        .frame(width: CGFloat(P.width), height: CGFloat(P.height), alignment: .topLeading)
        .onAppear { fieldFocused = true }   // the caret in "Actions"
        .shellTarget("commit details")
    }
}

/// An Authors block's anchor for the popover: a strip at the block's left
/// edge, the popover opening to its left (P-073).
struct AuthorsDetailsAnchor: View {
    var model: WorkspaceShellModel
    let controller: SourceEditorController

    var body: some View {
        let scm = model.sourceControl
        if case .authors(let first)? = scm.commitDetails?.anchor, model.authors.isShown,
           let entry = model.authors.entries.first(where: { $0.firstLine == first }), let d = scm.commitDetails {
            let c = controller
            let top = c.lineTop(first - 1) - c.top
            let h = c.lineHeight * CGFloat(max(1, entry.lineCount))
            Color.clear
                .frame(width: 1, height: h)
                .popover(isPresented: Binding(get: { model.sourceControl.commitDetails?.anchor == .authors(firstLine: first) },
                                              set: { if !$0 { model.closeCommitDetails() } }),
                         arrowEdge: .leading) {
                    CommitDetailsPopoverView(model: model, details: d)
                }
                .offset(x: c.viewport.width - CGFloat(AuthorsColumn.width), y: top)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
