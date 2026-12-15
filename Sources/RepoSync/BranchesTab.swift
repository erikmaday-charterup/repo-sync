import SwiftUI

private struct DeletionBatch: Identifiable {
    let id = UUID()
    let branches: [LeftoverBranch]
}

struct BranchesTab: View {
    // One height for every cell, so the taller Delete button can't stretch its row or move the text beside it.
    private static let cellHeight: CGFloat = 16

    @EnvironmentObject private var model: AppModel
    let query: String
    @State private var confirming: DeletionBatch?

    var body: some View {
        let all = model.leftoverBranches
        let shown = all.filter { Self.matches($0, query: query) }
        let deletable = model.deletableBranches
        let busy = model.isSyncing || model.isActing

        VStack(spacing: 0) {
            Table(shown) {
                TableColumn("Repo") { branch in
                    Text(branch.repoName).font(.rs(.callout)).frame(height: Self.cellHeight)
                }
                .width(min: 100, ideal: 140)

                TableColumn("Branch") { branch in
                    Text(branch.name).font(.rsMono(.body)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(branch.name)
                        .frame(height: Self.cellHeight)
                }
                .width(min: 130, ideal: 200)

                TableColumn("Status") { branch in
                    Text(BranchCopy.status(branch.verdict))
                        .foregroundStyle(branch.verdict.isDeletable ? .primary : .secondary)
                        .lineLimit(1)
                        .help(BranchCopy.status(branch.verdict))
                        .frame(height: Self.cellHeight)
                }
                .width(min: 150, ideal: 230)

                TableColumn("") { branch in
                    if branch.verdict.isDeletable {
                        TextButton(title: BranchCopy.delete) { model.deleteBranch(branch) }
                            .disabled(busy)
                            .accessibilityLabel(BranchCopy.deleteLabel(branch.name, repo: branch.repoName))
                            .frame(height: Self.cellHeight)
                    }
                }
                .width(min: 60, ideal: 60, max: 60)
            }
            .withoutStripedRows()
            .overlay { emptyState(all: all, shown: shown) }

            HStack(spacing: 12) {
                Text(BranchCopy.footer(shown: shown.count, total: all.count)).monospacedDigit()
                Spacer()
                if !deletable.isEmpty {
                    TextButton(title: BranchCopy.deleteAll(deletable.count)) { confirming = DeletionBatch(branches: deletable) }
                        .disabled(busy)
                }
            }
            .font(.rs(.caption))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
        .sheet(item: $confirming) { batch in
            ConfirmBranchDeletionSheet(branches: batch.branches)
        }
    }

    @ViewBuilder private func emptyState(all: [LeftoverBranch], shown: [LeftoverBranch]) -> some View {
        if model.liveLoaded && all.isEmpty {
            VStack(spacing: 4) {
                Text(BranchCopy.emptyTitle)
                Text(BranchCopy.emptyNote).font(.rs(.body)).foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
        } else if !all.isEmpty, let message = RepoTable.emptyMessage(scope: .branches, query: query, shown: shown.count, loaded: model.liveLoaded) {
            Text(message).foregroundStyle(.secondary)
        }
    }

    static func matches(_ branch: LeftoverBranch, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return [branch.repoName, branch.name].contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

struct ConfirmBranchDeletionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    let branches: [LeftoverBranch]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(BranchCopy.confirmTitle)
                .font(.rs(.title, weight: .semibold))
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(branches) { branch in
                        HStack(spacing: 10) {
                            Text(branch.repoName)
                            Text(branch.name).font(.rsMono(.body)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .truncationMode(.middle)
                    }
                }
                .font(.rs(.body))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
            }
            .frame(maxHeight: 180)
            Text(BranchCopy.confirmNote)
                .font(.rs(.body))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 10)
            HStack(spacing: 8) {
                Button("Cancel") { dismiss() }
                Button(BranchCopy.delete) {
                    model.deleteMergedBranches(branches)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isSyncing || model.isActing)
            }
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 14)
        }
        .frame(width: 400)
    }
}
