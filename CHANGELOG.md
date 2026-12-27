# Changelog

All notable changes to Muse are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and [Semantic Versioning](https://semver.org/).

## [1.0.0] - 2026-12-27

### Added
- **Obsidian Studio & Alabaster Daylight Themes**: WCAG AA contrast-calibrated 3-pane desktop workspace, tablet rail, and mobile shell with GPU-painted interactive waveform scrubber, playback speed (`0.75x` to `2.0x`), A-B section loop, autoplay similar tracks, synced karaoke lyrics, and `Ctrl+K` Command Palette.
- **Multi-Source Zero-Key Discovery & Energy Engine** (`lib/services/discovery_service.dart`): pairs Deezer public Related Artists graph with public iTunes metadata lookup (plus radio fallback) and real `TrackEnergy` (`chill` / `balanced` / `high`) classification for Muse DJ vibes.
- **PIN-Protected Zero-Install Wi-Fi Jam Session** (`lib/services/wifi_jam_service.dart`, `lib/widgets/jam_sheet.dart`): local party HTTP server (`port 47893`) serving a dark Obsidian Studio mobile web app where friends on the same Wi-Fi/hotspot view Now Playing, upvote tracks (`+1`) to reorder the host queue, and search/request songs without installing any app; protected with constant-time PIN check, brute-force lockout, queue rate limits, path sanitization, and 30-min idle auto-stop.
- **Native Android Hardware 5-Band Equalizer & Bass Boost** (`android/app/src/main/kotlin/io/github/shakeel777/muse/MainActivity.kt`, `lib/services/audio_fx_service.dart`): native Kotlin `MethodChannel` wrapping Android `Equalizer` (6 studio presets + custom band sliders), `BassBoost`, and runtime media/notification permission flows.
- **Studio Settings & Storage Manager, Stream Quality, Stream Volume Balance, Custom Local Folders & Stream-to-Stream Crossfade** (`lib/screens/settings_screen.dart`): bitrate selector (`Data Saver ~64k`, `Balanced ~128k`, `High`), stream volume balance toggle, recursive custom local folder scanning for lossless `.flac` / `.wav` plus `.opus`, `.mp3`, `.m4a`, `.ogg`, `.aac`, and `.webm`, real byte-level storage breakdown + 1-tap stream cache cleanup, and smooth crossfade extended to pre-resolved progressive streams.
- **10-Second Day-1 Taste Onboarding & Ambient Stage Visualizer** (`lib/widgets/onboarding_sheet.dart`, `lib/widgets/ambient_visualizer.dart`): quick genre/artist picker to seed Taste Memory and launch Muse DJ on empty libraries, plus a restrained GPU-painted harmonic acoustic aura behind Now Playing artwork while playing (respects reduced motion).
- Redesigned dark-obsidian studio app icon (machined gold-amber `M` monogram with acoustic pulse cutout on dark vinyl) across Android adaptive icons, Android 12 splash, Windows multi-resolution `.ico`, macOS `.appiconset`, and Linux desktop launcher.
- **Muse DJ 2.0** (`lib/services/dj_service.dart`, `lib/services/dj_ai_host.dart`): 3 illustrated obsidian-studio DJ host personas (**Noir**, **Pulse**, **Echo**) with reactive pulsing halo avatars (`DjAvatarRing`), on-device **Taste Memory** (completions, quick-skip pivots, time-of-day artist habits, real iTunes genre clustering), **More/Less like this** steering, **Discovery Dial** (`0%` to `100%`), **Ask the DJ** natural-language mood prompts, intentional energy-arc sequencing, crisp written studio liner notes, and optional opt-in BYOK AI Host settings (Local Ollama, Gemini, OpenAI).
- **Sub-Second Progressive Streaming Engine**: direct progressive `UrlSource` playback with automatic local temp-cache fallback, persistent `video_id_cache.json`, shared keep-alive HTTP client, non-blocking cover art, and 2-track ahead URL pre-resolution.
- **Shareable Studio PNG Cards** (`lib/widgets/share_card.dart`): 1-tap high-DPI 3x PNG export for Track/Lyric Quote cards and Muse Pulse stats cards.
- **Curated mixes** auto-generated local playlists (*Studio Mix 1 & 2*, *Heavy Rotation*, *Offline Essentials*, *Rediscover Mix*) on Home.
- **Muse Pulse**: 100% local, zero-telemetry listening insights modal with total listen time, play counts, top genre, 24-hour listening rhythm chart, top artists, and most replayed tracks.
- Configurable crossfade duration (`Off`, `3s`, `5s`, `8s`, `12s`), **End of track** sleep timer preset, and gentle 10-second sleep-timer volume fade-out.
- IzzyOnDroid/F-Droid Fastlane metadata (`fastlane/metadata/android/en-US/`), Arch Linux AUR `PKGBUILD` template (`packaging/aur/PKGBUILD`), and Obtainium auto-update instructions.
- Automated GitHub Actions CI (`ci.yml`) and multi-platform Release workflow (`release.yml`) shipping Android universal + split-ABI APKs, Windows x64 portable ZIP, Linux x64 tarball, and `SHA256SUMS.txt`.
- Linux zero-root user installer (`scripts/install-linux.sh`), uninstaller (`scripts/uninstall-linux.sh`), and FreeDesktop `.desktop` launcher.
- Configurable Android release keystore signing (`android/key.properties` or `MUSE_KEYSTORE_*` environment variables) and unique application identifier (`io.github.shakeel777.muse`).
- Windows desktop polish: multi-resolution application icon, single-instance window focus, `420x620` DPI-aware minimum window size, Windows Defender LAN adapter filtering, and Windows-safe file replacement (`safeReplaceFile`).
- Open-source community documentation: `SECURITY.md`, `CODE_OF_CONDUCT.md`, `CHANGELOG.md`, and GitHub issue/PR templates.

### Fixed
- Added `android/app/src/main/res/raw/keep.xml` so Android R8 resource shrinking preserves all 7 `audio_service` lock-screen/notification playback icons in release APKs.
- Upgraded track normalization to Unicode-safe `normalizeTrackKey` across imports, downloads, local search, Muse DJ, and Taste Memory so non-Latin scripts (Hindi, Malayalam, Japanese, Korean, Arabic, Cyrillic, CJK) never collide or drop.
- Fixed crossfade + End-of-Track sleep timer conflict, duplicate-track crossfade index lookup, stale playback rate on crossfade player, and audio jump-back during handoff.
- Hardened native Android `MainActivity.kt` (isolated `Equalizer`/`BassBoost` init, `MODIFY_AUDIO_SETTINGS` permission, loopback-only `network_security_config.xml`, and runtime audio/notification permission requests).
- Wired `MyAudioHandler.syncPosition` and `stop()` override so Android lock-screen scrubbers stay synchronized and stopping playback never leaves zombie audio.
- Eliminated synchronous disk `stat()` calls from UI `build()`, isolated 60fps animations and `MiniPlayer` `BackdropFilter` with `RepaintBoundary`, memoized Home/artist collections, and fixed Switch thumb visibility, Light Mode error SnackBar contrast, disposed modal controller crashes, and narrow-phone overflows.
- Bundled SIL Open Font License 1.1 (`assets/fonts/OFL.txt`) for included typography and fixed AUR `PKGBUILD`, `scripts/install-linux.sh` self-overwrite guard, macOS sandbox entitlements, and Windows C++ cleanup guards.
- Android audio routing no longer forces loudspeaker (`isSpeakerphoneOn: false`), restoring wired and Bluetooth headphone output.
- Forgiving LAN Sync peer parsing handles missing colons (`192.168.1.1047892`), bare IPs, spaces, accidental dots, and pasted `IP:Port PIN` strings.
- Hardened `LanSyncService` with constant-time PIN comparison, per-IP brute-force lockout, global failure auto-stop, 15-minute idle timeout, symlink traversal defense, and streaming payload caps.
- Hardened `ImportService` and `mergePortableManifest` against SSRF and multi-line quoted CSV edge cases.
- Fixed active stream offline download persistence (`canDownloadCurrentTrack`), cross-mode queue insertion, `deleteSong` queue index shifting, early seek before duration load, A-B loop throttling, multi-timestamp LRC chorus parsing, and lyrics scroll bounds.
- Fixed loopback stream proxy head-cache format validation, range edge cases, `yt-dlp` manifest/approx-size filtering, SSRF IPv4-mapped IPv6/ULA/DNS guards, octal LAN IP & NTFS ADS filename blocking, SnackBar Undo action contrast, and short-window empty-state overflows.
