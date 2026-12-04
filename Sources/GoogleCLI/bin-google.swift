import Arguments

@main
enum GoogleCLI {
    static func main() async {
        await GoogleCommand.main()
    }
}

enum GoogleCommand: ArgumentCommand {
    static let name = "google"

    static var children: [ArgumentCommandType] {
        [
            AuthorizeCommand.self,
            StatusCommand.self,
            RevokeCommand.self,
            ContactsCommand.self,
            BusinessCommand.self,
            AnalyticsCommand.self,
            TagManagerCommand.self,
            AdsCommand.self,
            SearchConsoleCommand.self,
        ]
    }

    static func components() throws -> [CommandComponentLowerable] {
        [
            about(
                "Google APIs for one profile. Profiles are declared in ~/.config/google/*.frame (in every root), with the Desktop OAuth client's id and secret by environment variable. Authorize once in the browser (`authorize`); the grant is kept in the Keychain (service `google`), and every later command runs without a browser."
            ),
        ]
    }
}
