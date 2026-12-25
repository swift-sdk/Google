import Foundation
import Google
@_spi(Testing) import GoogleBusinessProfile
@_spi(Testing) import GoogleSearchConsole
import TestFlows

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

enum ProfileTests {
    static func details() throws {
        let details = try GoogleBusinessProfile.decodeDetails(Data("""
        {"title":"Hondenmeesters","categories":{"primaryCategory":{"name":"categories/gcid:dog_trainer","displayName":"Hondentrainer"}},
         "serviceArea":{"businessType":"CUSTOMER_LOCATION_ONLY","places":{"placeInfos":[{"placeName":"Alkmaar, Nederland"}]}},
         "phoneNumbers":{"primaryPhone":"06 00000000"},"websiteUri":"https://example.nl/",
         "regularHours":{"periods":[{"openDay":"MONDAY","openTime":{"hours":9},"closeTime":{"hours":21,"minutes":30}}]},
         "serviceItems":[{"freeFormServiceItem":{"label":{"displayName":"Gedragstherapie","description":"Hulp"}}},{"structuredServiceItem":{"serviceTypeId":"job_type_id:dog_training"}}]}
        """.utf8))
        try Expect.equal(details.primaryCategory?.id, "gcid:dog_trainer", "Category id without prefix")
        try Expect.equal(details.serviceArea?.places, ["Alkmaar, Nederland"], "Service area places")
        try Expect.equal(details.hours, ["MONDAY 09:00–21:30"], "Hours, missing minutes as 0")
        try Expect.equal(details.services.map(\.structured), [false, true], "Free-form and Google's services")
        try Expect.equal(details.address, [], "No storefront address")
    }

    static func posts() throws {
        let page = try GoogleBusinessProfile.decodePostPage(Data("""
        {"localPosts":[{"name":"accounts/1/locations/2/localPosts/3","summary":"Hallo","topicType":"STANDARD","state":"LIVE","callToAction":{"actionType":"BOOK","url":"https://example.nl/"}}]}
        """.utf8))
        try Expect.equal(page.items.first?.action, "BOOK", "Button")
        try Expect.equal(page.items.first?.state, "LIVE", "State")

        typealias NewPost = GoogleBusinessProfile.NewPost
        _ = try NewPost(summary: "Tekst", action: .call)
        _ = try NewPost(summary: "Tekst", action: .book, actionURL: URL(string: "https://example.nl/"))
        try Expect.throwsError("Empty text") { _ = try NewPost(summary: "  ") }
        try Expect.throwsError("Too long") { _ = try NewPost(summary: String(repeating: "a", count: 1_501)) }
        try Expect.throwsError("Book without link") { _ = try NewPost(summary: "Tekst", action: .book) }
        try Expect.throwsError("Call with link") { _ = try NewPost(summary: "Tekst", action: .call, actionURL: URL(string: "https://example.nl/")) }
        try Expect.throwsError("http photo") { _ = try NewPost(summary: "Tekst", photoURL: URL(string: "http://example.nl/a.jpg")) }
        try Expect.equal(NewPost.Action(flag: "learn-more"), .learnMore, "Flag spelling")

        let categories = try GoogleBusinessProfile.decodeCategoryPage(Data(#"{"categories":[{"name":"categories/gcid:pet_trainer","displayName":"Huisdierentrainer"}]}"#.utf8))
        try Expect.equal(categories.items.first?.id, "gcid:pet_trainer", "Category id without prefix")

        let services = try GoogleBusinessProfile.decodeServiceTypes(Data(#"{"categories":[{"name":"categories/gcid:dog_trainer","serviceTypes":[{"serviceTypeId":"job_type_id:dog_training","displayName":"Hondentraining"}]}]}"#.utf8))
        try Expect.equal(services.map(\.id), ["job_type_id:dog_training"], "Service type ids")

        typealias ProfileEdit = GoogleBusinessProfile.ProfileEdit
        let edit = try JSONDecoder().decode(ProfileEdit.self, from: Data(#"{"description":" Tekst ","services":[{"predefined":"job_type_id:dog_training","description":"Op maat"},{"name":"Puppytraining"}]}"#.utf8))
        try Expect.equal(edit.description, "Tekst", "Description trimmed")
        try Expect.equal(edit.updateMask, "profile.description,serviceItems", "Mask from the fields present")
        try Expect.equal(try ProfileEdit(services: []).updateMask, "serviceItems", "Services only")
        let body = edit.requestBody(category: "gcid:dog_trainer")
        try Expect.equal(body["serviceItems"]?.array?.count, 2, "Both services sent")
        try Expect.equal(body["serviceItems"]?.array?[1]["freeFormServiceItem"]?["category"]?.string, "categories/gcid:dog_trainer", "Own service filed under the category")
        try Expect.equal(body["storefrontAddress"] == nil && body["title"] == nil && body["categories"] == nil, true, "Nothing beyond description and services")
        try Expect.throwsError("Empty edit") { _ = try ProfileEdit() }
        try Expect.throwsError("Link in description") { _ = try ProfileEdit(description: "Zie www.example.nl") }
        try Expect.throwsError("Too long") { _ = try ProfileEdit(description: String(repeating: "a", count: 751)) }
        try Expect.throwsError("Duplicate service") { _ = try ProfileEdit(services: [.own(name: "Puppytraining", description: nil), .own(name: "puppytraining", description: nil)]) }
        try Expect.throwsError("Bad predefined id") { _ = try ProfileEdit(services: [.predefined(id: "dog_training", description: nil)]) }
        try Expect.throwsError("Both keys") { _ = try JSONDecoder().decode(ProfileEdit.self, from: Data(#"{"services":[{"predefined":"job_type_id:x","name":"y"}]}"#.utf8)) }
    }
}
