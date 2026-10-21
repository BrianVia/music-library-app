#!/usr/bin/env python3
"""MediaMonkey 5 -> Navidrome migration. Read-only on the MM backup and on the music files.

  python3 mm_migrate.py playlists   # write .m3u8 / .nsp files into Music/Playlists/MediaMonkey
  python3 mm_migrate.py annotate    # push ratings + play history into Navidrome (after its scan finishes)
  python3 mm_migrate.py dates       # give Navidrome real "date added" values (writes navidrome.db; back it up first)
  python3 mm_migrate.py selftest

Navidrome login comes from NAVIDROME_USER / NAVIDROME_PASSWORD (env, else ~/docker/.env).
"""
import hashlib
import json
import os
import re
import secrets
import sqlite3
import sys
import urllib.parse
import urllib.request
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from pathlib import Path

MM_DB = os.environ.get("MM_DB", "/mnt/storage/Backups/DJing/MediaMonkey5/MM5.DB")
MUSIC = Path(os.environ.get("MUSIC_DIR", "/mnt/storage/Music"))
PLAYLIST_DIR = MUSIC / "Playlists" / "MediaMonkey"  # must match ND_PLAYLISTSPATH in ~/docker/docker-compose.yml
ND_DB = os.environ.get("ND_DB", str(Path.home() / "docker/navidrome/navidrome.db"))
ND_URL = os.environ.get("NAVIDROME_URL", "http://localhost:4533")
FOLDER_SEP = "/"
OLE_EPOCH = datetime(1899, 12, 30, tzinfo=timezone.utc)

# MM auto-playlists whose rules are "living" (relative to today, or by genre) become Navidrome smart
# playlists. The rest (dated "new tracks this month" lists) are frozen from MM's own DateAdded,
# because Navidrome only knows when *it* first saw a file.
SMART = {
    "Favorites - Top 50": {"all": [{"gt": {"playcount": 0}}, {"inTheLast": {"lastplayed": 60}}],
                           "sort": "playcount", "order": "desc", "limit": 50},
    "Last 50 played": {"all": [{"gt": {"playcount": 0}}], "sort": "lastplayed", "order": "desc", "limit": 50},
    "Recently Added": {"all": [{"inTheLast": {"dateadded": 28}}], "sort": "dateadded", "order": "desc"},
    # MM5 lost the field name on these rules ("field": ""); the playlist names say what they were.
    "Progressive House": {"all": [{"contains": {"genre": "Progressive House"}}], "sort": "playcount", "order": "desc", "limit": 200},
    "Anthem House": {"all": [{"contains": {"genre": "Anthem House"}}], "sort": "playcount", "order": "desc", "limit": 200},
    "Tropical House": {"all": [{"contains": {"genre": "Tropical House"}}], "sort": "playcount", "order": "desc", "limit": 200},
    "Future Bass/Trap": {"any": [{"contains": {"genre": "Future Bass"}}, {"contains": {"genre": "Trap"}}],
                         "sort": "playcount", "order": "desc", "limit": 200},
}


def ole(v):
    """MM stores dates as OLE automation days since 1899-12-30."""
    return OLE_EPOCH + timedelta(days=float(v)) if v and float(v) > 0 else None


def stars(mm_rating):
    """MM rating 0-100 (-1 unrated, 0 = explicit zero) -> Navidrome 1-5 stars, None to leave unrated."""
    return max(1, min(5, round(mm_rating / 20))) if mm_rating and mm_rating > 0 else None


def mm_rel(song_path):
    """':\\Music\\Artist\\Album\\x.mp3' -> 'Artist/Album/x.mp3'. MM5 keeps the drive in Medias, not the path."""
    p = song_path.replace("\\", "/")
    m = re.match(r"^(?:[A-Za-z]?:)?/Music/(.+)$", p)
    return m.group(1) if m else None


def mm_date(s, end=False):
    """MM rule dates: '8/1/2015', or '8/2017' meaning the whole month."""
    parts = [int(x) for x in s.split("/")]
    if len(parts) == 2:
        parts = [parts[0], 1, parts[1]]
    d = datetime(parts[2], parts[0], parts[1], tzinfo=timezone.utc)
    return d + timedelta(days=1) if end else d


