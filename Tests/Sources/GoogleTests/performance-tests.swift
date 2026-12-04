import Foundation
import Google
@_spi(Testing) import GoogleBusinessProfile
@_spi(Testing) import GoogleSearchConsole
import Testing

enum PerformanceTests {
    static func days() throws {
        let day = try Google.Day("2026-02-28")
        try Expect.equal([day.year, day.month, day.day], [2026, 2, 28], "Parts")
        try Expect.equal(day.monthKey, "2026-02", "Month key")
        try Expect.throwsError("No 30 February") { _ = try Google.Day("2026-02-30") }
        try Expect.throwsError("Month 13") { _ = try Google.Day("2026-13-01") }
        try Expect.throwsError("Short year") { _ = try Google.Day("26-01-01") }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 12))!
        try Expect.equal(try Google.Day.resolve("yesterday", now: now, calendar: calendar).raw, "2026-02-28", "Yesterday crosses the month")
        try Expect.equal(try Google.Day.resolve("90daysAgo", now: now, calendar: calendar).raw, "2025-12-01", "NdaysAgo")
        try Expect.equal(try Google.Day.resolve("2026-01-05", now: now, calendar: calendar).raw, "2026-01-05", "Literal day")
        try Expect.throwsError("Nonsense") { _ = try Google.Day.resolve("lastweek", now: now, calendar: calendar) }
    }

    static func businessDailyMetrics() throws {
        let json = """
        {"multiDailyMetricTimeSeries":[{"dailyMetricTimeSeries":[
          {"dailyMetric":"CALL_CLICKS","timeSeries":{"datedValues":[
            {"date":{"year":2026,"month":11,"day":1},"value":"3"},
            {"date":{"year":2026,"month":11,"day":2}}]}},
          {"dailyMetric":"SOMETHING_NEW","timeSeries":{"datedValues":[{"date":{"year":2026,"month":11,"day":1},"value":"9"}]}}
        ]}]}
        """
        let values = try GoogleBusinessProfile.decodeDailyMetrics(Data(json.utf8))
        try Expect.equal(values.count, 2, "Unknown metrics skipped")
        try Expect.equal(values.map(\.value), [3, 0], "int64 strings; missing value is 0")
        try Expect.equal(values[0].day.raw, "2026-11-01", "Date parts")

        let location = try GoogleBusinessProfile.LocationName("accounts/111/locations/222")
        try Expect.equal(location.performanceName, "locations/222", "Performance name")

        let page = try GoogleBusinessProfile.decodeKeywordPage(Data("""
        {"searchKeywordsCounts":[
          {"searchKeyword":"hondentrainer","insightsValue":{"value":"42"}},
          {"searchKeyword":"puppycursus","insightsValue":{"threshold":"15"}}],
         "nextPageToken":"t"}
        """.utf8))
        try Expect.equal(page.items.map(\.value), [42, nil], "Value or none")
        try Expect.equal(page.items.map(\.threshold), [nil, 15], "Threshold for low counts")
        try Expect.equal(page.nextPageToken, "t", "Next page")
    }

    static func searchConsoleRows() throws {
        let rows = try GoogleSearchConsole.decodeRows(Data("""
        {"rows":[{"keys":["hondentrainer alkmaar"],"clicks":4,"impressions":120,"ctr":0.0333,"position":6.2}]}
        """.utf8))
        try Expect.equal(rows.first?.keys, ["hondentrainer alkmaar"], "Keys")
        try Expect.equal(rows.first?.impressions, 120, "Impressions")
        try Expect.equal(try GoogleSearchConsole.decodeRows(Data("{}".utf8)).count, 0, "No rows")
        try Expect.throwsError("Row without counts") { _ = try GoogleSearchConsole.decodeRows(Data(#"{"rows":[{"keys":["x"]}]}"#.utf8)) }
    }
}
