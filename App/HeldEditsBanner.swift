import SwiftUI
import WealthCore

/// On the summary while unsent edits made for another backend address are held (#111): the user says whether this is
/// the same backend, moved, or gives them up. Nothing is sent before.
struct HeldEditsBanner: View {
    let userData: UserDataModel
    @State private var confirmsDiscard = false

    var body: some View {
        if let notice = userData.heldNotice {
            VStack(alignment: .leading, spacing: 8) {
                Label(notice, systemImage: "tray.full")
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                // Side by side, or one under the other when the text is large.
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack(alignment: .leading) { actions }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.warning.opacity(0.14), in: .rect(cornerRadius: 14))
            .accessibilityElement(children: .contain)
            .confirmationDialog(
                "Discard the changes that were not sent?", isPresented: $confirmsDiscard, titleVisibility: .visible
            ) {
                Button("Discard", role: .destructive) { userData.discardHeld() }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Send to this backend") { userData.sendHeld() }
            .buttonStyle(.bordered)
        Button("Discard", role: .destructive) { confirmsDiscard = true }
            .buttonStyle(.bordered)
    }
}
