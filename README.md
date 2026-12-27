<div align="center">
  <img src="assets/icon.jpg" alt="Muse logo" width="92" style="border-radius: 20px;" />
  <h1>Muse</h1>
  <p><strong>Offline-first cross-platform music studio for Android, Windows, Linux, and macOS.</strong></p>
  <p>Built-in Muse DJ. Zero ads. Zero accounts. Direct Laptop &lt;-&gt; Phone Wi-Fi sync. Built with Flutter.</p>
  <p>
    <a href="https://github.com/shakeel-777/muse/actions/workflows/ci.yml"><img src="https://github.com/shakeel-777/muse/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
    <a href="https://github.com/shakeel-777/muse/releases"><img src="https://img.shields.io/github/v/release/shakeel-777/muse?include_prereleases&label=Release" alt="Release" /></a>
    <a href="https://apps.obtainium.imranr.dev/redirect?r=obtainium://add/https://github.com/shakeel-777/muse"><img src="https://img.shields.io/badge/Obtainium-Auto%20Updates-00BFA5" alt="Get it on Obtainium" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-F5B73B.svg" alt="MIT License" /></a>
    <img src="https://img.shields.io/badge/Platforms-Android%20%7C%20Windows%20%7C%20Linux%20%7C%20macOS-18181E" alt="Platforms" />
  </p>
  <br />
  <img src="docs/screenshots/desktop-dark.png" alt="Muse Desktop - Obsidian Studio with Muse DJ Live" width="92%" />
</div>

<details>
  <summary><strong>More screenshots (Now Playing Stage, Alabaster Daylight desktop &amp; Android mobile)</strong></summary>
  <br />
  <div align="center">
    <img src="docs/screenshots/now-playing-stage.png" alt="Muse Full Ambient Now Playing Stage" width="88%" />
    <br /><br />
    <img src="docs/screenshots/desktop-light.png" alt="Muse Desktop - Alabaster Daylight" width="88%" />
    <br /><br />
    <img src="docs/screenshots/mobile-dark.png" alt="Muse Mobile - Obsidian Studio with Muse DJ" width="290" />
  </div>
</details>

---

## Why Muse?

Most open-source music players are either phone-only or force you into cloud logins, API keys, and fragile third-party servers. **Muse** brings a calm, studio-grade desktop workspace and a native mobile player together with a built-in **Muse DJ**, private on-device **Muse Pulse** listening stats, and **direct local Wi-Fi sync** between your computer and your phone.

### Flagship Features

- **Built-In Muse DJ 2.0 (3 Studio Personas, Taste Memory, Deezer + iTunes Discovery):** Choose from three illustrated studio hosts (**Noir**, **Pulse**, and **Echo**) framed in live reactive halo rings with crisp written liner notes. On-device **Taste Memory** learns from full completions, quick skips, time-of-day habits, real genre/energy tags, and 1-tap **More/Less like this** steering. Discovers genuinely similar artists via Deezer's public Related Artists graph + clean studio tracks via Apple iTunes (zero API keys, with YouTube Radio fallback). Includes an **Ask the DJ** mood prompt, **Discovery Dial**, 1-tap **Switch vibe** (`Shift+J`), and optional opt-in BYOK AI Host (**Ollama**, **Gemini**, **OpenAI-compatible**).
- **PIN-Protected Zero-Install Wi-Fi Jam Session:** Turn your laptop or phone into a local party speaker. Friends on the same Wi-Fi or mobile hotspot open `http://<host-ip>:47893` in any browser (no app install needed), enter the 6-digit PIN, see live Now Playing, upvote tracks (`+1`) to bump them up the queue, and search/request songs onto the host speaker. Protected by constant-time PIN checks, brute-force lockout, queue rate limits, and 30-min idle auto-stop.
- **Studio Settings, Hardware Equalizer & Custom Local Audio Folders:** Choose streaming quality (`Data Saver ~64k`, `Balanced ~128k`, `High`), toggle **Stream Volume Balance** (subtle `-1 dB` trim on streams to prevent volume jumps against local files), tune Android's native **5-band Hardware Equalizer & Bass Boost** with 6 studio presets, scan extra custom local folders for lossless **`.flac` / `.wav`** plus `.opus`, `.mp3`, `.m4a`, and `.ogg`, inspect real byte-level storage usage, and clear stream cache in 1 tap.
- **Sub-Second Progressive Streaming, Stream Crossfade & Offline-First Engine:** Plays streams directly via signed progressive URLs with persistent `video_id_cache.json`, shared HTTP keep-alive client, non-blocking cover art, 2-track ahead URL pre-resolution, and smooth crossfade across both local files and pre-resolved streams (`Off`, `3s`, `5s`, `8s`, `12s`). Supports local offline library storage with optional desktop `yt-dlp` acceleration.
- **10-Second Day-1 Taste Onboarding, Curated Studio Mixes, Muse Pulse & Shareable PNG Cards:** Brand-new users can pick favorite genres/artists to seed Muse DJ immediately, explore auto-generated local mixes (*Studio Mix 1 & 2*, *Heavy Rotation*, *Offline Essentials*, *Rediscover Mix*), inspect private on-device **Muse Pulse** listening insights, and export 3x high-DPI **Studio Track/Lyric** and **Muse Pulse** PNG poster cards.
- **Direct Laptop <-> Phone Wi-Fi Sync (No Cloud):** Start the built-in local sync server on one device, enter the 6-digit pairing PIN on the other, and merge playlists, liked songs, linked URLs, and offline audio from your default Music library (`.m4a`, `.flac`, `.wav`, `.mp3`, `.opus`) + artwork directly over local Wi-Fi.
- **Zero-Login Bulk Playlist Import & Official 600x600 Artwork:** Import tracklists from standard CSV exports (Exportify / TuneMyMusic), public playlist URLs, or plain `Artist - Song` lists. Automatically caches 600x600 square covers, album titles, genres, and durations via public metadata APIs.
- **Precision Playback & Ambient Stage:** Floating 3-pane **Obsidian Studio** & **Alabaster Daylight** themes (16/16 WCAG AA contrast pairs >= 4.9:1), collapsible right Studio Inspector Panel, GPU-painted **Ambient Stage Visualizer** behind Now Playing art, interactive acoustic waveform scrubber, **A-B section loop**, sleep timer fade-out + **End of track** stop, playback speed (`0.75x` to `2.0x`), and instant **`Ctrl+K` Command Palette**.

