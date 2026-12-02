import Foundation
import Frame
import Google
import GoogleAnalytics
import GoogleBusinessProfile
import IO
import Readers
import Roots

/// The `Google` Frame module: what `import Google;` makes nameable in the
/// files under `.config/google/`.
///
/// Every `let name: Profile` is a profile identified by its binding name, in
/// declaration order; the first is the default. The client secret is never
/// written in the file: it names an environment variable.
enum GoogleFrame {
    static let module = Frame.Module("Google", types: [
        .decodable(Setting.self, named: "Setting"),
        .decodable(Client.self, named: "Client"),
        .decodable(Business.self, named: "Business"),
        .decodable(Analytics.self, named: "Analytics"),
        .decodable(Profile.self, named: "Profile"),
    ])

    static let environment = Frame.Environment([module])

    /// A value written in the file, or read from an environment variable when
    /// the file loads: `"…apps.googleusercontent.com"` or `.{ .env = "GOOGLE_CLIENT_ID" }`.
    enum Setting: Sendable, Hashable, Decodable {
        case value(String)
        case env(String)

        private enum CodingKeys: String, CodingKey {
            case env
        }

        init(
            from decoder: any Decoder
        ) throws {
            if let value = try? decoder.singleValueContainer().decode(String.self) {
                self = .value(value)
                return
            }
            self = .env(try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .env))
        }
    }

    /// A secret, by reference only: `.{ .env = "GOOGLE_CLIENT_SECRET" }`.
    struct Secret: Sendable, Hashable, Decodable {
        let env: String
    }

    /// The Desktop OAuth client (Cloud console → Google Auth Platform → Clients).
    struct Client: Sendable, Hashable, Decodable {
        let id: Setting
        let secret: Secret
    }

    /// Business Profile settings: the location `gbp reviews snapshot` reads.
    struct Business: Sendable, Hashable, Decodable {
        let location: String?
    }

    /// GA4 settings: the property `ga4 report` reads.
    struct Analytics: Sendable, Hashable, Decodable {
        let property: String?
    }

    struct Profile: Sendable, Hashable, Decodable {
        let client: Client
        let business: Business?
        let analytics: Analytics?
        let about: String?
    }
}

/// Where Google configuration lives: every `*.frame` file in `.config/google/`
/// of every root (your home first, then each shared root in
/// `~/.config/roots.frame`) and their subdirectories. Profile names must be
/// unique across files; the first declared is the default.
///
/// The configuration holds the OAuth client by reference. A profile's grant
/// (the refresh token) is written by `google authorize` to the Keychain,
/// service `google`, item `<profile>.user`.
struct GoogleConfiguration: Sendable {
    struct Profile: Sendable {
        let name: String
        let client: Google.OAuthClient
        let businessLocation: GoogleBusinessProfile.LocationName?
        let analyticsProperty: GoogleAnalytics.PropertyName?
        let about: String?
        let file: URL
    }

    enum Failure: Error, Sendable, CustomStringConvertible {
        case invalid(file: String, message: String)
        case duplicate(name: String, first: String, second: String)
        case unset(profile: String, field: String, variable: String)
        case client(profile: String, failure: Google.CredentialFailure)

        var description: String {
            switch self {
            case .invalid(let file, let message):
                return "\(file): \(message)"
            case .duplicate(let name, let first, let second):
                return "Profile '\(name)' is declared in both \(first) and \(second); names must be unique across files and roots."
            case .unset(let profile, let field, let variable):
                return "Profile '\(profile)': \(field) reads \(variable), which is not set. Load your environment (`with_dev_environment google …`)."
            case .client(let profile, let failure):
                return "Profile '\(profile)': \(failure.localizedDescription)"
            }
        }
    }

    static let location = RootLocation.config("google")

    /// In declaration order: your own files first, then each shared root's.
    let profiles: [Profile]

    var defaultProfile: Profile? {
        profiles.first
    }

