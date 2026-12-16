import Arguments
import Foundation
import Google
import GoogleAnalytics
import GoogleBusinessProfile
import Milieu
import Readers

enum CLIFailure: Error, LocalizedError {
    case noProfile
    case unknownProfile(String, known: [String])
    case noUser(String)
    case noLocation(String)
    case noProperty(String)
    case partiallyApplied(Int)
    case invalidSwitch(String)
    /// A plain sentence saying why the command stops.
    case refused(String)
    case invalidChoice(String, [String])
    case chooseSite([String])
    case tooLong(String, Int)
    case incompleteReviews(fetched: Int, total: Int)
    case unknownScope(String)
    case invalidExternalID(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .noProfile:
            return "No Google profile configured. Declare one in ~/.config/google/<name>.frame (`import Google;` then `let <name>: Profile = .{ .client = .{ .id = .{ .env = \"…\" }, .secret = .{ .env = \"…\" } } };`)."
        case .unknownProfile(let name, let known):
            return "No Google profile '\(name)'. Configured: \(known.isEmpty ? "none" : known.joined(separator: ", "))."
        case .noLocation(let profile):
            return "No location for profile '\(profile)'. Pass --location, or set .business = .{ .location = \"accounts/…/locations/…\" } on the profile (`google gbp locations` lists them)."
        case .tooLong(let text, let limit):
            return "'\(text)' is \(text.count) characters; Google allows \(limit)."
        case .invalidSwitch(let value):
            return "Expected on or off, got '\(value)'."
        case .refused(let reason):
            return reason
        case .invalidChoice(let value, let choices):
            return "Expected one of \(choices.joined(separator: ", ")), got '\(value)'."
        case .chooseSite(let sites):
            return sites.isEmpty
                ? "The login sees no Search Console properties."
                : "Pass --site; the login sees: \(sites.joined(separator: ", "))."
        case .partiallyApplied(let count):
            return "\(count) change(s) were refused by Google; the others were applied."
        case .noProperty(let profile):
            return "No GA4 property for profile '\(profile)'. Pass --property, or set .analytics = .{ .property = \"<id>\" } on the profile (`google ga4 properties` lists them)."
        case .incompleteReviews(let fetched, let total):
            return "Fetched \(fetched) reviews but Google reports \(total); nothing was written."
        case .noUser(let profile):
            return "Profile '\(profile)' is not authorized. Run `google authorize --profile \(profile)`."
        case .unknownScope(let name):
            let known = Google.Scope.named.keys.sorted().joined(separator: ", ")
            return "Unknown scope '\(name)'. Known: \(known), or a full https://www.googleapis.com/auth/… URL."
        case .invalidExternalID(let value):
            return "Invalid external id '\(value)'. Expected type=value, e.g. sysid=1234."
        case .timedOut:
            return "No authorization arrived from the browser in time."
        }
    }
}

enum CLIOptions {
    static func profile() -> [CommandComponentLowerable] {
        [
            opt("profile", as: String.self, help: "A profile from ~/.config/google/*.frame; the first declared when absent."),
            opt(
                "credentials",
                as: String.self,
                help: "Read the authorized user from this authorized_user JSON file instead of the Keychain."
            ),
        ]
    }
}

/// A profile: its OAuth client from `.config/google/*.frame`, its grant
/// (the refresh token) from the Keychain, service `google`, item
/// `<profile>.user`, which `google authorize` writes.
struct Profile: Sendable {
    static let keychainService = "google"

    let name: String
    let credentialsFile: URL?
    /// The profile's Business Profile location, from its configuration.
    let businessLocation: GoogleBusinessProfile.LocationName?
    /// The profile's GA4 property, from its configuration.
    let analyticsProperty: GoogleAnalytics.PropertyName?
    private let configured: Google.OAuthClient?
    private let keychain = KeychainCredentialProvider(service: Profile.keychainService)

    init(_ invocation: ParsedInvocation) throws {
        let requested = try invocation.value("profile", as: String.self)
        credentialsFile = try invocation.value("credentials", as: String.self).map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
        }
        if credentialsFile != nil {
            // The authorized_user file carries its own client.
            name = requested ?? "file"
            configured = nil
            businessLocation = nil
            analyticsProperty = nil
            return
        }
        let configuration = try GoogleConfiguration.load()
        let profile: GoogleConfiguration.Profile
        if let requested {
            guard let found = configuration.profile(named: requested) else {
                throw CLIFailure.unknownProfile(requested, known: configuration.profiles.map(\.name))
            }
            profile = found
        } else {
            guard let first = configuration.defaultProfile else {
                throw CLIFailure.noProfile
            }
            profile = first
        }
        name = profile.name
        configured = profile.client
        businessLocation = profile.businessLocation
        analyticsProperty = profile.analyticsProperty
    }

    private var userReference: CredentialReference { .init("\(name).user") }

    func client() throws -> Google.OAuthClient {
        guard let configured else {
            throw CLIFailure.noProfile
        }
        return configured
    }

    func user() async throws -> Google.AuthorizedUser {
        if let credentialsFile {
            return try Google.AuthorizedUser(DataFileReader(credentialsFile).read().data)
        }
        do {
            let stored = try Google.AuthorizedUser(try await keychain.resolve(userReference).data)
            // The configuration is the authority on the client, so a new
            // secret in the environment applies without authorizing again.
            return Google.AuthorizedUser(
                client: try client(),
                refreshToken: stored.refreshToken,
                scopes: stored.scopes,
                account: stored.account
            )
        } catch CredentialError.missing {
            throw CLIFailure.noUser(name)
        }
    }

    func existingUser() async -> Google.AuthorizedUser? {
        try? await user()
    }

    func storeUser(_ user: Google.AuthorizedUser) async throws {
        try await keychain.store(CredentialMaterial(user.encoded()), for: userReference)
    }

    func removeUser() async throws {
        try await keychain.remove(userReference)
    }

    /// An authorizer that writes a rotated refresh token back to the Keychain.
    func authorizer() async throws -> Google.Authorizer {
        let user = try await user()
        let fromFile = credentialsFile != nil
        return Google.Authorizer(user: user, onRotation: { rotated in
            guard !fromFile else { return }
            try? await self.storeUser(rotated)
        })
    }

    func client(_ authorizer: Google.Authorizer) -> Google.Client {
        Google.Client(authorizer: authorizer)
    }
}

func scopes(_ names: [String]) throws -> Set<Google.Scope> {
    try Set(names.flatMap { $0.split(separator: ",") }.map { raw in
        let name = raw.trimmingCharacters(in: .whitespaces)
        if let scope = Google.Scope.named[name] {
            return scope
        }
        guard let scope = try? Google.Scope(name) else {
            throw CLIFailure.unknownScope(name)
        }
        return scope
    })
}

/// Prints rows as left-aligned, space-padded columns.
func printTable(_ header: [String], _ rows: [[String]]) {
    let all = [header] + rows
    let widths = header.indices.map { column in
        all.map { $0.indices.contains(column) ? $0[column].count : 0 }.max() ?? 0
    }
    for row in all {
        let cells = row.enumerated().map { index, cell in
            index == row.count - 1 ? cell : cell.padding(toLength: widths[index], withPad: " ", startingAt: 0)
        }
        print(cells.joined(separator: "  "))
    }
}
