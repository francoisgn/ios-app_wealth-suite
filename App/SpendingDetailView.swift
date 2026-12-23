import SwiftUI
import WealthCore

/// One category over the period (#38): its sub-categories, then its transactions, latest day first. A tap on a
/// transaction opens the category picker (#9); the figures follow at once, here and on the screen before.
struct SpendingDetailView: View {
    let destination: SpendingDestination
    let model: SpendingModel
    let openSettings: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var size
    @State private var edited: SpendingDetail.TransactionRow?

    var body: some View {
        let state = model.detailState(destination.row, side: destination.side)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                SpendingNotices(model: model, openSettings: openSettings)
                switch state {
                case .content(let detail):
                    header(detail)
                    if !detail.children.isEmpty {
                        SpendingCard {
                            sectionTitle("Sub-categories")
                            SpendingRows(rows: detail.children, side: destination.side)
                        }
                    }
                    ForEach(detail.days) { day in
                        SpendingCard {
                            sectionTitle(day.title)
                            ForEach(day.rows) { row in
                                if row.id != day.rows.first?.id { Divider() }
                                transaction(row)
                            }
                        }
                    }
                case .loading:
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                case .unavailable(let text):
                    SpendingEmptyState(title: "No data yet", text: text)
                case .gone:
                    SpendingEmptyState(
                        title: "No transaction here", text: "This category has none left in this period.")
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.background)
        .navigationTitle(title(state))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        // Replaced with the session (settings opened from here): the screen under this one does not load meanwhile.
        .onChange(of: ObjectIdentifier(model)) { Task { await model.refresh() } }
        .sheet(item: $edited) { row in
            CategoryPickerView(model: model, transaction: row)
        }
    }

    private func title(_ state: SpendingModel.DetailState) -> String {
        if case .content(let detail) = state { detail.title } else { "Category" }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(Theme.cardTitle)
            .foregroundStyle(Theme.textSecondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func header(_ detail: SpendingDetail) -> some View {
        SpendingCard {
            VStack(alignment: .leading, spacing: 4) {
                Text(detail.periodText).font(Theme.cardTitle).foregroundStyle(Theme.textSecondary)
                Text(detail.amountText)
                    .font(Theme.amount())
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text([detail.countText, detail.shareText].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.secondary)
                    .foregroundStyle(Theme.textSecondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func transaction(_ row: SpendingDetail.TransactionRow) -> some View {
        Button {
            edited = row
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                if size.isAccessibilitySize {
                    Text(row.wording).lineLimit(3)
                    amount(row)
                } else {
                    // The amount whole, a long wording cut, as on the account (#133); the picker shows it in full.
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(row.wording).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        amount(row).layoutPriority(1)
                    }
                }
                if let account = row.accountName {
                    Text(account).font(Theme.secondary).foregroundStyle(Theme.textSecondary)
                }
                if let moved = row.movedText {
                    Label(moved, systemImage: "arrow.left.arrow.right")
                        .font(Theme.secondary)
                        .foregroundStyle(Theme.textSecondary)
                }
                if row.isPending {
                    Text("Pending").font(Theme.secondary).foregroundStyle(Theme.warning)
                }
                Label(row.categoryTitle, systemImage: "tag")
                    .font(Theme.secondary)
                    .foregroundStyle(.tint)
            }
            .font(Theme.body)
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Changes its category")
    }

    private func amount(_ row: SpendingDetail.TransactionRow) -> some View {
        Text(row.amountText)
            .monospacedDigit()
            .foregroundStyle(row.isNegative ? Theme.negative : Theme.text)
            .lineLimit(1)
    }
}