    func profile(
        named name: String
    ) -> Profile? {
        profiles.first { $0.name == name }
    }

    static func load(
        roots: RootSet = Roots.load(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> GoogleConfiguration {
        var profiles: [Profile] = []
        for (_, directory) in roots.existing(location) {
            let issues = RootFileIssues.scan(directory)
            if let first = issues.notDownloaded.first ?? issues.conflictCopies.first {
                throw Failure.invalid(file: first.path, message: issues.descriptions.joined(separator: "\n"))
            }
            for file in try files(in: directory) {
                for profile in try load(file: file, environment: environment) {
                    if let first = profiles.first(where: { $0.name == profile.name }) {
                        throw Failure.duplicate(name: profile.name, first: first.file.path, second: file.path)
                    }
                    profiles.append(profile)
                }
            }
        }
        return GoogleConfiguration(profiles: profiles)
    }

    static func load(
        file: URL,
        environment: [String: String]
    ) throws -> [Profile] {
        let document: Frame.Document
        do {
            let source = try TextFileReader(file).read().text
            document = try Frame.parse(source, filePath: file.path, environment: GoogleFrame.environment)
        } catch {
            throw Failure.invalid(file: file.path, message: String(describing: error))
        }

        return try document.bindings(ofType: "Profile").map { binding in
            let name = binding.name
            let spec: GoogleFrame.Profile
            do {
                spec = try document.decode(GoogleFrame.Profile.self, binding: name)
            } catch {
                throw Failure.invalid(file: file.path, message: String(describing: error))
            }

            let clientID: String
            switch spec.client.id {
            case .value(let value):
                clientID = value
            case .env(let variable):
                clientID = try resolve(variable, in: environment, profile: name, field: "client.id")
            }
            let secret = try resolve(spec.client.secret.env, in: environment, profile: name, field: "client.secret")

            let client: Google.OAuthClient
            do throws(Google.CredentialFailure) {
                client = try Google.OAuthClient(clientID: clientID, clientSecret: secret)
            } catch {
                throw Failure.client(profile: name, failure: error)
            }
            var businessLocation: GoogleBusinessProfile.LocationName?
            if let location = spec.business?.location {
                guard let parsed = try? GoogleBusinessProfile.LocationName(location) else {
                    throw Failure.invalid(file: file.path, message: "Profile '\(name)': business.location must be accounts/{id}/locations/{id}, got \(location).")
                }
                businessLocation = parsed
            }
            var analyticsProperty: GoogleAnalytics.PropertyName?
            if let property = spec.analytics?.property {
                guard let parsed = try? GoogleAnalytics.PropertyName(id: property) else {
                    throw Failure.invalid(file: file.path, message: "Profile '\(name)': analytics.property must be a GA4 property id (digits) or properties/{id}, got \(property).")
                }
                analyticsProperty = parsed
            }
            return Profile(
                name: name,
                client: client,
                businessLocation: businessLocation,
                analyticsProperty: analyticsProperty,
                about: spec.about,
                file: file
            )
        }
    }

    private static func resolve(
        _ variable: String,
        in environment: [String: String],
        profile: String,
        field: String
    ) throws -> String {
        guard let value = environment[variable]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            throw Failure.unset(profile: profile, field: field, variable: variable)
        }
        return value
    }

    /// The `.frame` files below `directory`, by path; hidden entries are skipped.
    static func files(
        in directory: URL
    ) throws -> [URL] {
        var found: [URL] = []
        var pending = [directory]
        while let folder = pending.popLast() {
            for entry in try FileSystem.default.directory.entries(folder) {
                let name = entry.url.lastPathComponent
                guard !name.hasPrefix(".") else {
                    continue
                }
                if entry.kind == .directory {
                    pending.append(entry.url)
                } else if entry.url.pathExtension == "frame" {
                    found.append(entry.url)
                }
            }
        }
        return found.sorted { $0.path < $1.path }
    }
}
