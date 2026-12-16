import Arguments
import Foundation
import Google
import GoogleBusinessProfile
import IO
import Readers
import Writers

enum BusinessCommand: ArgumentCommand {
    static let name = "gbp"

    static var children: [ArgumentCommandType] {
        [
            BusinessAccountsCommand.self,
            BusinessLocationsCommand.self,
            BusinessReviewsCommand.self,
            BusinessPerformanceCommand.self,
            BusinessKeywordsCommand.self,
            BusinessProfileCommand.self,
            BusinessEditCommand.self,
            BusinessCategoriesCommand.self,
            BusinessPostsCommand.self,
        ]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [about("Google Business Profile: accounts, locations, review snapshots, performance, search keywords, the profile's details, posts and review replies (writes only with --apply: `edit`, `posts create`, `reviews reply`). Needs the `business` scope.")]
    }
}

private func businessClient(_ profile: Profile) async throws -> GoogleBusinessProfile.Client {
    GoogleBusinessProfile.Client(profile.client(try await profile.authorizer()))
}

enum BusinessAccountsCommand: RunnableArgumentCommand {
    static let name = "accounts"

    static func components() throws -> [CommandComponentLowerable] {
        [about("List the Business Profile accounts the profile can manage.")] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let accounts = try await businessClient(try Profile(invocation)).accounts()
        printTable(["NAME", "ACCOUNT", "TYPE"], accounts.map { [$0.accountName ?? "", $0.name.raw, $0.type ?? ""] })
    }
}

enum BusinessLocationsCommand: RunnableArgumentCommand {
    static let name = "locations"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("List locations, with the full name `reviews snapshot` and the profile's .business.location take."),
            opt("account", as: String.self, help: "accounts/{id}; every account when absent."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let client = try await businessClient(try Profile(invocation))
        let accounts: [GoogleBusinessProfile.AccountName]
        if let account = try invocation.value("account", as: String.self) {
            accounts = [try GoogleBusinessProfile.AccountName(account)]
        } else {
            accounts = try await client.accounts().map(\.name)
        }
        var rows: [[String]] = []
        for account in accounts {
            for location in try await client.locations(in: account) {
                rows.append([location.title ?? "", location.name.raw, location.placeID ?? "", location.mapsURL?.absoluteString ?? ""])
            }
        }
        printTable(["TITLE", "LOCATION", "PLACE ID", "MAPS"], rows)
    }
}

enum BusinessReviewsCommand: ArgumentCommand {
    static let name = "reviews"

    static var children: [ArgumentCommandType] {
        [BusinessReviewsSnapshotCommand.self, BusinessReviewsListCommand.self, BusinessReviewsReplyCommand.self]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [about("A location's reviews: snapshot, list, and the owner's replies (the only write: `reply --apply`).")]
    }
}

enum BusinessReviewsListCommand: RunnableArgumentCommand {
    static let name = "list"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("List a location's reviews, newest first: id (for `reviews reply`), date, reviewer, stars, whether it has a reply, and the start of the text."),
            opt("location", as: String.self, help: "accounts/{id}/locations/{id}; the profile's .business.location when absent."),
            flag("unreplied", negation: .none, help: "Only reviews without a reply."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let listing = try await businessClient(profile).reviews(of: try location(invocation, profile))
        let unreplied = try invocation.flag("unreplied")
        let reviews = listing.reviews
            .filter { !unreplied || $0.reply == nil }
            .sorted { $0.createTime > $1.createTime }
        printTable(
            ["ID", "DATE", "REVIEWER", "STARS", "REPLY", "TEXT"],
            reviews.map { review in
                let text = (review.comment?.original ?? "").replacingOccurrences(of: "\n", with: " ")
                return [
                    review.name.id,
                    String(review.createTime.prefix(10)),
                    review.reviewer.displayName ?? "",
                    review.rating.map(String.init) ?? "-",
                    review.reply == nil ? "-" : "yes",
                    text.count > 50 ? String(text.prefix(49)) + "…" : text,
                ]
            }
        )
        let replied = listing.reviews.filter { $0.reply != nil }.count
        print("reviews   \(reviews.count) shown; \(replied) of \(listing.reviews.count) have a reply")
    }
}

