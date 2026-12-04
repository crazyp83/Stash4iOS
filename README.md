# Stash4iOS

Stash4iOS is a small iPhone and iPad app that shows your [Stash](https://github.com/stashapp/stash) server in a full-screen web view. You point it at your own server. It does not ship with a server address.

## What it does

- On first launch, a welcome page asks you to set a server address.
- The gear at the top right opens settings for the server URL, an optional API key, and appearance (System, Light, or Dark).
- Pull down to refresh the page you are on.
- Swipe in from the edge to go back and forward.
- The page runs edge to edge, including under the Dynamic Island.

## Settings

The address needs `http://` or `https://`. For example, `http://192.168.1.10:9999` or `https://stash.example.com`.

A Stash server on a home network is often plain HTTP. The app allows that, and iOS asks permission before it uses the local network.

The API key is optional. It is sent with the page request. Stash's page then makes its own requests, so if the server has a password you may still need to sign in once inside the page.

Appearance is saved on this device and applied again the next time the app opens.

Test Connection asks the server for its Stash version. It does not save anything.

## Build

The app targets iOS 15. GitHub Actions builds an unsigned IPA on every push and pull request to `main`. That IPA is for sideloading with Esign or a similar tool. Signing is left off on purpose.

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
- `StashApp/SettingsViewController.swift` edits the server, API key, and appearance.
- `project.yml` is the XcodeGen spec. The Xcode project is generated and is not checked in.
