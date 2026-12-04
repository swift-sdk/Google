import Foundation
import Primitives

public extension Google {
    /// A calendar day, `YYYY-MM-DD`, as reporting APIs take it.
    struct Day: CodableInvariant, Sendable, Hashable, Comparable, CustomStringConvertible {
        public let raw: String

        public init(_ raw: String) throws(InvarianceFailure) {
            try Invariance([
                .predicate(
                    where: { Self.components($0) != nil },
                    on_failure: { _ in InvarianceViolation(DayViolation()) }
                ),
            ]).require(raw)
            self.raw = raw
        }

        /// The day `date` falls on in `calendar`'s time zone.
        public init(_ date: Date, calendar: Calendar = .current) {
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            raw = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }

        /// `YYYY-MM-DD`, `today`, `yesterday` or `NdaysAgo`, counted from `now`.
        public static func resolve(_ text: String, now: Date = Date(), calendar: Calendar = .current) throws(InvarianceFailure) -> Day {
            let ago: Int?
            switch text {
            case "today": ago = 0
            case "yesterday": ago = 1
            default:
                let number = text.hasSuffix("daysAgo") ? text.dropLast("daysAgo".count) : ""
                ago = number.isEmpty ? nil : Int(number)
            }
            guard let ago, let date = calendar.date(byAdding: .day, value: -ago, to: now) else {
                return try Day(text)
            }
            return Day(date, calendar: calendar)
        }

        public var year: Int { Self.components(raw)!.year }
        public var month: Int { Self.components(raw)!.month }
        public var day: Int { Self.components(raw)!.day }

        /// `YYYY-MM`.
        public var monthKey: String { String(raw.prefix(7)) }

        public var description: String { raw }

        public static func < (lhs: Day, rhs: Day) -> Bool { lhs.raw < rhs.raw }

        public init(year: Int, month: Int, day: Int) throws(InvarianceFailure) {
            try self.init(String(format: "%04d-%02d-%02d", year, month, day))
        }

        /// Only real Gregorian dates pass (no 2026-02-30).
        private static func components(_ raw: String) -> (year: Int, month: Int, day: Int)? {
            let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.map(\.count) == [4, 2, 2],
                  parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
                  let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
                  (1...12).contains(month), day >= 1
            else {
                return nil
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                  let days = calendar.range(of: .day, in: .month, for: first),
                  days.contains(day)
            else {
                return nil
            }
            return (year, month, day)
        }
    }
}

private struct DayViolation: InvarianceReason {
    var code: InvarianceCode { .custom("google.invalid_day") }
    var message: String { "Expected a day as YYYY-MM-DD, today, yesterday or NdaysAgo." }
}