enum BusinessReviewsReplyCommand: RunnableArgumentCommand {
    static let name = "reply"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Reply to a review as the owner, or remove the reply. Shows the review, its current reply and the new one; --apply posts it. A reply is public at once and Google notifies the reviewer. Replacing an existing reply needs --replace."),
            arg("review", as: String.self, help: "The review's id from `reviews list`, or its full name accounts/{id}/locations/{id}/reviews/{id}."),
            opt("text", as: String.self, help: "The reply."),
            opt("file", as: String.self, help: "Read the reply from this text file instead (for several lines)."),
            flag("delete", negation: .none, help: "Remove the review's reply."),
            flag("replace", negation: .none, help: "Allow overwriting a reply the review already has."),
            opt("location", as: String.self, help: "accounts/{id}/locations/{id}, for a bare review id; the profile's .business.location when absent."),
            flag("apply", negation: .none, help: "Post (or remove) it."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let given = try invocation.require("review", as: String.self)
        let name = given.contains("/")
            ? try GoogleBusinessProfile.ReviewName(given)
            : try GoogleBusinessProfile.ReviewName("\(try location(invocation, profile).raw)/reviews/\(given)")
        let delete = try invocation.flag("delete")
        let text = try invocation.value("text", as: String.self)
        let file = try invocation.value("file", as: String.self)
        let reply: GoogleBusinessProfile.NewReply?
        switch (delete, text, file) {
        case (true, nil, nil):
            reply = nil
        case (false, let text?, nil):
            reply = try GoogleBusinessProfile.NewReply(text)
        case (false, nil, let file?):
            let url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
            reply = try GoogleBusinessProfile.NewReply(try TextFileReader(url).read().text)
        default:
            throw CLIFailure.refused("Give exactly one of --text, --file or --delete.")
        }

        let client = try await businessClient(profile)
        let review = try await client.review(name)
        func block(_ label: String, _ value: String) {
            print(label.padding(toLength: 10, withPad: " ", startingAt: 0) + value.replacingOccurrences(of: "\n", with: "\n          "))
        }
        block("review", name.raw)
        block("reviewer", "\(review.reviewer.displayName ?? "-") (\(review.rating.map { "\($0)★" } ?? "no rating"), \(review.createTime.prefix(10)))")
        block("text", review.comment?.original ?? "-")
        block("reply now", review.reply.map { GoogleBusinessProfile.ReviewComment(parsing: $0.comment).original } ?? "-")
        block("reply new", reply?.comment ?? "- (removed)")

        if delete, review.reply == nil {
            print("the review has no reply; nothing to remove.")
            return
        }
        if !delete, review.reply != nil, !(try invocation.flag("replace")) {
            throw CLIFailure.refused("The review already has a reply; pass --replace to overwrite it.")
        }
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        if let reply {
            let posted = try await client.reply(reply, to: name)
            print("posted    \(posted.updateTime ?? "")")
        } else {
            try await client.deleteReply(of: name)
            print("removed")
        }
    }
}

