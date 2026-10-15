# music-library-app

Brian's music library, served by Navidrome, with MediaMonkey 5 history carried over.

- **Files stay put:** `/mnt/storage/Music`. Navidrome mounts it read-only. Files + tags are the source of truth.
- **Server:** the `navidrome` service in `~/docker/docker-compose.yml`
  - LAN / Tailscale: `http://via-server:4533`
  - Proxy: a public HTTPS address through SWAG (see the SWAG config in `~/docker`)
  - Login: `NAVIDROME_USER` / `NAVIDROME_PASSWORD` in `~/docker/.env`
- **Clients:** any Subsonic app. Mac: Feishin. iPhone: play:Sub or Substreamer.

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
