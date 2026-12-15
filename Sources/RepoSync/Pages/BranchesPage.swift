import SwiftUI

private struct DeletionBatch: Identifiable {
    let id = UUID()
    let branches: [LeftoverBranch]
}

struct BranchesPage: View {
    @EnvironmentObject private var model: AppModel
    @Binding var query: String
    @State private var selection = Set<String>()
    @State private var confirming: DeletionBatch?

    var body: some View {
        let all = model.leftoverBranches
        let shown = all.filter { Self.matches($0, query: query) }
        let deletable = model.deletableBranches
        let empty = RepoTable.emptyMessage(scope: .branches, query: query, shown: shown.count, loaded: model.liveLoaded)

        VStack(spacing: 0) {
            PageHeader(title: BranchCopy.scopeTitle) {
                FilterField(query: $query, help: "Filter branches or repos")
                if !deletable.isEmpty {
                    Button(BranchCopy.deleteAll(deletable.count)) { confirming = DeletionBatch(branches: deletable) }.buttonStyle(.pill).disabled(isBusy)
                }
            }
            if let empty {
                EmptyPage(title: empty.title, note: empty.note)
            } else {
                ListTable(shown, columns: columns(hints: model.folderHints), selection: $selection) { ids in
                    if let branch = shown.first(where: { ids.count == 1 && ids.contains($0.id) }) {
                        OpenMenuItems(path: branch.repoPath)
                        Button("Copy branch name") { Clipboard.copy(branch.name) }
                        if branch.verdict.isDeletable {
                            Divider()
                            Button(BranchCopy.delete) { model.deleteBranch(branch) }.disabled(isBusy)
                        }
                    }
                }
            }
        }
        .onChange(of: shown.map(\.id)) { ids in selection = selection.intersection(ids) }
        .sheet(item: $confirming) { ConfirmBranchDeletionSheet(branches: $0.branches) }
    }

    private var isBusy: Bool { model.isSyncing || model.isActing }

    private func columns(hints: FolderHints) -> [ListColumn<LeftoverBranch>] {
        [
            ListColumn("Repo", share: 130) { branch, _ in
                RepoLabel.text(branch.repoName, hint: hints.hint(for: branch.repoPath)).text(.body, .medium).truncationMode(.middle)
            },
            ListColumn("Branch", share: 200) { branch, _ in BranchLabel(name: branch.name) },
            ListColumn("Status", share: 205) { branch, _ in MarkedText(text: BranchCopy.status(branch.verdict), mark: nil, isQuiet: !branch.verdict.isDeletable) },
            ListColumn("", share: 60, isTrailing: true) { branch, _ in
                if branch.verdict.isDeletable {
                    TextButton(title: BranchCopy.delete) { model.deleteBranch(branch) }
                        .disabled(isBusy)
                        .accessibilityLabel(BranchCopy.deleteLabel(branch.name, repo: branch.repoName))
                }
            }
        ]
    }

    static func matches(_ branch: LeftoverBranch, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return [branch.repoName, branch.name].contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

struct ConfirmBranchDeletionSheet: View {
    private static let listHeight: CGFloat = 190

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    let branches: [LeftoverBranch]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle(BranchCopy.confirmTitle(branches.count))
            Text(BranchCopy.confirmNote)
                .text(.body, .regular, Palette.ink2)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Metric.menuInset)
                .padding(.top, 6)
                .padding(.bottom, 12)
            FittedScroll(maxHeight: Self.listHeight) {
                VStack(spacing: 0) {
                    ForEach(branches) { branch in
                        LineRule()
                        HStack(spacing: 12) {
                            Text(branch.repoName).text(.body).lineLimit(1)
                            Spacer(minLength: 8)
                            BranchLabel(name: branch.name)
                        }
                        .frame(height: Metric.row)
                    }
                    LineRule()
                }
                .padding(.horizontal, Metric.menuInset)
            }
            PaneButtons {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(BranchCopy.confirmDelete(branches.count)) {
                    model.deleteMergedBranches(branches)
                    dismiss()
                }
                .buttonStyle(.pill(.destructive))
                .keyboardShortcut(.defaultAction)
                .disabled(model.isSyncing || model.isActing)
            }
        }
        .frame(width: Metric.sheetWidth)
        .background(Palette.solid)
    }
}
