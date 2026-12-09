import Foundation

/// Which transactions are external cash flows for the time-weighted return (#26).
///
/// An external cash flow is "capital (cash or investments) that enters or exits a portfolio. Dividend and interest
/// income payments are not considered external cash flows" (GIPS Standards for Firms 2020, glossary, CFA Institute:
/// https://www.gipsstandards.org/wp-content/uploads/2021/03/2020_gips_standards_firms.pdf). A flow is taken out of the
/// return; everything else that moves the value of an account is performance.
public enum ExternalFlow {
    /// Powens transaction types that are performance, not money in or out (operator's list, issue #26): earnings
    /// (`profit`), orders that only swap cash and securities inside the account (`market_order`, `arbitrage`) and
    /// costs (`market_fee`, `fee`, `bank`). Type values and their meaning:
    /// https://docs.powens.com/api-reference/products/data-aggregation/bank-transactions (read 2026-12-08).
    public static let performanceTypes: Set<String> = [
        "profit", "market_order", "market_fee", "fee", "bank", "arbitrage",
    ]

    /// `true` unless `type` is one of `performanceTypes`, compared without case or surrounding white space. A type
    /// this table does not know, or no type, is a flow: Powens adds types over time, and an unknown movement must
    /// not show up as a gain or a loss.
    public static func isExternalFlow(type: String?) -> Bool {
        guard let type else { return true }
        return !performanceTypes.contains(type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}