def frozen_members(rule, songs):
    """Evaluate the 'between' rules MM used for monthly lists. Unknown conditions are reported, not guessed."""
    keep, skipped = list(songs), []
    for c in rule["conditions"]["data"]:
        col = {"dateAdded": "added", "fileModified": "modified"}.get(c.get("field"))
        if c.get("operator") != "between" or not col:
            skipped.append(c)
            continue
        lo, hi = mm_date(c["value"]), mm_date(c.get("valueHi") or c["value"], end=True)
        keep = [s for s in keep if s[col] and lo <= s[col] < hi]
    return sorted(keep, key=lambda s: s["added"]), skipped


def open_mm():
    con = sqlite3.connect(f"file:{MM_DB}?mode=ro&immutable=1", uri=True)
    con.create_collation("IUNICODE", lambda a, b: (a.lower() > b.lower()) - (a.lower() < b.lower()))
    con.row_factory = sqlite3.Row
    return con


def library_index():
    """lower-case relative path -> real relative path, so MM's case-insensitive Windows paths resolve on Linux."""
    idx = {}
    for root, _, files in os.walk(MUSIC):
        for f in files:
            rel = os.path.relpath(os.path.join(root, f), MUSIC)
            idx[rel.lower()] = rel
    return idx


def load_songs(con, idx):
    songs, unresolved = {}, 0
    for r in con.execute("SELECT ID, SongPath, Artist, SongTitle, Rating, PlayCounter, DateAdded, "
                         "FileModified, LastTimePlayed FROM Songs"):
        rel = mm_rel(r["SongPath"] or "")
        rel = idx.get(rel.lower()) if rel else None
        unresolved += rel is None
        songs[r["ID"]] = {"id": r["ID"], "rel": rel, "artist": r["Artist"], "title": r["SongTitle"],
                          "rating": r["Rating"], "plays": r["PlayCounter"] or 0, "added": ole(r["DateAdded"]),
                          "modified": ole(r["FileModified"]), "last": ole(r["LastTimePlayed"])}
    print(f"MM songs: {len(songs)}  resolved to files: {len(songs) - unresolved}  missing: {unresolved}")
    return songs


def cmd_playlists():
    con = open_mm()
    songs = load_songs(con, library_index())
    pls = {r["IDPlaylist"]: dict(r) for r in con.execute(
        "SELECT IDPlaylist, PlaylistName, ParentPlaylist, IsAutoPlaylist, QueryDataJSON FROM Playlists")}
    members = defaultdict(list)
    for r in con.execute("SELECT IDPlaylist, IDSong FROM PlaylistSongs ORDER BY IDPlaylist, SongOrder"):
        members[r["IDPlaylist"]].append(r["IDSong"])

    def full_name(pid):
        names = []
        while pid in pls:
            names.append(" ".join(pls[pid]["PlaylistName"].split()))  # also folds MM's non-breaking spaces
            pid = pls[pid]["ParentPlaylist"]
        return list(reversed(names))

    PLAYLIST_DIR.mkdir(parents=True, exist_ok=True)
    used, report = set(), []
    for pid, pl in sorted(pls.items()):
        parts = full_name(pid)
        # Folders live in the playlist name ("Recently Added/2019/11 - November Tracks"); the apps split on "/".
        name = FOLDER_SEP.join(x.replace(FOLDER_SEP, "\u2215") for x in parts)
        fname = re.sub(r'[<>:"/\\|?*]', "_", " - ".join(parts))
        if fname.lower() in used:
            fname += f" ({pid})"
        if pl["IsAutoPlaylist"] and pl["PlaylistName"] in SMART:
            used.add(fname.lower())
            nsp = {"name": name, "comment": "Migrated from MediaMonkey auto-playlist", **SMART[pl["PlaylistName"]]}
            (PLAYLIST_DIR / f"{fname}.nsp").write_text(json.dumps(nsp, indent=2) + "\n")
            report.append(f"smart   {name}")
            continue
        if pl["IsAutoPlaylist"]:
            rule = json.loads(pl["QueryDataJSON"] or "{}")
            if not any(c.get("operator") == "between" for c in rule.get("conditions", {}).get("data", [])):
                report.append(f"SKIPPED {name}: no rule we can reproduce")
                continue
            picked, skipped = frozen_members(rule, songs.values())
            ids = [s["id"] for s in picked]
            if skipped:
                report.append(f"NOTE    {name}: ignored rule(s) {[(c.get('field'), c.get('operator'), c.get('value')) for c in skipped]}")
        else:
            ids = members.get(pid, [])
        tracks = [songs[i] for i in ids if i in songs and songs[i]["rel"]]
        if not tracks:
            continue  # folders and empty lists
        used.add(fname.lower())
        lines = ["#EXTM3U", f"#PLAYLIST:{name}"]
        for s in tracks:
            lines += [f"#EXTINF:-1,{s['artist']} - {s['title']}", "../../" + s["rel"]]
        (PLAYLIST_DIR / f"{fname}.m3u8").write_text("\n".join(lines) + "\n", encoding="utf-8")
        report.append(f"{'frozen' if pl['IsAutoPlaylist'] else 'static'}  {name}  ({len(tracks)}/{len(ids)} tracks)")
    print("\n".join(report))
    print(f"\nWrote {len(used)} playlists to {PLAYLIST_DIR}. Navidrome picks them up on its next scan.")


