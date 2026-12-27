# Security Policy

## Supported Versions

Security fixes apply to the latest release on the default branch.

| Version | Supported |
| --- | --- |
| Latest release (`1.x`) | Yes |
| Older snapshots | No |

## Reporting a Vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities.

Instead, report privately through **GitHub Security Advisories** on this repository (`Security` tab -> `Advisories` -> `Report a vulnerability`). Include:
- Affected platform (Android, Windows, Linux, or macOS)
- Steps to reproduce or proof of concept
- Suggested remediation if you have one

We aim to acknowledge reports within 72 hours and publish a fix promptly.

## Security Architecture

Muse is designed as a local-first application with zero cloud backend and zero telemetry:

- **LAN Wi-Fi Sync (`LanSyncService`):**
  - The local HTTP server on TCP `47892` stays completely stopped until the user explicitly clicks **Start sync server**, and automatically stops after 15 minutes of inactivity.
  - Authentication uses a random 6-digit pairing PIN verified in constant time.
  - Five consecutive invalid PIN attempts trigger a 60-second per-IP lockout (`HTTP 429`); 15 global failures automatically stop the server.
  - File downloads enforce strict filename allowlisting (media/artwork extensions only, no path traversal, no symlinks via `followLinks: false` and canonical root prefix checks), a 2 MB JSON merge cap, and a 150 MB per-file download cap with atomic `.part` writes.
  - All client requests enforce private RFC1918 or loopback peer validation with redirects disabled (`followRedirects = false`), and the server rejects non-private remote peer IPs (`HTTP 403`).
  - **Firewall guidance:** Always restrict port `47892/tcp` to private RFC1918 LAN ranges (Linux UFW) or Windows Private networks only. Never expose port `47892` to the public internet.
- **Wi-Fi Jam Session (`WiFiJamService`):**
  - The local party queue server on TCP `47893` stays completely stopped until started by the host, rejects non-private remote IPs (`HTTP 403`), and auto-stops after 30 minutes of inactivity or 15 global invalid PIN attempts.
  - All guest API routes (`/api/state`, `/api/search`, `/api/queue`, `/api/vote`) require a random 6-digit PIN verified in constant time, with 5-attempt 60-second per-IP lockout (`HTTP 429`), 16 KB body caps, per-IP rate limits (queue 15/min, search 20/min, vote 30/min), opaque session tokens (never exposing raw host filesystem paths), and HTML/XSS escaping in the served web client.
  - **Firewall guidance:** Restrict port `47893/tcp` to private RFC1918 LAN ranges or Windows Private networks only.
- **Optional BYOK AI Host (`DjAiHost`):**
  - Disabled by default (`DjAiProvider.off`). When opted in, remote providers (`gemini`, `openai`) require public HTTPS with redirects disabled and block cloud metadata / link-local / IPv6 metadata (`fd00:ec2::254`, `::ffff:169.254.169.254`, `169.254.0.0/16`) and private LAN targets; `ollama` allows HTTP only on loopback/private LAN hosts.
  - Optional API keys are stored locally in app `SharedPreferences` (protected from Android cloud/D2D extraction via `allowBackup="false"` and `data_extraction_rules.xml`); avoid entering sensitive production keys on shared multi-user desktop accounts.
- **URL Import & Metadata Hardening (`ImportService`, `MetadataService`):**
  - Imported URLs and synced playlist source links are validated strictly against HTTPS Spotify and YouTube allowlists (`isSafeCanonicalSourceUrl`) with bounded 3xx redirect validation to prevent SSRF.
  - Artwork downloads enforce exact/subdomain HTTPS `mzstatic.com` host validation, disable redirects, and stream with a 5 MB byte cutoff.
- **Android Hardening:**
  - `android:allowBackup="false"` and `data_extraction_rules.xml` prevent cloud backup and D2D transfer of local app state.
  - Legacy `WRITE_EXTERNAL_STORAGE` is not requested; `READ_EXTERNAL_STORAGE` is scoped to `maxSdkVersion="32"`.
  - Release builds support private keystore signing via `android/key.properties` or CI secrets (`MUSE_KEYSTORE_*`).
