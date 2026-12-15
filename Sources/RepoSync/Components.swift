import SwiftUI

// Views both the window and the setup screens use.

struct WarningText: View {
    let text: String
    var mark = RowMark.attention

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            KeySquare(color: mark.color)
            Text(text).text(.small, .regular, mark.textColor).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// One repo in the list of what a folder change moves.
struct MoveRow: View {
    let name: String
    let detail: String?
    var quiet = false

    var body: some View {
        HStack(spacing: 8) {
            Text(name).text(.body, .regular, quiet ? Palette.ink3 : Palette.ink).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Spacer(minLength: 8)
            if let detail { Text(detail).text(.small, .regular, Palette.ink3).lineLimit(1).truncationMode(.tail).help(detail) }
        }
        .frame(minHeight: 24)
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
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(OrganizationRows.ssoSteps, id: \.self) { step in
                Text(step).text(.small, .regular, Palette.ink2).fixedSize(horizontal: false, vertical: true)
                if step == OrganizationRows.ssoSteps[2] { CopyableCommand(command: OrganizationRows.ssoCommand).padding(.vertical, 3) }
            }
        }
    }
}
