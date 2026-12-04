# Google

Swift package for Google APIs.

- `Google`: credentials (Desktop OAuth client, `authorized_user`), the browser
  authorization with PKCE, refresh and revocation, a token cache, and the
  authorized transport (Google error envelope, refresh once on 401, backoff
  for reads only).
- `GoogleContacts`: the People API. Contacts, contact groups, and an upsert
  keyed by an external id. What it writes shows up in Gmail and in every app
  that syncs the account, including Apple Contacts.
- `GoogleBusinessProfile`: accounts, locations and reviews (read-only), the
  review comment split into original and Google's translation, and review
  snapshots (`google.gbp.reviews/1`): every review of a location in neutral
  JSON plus reviewer photos under stable names, byte-identical when nothing
  changed. `google gbp reviews snapshot --out <dir>` writes one; the location
  comes from `--location` or the profile's `.business = .{ .location = … }`.
  Performance (Business Profile Performance API): daily views on Search and
  Maps, calls, website clicks, route requests, messages and bookings
  (`google gbp performance`), and the search terms that showed the profile
  (`google gbp keywords`). The profile's details (`google gbp profile`:
  categories, service area, services, hours), Google's category list (`google gbp categories <search>`, and a category's predefined services with `--services`), edits to the description and services only (`google gbp edit --file`: Google validates first, `--apply` saves; name, address, categories, service area and hours cannot be changed this way) and posts (`google gbp posts list`;
  `posts create` prints the post and publishes only with `--apply`).
- `GoogleSearchConsole`: properties and Search Analytics (organic clicks,
  impressions, CTR, position by query, page, date, …), read-only; scope
  `searchconsole`. `google search-console query --dimensions date --by month`.
- `google`: the command line, a thin layer over the same operations.

Product targets depend on `Google`, never on each other.

## Setup

1. In the Cloud console, create an OAuth client of type **Desktop app** and
   enable the APIs you need (People API for contacts). Put the consent screen
   in production: in testing, refresh tokens expire after 7 days.
2. Put the client id and secret in your environment and declare a profile in
   `~/.config/google/<name>.frame`:

   ```
   import Google;

   let example: Profile = .{
       .client = .{
           .id = .{ .env = "GOOGLE_CLIENT_ID_EXAMPLE" },
           .secret = .{ .env = "GOOGLE_CLIENT_SECRET_EXAMPLE" },
       },
       .about = "What this account is for.",
   };
   ```

   Every root's `.config/google/` is read (Frame's `Roots`); profile names are
   unique across files, and the first declared is the default. The id may
   also be written as a plain string; the secret is only ever a reference.
3. `google authorize --profile example --scopes contacts` (once, in the browser)
4. `google status --profile example`

The grant (refresh token) lives in the Keychain, service `google`, item
`<profile>.user`; `authorize` writes it and a rotated token is written back.
The client always comes from the configuration, so a new secret takes effect
without authorizing again. On a machine without a Keychain grant, pass
`--credentials` with an `authorized_user` JSON file, or build a
`Google.AuthorizedUser` from any Milieu provider.

## Tests

- `sbm test`: offline (`t_google`); fixtures only, no network.
- `GOOGLE_LIVE=1 GOOGLE_LIVE_PROFILE=<name> t_google_live`: read-only checks
  against Google with a stored profile.

Credentials must never be committed to this repository.
