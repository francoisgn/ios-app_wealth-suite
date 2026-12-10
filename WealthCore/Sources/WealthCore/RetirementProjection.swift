import Foundation

/// An age in whole years and months.
public struct RetirementAge: Hashable, Comparable, Sendable {
    public let years: Int
    /// 0 to 11.
    public let months: Int

    public init(years: Int, months: Int) {
        self.years = years
        self.months = months
    }

    public static func < (lhs: RetirementAge, rhs: RetirementAge) -> Bool {
        (lhs.years, lhs.months) < (rhs.years, rhs.months)
    }
}

/// What the retirement projection starts from. Amounts are in today's euros; rates are yearly fractions
/// (`0.05` is 5 % a year).
public struct RetirementInputs: Equatable, Sendable {
    /// How `yearlySavingsIncrease` is read.
    public enum SavingsIncreaseBasis: Equatable, Sendable {
        /// The increase is what the user sees on the bank statement: inflation is taken out of it.
        case nominal
        /// The increase comes on top of inflation.
        case aboveInflation
    }

    /// The savings counted today.
    public var startingBalance: Decimal
    /// In whole years.
    public var currentAge: Int
    /// In whole years: savings stop and spending starts on that birthday.
    public var retirementAge: Int
    /// In whole years: the last age of the projection.
    public var horizonAge: Int
    /// Saved at the end of each month until retirement.
    public var monthlySavings: Decimal
    /// Applied to `monthlySavings` every twelve months.
    public var yearlySavingsIncrease: Decimal
    public var savingsIncreaseBasis: SavingsIncreaseBasis
    /// Withdrawn at the end of each month from retirement on.
    public var monthlySpending: Decimal
    public var inflation: Decimal
    /// Average yearly return before inflation, expected path.
    public var expectedReturn: Decimal
    /// Average yearly return before inflation, weaker market.
    public var weakerReturn: Decimal
    /// Average yearly return before inflation, stronger market.
    public var strongerReturn: Decimal

    public init(
        startingBalance: Decimal, currentAge: Int, retirementAge: Int, horizonAge: Int, monthlySavings: Decimal,
        yearlySavingsIncrease: Decimal, savingsIncreaseBasis: SavingsIncreaseBasis, monthlySpending: Decimal,
        inflation: Decimal, expectedReturn: Decimal, weakerReturn: Decimal, strongerReturn: Decimal
    ) {
        self.startingBalance = startingBalance
        self.currentAge = currentAge
        self.retirementAge = retirementAge
        self.horizonAge = horizonAge
        self.monthlySavings = monthlySavings
        self.yearlySavingsIncrease = yearlySavingsIncrease
        self.savingsIncreaseBasis = savingsIncreaseBasis
        self.monthlySpending = monthlySpending
        self.inflation = inflation
        self.expectedReturn = expectedReturn
        self.weakerReturn = weakerReturn
        self.strongerReturn = strongerReturn
    }
}

/// Why a set of inputs is refused; the form shows one message per case.
public enum RetirementInputIssue: Hashable, Sendable {
    public enum Amount: Hashable, Sendable {
        case startingBalance, monthlySavings, monthlySpending
    }

    public enum Rate: Hashable, Sendable {
        case yearlySavingsIncrease, inflation, expectedReturn, weakerReturn, strongerReturn
    }

    /// An age outside `RetirementProjection.ageRange`.
    case ageOutOfRange
    case retirementAgeBelowCurrentAge
    case horizonBelowRetirementAge
    /// Nothing to project: the horizon is the current age.
    case horizonNotAfterCurrentAge
    /// Negative, or not a number.
    case negativeAmount(Amount)
    /// Above `RetirementProjection.maxAmount`.
    case amountTooLarge(Amount)
    /// Outside `RetirementProjection.rateRange`, or not a number.
    case rateOutOfRange(Rate)
    /// The weaker return is above the expected one, or the stronger one below it.
    case bandsOutOfOrder
}

/// Thrown by `RetirementProjection.project` on refused inputs.
public struct RetirementInputError: Error, Equatable, Sendable {
    /// Never empty, in the order of `RetirementProjection.validate`.
    public let issues: [RetirementInputIssue]
}

