# Muse Design Direction: Obsidian Studio & Alabaster Daylight

## Identity & Character
Muse is an offline-first hi-fi music player for Linux, Windows, Android, and macOS. Its aesthetic pairs neutral obsidian studio surfaces and crisp editorial typography with official square album artwork as the hero source of color. Instead of noisy pill badges, boxy per-row borders, or muddy decorative gradients, every pixel prioritizes album covers, fast scanning, and tactile playback control.

## Dials
- **ENERGY:** 2 (calm, artwork-forward listening room with vertical ambient cover glow)
- **RHYTHM:** 3 (floating 3-pane desktop workspace, compact 6-tile quick-access shelf, horizontal artist/album rails, borderless studio-grade track tables)
- **MOTION:** 2 (custom cubic-bezier press feedback, smooth sleeve play/pause lift, finger-tracked mobile dismiss, zero endless decorative loops)

## Color Palette (WCAG AA Verified, 16/16 Pairs >= 4.9:1)
### Dark Studio (Default)
- Outer Frame: `#070709` (true deep obsidian backing behind rounded desktop panes)
- Pane Canvas: `#101014` (pure neutral studio charcoal)
- Surface (Card / Control): `#18181E`
- Surface Elevated (Hover / Active): `#22222A`
- Border Hairline: `#25252E` (used strictly on pane frames and inputs, never boxed around track rows)
- Primary Ink: `#F8F8FA` (contrast vs `#101014`: 17.9:1)
- Muted Ink: `#9B9BA8` (contrast vs `#101014`: 6.9:1)
- Deliberate Accent (Studio Gold): `#F5B73B` with `#11100C` ink (10.6:1)
- Semantic Status Only:
  - Offline Downloaded Check: `#34D399` (Teal)
  - Cloud / Buffering: `#60A5FA` (Cobalt)
  - Liked Heart: `#F45B7A` (Coral)
  - Destructive / Error: `#EF5350`

### Alabaster Daylight
- Outer Frame: `#EBEAE6`
- Pane Canvas: `#FFFFFF`
- Surface: `#F5F4F0`
- Surface Elevated: `#EAE8E1`
- Border Hairline: `#E2DFD7`
- Primary Ink: `#121216` (contrast vs `#FFFFFF`: 18.7:1)
- Muted Ink: `#585864` (contrast vs `#FFFFFF`: 7.0:1)
- Deliberate Accent (Warm Ochre): `#9E5100` with `#FFFFFF` ink (5.8:1; on `#F5F4F0`: 5.3:1)
- Semantic Status Only:
  - Offline Downloaded Check: `#0D6E4F`
  - Cloud / Buffering: `#1D5CD6`
  - Liked Heart: `#C82848`
  - Destructive / Error: `#C62828`

## Typography
- **Display & Stage Titles (`BricolageGrotesque`, 600/700/800):** Expressive geometric grotesque with tight negative tracking for greetings, hero headers, and active karaoke lyric lines.
- **UI, Track Tables & Metadata (`PlusJakartaSans`, 400/500/600/700):** Crisp modern sans with `tabularFigures` on all timestamps, track indices, durations, and speeds.

## Component & Dose Rules
- **Floating Rounded Desktop Panes:** `8px` obsidian gutter separating Left Sidebar (`228px`), Center Stage, and optional Right Studio Panel (`296px`) with `12px` radius.
- **Borderless Track Tables:** Zero per-row box borders; hover uses subtle `surfaceElevated` fill, desktop rows expose `#`, `Title / Artist`, `Album`, `Duration`, Heart, and contextual `...` menu.
- **Silent Streaming, Quiet Offline Mark:** No blue `Stream` badge spam on rows; offline tracks show a crisp subtle downloaded checkmark icon.
- **Glassmorphism Cap:** Used on at most 1 floating element (mobile floating MiniPlayer frosted bar); desktop chrome stays matte and solid.
- **Motion Curves:** Strong ease-out `Cubic(0.23, 1.0, 0.32, 1.0)` under 300ms; iOS drawer curve `Cubic(0.32, 0.72, 0.0, 1.0)` for full stage transitions; zero animation on `Ctrl+K` Command Palette; `MediaQuery.disableAnimationsOf` honored everywhere.
