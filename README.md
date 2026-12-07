# Stash4iOS

Stash4iOS is a small iPhone and iPad app that shows your [Stash](https://github.com/stashapp/stash) server in a full-screen web view. You point it at your own server. It does not ship with a server address.

## What it does

- On first launch, a welcome page asks you to set a server address.
- The gear opens settings for the server URL, an optional API key, appearance, and the certificate switch. Drag it to another spot. Touch and hold it to switch between Web, Scenes, and Performers, or to hide it. Touch and hold with two fingers anywhere for the same choices. The spot and whether it is hidden are remembered.
- Scenes and Performers are lists from your server, with search and pictures. Tap one for details, then Open in Stash to see it in the full-screen page. Web stays the main view.
- Pull down from the top of the page to refresh, including when Stash scrolls inside the page. A "Refreshing" label appears while it reloads.
- Swipe in from the edge to go back and forward.
- The page runs edge to edge, including under the Dynamic Island.

## Settings

The address needs `http://` or `https://`. For example, `http://your-server:9999` or `https://stash.example.com`.

A Stash server on a home network is often plain HTTP. The app allows that, and iOS asks permission before it uses the local network.

The API key is optional. Leave it empty to sign in on the page. With no key, and with the certificate switch off, the page opens your server address directly. After a password sign-in, the app reads the API key from your Stash account and saves it on this device for Scenes and Performers. The page stays on the server address so the sign-in cookie keeps working. Get API key from Stash, in Settings, does the same thing when you ask. If the server has no key yet, the app asks before it creates one. It does not replace a key that already exists.

A key you type in Settings is added to page requests only when you are not signed in on the page. Turning on **Trust this server's certificate** also uses that on-device proxy, so the switch can apply to the saved server only. The key is not put in the page address.

If a page does not finish loading, the app stops the spinner, shows what went wrong, and offers Retry. Debug, on that screen and in Settings, keeps a log of requests, JavaScript console output, and page loads. Run diagnostics compares the server with the proxy. Copy, Share, and Send to Developer send that log. The mail draft goes to the address in the app and does not upload the log anywhere else. API keys and cookies are left out of the log.

If that server uses a self-signed or private certificate, turn on **Trust this server's certificate**. The switch applies only to the address you save, and the screen explains the risk. Leave it off when the server has a normal public certificate. Test Connection uses the switch as it is set, before you save.

Appearance is saved on this device and applied again the next time the app opens.

Test Connection asks the server for its Stash version. It does not save anything.

## Signing

The bundle id is `com.crazyp83.stash4ios`. A phone that already has the older `org.doylerules.stash` build keeps that copy. This id installs beside it, with no saved server until you enter one.

`DEVELOPMENT_TEAM` in `project.yml` is the only Team ID setting. Leave it empty for the unsigned eSign IPA. When the paid Apple Developer account is ready, set it to the 10-character Team ID from the developer account. The unsigned build command below does not need that value.

There are no app extensions, app groups, or keychain access groups. If one is added later, derive it from this bundle id, for example `group.com.crazyp83.stash4ios`.

The marketing version is `MARKETING_VERSION` in `project.yml`, currently `1.0.3`. GitHub Actions sets the build number, `CURRENT_PROJECT_VERSION`, to the workflow run number. App Store Connect uses both: the marketing version, and a build number that increases for each upload of that version.

## Build

The app targets iOS 15. GitHub Actions runs the framing tests, then builds an unsigned IPA on every push and pull request to `main`. That IPA is for sideloading with Esign or a similar tool. Signing is left off on purpose. The same run publishes `StashApp.ipa` on the GitHub Release tagged `ios-` plus the marketing version, for example `ios-1.0.3`.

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

- `StashApp/StashWebViewController.swift` shows the server.
- `StashApp/StashProxy.swift` adds the saved API key to every request from the page when a key is set.
- `StashApp/StashDebugViewController.swift` keeps the request log and can mail it to the developer.
- `StashApp/StashLibraryViewController.swift` lists scenes and performers.
- `StashApp/SettingsViewController.swift` edits the server, API key, and appearance.
- `project.yml` is the XcodeGen spec. The Xcode project is generated and is not checked in.