/// One market path of the projection.
public struct RetirementPath: Equatable, Sendable {
    /// Balance in today's euros at each age of `RetirementProjectionReport.ages`, rounded to the cent; the first is
    /// the starting balance, and 0 once the savings are spent.
    public let balances: [Decimal]
    /// Balance on the retirement birthday, rounded to the cent.
    public let balanceAtRetirement: Decimal
    /// The age the savings last to: the start of the first month whose spending they cannot pay. Nil when they
    /// last to the horizon.
    public let lastsUntil: RetirementAge?
    /// Yearly return once inflation is taken out, `(1 + return) / (1 + inflation) − 1`.
    public let realYearlyReturn: Decimal

    /// The return is below inflation: without new savings the balance shrinks in today's euros.
    public var shrinksInRealTerms: Bool { realYearlyReturn < 0 }
}

/// The projection: one point per year of age, three market paths.
public struct RetirementProjectionReport: Equatable, Sendable {
    /// From the current age to the horizon, one per year.
    public let ages: [Int]
    /// Index of the retirement age in `ages`.
    public let retirementIndex: Int
    public let expected: RetirementPath
    public let weaker: RetirementPath
    public let stronger: RetirementPath
}

/// Projects savings to retirement and through it, in today's euros (#17).
///
/// Deterministic: fixed yearly rates, no random draw. Each path steps month by month with the monthly rate that
/// compounds to its real yearly return over twelve months; savings and spending move at the end of the month.
public enum RetirementProjection {
    /// Ages accepted, in whole years: bounds the work (at most 1 800 monthly steps per path).
    public static let ageRange = 0...150
    /// Yearly rates accepted: above −100 % (a factor of zero or less has no meaning), at most +100 % (keeps
    /// `Decimal` far from its overflow over 150 years).
    public static let rateRange: ClosedRange<Decimal> = Decimal(-99) / 100...1
    /// Yearly inflation accepted, −20 % to +100 %: with a collapse to −90 % the real factor reaches 10^150 over 150
    /// years and `Decimal` overflows into a plausible but wrong result.
    public static let inflationRange: ClosedRange<Decimal> = Decimal(-20) / 100...1
    /// Largest starting balance, monthly saving or monthly spending accepted (10^12): with the widest rates, the
    /// balance stays far below the `Decimal` overflow (about 10^126) over 150 years.
    public static let maxAmount: Decimal = Decimal(sign: .plus, exponent: 12, significand: 1)

    /// Every reason the inputs are refused, in a stable order; empty when they are accepted.
    public static func validate(_ inputs: RetirementInputs) -> [RetirementInputIssue] {
        var issues: [RetirementInputIssue] = []
        let ages = [inputs.currentAge, inputs.retirementAge, inputs.horizonAge]
        if !ages.allSatisfy(ageRange.contains) {
            issues.append(.ageOutOfRange)
        }
        if inputs.retirementAge < inputs.currentAge {
            issues.append(.retirementAgeBelowCurrentAge)
        }
        if inputs.horizonAge < inputs.retirementAge {
            issues.append(.horizonBelowRetirementAge)
        } else if inputs.horizonAge <= inputs.currentAge {
            issues.append(.horizonNotAfterCurrentAge)
        }
        let amounts: [(RetirementInputIssue.Amount, Decimal)] = [
            (.startingBalance, inputs.startingBalance), (.monthlySavings, inputs.monthlySavings),
            (.monthlySpending, inputs.monthlySpending),
        ]
        // `!(x >= 0)` rather than `x < 0`: NaN is refused too.
        issues += amounts.filter { $0.1.isNaN || !($0.1 >= 0) }.map { .negativeAmount($0.0) }
        issues += amounts.filter { $0.1 > maxAmount }.map { .amountTooLarge($0.0) }
        let rates: [(RetirementInputIssue.Rate, Decimal)] = [
            (.yearlySavingsIncrease, inputs.yearlySavingsIncrease), (.inflation, inputs.inflation),
            (.expectedReturn, inputs.expectedReturn), (.weakerReturn, inputs.weakerReturn),
            (.strongerReturn, inputs.strongerReturn),
        ]
        issues += rates.filter { $0.1.isNaN || !rateRange.contains($0.1) }.map { .rateOutOfRange($0.0) }
        if !inputs.inflation.isNaN, rateRange.contains(inputs.inflation), !inflationRange.contains(inputs.inflation) {
            issues.append(.rateOutOfRange(.inflation))
        }
        if inputs.weakerReturn > inputs.expectedReturn || inputs.strongerReturn < inputs.expectedReturn {
            issues.append(.bandsOutOfOrder)
        }
        return issues
    }

