# music-library-app

Brian's music library, served by Navidrome, with MediaMonkey 5 history carried over.

- **Files stay put:** `/mnt/storage/Music`. Navidrome mounts it read-only. Files + tags are the source of truth.
- **Server:** the `navidrome` service in `~/docker/docker-compose.yml`
  - LAN / Tailscale: `http://via-server:4533`
  - Proxy: a public HTTPS address through SWAG (see the SWAG config in `~/docker`)
  - Login: `NAVIDROME_USER` / `NAVIDROME_PASSWORD` in `~/docker/.env`
- **Clients:**
  - **Crate web** (`web/`): `http://via-server:4540`, the `crate` nginx service in `~/docker/docker-compose.yml`. Rebuild: `cd web && pnpm build` (the container serves `web/dist` live).
  - **Crate for Mac** (`mac/`): SwiftUI, built with Command Line Tools only (no Xcode) on the Mac mini: `rsync` `mac/` over, then `./build.sh --install`. Uses SDK 26.x because SDK 27 makes `@State` an Xcode-only macro.
  - **Crate for iPhone** (`ios/`): SwiftUI, iOS 26+. Needs full Xcode (the work MacBook has it; the Mac mini doesn't). Open `ios/Crate.xcodeproj`, pick your team under Signing, plug in the iPhone, Run. Shares `mac/Sources/Crate/Shared/` (API, library, theme) with the Mac app. Background play, lock screen + AirPods controls, AirPlay, crate-hub speakers, offline downloads, data saver on cellular. Simulator dev hooks (auto sign-in, open a page, play muted) are listed in `ios/Crate/CrateApp.swift`.
  - **crate-hub** (`hub/hub.py`): the `crate-hub` service (host network, port 4541, reached through the web app at `:4540/hub`). Runs the Google Cast speakers (each its own queue, streams from `http://192.168.4.100:4533`) and the Spotify account. Spotify token: `~/docker/crate-hub/spotify.json` (client `1ecf8588…`, redirect `http://127.0.0.1:8888/callback`). Self-check: `python3 hub/hub.py selftest`. Rebuild: `docker compose up -d --build crate-hub`.
  - Any other Subsonic app works too (play:Sub, Substreamer).
- **Design:** `.impeccable.md`. Both clients share the palette and layout.

## MediaMonkey migration

Source: `/mnt/storage/Backups/DJing/MediaMonkey5/MM5.DB` (May 2021, opened read-only).

```bash
python3 mm_migrate.py selftest
python3 mm_migrate.py playlists   # -> /mnt/storage/Music/Playlists/MediaMonkey (ND_PLAYLISTSPATH)
python3 mm_migrate.py annotate    # ratings + play history -> Navidrome, after its scan finishes. Safe to re-run.
```

What carries over:

| MediaMonkey | Navidrome |
|---|---|
| Static playlists + playlist folders | `.m3u8` files; folders live in the name (`Recently Added/2019/11 - November Tracks`), apps split on `/` |
| Monthly "New Tracks" auto-playlists | frozen `.m3u8` (Navidrome only knows when *it* saw a file) |
| Top 50 / Last 50 / Recently Added / genre auto-playlists | smart playlists (`.nsp`) |
| Ratings 0–100 | 1–5 stars (half stars round) |
| Play counts + `Played` log | scrobbles with the real dates |

Not carried over: "Needs Genre" auto-playlist (MM5 dropped its field names), and ~380 songs whose files are gone.