enum BusinessReviewsSnapshotCommand: RunnableArgumentCommand {
    static let name = "snapshot"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Fetch every review of a location into <out>/reviews.json (schema google.gbp.reviews/1), reviewer photos into <out>/photos/ and the photos attached to reviews (not videos) into <out>/media/. Writes nothing when Google's total does not match what was fetched; reviews.json is rewritten only when it changed, photos already present are not fetched again, and files in media/ no review has any more are removed. Prints which reviews are new, updated or removed."),
            opt("out", as: String.self, arity: .required, help: "The snapshot directory."),
            opt("location", as: String.self, help: "accounts/{id}/locations/{id}; the profile's .business.location when absent."),
            flag("dry-run", negation: .none, help: "Fetch from Google and report what would change; write and download nothing."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let location: GoogleBusinessProfile.LocationName
        if let given = try invocation.value("location", as: String.self) {
            location = try GoogleBusinessProfile.LocationName(given)
        } else if let configured = profile.businessLocation {
            location = configured
        } else {
            throw CLIFailure.noLocation(profile.name)
        }
        let out = URL(fileURLWithPath: (try invocation.require("out", as: String.self) as NSString).expandingTildeInPath, isDirectory: true)
        let dryRun = try invocation.flag("dry-run")

        let client = try await businessClient(profile)
        let listing = try await client.reviews(of: location)
        guard listing.isComplete else {
            throw CLIFailure.incompleteReviews(fetched: listing.reviews.count, total: listing.totalReviewCount ?? 0)
        }

        let mapsURL = try await client.locations(in: location.account).first { $0.name == location }?.mapsURL
        let photos = try await PhotoStore(directory: out.appendingPathComponent("photos", isDirectory: true))
            .ensure(
                Dictionary(
                    listing.reviews.compactMap(\.reviewer.photoURL).map { (GoogleBusinessProfile.ReviewSnapshot.photoStem($0), $0) },
                    uniquingKeysWith: { first, _ in first }
                ),
                dryRun: dryRun
            )
        let mediaStore = PhotoStore(directory: out.appendingPathComponent("media", isDirectory: true))
        let wanted = GoogleBusinessProfile.ReviewSnapshot.mediaFiles(listing)
        let media = try await mediaStore.ensure(wanted, dryRun: dryRun)
        let snapshot = GoogleBusinessProfile.ReviewSnapshot(listing, photos: photos.files, media: media.files, mapsURL: mapsURL)
        let data = try snapshot.encoded()

        let file = out.appendingPathComponent("reviews.json")
        let existing = FileSystem.default.exists(file) ? try DataFileReader(file).read().data : nil
        let previous = existing.flatMap { try? JSONDecoder().decode(GoogleBusinessProfile.ReviewSnapshot.self, from: $0) }
        let changes = ReviewChanges(from: previous, to: snapshot)
        // In a dry run, photos not downloaded yet are missing from `data`;
        // they would be present after a real run.
        let changed = existing == nil || !changes.isEmpty || photos.missing > 0 || media.missing > 0 || existing != data
        if changed, !dryRun {
            try FileWriter(file).write(data, options: .overwriteWithoutBackup)
        }
        // After reviews.json, which no longer names them.
        let pruned = try mediaStore.prune(keeping: Set(wanted.keys), prefix: GoogleBusinessProfile.ReviewSnapshot.mediaPrefix, dryRun: dryRun)

        let average = snapshot.averageRating.map { String(format: "%.2f", $0) } ?? "-"
        print("reviews   \(snapshot.reviews.count) (Google total \(snapshot.totalReviewCount ?? 0), average \(average))")
        print("changes   \(changes.added) new, \(changes.updated) updated, \(changes.removed) removed")
        if dryRun {
            print("photos    \(photos.files.count) present, \(photos.missing) to fetch")
            print("media     \(media.files.count) present, \(media.missing) to fetch, \(pruned) to remove")
            print("snapshot  \(changed ? "would be written" : "unchanged") (dry run, nothing written): \(file.path)")
        } else {
            print("photos    \(photos.files.count) present, \(photos.fetched) fetched, \(photos.failed) failed")
            print("media     \(media.files.count) present, \(media.fetched) fetched, \(media.failed) failed, \(pruned) removed")
            print("snapshot  \(changed ? "written" : "unchanged"): \(file.path)")
        }
        if photos.failed + media.failed > 0 {
            print("warning   \(photos.failed + media.failed) photo(s) could not be fetched; those reviews lack them until the next run.")
        }
    }
}

/// Photos by stable name; files already present are kept as they are.
struct PhotoStore {
    struct Result {
        /// Stem → file name, for every photo present after the run.
        var files: [String: String] = [:]
        var fetched = 0
        var failed = 0
        /// Not present and not fetched (dry run).
        var missing = 0
    }

