import SwiftUI
import WealthCore

/// Shown until the backend address and the client certificate are set (settings screen: #5, #6).
struct SetupView: View {
    @State private var certificate: CertificateInfo?

    var body: some View {
        VStack(spacing: 24) {
            CerneMark()
                .frame(width: 168, height: 168)
            Text("Wealth Manager SH")
                .font(Theme.title())
                .foregroundStyle(Theme.text)
            Text(certificateLine)
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .task { certificate = KeychainIdentityStore().load()?.info }
    }

    private var certificateLine: String {
        guard let certificate else { return "No client certificate yet." }
        let name = certificate.commonName ?? "client certificate"
        return "\(name), valid until \(certificate.notAfter.formatted(date: .abbreviated, time: .omitted))."
    }
}

#Preview {
    SetupView()
}