def nd_creds():
    user, pw = os.environ.get("NAVIDROME_USER"), os.environ.get("NAVIDROME_PASSWORD")
    if not (user and pw):
        env = dict(l.split("=", 1) for l in (Path.home() / "docker/.env").read_text().splitlines()
                   if "=" in l and not l.lstrip().startswith("#"))
        user, pw = env["NAVIDROME_USER"].strip(), env["NAVIDROME_PASSWORD"].strip()
    return user, pw


def subsonic(endpoint, user, pw, **params):
    salt = secrets.token_hex(6)
    q = {"u": user, "t": hashlib.md5((pw + salt).encode()).hexdigest(), "s": salt,
         "v": "1.16.1", "c": "mm-migrate", "f": "json", **params}
    with urllib.request.urlopen(f"{ND_URL}/rest/{endpoint}?{urllib.parse.urlencode(q)}", timeout=30) as r:
        body = json.load(r)["subsonic-response"]
    if body["status"] != "ok":
        raise RuntimeError(f"{endpoint}: {body.get('error')}")
    return body


def cmd_annotate():
    user, pw = nd_creds()
    subsonic("ping", user, pw)
    if subsonic("getScanStatus", user, pw)["scanStatus"]["scanning"]:
        sys.exit("Navidrome is still scanning. Run this again when it finishes.")

    nd = sqlite3.connect(f"file:{ND_DB}?mode=ro", uri=True)
    uid = nd.execute("SELECT id FROM user WHERE user_name=?", (user,)).fetchone()[0]
    nd_ids = {p.lower(): i for i, p in nd.execute("SELECT id, path FROM media_file WHERE missing=0")}
    # Idempotency: anything already played/rated in Navidrome is left alone, so re-runs never double-count.
    done = {i: (pc or 0, r or 0) for i, pc, r in nd.execute(
        "SELECT item_id, play_count, rating FROM annotation WHERE user_id=? AND item_type='media_file'", (uid,))}

    con = open_mm()
    songs = load_songs(con, library_index())
    history = defaultdict(list)
    for r in con.execute("SELECT IDSong, PlayDate FROM Played ORDER BY PlayDate"):
        if ole(r["PlayDate"]):
            history[r["IDSong"]].append(ole(r["PlayDate"]))

    rated = played = scrobbles = no_match = 0
    for s in songs.values():
        if not (stars(s["rating"]) or s["plays"]):
            continue
        nid = nd_ids.get((s["rel"] or "").lower())
        if not nid:
            no_match += 1
            continue
        pc, rt = done.get(nid, (0, 0))
        if stars(s["rating"]) and not rt:
            subsonic("setRating", user, pw, id=nid, rating=stars(s["rating"]))
            rated += 1
        if s["plays"] and not pc:
            # Real timestamps from MM's play log, padded at LastTimePlayed up to MM's PlayCounter.
            times = history[s["id"]][: s["plays"]]
            filler = s["last"] or (times[-1] if times else None) or s["added"]
            times = sorted(times + [filler] * (s["plays"] - len(times)))
            for t in times:
                subsonic("scrobble", user, pw, id=nid, submission="true", time=int(t.timestamp() * 1000))
            played += 1
            scrobbles += len(times)
            if played % 250 == 0:
                print(f"  ...{played} songs, {scrobbles} plays")
    print(f"Ratings set: {rated}  songs with plays: {played}  plays sent: {scrobbles}  "
          f"rated/played but not in Navidrome: {no_match}")