    let directory: URL
    var transport: Google.Transport = .live

    func ensure(_ wanted: [String: URL], dryRun: Bool = false) async throws -> Result {
        let present = try self.present().mapValues(\.lastPathComponent)

        var result = Result()
        for (stem, url) in wanted.sorted(by: { $0.key < $1.key }) {
            if let name = present[stem] {
                result.files[stem] = name
                continue
            }
            if dryRun {
                result.missing += 1
                continue
            }
            guard let (data, contentType) = await fetch(url) else {
                result.failed += 1
                continue
            }
            let name = "\(stem).\(GoogleBusinessProfile.ReviewSnapshot.photoExtension(contentType: contentType))"
            try FileWriter(directory.appendingPathComponent(name)).write(data, options: .overwriteWithoutBackup)
            result.files[stem] = name
            result.fetched += 1
        }
        return result
    }

    /// Removes files named `prefix…` whose stem is not in `stems`; returns
    /// how many (would) go.
    func prune(keeping stems: Set<String>, prefix: String, dryRun: Bool) throws -> Int {
        let stale = try present().filter { $0.key.hasPrefix(prefix) && !stems.contains($0.key) }.values
        if !dryRun {
            for url in stale {
                try FileSystem.default.remove(url)
            }
        }
        return stale.count
    }

    /// Stem → file.
    private func present() throws -> [String: URL] {
        guard FileSystem.default.exists(directory) else {
            return [:]
        }
        var files: [String: URL] = [:]
        for entry in try FileSystem.default.directory.entries(directory) where entry.kind != .directory {
            files[entry.url.deletingPathExtension().lastPathComponent] = entry.url
        }
        return files
    }

    /// Three attempts; only an image response counts.
    private func fetch(_ url: URL) async -> (Data, String?)? {
        for attempt in 1...3 {
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("image/*", forHTTPHeaderField: "Accept")
            if let (data, response) = try? await transport.send(request),
               response.statusCode == 200, !data.isEmpty {
                let type = response.value(forHTTPHeaderField: "Content-Type")
                guard type?.lowercased().hasPrefix("image/") ?? true else {
                    return nil
                }
                return (data, type)
            }
            if attempt < 3 {
                try? await Task.sleep(for: .seconds(attempt * 2))
            }
        }
        return nil
    }
}

/// Reviews added, changed or gone between two snapshots, by review name.
/// A photo name alone is not a change to the review.
struct ReviewChanges {
    var added = 0
    var updated = 0
    var removed = 0

    var isEmpty: Bool {
        added == 0 && updated == 0 && removed == 0
    }

