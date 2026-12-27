Muse - Offline-First Music Studio (Windows Portable)
====================================================

Quick Start:
1. Extract this entire ZIP folder to any location (e.g. C:\Users\You\Apps\Muse).
2. Double-click muse.exe to launch.
   (Keep muse.exe alongside its .dll files and the data\ folder.)

Downloaded Music Location:
- Saved offline tracks live in C:\Users\<You>\Music.

Optional Wi-Fi LAN Sync & Wi-Fi Jam (Laptop <-> Phone):
- LAN Sync (TCP 47892): Open Import & Sync -> Device Sync -> Start sync server.
- Wi-Fi Jam (TCP 47893): Open Wi-Fi Jam -> Start Wi-Fi Jam so friends on the same
  Wi-Fi can vote and queue songs from any browser using the 6-digit PIN.
- When Windows Defender Firewall prompts on first start, allow access on
  "Private networks" only. Never allow ports 47892 or 47893 on public networks.

Optional Faster Desktop Downloads:
- Muse works out of the box with zero external dependencies.
- If you install yt-dlp (winget install yt-dlp.yt-dlp), Muse automatically
  detects and uses it for faster batch downloads.
