import Foundation
import Google

public extension GoogleBusinessProfile {
    /// What Business Profile Performance counts per day.
    enum DailyMetric: String, CaseIterable, Sendable, Hashable {
        case impressionsMobileSearch = "BUSINESS_IMPRESSIONS_MOBILE_SEARCH"
        case impressionsMobileMaps = "BUSINESS_IMPRESSIONS_MOBILE_MAPS"
        case impressionsDesktopSearch = "BUSINESS_IMPRESSIONS_DESKTOP_SEARCH"
        case impressionsDesktopMaps = "BUSINESS_IMPRESSIONS_DESKTOP_MAPS"
        case callClicks = "CALL_CLICKS"
        case websiteClicks = "WEBSITE_CLICKS"
        case directionRequests = "BUSINESS_DIRECTION_REQUESTS"
        case conversations = "BUSINESS_CONVERSATIONS"
        case bookings = "BUSINESS_BOOKINGS"

        /// A short column name: `search-mobile`, `calls`, …
        public var label: String {
            switch self {
            case .impressionsMobileSearch: "search-mobile"
            case .impressionsMobileMaps: "maps-mobile"
            case .impressionsDesktopSearch: "search-desktop"
            case .impressionsDesktopMaps: "maps-desktop"
            case .callClicks: "calls"
            case .websiteClicks: "website"
            case .directionRequests: "directions"
            case .conversations: "messages"
            case .bookings: "bookings"
            }
        }
    }

    struct DailyValue: Sendable, Hashable {
        public let day: Google.Day
        public let metric: DailyMetric
        public let value: Int
    }

    /// A search term that showed the profile, over a range of months. Google
    /// gives low counts only as a threshold ("fewer than 15").
    struct KeywordCount: Sendable, Hashable {
        public let keyword: String
        public let value: Int?
        public let threshold: Int?
    }
}

public extension GoogleBusinessProfile.LocationName {
    /// `locations/{id}`, the name the Performance API uses.
    var performanceName: String {
        "locations/\(GoogleBusinessProfile.segments(raw, ["accounts", "locations"])![1])"
    }
}

public extension GoogleBusinessProfile.Client {
    static let performanceBase = URL(string: "https://businessprofileperformance.googleapis.com/v1")!

    /// Daily counts from `from` to `to` inclusive. Days Google reports no value for count as 0.
    func dailyMetrics(_ metrics: [GoogleBusinessProfile.DailyMetric], of location: GoogleBusinessProfile.LocationName, from: Google.Day, to: Google.Day) async throws -> [GoogleBusinessProfile.DailyValue] {
        guard !metrics.isEmpty else {
            return []
        }
        let query = metrics.map { URLQueryItem(name: "dailyMetrics", value: $0.rawValue) } + [
            .init(name: "dailyRange.startDate.year", value: String(from.year)),
            .init(name: "dailyRange.startDate.month", value: String(from.month)),
            .init(name: "dailyRange.startDate.day", value: String(from.day)),
            .init(name: "dailyRange.endDate.year", value: String(to.year)),
            .init(name: "dailyRange.endDate.month", value: String(to.month)),
            .init(name: "dailyRange.endDate.day", value: String(to.day)),
        ]
        let data = try await google.send(
            Google.Request(.get, base: Self.performanceBase, path: "/\(location.performanceName):fetchMultiDailyMetricsTimeSeries", query: query, scopes: [.businessManage])
        )
        return try GoogleBusinessProfile.decodeDailyMetrics(data)
    }

    /// Search terms that showed the profile, summed over the months of `from` through `to`.
    func searchKeywords(of location: GoogleBusinessProfile.LocationName, from: Google.Day, to: Google.Day) async throws -> [GoogleBusinessProfile.KeywordCount] {
        try await Google.all { token in
            let query: [URLQueryItem] = [
                .init(name: "monthlyRange.startMonth.year", value: String(from.year)),
                .init(name: "monthlyRange.startMonth.month", value: String(from.month)),
                .init(name: "monthlyRange.endMonth.year", value: String(to.year)),
                .init(name: "monthlyRange.endMonth.month", value: String(to.month)),
                .init(name: "pageSize", value: "100"),
            ] + (token.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            let data = try await self.google.send(
                Google.Request(.get, base: Self.performanceBase, path: "/\(location.performanceName)/searchkeywords/impressions/monthly", query: query, scopes: [.businessManage])
            )
            return try GoogleBusinessProfile.decodeKeywordPage(data)
        }
    }
}

extension GoogleBusinessProfile {
    @_spi(Testing) public static func decodeDailyMetrics(_ data: Data) throws -> [DailyValue] {
        let body = try JSONDecoder().decode(Google.JSON.self, from: data)
        var values: [DailyValue] = []
        for group in body["multiDailyMetricTimeSeries"]?.array ?? [] {
            for series in group["dailyMetricTimeSeries"]?.array ?? [] {
                guard let metric = series["dailyMetric"]?.string.flatMap(DailyMetric.init(rawValue:)) else {
                    continue
                }
                for dated in series["timeSeries"]?["datedValues"]?.array ?? [] {
                    guard let date = dated["date"],
                          let year = int(date["year"]), let month = int(date["month"]), let day = int(date["day"]),
                          let parsed = try? Google.Day(year: year, month: month, day: day)
                    else {
                        throw Google.Failure.invalidResponse
                    }
                    values.append(.init(day: parsed, metric: metric, value: int(dated["value"]) ?? 0))
                }
            }
        }
        return values
    }

    @_spi(Testing) public static func decodeKeywordPage(_ data: Data) throws -> Google.Page<KeywordCount> {
        let body = try JSONDecoder().decode(Google.JSON.self, from: data)
        let items = (body["searchKeywordsCounts"]?.array ?? []).compactMap { entry -> KeywordCount? in
            guard let keyword = entry["searchKeyword"]?.string else { return nil }
            return .init(keyword: keyword, value: int(entry["insightsValue"]?["value"]), threshold: int(entry["insightsValue"]?["threshold"]))
        }
        return .init(items: items, nextPageToken: body["nextPageToken"]?.string)
    }

    /// int64 arrives as a string, int32 as a number.
    private static func int(_ value: Google.JSON?) -> Int? {
        switch value {
        case .string(let text): Int(text)
        case .number(let number): Int(number)
        default: nil
        }
    }
}
