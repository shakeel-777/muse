# Contributing to Muse

Thank you for helping make Muse better.

## Development Setup

1. Install Flutter (`>= 3.44`, Dart `>= 3.13`) and platform toolchains:
   - **Linux (Ubuntu/Debian):** `sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev gstreamer1.0-plugins-good gstreamer1.0-libav`
   - **Linux (Arch):** `sudo pacman -S clang cmake ninja pkgconf gtk3 gstreamer gst-plugins-base gst-plugins-good gst-libav`
   - **Windows:** Visual Studio 2022 with the **Desktop development with C++** workload.
   - **Android:** Android SDK + JDK 21 (`flutter config --jdk-dir=<path-to-jdk-21>`).
   - **Optional CLI acceleration:** Installing `yt-dlp` on Linux/Windows/macOS speeds up desktop batch downloads, though Muse automatically falls back to its built-in pure-Dart engine without it.

2. Fetch dependencies and run verification checks:
   ```bash
   flutter pub get
   dart format --output=none --set-exit-if-changed lib test
   flutter analyze --no-fatal-infos
   flutter test
   ```

3. Optional Android release signing:
   - Copy `android/key.properties.example` to `android/key.properties` (gitignored) and fill in your keystore credentials, or export `MUSE_KEYSTORE_PATH`, `MUSE_KEYSTORE_PASSWORD`, `MUSE_KEY_ALIAS`, and `MUSE_KEY_PASSWORD`.
   - Without a release keystore configured, `flutter build apk --release` safely falls back to the local debug key for development testing.

## Architectural Invariants

Please preserve these invariants in all pull requests:

1. **Zero Personal Paths or Secrets:** Never hardcode home directories, personal IPs, API keys, or keystores in source.
2. **Media Stream Compatibility:** Preserve `createVisionOsClient()` in `lib/services/youtube_service.dart`.
3. **Synced Lyrics Scrolling:** Keep karaoke lyrics rendered inside `SingleChildScrollView + Column + GlobalKey` in `lib/widgets/synced_lyrics_view.dart` (never `ListView.builder`) so `Scrollable.ensureVisible` works reliably.
4. **Cross-Platform Atomic File Writes:** Write downloads, metadata, and LAN transfers to `.part` files and commit via `safeReplaceFile()` so Windows overwrites never hit `errno 183`.
5. **High-Frequency State Isolation:** Route playback position updates through `MuseController.positionNotifier` (`ValueNotifier<Duration>`) and theme toggles through `themeModeNotifier` rather than triggering full-app rebuilds.
6. **WCAG AA Contrast & Design Tokens:** Follow `DESIGN.md` tokens and verify both Dark Studio and Alabaster Daylight modes across mobile (`360px`), tablet (`768px`), and desktop (`1280px+`) breakpoints.
