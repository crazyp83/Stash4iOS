# Stash4iOS

Stash4iOS is an unofficial iOS client for [Stash](https://github.com/stashapp/stash). It is not affiliated with or endorsed by the Stash project. Stash is licensed under AGPL-3.0. This app only talks to a Stash server over its API and does not include any Stash code.

If Stash4iOS is useful, you can [sponsor the work on GitHub](https://github.com/sponsors/crazyp83).

Stash4iOS is a native iPhone and iPad app for your own [Stash](https://github.com/stashapp/stash) server. Version 2.0.8 does not use a web view. You point it at your server. It does not ship with a server address. After a password login it can save the server API key in the Keychain and send it as the `ApiKey` header. The API key field then shows that saved key with only the last four characters visible. Debug mail attaches a gzip of the newest log, kept under about 5 MB uncompressed. The job socket closes in the background and reconnects when the app is open again. Built-in SVG images and logos are drawn in the app. A default placeholder that is not a real photo is shown as a symbol.

The queries, filters, and task names follow the Stash v0.32 GraphQL schema.

## What it does

- Sign in with the server username and password. The session cookie stays on this device. If the server already has an API key, it is saved in the Keychain and sent as the `ApiKey` header. If the server has no key, the app asks before it creates one. It never clears a key and it never replaces a key that already exists. You can also type a key, or continue when the server has no password.
- **Trust this server's certificate** accepts that server's certificate for the saved host and port only. It applies to the app's own requests. Leave it off for a normal public certificate.
- Scenes: grid and list, search, sort, filters (tags, performers, studios, rating, organized, date, resolution, duration, o-counter), and saved filters from the server. A scene shows its screenshot, metadata, files, and markers. Play streams the file in the system player, with an HLS option when the server exposes one. Edit the title, details, date, rating, tags, performers, studio, organized flag, and resume time. O-counter and play count can go up or down. Markers can be added and deleted.
- Performers, studios, tags, and groups: search, sort, detail, their scenes, and the main fields.
- Galleries and images: a grid, a full-screen viewer you can swipe, and basic edits.
- A marker list.
- Server settings for the common general and interface options, library paths, exclude patterns, scraping, plugin switches, DLNA, system info, and a database backup. Risky Actions holds clean, deleting generated files, removing a library path, optimise, metadata import, migrations, and API key regeneration. Each destructive action asks for a typed word before it runs. A dry run does not. The API key value is not shown.
- Tasks: Scan, Generate, Auto Tag, Identify, and plugin tasks. The queue follows `jobsSubscribe` over a `graphql-transport-ws` websocket, and falls back to polling the job queue and server logs when that connection fails. The reason is written in Debug. You can stop a job. Logs are on the Tasks screen in Settings.
- App settings: server address, API key, the certificate switch, appearance, sign out, acknowledgements, and Advanced. Advanced holds debug logging, Send debug log, the self-test, and the last error. Debug logging is off on a new install. Errors are still recorded when that switch is off.

Images and thumbnails are loaded with the same sign-in and cached on the device.

## Debug

Debug logging is off on a new install. Settings has a switch to turn the detail on. Errors are still recorded when that switch is off. The log records requests, GraphQL variables with secrets removed, websocket messages, sign-in, Keychain reads and writes without the key, playback, image failures, and which screen is open. It is saved on the device and rotated after a few megabytes. A crash or uncaught exception is written down and shown the next time the app opens.

Debug has the log, with search and a level filter, a diagnostics page, and Run all tests. The self-test reads the live server. Write tests stay off unless you turn them on. Those only change one scene and then put it back, and they create a marker only to delete that same marker. They do not scan, clean, or generate. Share and Send to Developer export the log and the test report. The mail draft has no address filled in. API keys, passwords, and cookies are left out.

## App Transport Security

This app is a client for a self-hosted media and GraphQL library. You enter your own server address. That address may be plain HTTP on a LAN, a `.local` name, or a custom hostname. iOS cannot add App Transport Security exceptions at runtime, so the app keeps `NSAllowsArbitraryLoads` open. Use HTTPS where you can. The certificate switch in Settings is only for a certificate you expect on the saved host.

## Signing

The bundle id is `com.crazyp83.stash4ios`.

`DEVELOPMENT_TEAM` in `project.yml` is the only Team ID setting. Leave it empty for the unsigned eSign IPA. When the paid Apple Developer account is ready, set it to the 10-character Team ID from the developer account.

There are no app extensions, app groups, or keychain access groups. If one is added later, derive it from this bundle id, for example `group.com.crazyp83.stash4ios`.

The marketing version is `MARKETING_VERSION` in `project.yml`, currently `2.0.8`. The build number is `CURRENT_PROJECT_VERSION` in `project.yml`, currently `208`.

## Build

The app targets iOS 17. GitHub Actions builds the simulator tests, then separate jobs run the logic tests and the UI tests without rebuilding, then builds an unsigned IPA. The UI test job downloads the official Stash v0.32.0 macOS binary, starts it on localhost with a fresh database, and generates a throwaway username, password, and API key for that run. Nothing in the repository or the workflow is a real server address or a real key. The unsigned IPA is published only after those test jobs pass. An existing release tag is left in place. The IPA is for sideloading with Esign or a similar tool. Signing is left off on purpose. The release is tagged `ios-` plus the marketing version, for example `ios-2.0.8`.

## Third-party notices

This app's own code is under the MIT license in `LICENSE`, copyright (c) 2026 Paul Doyle.

[SwiftDraw](https://github.com/swhitty/SwiftDraw) 0.20.0 renders SVG images. Copyright (c) 2019 Simon Whitty. It is used under the zlib license. The notice is in `THIRD_PARTY_NOTICES`. Settings, Acknowledgements, shows the same note in the app.

To build locally on a Mac:

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project StashApp.xcodeproj -scheme StashApp \
  -destination 'generic/platform=iOS' -sdk iphoneos -configuration Release \
  archive -archivePath build/StashApp.xcarchive CODE_SIGNING_ALLOWED=NO
```

The workflow zips that archive into `StashApp.ipa` and uploads it as a build artifact.

The home-screen icon is the image set in `StashApp/Assets.xcassets`.

## Project layout

- `StashApp/StashClient.swift` talks to GraphQL, signs in, loads images, and opens the websocket.
- `StashApp/StashGraphQL.swift` builds the v0.32 filters, task inputs, and websocket frames.
- `StashApp/StashTrust.swift` accepts the saved server's certificate when that switch is on.
- `StashApp/StashDebugViewController.swift` keeps the request log and can mail it to the developer.
- `project.yml` is the XcodeGen spec. The Xcode project is generated and is not checked in.

## Not in this version

Sprite scrubbing, creating or editing saved filters, bulk edits, running a scraper by hand, plugin install, gallery chapters, and the system video player using the certificate switch. Playback uses the system player with the API key header and the session cookie. API calls, images, and the job socket use the certificate switch.
