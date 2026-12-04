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

The address needs `http://` or `https://`. For example, `http://192.168.1.10:9999` or `https://stash.example.com`.

A Stash server on a home network is often plain HTTP. The app allows that, and iOS asks permission before it uses the local network.

The API key is optional. When you save one, the app adds it to every request the page makes, including images and Stash's own data calls. Leave it empty to sign in on the page instead. The key stays on this device and is not put in the page address.

If that server uses a self-signed or private certificate, turn on **Trust this server's certificate**. The switch applies only to the address you save, and the screen explains the risk. Leave it off when the server has a normal public certificate. Test Connection uses the switch as it is set, before you save.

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
- `StashApp/StashProxy.swift` adds the saved API key to every request from the page.
- `StashApp/StashLibraryViewController.swift` lists scenes and performers.
- `StashApp/SettingsViewController.swift` edits the server, API key, and appearance.
- `project.yml` is the XcodeGen spec. The Xcode project is generated and is not checked in.
