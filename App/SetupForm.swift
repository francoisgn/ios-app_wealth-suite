import SwiftUI
import UniformTypeIdentifiers
import WealthCore

/// The backend address and the client certificate: the body of the first-launch screen and of the settings sheet
/// (#5, #6). All the logic is in `SetupModel`; this view only collects input.
///
/// - The `.p12` comes from `fileImporter`; its bytes are read once from the security-scoped URL and held in memory by
///   the model, never copied to disk.
/// - The password lives only in this view's `@State` and in the `importSelected` call; it is cleared right after
///   every attempt, and never logged.
struct SetupForm: View {
    @Bindable var model: SetupModel
    @State private var password = ""
    @State private var picking = false
    @State private var confirmingDelete = false
    @FocusState private var focus: Field?

    private enum Field { case address, password }

    /// `.p12`, plus `.pfx` which is the same format under another extension.
    /// https://developer.apple.com/documentation/uniformtypeidentifiers/uttype-swift.struct/pkcs12
    private static let certificateTypes: [UTType] = [.pkcs12, UTType(filenameExtension: "pfx")].compactMap { $0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            addressSection
            certificateSection
            importSection
            if let notice = model.notice { NoticeView(notice: notice) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // https://developer.apple.com/documentation/swiftui/view/fileimporter(ispresented:allowedcontenttypes:allowsmultipleselection:oncompletion:)
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.certificateTypes) { result in
            handlePicked(result)
        }
        .onChange(of: model.notice) { _, notice in
            if let notice { AccessibilityNotification.Announcement(notice.text).post() }
        }
        .confirmationDialog(
            "Delete the certificate?", isPresented: $confirmingDelete, titleVisibility: .visible
        ) {
            Button("Delete certificate and cached bank data", role: .destructive) { model.removeCertificate() }
        } message: {
            // The classification is the user's input, not bank data: `OnDeviceBankData.wipe` leaves it (#32).
            Text(
                "The app can no longer reach your backend until you import a certificate again. "
                    + "Your investment classifications stay on this iPhone.")
        }
        #if DEBUG
            .task { await DebugImport.runIfRequested(model: model, password: $password) }
        #endif
    }

    // MARK: Sections

    private var addressSection: some View {
        Card(title: "Backend address") {
            TextField("https://your-backend", text: $model.addressText)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($focus, equals: .address)
                .onSubmit { model.commitAddress() }
                .accessibilityLabel("Backend address")
            if let error = model.addressError {
                Text(error).font(Theme.secondary).foregroundStyle(Theme.negative)
            } else if let backend = model.backend {
                // The field scrolls a long hostname; here it is whole, wrapped, and selectable.
                Text(backend.url.absoluteString)
                    .font(Theme.secondary)
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
            }
            if model.hasUncommittedAddress {
                Button("Save address") {
                    focus = nil
                    model.commitAddress()
                }
                .buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder private var certificateSection: some View {
        if let line = model.certificateLine {
            Card(title: "Client certificate") {
                Label(line, systemImage: "checkmark.seal")
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if case .expiringSoon(let days) = model.certificateStatus {
                    Label(
                        "Expires in \(days) \(days == 1 ? "day" : "days"): issue a new one soon.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(Theme.secondary)
                    .foregroundStyle(Theme.warning)
                }
                Button("Delete certificate", role: .destructive) { confirmingDelete = true }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var importSection: some View {
        Card(title: model.certificate == nil ? "Import your certificate" : "Replace the certificate") {
            Button {
                picking = true
            } label: {
                Label(model.selectedFileName ?? "Choose the .p12 file", systemImage: "doc.badge.plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.bordered)
            SecureField("Password of the file", text: $password)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focus, equals: .password)
                .onSubmit(importNow)
            Button("Import", action: importNow)
                .buttonStyle(.borderedProminent)
                .disabled(model.selectedFileName == nil || password.isEmpty)
        }
    }

    // MARK: Actions

    private func importNow() {
        focus = nil
        let attempt = password
        // The password is cleared before the import returns to the UI, whatever the outcome.
        password = ""
        model.importSelected(password: attempt)
    }

    private func handlePicked(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled { model.fileUnreadable() }
        case .success(let url):
            // https://developer.apple.com/documentation/foundation/url/startaccessingsecurityscopedresource()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                // One byte more than the limit: the model refuses an oversized file without loading it all.
                let data = try handle.read(upToCount: SetupModel.maxFileSize + 1) ?? Data()
                model.select(fileName: url.lastPathComponent, data: data)
            } catch {
                model.fileUnreadable()
            }
        }
    }
}

private struct Card<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(Theme.cardTitle).foregroundStyle(Theme.text)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct NoticeView: View {
    let notice: SetupModel.Notice

    var body: some View {
        Label(notice.text, systemImage: symbol)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isStaticText)
    }

    private var symbol: String {
        switch notice.kind {
        case .success: "checkmark.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        }
    }

    private var color: Color {
        switch notice.kind {
        case .success: Theme.positive
        case .warning: Theme.warning
        case .error: Theme.negative
        }
    }
}
