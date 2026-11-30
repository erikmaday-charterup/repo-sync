import SwiftUI

// Views both the menu and the onboarding window use.

// Between rows in a card, inset to line up with the card's rows.
struct RowDivider: View {
    var inset: CGFloat = 10

    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5).padding(.horizontal, inset)
    }
}

// The menu's move pane lines rows up at 16 with a fixed height; the onboarding window's move list sits in a card.
struct MoveRow: View {
    enum Style {
        case pane, card
    }

    let name: String
    let detail: String?
    var quiet = false
    var style = Style.pane

    var body: some View {
        switch style {
        case .pane: row.frame(minHeight: 18).padding(.horizontal, 16).padding(.vertical, 3)
        case .card: row.padding(.horizontal, 12).padding(.vertical, 3)
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            Text(name)
                .font(.system(size: 13))
                .foregroundStyle(quiet ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(detail)
            }
        }
    }
}

// Previews draw the single sign-on steps open; in the app they open with a click.
private struct SingleSignOnStepsOpenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var singleSignOnStepsOpen: Bool {
        get { self[SingleSignOnStepsOpenKey.self] }
        set { self[SingleSignOnStepsOpenKey.self] = newValue }
    }
}

// GitHub's steps for approving gh's login for an organization, with the command under the step that runs it.
struct SingleSignOnSteps: View {
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(OrganizationRows.ssoSteps, id: \.self) { step in
                Text(step).font(.system(size: size)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if step == OrganizationRows.ssoSteps[2] { CopyableCommand(command: OrganizationRows.ssoCommand).padding(.vertical, 2) }
            }
        }
    }
}