    /// The projection of accepted inputs; refused inputs throw every reason at once.
    public static func project(_ inputs: RetirementInputs) throws(RetirementInputError) -> RetirementProjectionReport {
        let issues = validate(inputs)
        guard issues.isEmpty else { throw RetirementInputError(issues: issues) }
        return RetirementProjectionReport(
            ages: Array(inputs.currentAge...inputs.horizonAge),
            retirementIndex: inputs.retirementAge - inputs.currentAge,
            expected: path(inputs, nominalReturn: inputs.expectedReturn),
            weaker: path(inputs, nominalReturn: inputs.weakerReturn),
            stronger: path(inputs, nominalReturn: inputs.strongerReturn))
    }

    private static func path(_ inputs: RetirementInputs, nominalReturn: Decimal) -> RetirementPath {
        let deflator = 1 + inputs.inflation
        let yearlyFactor = (1 + nominalReturn) / deflator
        let monthlyFactor = twelfthRoot(yearlyFactor)
        let savingsFactor: Decimal =
            switch inputs.savingsIncreaseBasis {
            case .nominal: (1 + inputs.yearlySavingsIncrease) / deflator
            case .aboveInflation: 1 + inputs.yearlySavingsIncrease
            }
        let monthsToRetirement = (inputs.retirementAge - inputs.currentAge) * 12
        let months = (inputs.horizonAge - inputs.currentAge) * 12

        var balance = inputs.startingBalance
        var savings = inputs.monthlySavings
        var balances = [cents(balance)]
        var balanceAtRetirement = monthsToRetirement == 0 ? cents(balance) : 0
        var lastsUntil: RetirementAge?
        for month in 0..<months {
            if lastsUntil == nil {
                balance *= monthlyFactor
                if month < monthsToRetirement {
                    balance += savings
                } else {
                    balance -= inputs.monthlySpending
                    if balance < 0 {
                        balance = 0
                        lastsUntil = RetirementAge(years: inputs.currentAge + month / 12, months: month % 12)
                    }
                }
            }
            if (month + 1) % 12 == 0 {
                balances.append(cents(balance))
                if month < monthsToRetirement { savings *= savingsFactor }
            }
            if month + 1 == monthsToRetirement {
                balanceAtRetirement = cents(balance)
            }
        }
        return RetirementPath(
            balances: balances, balanceAtRetirement: balanceAtRetirement, lastsUntil: lastsUntil,
            realYearlyReturn: yearlyFactor - 1)
    }

    /// `x` with `x^12 = value`, for `value > 0`, by Newton's iteration; rounded to 24 decimals so that the last
    /// digits of a `Decimal` division cannot change a balance in cents.
    static func twelfthRoot(_ value: Decimal) -> Decimal {
        var x = 1 + (value - 1) / 12
        for _ in 0..<200 {
            let eleventh = pow(x, 11)
            let next = x - (eleventh * x - value) / (12 * eleventh)
            let settled = abs(next - x) < Decimal(sign: .plus, exponent: -30, significand: 1)
            x = next
            if settled { break }
        }
        return rounded(x, scale: 24)
    }

    private static func cents(_ value: Decimal) -> Decimal {
        rounded(value, scale: 2)
    }

    private static func rounded(_ value: Decimal, scale: Int) -> Decimal {
        var input = value
        var output = Decimal()
        NSDecimalRound(&output, &input, scale, .plain)
        return output
    }
}