FIRST_SCAN = "2026-10-15"  # the day Navidrome first scanned the library; every song then got this as "added"


def nd_stamp(d):
    """Navidrome's timestamp text. All UTC, so these strings sort as dates."""
    return d.astimezone(timezone.utc).strftime("%Y-%m-%d %H:%M:%S+00:00")


def added_date(mm_added, birth, mtime):
    """MediaMonkey's DateAdded when it knew the song, else the older file date (copy time vs. modified time)."""
    if mm_added:
        return nd_stamp(mm_added)
    dates = [d for d in (birth, mtime) if d and d >= "2000"]
    return min(dates) if dates else None


def cmd_dates():
    """Albums take their oldest song's date. Only song rows still stamped with FIRST_SCAN change, so songs added later keep Navidrome's real date and
    re-runs are no-ops. Navidrome keeps created_at across rescans, so this sticks."""
    mm = {s["rel"].lower(): s["added"] for s in load_songs(open_mm(), library_index()).values() if s["rel"]}
    nd = sqlite3.connect(ND_DB, timeout=30)
    rows = nd.execute("SELECT id, path, birth_time, updated_at FROM media_file WHERE substr(created_at, 1, 10) = ?",
                      (FIRST_SCAN,)).fetchall()
    fixes = [(d, i) for i, path, birth, mtime in rows if (d := added_date(mm.get(path.lower()), birth, mtime))]
    with nd:
        nd.executemany("UPDATE media_file SET created_at = ? WHERE id = ?", fixes)
        albums = nd.execute("""UPDATE album SET created_at = (SELECT min(created_at) FROM media_file m WHERE m.album_id = album.id)
                               WHERE created_at > (SELECT min(created_at) FROM media_file m WHERE m.album_id = album.id)""").rowcount
    from_mm = sum(1 for _, path, *_ in rows if mm.get(path.lower()))
    print(f"Songs re-dated: {len(fixes)} of {len(rows)} (from MediaMonkey: {from_mm}, from file dates: {len(fixes) - from_mm})  albums: {albums}")


def cmd_selftest():
    assert ole(40366.5).date().isoformat() == "2010-07-07"
    assert ole(0) is None and ole(None) is None
    assert [stars(x) for x in (-1, 0, 5, 20, 50, 63, 89, 100)] == [None, None, 1, 1, 2, 3, 4, 5]
    assert mm_rel(r":\Music\A\B\c.mp3") == "A/B/c.mp3" == mm_rel(r"Z:\Music\A\B\c.mp3")
    assert mm_rel(r":\Users\x.mp3") is None
    s = lambda i, y, m, d: {"id": i, "added": datetime(y, m, d, 12, tzinfo=timezone.utc), "modified": None}
    rows = [s(1, 2017, 7, 31), s(2, 2017, 8, 1), s(3, 2017, 8, 31), s(4, 2017, 9, 1)]
    rule = {"conditions": {"data": [{"field": "dateAdded", "operator": "between", "value": "8/2017", "valueHi": "8/31/2017"},
                                    {"field": "", "operator": "=", "value": "13"}]}}
    got, skipped = frozen_members(rule, rows)
    assert [x["id"] for x in got] == [2, 3] and len(skipped) == 1
    assert nd_stamp(datetime(2015, 3, 4, 5, 6, 7, tzinfo=timezone.utc)) == "2015-03-04 05:06:07+00:00"
    assert added_date(datetime(2015, 3, 4, tzinfo=timezone.utc), "2024-12-12 1", "2019-01-01 1") == "2015-03-04 00:00:00+00:00"
    assert added_date(None, "2024-12-12 1", "2019-01-01 1") == "2019-01-01 1"
    assert added_date(None, "2024-12-12 1", "1980-01-01 1") == "2024-12-12 1" and added_date(None, None, None) is None
    print("selftest ok")


if __name__ == "__main__":
    cmds = {"playlists": cmd_playlists, "annotate": cmd_annotate, "dates": cmd_dates, "selftest": cmd_selftest}
    if len(sys.argv) != 2 or sys.argv[1] not in cmds:
        sys.exit(__doc__)
    cmds[sys.argv[1]]()