    init(from previous: GoogleBusinessProfile.ReviewSnapshot?, to current: GoogleBusinessProfile.ReviewSnapshot) {
        let before = Dictionary((previous?.reviews ?? []).map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let names = Set(current.reviews.map(\.name))
        for entry in current.reviews {
            guard let old = before[entry.name] else {
                added += 1
                continue
            }
            if old.rating != entry.rating || old.comment != entry.comment || old.updateTime != entry.updateTime
                || old.reply != entry.reply || old.reviewer.displayName != entry.reviewer.displayName
                || old.reviewer.photoUrl != entry.reviewer.photoUrl || old.photos != entry.photos {
                updated += 1
            }
        }
        removed = before.keys.filter { !names.contains($0) }.count
    }
}

private func location(_ invocation: ParsedInvocation, _ profile: Profile) throws -> GoogleBusinessProfile.LocationName {
    if let given = try invocation.value("location", as: String.self) {
        return try GoogleBusinessProfile.LocationName(given)
    }
    guard let configured = profile.businessLocation else {
        throw CLIFailure.noLocation(profile.name)
    }
    return configured
}

enum BusinessPerformanceCommand: RunnableArgumentCommand {
    static let name = "performance"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("What the profile brought in: views on Search and Maps (mobile, desktop), calls, website clicks, route requests, messages and bookings, per month, day or in total. Google keeps about 18 months and reports with a few days' delay."),
            opt("location", as: String.self, help: "accounts/{id}/locations/{id}; the profile's .business.location when absent."),
            opt("from", as: String.self, default: "90daysAgo", help: "YYYY-MM-DD, today, yesterday or NdaysAgo."),
            opt("to", as: String.self, default: "yesterday", help: "YYYY-MM-DD, today, yesterday or NdaysAgo."),
            opt("by", as: String.self, default: "month", help: "month, day or total."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let location = try location(invocation, profile)
        let from = try Google.Day.resolve(try invocation.value("from", as: String.self) ?? "90daysAgo")
        let to = try Google.Day.resolve(try invocation.value("to", as: String.self) ?? "yesterday")
        let by = try invocation.value("by", as: String.self) ?? "month"
        guard ["month", "day", "total"].contains(by) else { throw CLIFailure.invalidChoice(by, ["month", "day", "total"]) }

        let metrics = GoogleBusinessProfile.DailyMetric.allCases
        let values = try await businessClient(profile).dailyMetrics(metrics, of: location, from: from, to: to)
        var totals: [String: [GoogleBusinessProfile.DailyMetric: Int]] = [:]
        for value in values {
            let key = by == "day" ? value.day.raw : by == "month" ? value.day.monthKey : "\(from)..\(to)"
            totals[key, default: [:]][value.metric, default: 0] += value.value
        }
        let keys = totals.keys.sorted()
        printTable(
            [by.uppercased()] + metrics.map { $0.label.uppercased() },
            keys.map { key in [key] + metrics.map { String(totals[key]?[$0] ?? 0) } }
        )
    }
}

enum BusinessKeywordsCommand: RunnableArgumentCommand {
    static let name = "keywords"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("The search terms that showed the profile on Google Search and Maps, summed over whole months, most first. Google gives small counts only as a threshold (<15)."),
            opt("location", as: String.self, help: "accounts/{id}/locations/{id}; the profile's .business.location when absent."),
            opt("from", as: String.self, default: "90daysAgo", help: "A day in the first month: YYYY-MM-DD, today, yesterday or NdaysAgo."),
            opt("to", as: String.self, default: "yesterday", help: "A day in the last month."),
            opt("limit", as: Int.self, help: "At most this many rows."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let location = try location(invocation, profile)
        let from = try Google.Day.resolve(try invocation.value("from", as: String.self) ?? "90daysAgo")
        let to = try Google.Day.resolve(try invocation.value("to", as: String.self) ?? "yesterday")
        var keywords = try await businessClient(profile).searchKeywords(of: location, from: from, to: to)
            .sorted { ($0.value ?? 0, $0.threshold ?? 0) > ($1.value ?? 0, $1.threshold ?? 0) }
        if let limit = try invocation.value("limit", as: Int.self) {
            keywords = Array(keywords.prefix(limit))
        }
        printTable(["KEYWORD", "IMPRESSIONS"], keywords.map { [$0.keyword, $0.value.map(String.init) ?? "<\($0.threshold ?? 0)"] })
        print("months    \(from.monthKey) to \(to.monthKey), \(keywords.count) keywords")
    }
}

enum BusinessProfileCommand: RunnableArgumentCommand {
    static let name = "profile"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("What the profile says: categories, service area, services, address, phone, website, hours and description. Read only."),
            opt("location", as: String.self, help: "accounts/{id}/locations/{id}; the profile's .business.location when absent."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let details = try await businessClient(profile).details(of: try location(invocation, profile))
        func line(_ label: String, _ value: String?) {
            print(label.padding(toLength: 12, withPad: " ", startingAt: 0) + (value?.isEmpty == false ? value! : "-"))
        }
        line("title", details.title)
        line("status", details.openStatus)
        line("category", details.primaryCategory.map { "\($0.name) (\($0.id))" })
        for category in details.additionalCategories {
            line("  also", "\(category.name) (\(category.id))")
        }
        line("area type", details.serviceArea?.businessType)
        for place in details.serviceArea?.places ?? [] {
            line("  area", place)
        }
        line("address", details.address.joined(separator: ", "))
        line("phone", details.phone)
        line("website", details.website?.absoluteString)
        line("hours", details.hours.isEmpty ? nil : details.hours.joined(separator: "; "))
        line("services", details.services.isEmpty ? nil : "\(details.services.count)")
        for service in details.services {
            line("  service", service.name + (service.structured ? " (Google's)" : "") + (service.description.map { ": \($0)" } ?? ""))
        }
        line("description", details.description)
        line("pending", details.pendingEdits ? "yes: edits waiting for Google's review" : "no")
        line("owner shown", details.voiceOfMerchant.map { $0 ? "yes" : "no: the profile is held (verification)" })
        line("google upd.", details.googleUpdated ? "yes: Google changed something we set" : "no")
    }
}

enum BusinessEditCommand: RunnableArgumentCommand {
    static let name = "edit"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Change the profile's description and services from a JSON file ({\"description\": \"…\", \"services\": [{\"predefined\": \"job_type_id:…\", \"description\": \"…\"}, {\"name\": \"…\", \"description\": \"…\"}]}; either key may be left out). The services list replaces every service. Nothing else on the profile can be changed this way: not the name, address, categories, service area or hours. Shows current and new, has Google validate the edit without saving; --apply saves it and reads the profile back."),
            opt("file", as: String.self, arity: .required, help: "The JSON file."),
            opt("location", as: String.self, help: "accounts/{id}/locations/{id}; the profile's .business.location when absent."),
            flag("apply", negation: .none, help: "Save the edit."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let path = try invocation.require("file", as: String.self)
        let edit = try JSONDecoder().decode(
            GoogleBusinessProfile.ProfileEdit.self,
            from: DataFileReader(URL(fileURLWithPath: (path as NSString).expandingTildeInPath)).read().data
        )
        let profile = try Profile(invocation)
        let location = try location(invocation, profile)
        let client = try await businessClient(profile)
        let current = try await client.details(of: location)
        guard let category = current.primaryCategory else {
            throw CLIFailure.refused("The profile has no primary category to file services under.")
        }

        print("fields      \(edit.updateMask)")
        if let description = edit.description {
            print("\ndescription, now:\n\(current.description ?? "-")\n\ndescription, new (\(description.count) characters):\n\(description)")
        }
        if let services = edit.services {
            print("\nservices, now:")
            for service in current.services {
                print("  - \(service.name)\(service.structured ? " (Google's)" : "")\(service.description.map { ": \($0)" } ?? "")")
            }
            print("services, new:")
            for service in services {
                switch service {
                case .predefined(let id, let description):
                    print("  + \(id) (Google's)\(description.map { ": \($0)" } ?? "")")
                case .own(let name, let description):
                    print("  + \(name)\(description.map { ": \($0)" } ?? "")")
                }
            }
        }

        try await client.update(edit, of: location, category: category.id, validateOnly: true)
        print("\nGoogle validated the edit (nothing saved).")
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        try await client.update(edit, of: location, category: category.id, validateOnly: false)
        let after = try await client.details(of: location)
        print("saved. pending review: \(after.pendingEdits ? "yes" : "no"); owner shown: \(after.voiceOfMerchant.map { $0 ? "yes" : "NO" } ?? "-"); address: \(after.address.isEmpty ? "none" : after.address.joined(separator: ", ")); area type: \(after.serviceArea?.businessType ?? "-")")
    }
}

enum BusinessPostsCommand: ArgumentCommand {
    static let name = "posts"

    static var children: [ArgumentCommandType] {
        [BusinessPostsListCommand.self, BusinessPostsCreateCommand.self]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [about("Posts on the profile (updates shown in Search and Maps).")]
    }
}

enum BusinessPostsListCommand: RunnableArgumentCommand {
    static let name = "list"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("List the profile's posts, newest first: date, state, button and the start of the text."),
            opt("location", as: String.self, help: "accounts/{id}/locations/{id}; the profile's .business.location when absent."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let posts = try await businessClient(profile).posts(of: try location(invocation, profile))
            .sorted { ($0.createTime ?? "") > ($1.createTime ?? "") }
        printTable(
            ["CREATED", "STATE", "TYPE", "BUTTON", "TEXT"],
            posts.map { post in
                let text = post.summary.replacingOccurrences(of: "\n", with: " ")
                return [String((post.createTime ?? "").prefix(10)), post.state, post.topicType, post.action ?? "", text.count > 70 ? String(text.prefix(69)) + "…" : text]
            }
        )
        print("posts     \(posts.count)")
    }
}

enum BusinessPostsCreateCommand: RunnableArgumentCommand {
    static let name = "create"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Publish a post on the profile: text, optionally a button and a photo. Prints the post; --apply publishes it (public once Google has reviewed it)."),
            opt("summary", as: String.self, arity: .required, help: "The text, at most 1500 characters."),
            opt("action", as: String.self, help: "Button: learn-more, book, sign-up or call (call uses the profile's phone)."),
            opt("url", as: String.self, help: "The button's https link (not for call)."),
            opt("photo-url", as: String.self, help: "A public https image Google fetches."),
            opt("location", as: String.self, help: "accounts/{id}/locations/{id}; the profile's .business.location when absent."),
            flag("apply", negation: .none, help: "Publish it."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let profile = try Profile(invocation)
        let location = try location(invocation, profile)
        let action = try invocation.value("action", as: String.self).map { flag in
            guard let action = GoogleBusinessProfile.NewPost.Action(flag: flag) else {
                throw CLIFailure.invalidChoice(flag, GoogleBusinessProfile.NewPost.Action.allCases.map(\.flag))
            }
            return action
        }
        let post = try GoogleBusinessProfile.NewPost(
            summary: try invocation.require("summary", as: String.self),
            action: action,
            actionURL: try invocation.value("url", as: String.self).flatMap(URL.init(string:)),
            photoURL: try invocation.value("photo-url", as: String.self).flatMap(URL.init(string:))
        )
        print("location  \(location.raw)")
        print("text      \(post.summary.replacingOccurrences(of: "\n", with: "\n          "))")
        print("button    \(post.action.map { $0.flag + (post.actionURL.map { " -> \($0.absoluteString)" } ?? "") } ?? "-")")
        print("photo     \(post.photoURL?.absoluteString ?? "-")")
        guard try invocation.flag("apply") else {
            print("plan only; run again with --apply.")
            return
        }
        let created = try await businessClient(profile).create(post, on: location)
        print("published \(created.name): \(created.state)\(created.searchURL.map { ", \($0.absoluteString)" } ?? "")")
    }
}

enum BusinessCategoriesCommand: RunnableArgumentCommand {
    static let name = "categories"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Search Google's business categories by name (what the profile editor offers), for picking a primary or additional category. Read only."),
            arg("search", as: String.self, help: "Part of the category name, e.g. hond or gedrag; with --services, a category id such as gcid:dog_trainer."),
            flag("services", negation: .none, help: "List Google's predefined services for the category id given instead."),
            opt("region", as: String.self, default: "NL", help: "Region code."),
            opt("language", as: String.self, default: "nl", help: "Language code."),
        ] + CLIOptions.profile()
    }

    static func run(_ invocation: ParsedInvocation) async throws {
        let client = try await businessClient(try Profile(invocation))
        let search = try invocation.require("search", as: String.self)
        let region = try invocation.value("region", as: String.self) ?? "NL"
        let language = try invocation.value("language", as: String.self) ?? "nl"
        if try invocation.flag("services") {
            let services = try await client.serviceTypes(of: search, region: region, language: language)
            printTable(["SERVICE", "ID"], services.map { [$0.name, $0.id] })
            return
        }
        let categories = try await client.categories(matching: search, region: region, language: language)
        printTable(["CATEGORY", "ID"], categories.map { [$0.name, $0.id] })
    }
}
