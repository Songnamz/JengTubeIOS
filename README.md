# JengTube for iOS

The iPhone version of [JengTube](https://github.com/Songnamz/JengTube): a personal, ad-free YouTube client in English and Thai. It's a native SwiftUI app (iOS 15 or later, so iPhone 6s and newer), installed by sideloading and never published to a store.

## Features

- **Playback:** no ads, background play, lock screen controls, picture-in-picture, speed, loop, queue, autoplay, resume where you stopped
- **SponsorBlock** with Undo, and parts marked on the seek bar
- **Whole channels:** Home, Videos, Shorts, Live, Releases, Podcasts, Playlists and Posts, whichever the channel has. Shorts stay out of every other list
- **Playlists, albums and mixes** in order, shuffled or looped; Start mix on any video
- **Live chat** under live videos
- **Search filters:** type, length, upload date and sorting
- **New videos** from the channels you follow, with optional notifications
- **Pictures while dragging** the seek bar
- **Two subtitle languages at once**, and **search inside a video**
- **Swipe for brightness and volume** in fullscreen; double tap a side to jump 10 seconds
- **Google sign-in** (optional, several accounts): your subscriptions, playlists and liked videos; like, subscribe, save to a playlist
- **Follow channels and group them** without a Google account; import your YouTube subscriptions from Google Takeout
- **Hidden words, blocked channels**, "not interested"
- **Downloads** (video or audio only), kept in the Files app under On My iPhone > JengTube
- **Watch time** per day and channel, with an optional daily limit
- **Updates in the app:** it tells you about a new version and hands it to KSign with one tap
- **Backup and restore**, in the same file format as the Android app

### Not here yet, compared with Android

- Automatic error reports (Settings > Error log keeps them on the phone)

### Limits set by iOS

- Downloads run while the app is open, and only for a short time after you leave it.
- iOS decides when the app may look for new videos in the background. They're always checked when you open the app.
- YouTube links can't open in the app by themselves. See "Open links from Safari" below.
- With the web player fallback, iOS may pause the video when the screen locks.

## Install

GitHub builds an **unsigned** IPA. SideStore or AltStore signs it with your own Apple ID when it installs it.

1. Set up [SideStore](https://docs.sidestore.io) or [AltStore Classic](https://faq.altstore.io) by following its guide. Both need a computer the first time.
2. In SideStore or AltStore, add this source. Updates then show up there:
   `https://github.com/Songnamz/JengTubeIOS/releases/latest/download/apps.json`
3. Install JengTube from that source. You can also download the IPA from **Releases** and open it with SideStore or AltStore.

**With TrollStore, KSign, Scarlet, ESign or Feather:** download the IPA from **Releases** and install it. Later versions are offered in the app (also in Settings > Check for updates): tap Update and pick the installer on your phone, or "Download and open in another app" to send the IPA to any app that signs it. For TrollStore, turn on its URL scheme in TrollStore's settings first. Keep the same certificate and bundle ID, so the update replaces the app and keeps its data.

With a free Apple ID, the app has to be refreshed every 7 days and you can have 3 sideloaded apps at a time. With a paid Apple Developer account it lasts a year.

The repo must be public for the source and the download links to work. macOS builds are also free only for public repos.

## Moving from Android

1. Android: Settings > Back up, and send the file to the iPhone (Drive, AirDrop, email).
2. iPhone: You > Settings > Restore.

History, resume positions, hidden words, blocked channels, groups and watch time come over.

To bring your YouTube subscriptions: export them at [takeout.google.com](https://takeout.google.com) (YouTube > subscriptions only), then tap the import button in the Subscriptions tab and pick `subscriptions.csv`.

## Google sign-in

Tap **Sign in with Google** on the You tab. Google's own page opens, so the app never sees your password. It asks for one permission: to manage your YouTube account. The sign-in is kept only in the iPhone's Keychain, not in backups.

The client ID is in `App/Account/SignIn.swift`. To use your own Google Cloud project, turn on **YouTube Data API v3** there and create an OAuth client of type **iOS**. It has no secret. Publish the app on the consent screen, or Google signs you out every week.

Signing out only forgets the account on this iPhone. To end the access everywhere, including the Android app, remove JengTube at [myaccount.google.com/connections](https://myaccount.google.com/connections).

## Open links from Safari

In the Shortcuts app, make a shortcut that shows in the share sheet and accepts URLs:

1. **URL Encode** the Shortcut Input.
2. **Open URL** `jengtube://open?url=` followed by the encoded text.

You can also paste a link into the app's search box (the magnifying glass on Home).

## When something stops working

YouTube changes often. Check Settings > Error log first.

- **Videos don't play:** raise `YouTubeKit` in `project.yml` to the [latest version](https://github.com/alexeichhorn/YouTubeKit/releases). The app tries HLS, then separate streams, then YouTube's own page (the web player), so one broken way often isn't noticed.
- **Video details, comments or captions are empty:** replace `Packages/YouTubeBrowse/Sources/YouTubeBrowse` with `Sources/YouTubeKit` from [b5i/YouTubeKit](https://github.com/b5i/YouTubeKit), then change the few `YouTubeKit.` prefixes in `VideoInfosWithDownloadFormatsResponse.swift` to `YouTubeBrowse.`. It's copied in because both libraries have the same module name.
- **Search, channels, playlists or live chat are empty:** YouTube changed its answers. They're read in `App/YouTube/Pages.swift` and `PageItems.swift`; the version sent with each request is in `InnerTube.swift`.
- **Subscriptions are empty:** they come from YouTube's public RSS feeds (`App/YouTube/ChannelFeed.swift`).

Push to `main` and GitHub builds, tests and releases a new version.

## Layout

```
project.yml            the Xcode project, made by XcodeGen (no .xcodeproj in git)
App/Core/              settings, history, filters, groups, watch time, backup, translations
App/Account/           Google sign-in and the YouTube Data API
App/YouTube/           search, channels, comments, captions, streams, SponsorBlock, Home
App/Player/            the player, web player, downloads
App/UI/                screens
App/Resources/         icon, Thai strings (th.json), web player script and styles
Packages/YouTubeBrowse b5i/YouTubeKit under another module name
Tests/                 unit tests with saved samples; they never contact YouTube
```

To work on it on a Mac: `brew install xcodegen && xcodegen generate && open JengTube.xcodeproj`

`webplayer.js` and `webplayer.css` come from the Android app's `WebPlayerScript.kt`; copy fixes over when that changes.

## Credits

[YouTubeKit by alexeichhorn](https://github.com/alexeichhorn/YouTubeKit) and [YouTubeKit by b5i](https://github.com/b5i/YouTubeKit), both MIT. Segments from [SponsorBlock](https://sponsor.ajay.app). For personal use only.
