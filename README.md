# 🎵 Muse — Offline-First Music App

A premium Flutter music app built for Android. Uses YouTube as the audio source (via `youtube_explode_dart`) — no Spotify subscription needed. Streams or downloads songs directly to the device.

---

## ⚡ Quick Start (for any AI continuing this project)

```bash
flutter pub get
flutter run --release -d <device-id>     # Run on phone
flutter build apk --release              # Build shareable APK
# APK: build/app/outputs/flutter-apk/app-release.apk
```
Find device ID: `adb devices`

---

## 🏗️ Architecture

**Single file app** — all logic in `lib/main.dart` (~2300 lines). Playlists in `lib/playlists.dart`.

### Audio Engine (top of main.dart)
| Symbol | Purpose |
|--------|---------|
| `gPlayer` | Main AudioPlayer |
| `gCrossfadePlayer` | Secondary player for 3-second crossfade |
| `playGlobal(path)` | Play a local .m4a file, update UI + system notification |
| `playStreamGlobal(video)` | Stream from YouTube via temp cache (no permanent save) |
| `doCrossfade(nextPath)` | 30-step fade loop with `_crossfadeActive` cancellation token |
| `downloadSong(video, onProgress)` | Download audio + cover art using VisionOS client spoofer |
| `nowPlayingTitle` / `nowPlayingPath` | Global ValueNotifiers that drive all UI |

### Screens
| Screen | Class | Notes |
|--------|-------|-------|
| Home | `HomeScreen` | Time-of-day gradient, recently played |
| Search | `SearchScreen` | Tap row = stream, tap icon = download |
| Library | `LibraryScreen` | Local .m4a files from /Music folder |
| Playlists | `PlaylistsScreen` | lib/playlists.dart |
| Now Playing | `NowPlayingScreen` | Breathing album art, LRC lyrics card |
| Mini Player | `MiniPlayer` | Persistent bottom bar |

---

## 🔑 Key Features

### YouTube 403 Bypass (CRITICAL — never remove!)
`downloadSong` and `playStreamGlobal` both use a fake **Apple VisionOS** API client to bypass YouTube's bot detection. See ~line 420 in main.dart (`visionOsClient`).

### Streaming vs Downloading
- **Tap song row** → `playStreamGlobal()` → temp cache in `getTemporaryDirectory()` → plays, deleted by OS later
- **Tap download icon** → `downloadSong()` → saved to `/Music/Muse/` permanently

### LRC Lyrics
- Fetched from LRCLIB API by title
- **Uses `SingleChildScrollView + Column`, NOT `ListView.builder`** — lazy loading breaks `Scrollable.ensureVisible()`
- Auto-scrolls to active line using GlobalKey

### Search Filter
Appends `"audio"` to all queries. Filters: `!v.isLive && v.duration!.inMinutes < 15` (blocks movies/livestreams)

### Crossfade Race Condition
`_crossfadeActive` bool acts as cancellation token. `playGlobal()` sets it `false` + stops `gCrossfadePlayer` to instantly kill any active fade when user skips.

### Voice Control
`MyAudioHandler.onPlayFromSearch()` handles Google Assistant "Hey Google, play X on Muse".

---

## 📦 Key Dependencies

| Package | Purpose |
|---------|---------|
| `youtube_explode_dart` | Fetch YouTube audio streams |
| `audioplayers` | Play local + URL audio |
| `audio_service` | Lock screen / notification controls |
| `palette_generator` | Extract album art color for dynamic bg gradient |
| `connectivity_plus` | Offline detection banner |
| `flutter_launcher_icons` | Regenerate app icon: `dart run flutter_launcher_icons:main` |
| `flutter_native_splash` | Regenerate splash: `dart run flutter_native_splash:create` |

---

## 🐛 Critical Gotchas

1. **Never remove `uses-material-design: true` from pubspec.yaml** — breaks all Icons.*
2. **Gradle crash**: Run `cd android && ./gradlew --stop` then retry build
3. **App icon**: Must update BOTH `mipmap-*/ic_launcher.png` AND `drawable-*/ic_launcher_foreground.png` (flutter_launcher_icons handles this)
4. **`Scrollable.ensureVisible` + `ListView.builder`** = silent failure. Use `SingleChildScrollView` instead for lyrics.
5. **Regex in Dart**: Use `caseSensitive: false` flag, NOT `(?i)` prefix — Dart doesn't support inline flags

---

## 🎨 Design
- Dark `#121212` base, Spotify green `#1DB954` accent
- App icon: Sandal/silver/yellow metallic ribbon → `assets/icon.jpg`
- Now Playing: Breathing album art (scale animation), dynamic color gradient from album art, scrolling LRC lyrics beneath

---

## 👤 Owner
GitHub: `shakeel-777` | Device: Xiaomi Android (`IB4LZ9PRLV7LMN4D`)

### Recent Fixes
- **Stream Auto-Advance:** Fixed a critical bug where stream mode wouldn't auto-advance or would replay the same song. Streams now securely lock into a global `gStreamQueue`.
- **Liked Songs Screen:** Added a dedicated screen for all Liked Songs inside the Playlists tab, gracefully handling both local downloaded `.m4a` files and pure stream titles (`TITLE:Song`).
- **Playlist Management:** Added Rename and Delete functionality to all custom playlists.