### How Muse Compares

| Capability | Muse | Typical Mobile-Only FOSS Players | Account-Tied Desktop Clients |
| --- | :---: | :---: | :---: |
| Android + Windows + Linux + macOS | Yes | Android only | Desktop or limited |
| Direct Laptop <-> Phone Wi-Fi Audio Sync | Yes (PIN-protected) | No | Cloud account required |
| Zero-Install Browser Wi-Fi Jam Party Queue | Yes (PIN + Upvotes) | No | Paid tier only |
| Built-in Personal DJ + Switch Vibe | Yes (Offline + Online) | No | Subscription required |
| Hardware 5-Band EQ & Lossless `.flac`/`.wav` Folders | Yes | Partial | Limited |
| Zero Login / Zero API Keys | Yes | Usually | OAuth / Account required |
| Private On-Device Listening Stats (Pulse) | Yes | Rare | Cloud-tracked |
| Public Playlist URL & CSV Import | Yes | Partial | Platform-locked |
| Waveform Scrubber, A-B Loop & `Ctrl+K` Palette | Yes | No | No |

---

## Download & Install

Grab prebuilt binaries from the [**GitHub Releases**](https://github.com/shakeel-777/muse/releases) page (every release includes `SHA256SUMS.txt` verification):

| Platform | File | How to Install |
| --- | --- | --- |
| **Android** (recommended) | `muse-android-arm64-v8a.apk` *(or `muse-android-universal.apk`)* | Download on your phone, tap the APK, allow "Install unknown apps" when prompted, and open **Muse**. |
| **Windows (64-bit)** | `muse-windows-x64-portable.zip` | Extract the ZIP anywhere and double-click `muse.exe`. Keep `muse.exe` together with its `.dll` files and `data/` folder. |
| **Linux (64-bit)** | `muse-linux-x64.tar.gz` | Extract, run `cd muse-linux-x64 && ./install-linux.sh` (installs into `~/.local`, adds app-menu launcher, no `sudo` needed). |
| **macOS** | Build from source | Clone the repo and run `flutter build macos --release` (sandbox network & Music entitlements included). |

> **Android auto-updates (Obtainium):** Add `https://github.com/shakeel-777/muse` in [Obtainium](https://github.com/ImranR98/Obtainium) to receive automatic release updates directly from GitHub Releases (Fastlane metadata is included in `fastlane/metadata/android/en-US/` for IzzyOnDroid / F-Droid listings).
>
> **Linux runtime note:** Most desktop distros already include GTK3 and GStreamer (`libgstreamer1.0`, `gst-plugins-base`, `gst-plugins-good`, `gst-libav`). If audio fails to play on a minimal Linux install, install your distro's GStreamer good and libav plugin packages (`gstreamer1.0-plugins-good gstreamer1.0-libav` on Debian/Ubuntu, `gst-plugins-good gst-libav` on Arch). Arch users can also package from [`packaging/aur/PKGBUILD`](packaging/aur/PKGBUILD).

---

## Laptop <-> Phone Wi-Fi Sync Setup

1. Connect your laptop/PC and phone to the **same Wi-Fi network** (or mobile hotspot).
2. On the host device, open **Import & Sync -> Device Sync** and press **Start sync server**.
3. On the second device, enter the shown `IP:Port` and 6-digit PIN (or paste the copied details string) and press **Sync now**.

If your computer's firewall blocks incoming local traffic on TCP port `47892` (LAN Sync) or `47893` (Wi-Fi Jam), allow **private LAN subnets only**:

- **Linux (UFW):**
  ```bash
  # LAN Sync (port 47892)
  sudo ufw allow proto tcp from 10.0.0.0/8 to any port 47892 comment 'Muse LAN Sync'
  sudo ufw allow proto tcp from 192.168.0.0/16 to any port 47892 comment 'Muse LAN Sync'
  sudo ufw allow proto tcp from 172.16.0.0/12 to any port 47892 comment 'Muse LAN Sync'

  # Optional Wi-Fi Jam Session (port 47893)
  sudo ufw allow proto tcp from 10.0.0.0/8 to any port 47893 comment 'Muse Wi-Fi Jam'
  sudo ufw allow proto tcp from 192.168.0.0/16 to any port 47893 comment 'Muse Wi-Fi Jam'
  sudo ufw allow proto tcp from 172.16.0.0/12 to any port 47893 comment 'Muse Wi-Fi Jam'
  ```
- **Windows:** When Windows Defender Firewall prompts on first server start, check **Private networks** only (leave Public networks unchecked).

See [SECURITY.md](SECURITY.md) for the full LAN sync threat model (constant-time PIN check, brute-force lockout, idle auto-stop, and symlink isolation).

---

## Keyboard Shortcuts (Desktop)

| Shortcut | Action |
| --- | --- |
| `Ctrl+K` | Open instant Command Palette (songs, playlists, studio actions) |
| `/` | Jump to Search |
| `Space` | Play / Pause (resumes last session on startup) |
| `Left` / `Right` | Seek -5s / +5s |
| `Shift+Left` / `Shift+Right` | Previous / Next track |
| `Shift+Up` / `Shift+Down` | Volume +5% / -5% (or scroll wheel over volume slider) |
| `M` | Mute / Unmute |
| `S` | Toggle Shuffle |
| `R` | Toggle Repeat |
| `L` | Like / Unlike current track |
| `J` / `Shift+J` | Open Muse DJ Studio / Switch DJ vibe immediately |
| `I` | Toggle right Studio Inspector Panel (`>= 1180px`) |
| `Q` | Open / toggle Up Next Queue panel (`>= 1180px`) |
| `F` | Expand / close Full Now Playing Stage |
| `Esc` | Close modals, Command Palette, or Now Playing |

---

## Build From Source

Requires Flutter `>= 3.44` (Dart `>= 3.13`). See [CONTRIBUTING.md](CONTRIBUTING.md) for platform toolchain packages and Android release signing.

```bash
git clone https://github.com/shakeel-777/muse.git
cd muse
flutter pub get
flutter test

# Linux release + local install
flutter build linux --release
./scripts/install-linux.sh

# Windows release (run on Windows with Visual Studio 2022 C++ workload)
flutter build windows --release

# Android APK
flutter build apk --release
```

### Publishing Automated Releases

Pushing a semantic version tag triggers `.github/workflows/release.yml`, which verifies tests and publishes Android APKs (universal + ABI splits), Windows portable ZIP, Linux tarball, and `SHA256SUMS.txt` automatically:

```bash
git tag v1.0.0
git push origin v1.0.0
```

To sign GitHub Release APKs with your own release key, add repository secrets `MUSE_KEYSTORE_BASE64`, `MUSE_KEYSTORE_PASSWORD`, `MUSE_KEY_ALIAS`, and `MUSE_KEY_PASSWORD`.

---

## Project Layout

```text
lib/
  main.dart                            # Entrypoint, AudioContext, AudioService init, MuseApp
  theme/
    muse_theme.dart                    # Obsidian Studio & Alabaster Daylight WCAG AA tokens + fonts
  services/
    audio_fx_service.dart              # Platform bridge for Android Hardware EQ, BassBoost & runtime permissions
    discovery_service.dart             # Zero-key Deezer Related Artists -> iTunes studio discovery + TrackEnergy
    dj_service.dart                    # Muse DJ 2.0 Taste Memory, 3 personas, energy arcs, liner notes & Pulse
    dj_ai_host.dart                    # Optional BYOK AI host client (Local Ollama, Gemini, OpenAI)
    metadata_service.dart              # Zero-auth iTunes 600x600 square cover art, album, genre & duration cache
    stream_proxy_service.dart          # Loopback ranged proxy (512 KB pipelined chunks, 4-track RAM head cache, retry)
    youtube_service.dart               # Multi-client audio engine, Linux seekable WebM, yt-dlp fallback & LRU cache
    import_service.dart                # Spotify link/URI, YouTube playlist, Exportify CSV & bulk parser
    lan_sync_service.dart              # PIN-authenticated Wi-Fi LAN sync with lockout & atomic transfers
    wifi_jam_service.dart              # PIN-protected zero-install local browser Wi-Fi Jam party server
    lyrics_service.dart                # LRCLIB synced/plain lyrics + lyrics.ovh fallback + LRC parser
    audio_handler.dart                 # OS media controls & smart playFromSearch
  state/
    muse_controller.dart               # Core state, lifecycle, preferences, settings, EQ, sleep timer & micro-fade
    muse_controller_playback.dart      # Playback, stream crossfade, coalesced seeking, prefetch & queue operations
    muse_controller_dj.dart            # Muse DJ 2.0 session orchestration, Taste Memory & Wi-Fi Jam controller
    muse_controller_library.dart       # Downloads, batch queue, Spotify/CSV import, LAN sync & playlist CRUD
  widgets/
    adaptive_shell.dart                # 3-pane desktop / rail tablet / mobile nav + global shortcuts
    ambient_visualizer.dart            # GPU-painted harmonic acoustic aura behind Now Playing hero artwork
    command_palette.dart               # Instant Ctrl+K Command Palette
    desktop_player_dock.dart           # Studio dock with waveform scrubber, speed, scroll-wheel volume
    jam_sheet.dart                     # Wi-Fi Jam host dashboard (URL, 6-digit PIN, guest & queue counters)
    mini_player.dart                   # Floating frosted mobile bar with swipe gestures
    onboarding_sheet.dart              # 10-second Day-1 Taste Onboarding genre/artist picker
    share_card.dart                    # High-DPI 3x Obsidian Studio Track/Lyric & Muse Pulse PNG poster cards
    sheets.dart                        # Crossfade, Sleep Timer, Playback Speed, Up Next, Radio & Playlist sheets
    sheets_dj.dart                     # Muse DJ 2.0 Studio, BYOK AI Host settings & Muse Pulse insights sheets
    studio_inspector_panel.dart        # Collapsible desktop right panel (Playing, Lyrics, Queue)
    synced_lyrics_view.dart            # Single-source synced karaoke lyrics with ShaderMask fade
    tactile_widgets.dart               # TrackListRow, PlaylistMosaic, ArtworkTile, shared studio controls
    waveform_scrubber.dart             # GPU-painted waveform scrubber with hover preview, 1-tap seek & A-B loop
  screens/
    home_screen.dart                   # Time-of-day hero, DJ banner, Day-1 Onboarding, Quick-Play, Daily Mixes
    import_sync_screen.dart            # Spotify/YouTube URL, CSV/Bulk list, Wi-Fi & JSON Sync
    search_screen.dart                 # 0ms local matches, URL link detector, YouTube streaming/downloads
    library_screen.dart                # Filter, Recent/A-Z sort, lossless folder playback, safe delete
    playlists_screen.dart              # Liked Songs banner, playlist mosaics, linked sync
    playlist_detail_screen.dart        # Inline filter, Sync now, sort/reorder, batch offline download
    liked_songs_screen.dart            # Inline filter, All/Offline/Streaming tabs, batch offline download
    now_playing_screen.dart            # Multi-point ambient stage, visualizer, waveform, A-B loop, swipe dismiss
    settings_screen.dart               # Streaming quality, loudness, Hardware EQ sheet, custom FLAC folders & storage
```

See [DESIGN.md](DESIGN.md) for the full visual system and WCAG AA contrast tokens.

---

## Disclaimer

Muse is an independent, open-source offline-first music player and local library manager. It does **not** host, store, or distribute any copyrighted audio files, does **not** bypass DRM or paid subscription tiers, and is **not** affiliated with, sponsored by, or endorsed by Spotify AB, Google LLC / YouTube, Apple Inc., Deezer, OpenAI, or LRCLIB. All third-party product names and trademarks belong to their respective owners and are referenced solely to describe playlist CSV/URL interoperability. Users are solely responsible for ensuring their use of Muse complies with applicable copyright laws and the Terms of Service of any third-party services they interact with.

## License

Source code is released under the [MIT License](LICENSE). Bundled typography (*Plus Jakarta Sans* and *Bricolage Grotesque*) is licensed under the [SIL Open Font License 1.1](assets/fonts/OFL.txt).
