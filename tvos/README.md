# Lumora TV for Apple TV (early preview)

Native SwiftUI app for tvOS 17+. Uses the same Lumora website (remote management) as the Android app.

**Stage 1:** playlists (Xtream Codes, M3U), website pairing, Live TV with groups, preview and now/next,
fullscreen player with channel banner (▲▼ change channel), favourites, recently watched.
Coming next: TV guide grid, movies & series, `.ts` streams (VLC player), sports hub.

## Build on a Mac
```
brew install xcodegen
cd tvos && xcodegen generate && open LumoraTV.xcodeproj
```
In Xcode: select the LumoraTV target → Signing & Capabilities → Team (your Apple ID), pick your Apple TV
as the run destination (pair it once in Xcode → Window → Devices and Simulators) and press Run.

Every push to `tvos/` is built on GitHub (macOS) and run in the Apple TV simulator; results go to the `ci-tvos` branch.
