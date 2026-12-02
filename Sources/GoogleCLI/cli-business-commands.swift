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
        ]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [about("Google Business Profile, read-only: accounts, locations and review snapshots. Needs the `business` scope.")]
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
                rows.append([location.title ?? "", location.name.raw, location.placeID ?? ""])
            }
        }
        printTable(["TITLE", "LOCATION", "PLACE ID"], rows)
    }
}

enum BusinessReviewsCommand: ArgumentCommand {
    static let name = "reviews"

    static var children: [ArgumentCommandType] {
        [BusinessReviewsSnapshotCommand.self]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [about("A location's reviews.")]
    }
}

enum BusinessReviewsSnapshotCommand: RunnableArgumentCommand {
    static let name = "snapshot"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Fetch every review of a location into <out>/reviews.json (schema google.gbp.reviews/1) and reviewer photos into <out>/photos/. Writes nothing when Google's total does not match what was fetched; reviews.json is rewritten only when it changed, and photos already present are not fetched again."),
            opt("out", as: String.self, arity: .required, help: "The snapshot directory."),
            opt("location", as: String.self, help: "accounts/{id}/locations/{id}; the profile's .business.location when absent."),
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

        let listing = try await businessClient(profile).reviews(of: location)
        guard listing.isComplete else {
            throw CLIFailure.incompleteReviews(fetched: listing.reviews.count, total: listing.totalReviewCount ?? 0)
        }

        let photos = try await PhotoStore(directory: out.appendingPathComponent("photos", isDirectory: true))
            .ensure(listing.reviews.compactMap(\.reviewer.photoURL))
        let snapshot = GoogleBusinessProfile.ReviewSnapshot(listing, photos: photos.files)
        let data = try snapshot.encoded()

        let file = out.appendingPathComponent("reviews.json")
        let existing = FileSystem.default.exists(file) ? try DataFileReader(file).read().data : nil
        let changed = existing != data
        if changed {
            try FileWriter(file).write(data, options: .overwriteWithoutBackup)
        }

        let average = snapshot.averageRating.map { String(format: "%.2f", $0) } ?? "-"
        print("reviews   \(snapshot.reviews.count) (Google total \(snapshot.totalReviewCount ?? 0), average \(average))")
        print("photos    \(photos.files.count) present, \(photos.fetched) fetched, \(photos.failed) failed")
        print("snapshot  \(changed ? "written" : "unchanged"): \(file.path)")
        if photos.failed > 0 {
            print("warning   \(photos.failed) photo(s) could not be fetched; those reviews have no photo until the next run.")
        }
    }
}

/// Reviewer photos by stable name; files already present are kept as they are.
struct PhotoStore {
    struct Result {
        /// Photo URL → file name, for every photo present after the run.
        var files: [URL: String] = [:]
        var fetched = 0
        var failed = 0
    }

    let directory: URL
    var transport: Google.Transport = .live

    func ensure(_ urls: [URL]) async throws -> Result {
        var present: [String: String] = [:]
        if FileSystem.default.exists(directory) {
            for entry in try FileSystem.default.directory.entries(directory) where entry.kind != .directory {
                let name = entry.url.lastPathComponent
                present[entry.url.deletingPathExtension().lastPathComponent] = name
            }
        }

        var result = Result()
        for url in Set(urls).sorted(by: { $0.absoluteString < $1.absoluteString }) {
            let stem = GoogleBusinessProfile.ReviewSnapshot.photoStem(url)
            if let name = present[stem] {
                result.files[url] = name
                continue
            }
            guard let (data, contentType) = await fetch(url) else {
                result.failed += 1
                continue
            }
            let name = "\(stem).\(GoogleBusinessProfile.ReviewSnapshot.photoExtension(contentType: contentType))"
            try FileWriter(directory.appendingPathComponent(name)).write(data, options: .overwriteWithoutBackup)
            present[stem] = name
            result.files[url] = name
            result.fetched += 1
        }
        return result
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
