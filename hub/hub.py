#!/usr/bin/env python3
"""crate-hub: the server half of Crate's zones.

Owns every speaker the server drives (Google Cast devices on the LAN, each with its own queue) and
the Spotify account (one refresh token, used to browse and to drive Spotify Connect devices).
Crate clients (web + Mac) are adapters: they render /hub/zones and send commands; local playback
(this browser / this Mac / AirPods) stays inside the client.

Auth: every request carries the caller's Subsonic u/t/s, checked against Navidrome.
Run: python hub.py            (serve)       python hub.py selftest
"""
import hashlib, json, os, re, secrets, sys, threading, time, urllib.error, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ND = os.environ.get("ND_URL", "http://127.0.0.1:4533")  # how the hub reaches Navidrome
ND_LAN = os.environ.get("ND_LAN_URL", ND)                # how the speakers reach Navidrome
USER, PW = os.environ.get("NAVIDROME_USER", ""), os.environ.get("NAVIDROME_PASSWORD", "")
SPOTIFY_FILE = os.environ.get("SPOTIFY_FILE", "/data/spotify.json")
PORT = int(os.environ.get("PORT", "4541"))


# ---- Navidrome ------------------------------------------------------------------------------------
def nd_auth():
    s = secrets.token_hex(6)
    return {"u": USER, "t": hashlib.md5((PW + s).encode()).hexdigest(), "s": s, "v": "1.16.1", "c": "crate-hub", "f": "json"}

def nd_url(base, endpoint, **p):
    return f"{base}/rest/{endpoint}?{urllib.parse.urlencode({**nd_auth(), **p})}"

def nd(endpoint, **p):
    r = json.load(urllib.request.urlopen(nd_url(ND, endpoint, **p), timeout=10))["subsonic-response"]
    if r["status"] != "ok": raise RuntimeError(r.get("error", {}).get("message", endpoint))
    return r

_good, _good_lock = {}, threading.Lock()
def authorized(q):
    """The caller's own Subsonic credentials must work on Navidrome. Cached 10 min."""
    key = (q.get("u", ""), q.get("t", ""), q.get("s", ""))
    if not all(key): return False
    with _good_lock:
        if _good.get(key, 0) > time.time(): return True
    try:
        url = f"{ND}/rest/ping?" + urllib.parse.urlencode({"u": key[0], "t": key[1], "s": key[2], "v": "1.16.1", "c": "crate-hub", "f": "json"})
        ok = json.load(urllib.request.urlopen(url, timeout=5))["subsonic-response"]["status"] == "ok"
    except Exception:
        return False
    if ok:
        with _good_lock: _good[key] = time.time() + 600
    return ok


# ---- quality: what the file is, and what reaches the speaker ---------------------------------------
# Google Cast plays these as-is. Anything else (ALAC m4a, AIFF) is converted to FLAC, so it stays lossless.
CAST_NATIVE = {"mp3": "audio/mpeg", "flac": "audio/flac", "wav": "audio/wav", "aac": "audio/aac", "ogg": "audio/ogg", "opus": "audio/ogg"}

def lossless(s):
    suf = (s.get("suffix") or "").lower()
    # m4a is either AAC (lossy, ~256 kbps) or ALAC (lossless, ~1000+ kbps); Navidrome doesn't expose the codec.
    return suf in {"flac", "wav", "aif", "aiff"} or (suf in {"m4a", "alac"} and (s.get("bitRate") or 0) > 500)

def source_label(s):
    suf = (s.get("suffix") or "?").upper()
    if lossless(s) and s.get("bitDepth") and s.get("samplingRate"):
        return f"{suf} {s['bitDepth']}-bit / {s['samplingRate'] / 1000:g} kHz"
    return f"{suf} {s['bitRate']} kbps" if s.get("bitRate") else suf

def cast_stream(s):
    """(format param for Navidrome, mime, quality dict) for sending song s to a Cast speaker."""
    suf, ll = (s.get("suffix") or "").lower(), lossless(s)
    mime = CAST_NATIVE.get(suf) or ("audio/mp4" if suf == "m4a" and not ll else None)
    if mime:
        return "raw", mime, {"source": source_label(s), "stream": "Original file", "lossless": ll, "untouched": True}
    # Navidrome's own decision engine would pick lossy Opus for "no compatible profile"; asking for FLAC keeps it lossless.
    return "flac", "audio/flac", {"source": source_label(s), "stream": "Converted to FLAC (lossless)", "lossless": ll, "untouched": False}


# ---- Spotify --------------------------------------------------------------------------------------
class Spotify:
    def __init__(self, path):
        self.path, self.token, self.expires, self.lock = path, None, 0, threading.Lock()
        self._cache = {}

    @property
    def linked(self): return os.path.exists(self.path)

    def _access(self):
        with self.lock:
            if self.token and time.time() < self.expires - 60: return self.token
            c = json.load(open(self.path))
            body = urllib.parse.urlencode({"grant_type": "refresh_token", "refresh_token": c["refresh_token"], "client_id": c["client_id"]}).encode()
            t = json.load(urllib.request.urlopen(urllib.request.Request("https://accounts.spotify.com/api/token", data=body), timeout=10))
            if t.get("refresh_token") and t["refresh_token"] != c["refresh_token"]:  # Spotify rotates it; losing it = re-login
                c["refresh_token"] = t["refresh_token"]
                tmp = self.path + ".tmp"
                fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
                os.write(fd, json.dumps(c).encode()); os.close(fd); os.replace(tmp, self.path)
            self.token, self.expires = t["access_token"], time.time() + t["expires_in"]
            return self.token

    def call(self, method, path, body=None, **q):
        url = "https://api.spotify.com/v1" + path + ("?" + urllib.parse.urlencode(q) if q else "")
        req = urllib.request.Request(url, method=method, data=json.dumps(body).encode() if body is not None else None,
                                     headers={"Authorization": "Bearer " + self._access(), "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                data = r.read()
        except urllib.error.HTTPError as e:
            try: msg = json.load(e)["error"]["message"]
            except Exception: msg = str(e)
            raise RuntimeError(f"Spotify: {msg}")
        return json.loads(data) if data else None

    def cached(self, key, ttl, fn):
        hit = self._cache.get(key)
        if hit and hit[0] > time.time(): return hit[1]
        v = fn(); self._cache[key] = (time.time() + ttl, v)
        return v

    def forget(self): self._cache.clear()

    def all_pages(self, path, **q):
        out, page = [], self.call("GET", path, limit=50, **q)
        while page:
            out += page["items"]
            page = self.call("GET", page["next"].split("/v1", 1)[1]) if page.get("next") else None
        return out

    def player(self):
        """Devices + whatever is playing, cached briefly because every client polls."""
        def load():
            devices = self.call("GET", "/me/player/devices")["devices"]
            state = self.call("GET", "/me/player")
            return devices, state
        return self.cached("player", 1.5, load)

def sp_track(t):
    if not t: return None
    imgs = (t.get("album") or {}).get("images") or []
    return {"id": t["uri"], "title": t["name"], "artist": ", ".join(a["name"] for a in t.get("artists", [])),
            "album": (t.get("album") or {}).get("name", ""), "duration": round(t.get("duration_ms", 0) / 1000),
            "image": imgs[-2]["url"] if len(imgs) > 1 else (imgs[0]["url"] if imgs else None)}

def sp_playlist(p):
    imgs = p.get("images") or []
    return {"id": p["id"], "uri": p["uri"], "name": p["name"], "image": imgs[0]["url"] if imgs else None,
            "count": (p.get("items") or p.get("tracks") or {}).get("total", 0), "owner": (p.get("owner") or {}).get("display_name")}

SPOTIFY_QUALITY = {"source": "Spotify", "stream": "Streamed by Spotify (Ogg Vorbis, up to 320 kbps)", "lossless": False, "untouched": False}


# ---- Cast zones -----------------------------------------------------------------------------------
DEFAULT_RECEIVER = "CC1AD845"

class CastZone:
    """One Google Cast speaker with its own Crate queue."""
    def __init__(self, uuid, cast, info):
        self.uuid, self.cast, self.info = uuid, cast, info
        self.queue, self.index, self.url, self.counted = [], -1, None, False
        self.lock = threading.RLock()
        cast.media_controller.register_status_listener(self)

    @property
    def mc(self): return self.cast.media_controller
    @property
    def current(self): return self.queue[self.index] if 0 <= self.index < len(self.queue) else None
    @property
    def ours(self):  # is the speaker still playing what we sent it?
        return self.url is not None and (self.cast.app_id in (None, DEFAULT_RECEIVER))

    def play(self, songs, start=0):
        with self.lock:
            self.queue = [s for s in songs if s.get("id")]
            self._load(max(0, min(start, len(self.queue) - 1)))

    def _load(self, i):
        s = self.queue[i]
        fmt, mime, _ = cast_stream(s)
        self.index, self.counted = i, False
        self.url = nd_url(ND_LAN, "stream", id=s["id"], format=fmt)
        cover = nd_url(ND_LAN, "getCoverArt", id=s.get("coverArt") or s["id"], size=600)
        self.mc.play_media(self.url, mime, title=s.get("title"), thumb=cover, stream_type="BUFFERED",
                           metadata={"metadataType": 3, "title": s.get("title"), "artist": s.get("artist"),
                                     "albumName": s.get("album"), "images": [{"url": cover}]})
        threading.Thread(target=lambda: _try(nd, "scrobble", id=s["id"], submission="false"), daemon=True).start()

    def add(self, songs, next_up=False):
        with self.lock:
            if not self.queue or self.index < 0: return self.play(songs)
            at = self.index + 1 if next_up else len(self.queue)
            self.queue[at:at] = [s for s in songs if s.get("id")]

    def remove(self, i):
        with self.lock:
            if i == self.index or not 0 <= i < len(self.queue): return
            del self.queue[i]
            if i < self.index: self.index -= 1

    def next(self, auto=False):
        with self.lock:
            if self.index + 1 < len(self.queue): self._load(self.index + 1)
            elif not auto: self.mc.stop()

    def prev(self):
        with self.lock:
            if (self.mc.status.adjusted_current_time or 0) > 3 or self.index <= 0: self.mc.seek(0)
            else: self._load(self.index - 1)

    def toggle(self):
        if self.mc.status.player_state == "PLAYING": self.mc.pause()
        elif self.ours and self.mc.status.player_state in ("PAUSED", "BUFFERING"): self.mc.play()
        elif self.current:
            with self.lock: self._load(self.index)

    # pychromecast calls these from its socket thread
    def new_media_status(self, st):
        # Advance only when *our* current file finished, once.
        if st.player_state == "IDLE" and st.idle_reason == "FINISHED" and self.url and st.content_id == self.url:
            self.url = None
            threading.Thread(target=self.next, kwargs={"auto": True}, daemon=True).start()
    def load_media_failed(self, item, code): print(f"[{self.name}] load failed {code}", flush=True)

    def tick(self):
        """Count a play after half the track or 4 minutes, like Last.fm and the clients do."""
        s, st = self.current, self.mc.status
        if not s or self.counted or not self.ours or st.player_state != "PLAYING": return
        t, dur = st.adjusted_current_time or 0, s.get("duration") or st.duration or 0
        if dur and t > min(240, dur / 2):
            self.counted = True
            if not _try(nd, "scrobble", id=s["id"], submission="true"): self.counted = False

    @property
    def name(self): return self.info().friendly_name

    def state(self, spotify_dev=None, spotify_state=None):
        cs, st = self.cast.status, self.mc.status
        z = {"id": self.uuid, "name": self.name, "kind": "cast", "model": self.info().model_name,
             "volume": round(cs.volume_level, 3) if cs else None, "spotifyId": spotify_dev["id"] if spotify_dev else None}
        if self.ours and self.current:
            s = self.current
            z.update(source="library", playing=st.player_state in ("PLAYING", "BUFFERING"), time=st.adjusted_current_time or 0,
                     duration=s.get("duration") or st.duration or 0, now=s, queue=self.queue, index=self.index,
                     quality={**cast_stream(s)[2], "output": self.name})
        elif spotify_state and spotify_dev and spotify_state.get("device", {}).get("id") == spotify_dev["id"]:
            z.update(spotify_view(spotify_state), quality={**SPOTIFY_QUALITY, "output": self.name})
        elif cs and cs.app_id and cs.app_id != DEFAULT_RECEIVER and not (cs.display_name or "").lower().startswith("backdrop"):
            z.update(source="other", playing=st.player_state == "PLAYING", now={"title": cs.display_name or "Another app", "artist": st.artist or st.title or ""},
                     time=st.adjusted_current_time or 0, duration=st.duration or 0)
        else:
            z.update(source=None, playing=False, now=self.current, queue=self.queue, index=self.index, time=0, duration=0)
        return z

def spotify_view(state):
    track = sp_track(state.get("item"))
    return {"source": "spotify", "playing": state.get("is_playing", False), "time": (state.get("progress_ms") or 0) / 1000,
            "duration": track["duration"] if track else 0, "now": track,
            "context": (state.get("context") or {}).get("uri")}

def _try(fn, *a, **k):
    try: fn(*a, **k); return True
    except Exception as e: print("warn:", e, flush=True); return False


class Hub:
    def __init__(self):
        import pychromecast, zeroconf
        self.zones, self.lock = {}, threading.Lock()
        self.spotify = Spotify(SPOTIFY_FILE)
        self.zconf = zeroconf.Zeroconf()
        self.browser = pychromecast.CastBrowser(pychromecast.SimpleCastListener(add_callback=self._found), self.zconf)
        self.browser.start_discovery()
        threading.Thread(target=self._ticker, daemon=True).start()

    def _found(self, uuid, _service):
        import pychromecast
        info = self.browser.devices[uuid]
        with self.lock:
            if str(uuid) in self.zones: return
            cast = pychromecast.get_chromecast_from_cast_info(info, self.zconf)
            cast.start()
            self.zones[str(uuid)] = CastZone(str(uuid), cast, lambda: self.browser.devices.get(uuid, info))
        print(f"found {info.friendly_name} ({info.model_name})", flush=True)

    def _ticker(self):
        while True:
            for z in list(self.zones.values()): _try(z.tick)
            time.sleep(1)

    def spotify_player(self):
        if not self.spotify.linked: return [], None
        try: return self.spotify.player()
        except Exception as e: print("spotify:", e, flush=True); return [], None

    def list(self):
        devices, state = self.spotify_player()
        by_name = {d["name"].lower(): d for d in devices}
        out, cast_names = [], set()
        for z in sorted(self.zones.values(), key=lambda z: z.name):
            if not z.cast.socket_client.is_connected: continue
            cast_names.add(z.name.lower())
            out.append(z.state(by_name.get(z.name.lower()), state))
        for d in devices:  # Spotify Connect devices that aren't one of our Cast speakers (Macs, phones, …)
            if d["name"].lower() in cast_names or d.get("is_restricted"): continue
            z = {"id": "sp:" + d["id"], "name": d["name"], "kind": "spotify", "model": d["type"], "volume": (d.get("volume_percent") or 0) / 100,
                 "spotifyId": d["id"], "source": None, "playing": False, "time": 0, "duration": 0, "now": None}
            if state and (state.get("device") or {}).get("id") == d["id"]:
                z.update(spotify_view(state), quality={**SPOTIFY_QUALITY, "output": d["name"]})
            out.append(z)
        return {"zones": out, "spotify": self.spotify.linked}

    def _spotify_device(self, zid):
        if zid.startswith("sp:"): return zid[3:]
        z = self.zones.get(zid)
        devices, _ = self.spotify_player()
        d = next((d for d in devices if z and d["name"].lower() == z.name.lower()), None)
        if not d:
            raise RuntimeError(f"Spotify can't see {z.name if z else 'that speaker'} yet. Play anything from Spotify on it once (phone → Connect to a device), then try again.")
        return d["id"]

    def _spotify_active(self, zid):
        """True when this zone is currently a Spotify device that's playing/paused — controls go to Spotify."""
        if zid.startswith("sp:"): return True
        z = self.zones.get(zid)
        return bool(z) and not z.ours and z.cast.app_id not in (None, DEFAULT_RECEIVER)

    def command(self, zid, cmd, body):
        sp = self.spotify
        if cmd == "play" and body.get("spotify"):
            dev, b = self._spotify_device(zid), body["spotify"]
            payload = {"context_uri": b["context"], "offset": {"position": b.get("offset", 0)}} if b.get("context") else {"uris": b["uris"][:500], "offset": {"position": b.get("offset", 0)}}
            z = self.zones.get(zid)
            if z: z.url = None  # the speaker is Spotify's now
            sp.call("PUT", "/me/player/play", payload, device_id=dev); sp.forget(); return
        z = self.zones.get(zid)
        if cmd == "play":
            if not z: raise RuntimeError("Your own library can only go to a Cast speaker (or this device).")
            z.play(body.get("songs", []), int(body.get("start", 0))); return
        if self._spotify_active(zid) and sp.linked:
            dev = self._spotify_device(zid)
            _, state = self.spotify_player()
            if cmd == "toggle": sp.call("PUT", "/me/player/" + ("pause" if state and state.get("is_playing") else "play"), device_id=dev)
            elif cmd == "next": sp.call("POST", "/me/player/next", device_id=dev)
            elif cmd == "prev": sp.call("POST", "/me/player/previous", device_id=dev)
            elif cmd == "seek": sp.call("PUT", "/me/player/seek", position_ms=int(float(body["t"]) * 1000), device_id=dev)
            elif cmd == "volume" and zid.startswith("sp:"): sp.call("PUT", "/me/player/volume", volume_percent=round(float(body["v"]) * 100), device_id=dev)
            elif cmd == "volume": z.cast.set_volume(float(body["v"]))
            elif cmd == "stop": sp.call("PUT", "/me/player/pause", device_id=dev)
            sp.forget(); return
        if not z: raise RuntimeError("Unknown zone")
        if cmd == "toggle": z.toggle()
        elif cmd == "next": z.next()
        elif cmd == "prev": z.prev()
        elif cmd == "seek": z.mc.seek(float(body["t"]))
        elif cmd == "volume": z.cast.set_volume(max(0.0, min(1.0, float(body["v"]))))
        elif cmd == "stop": z.url = None; z.cast.quit_app()
        elif cmd == "jump": z.play(z.queue, int(body["index"]))
        elif cmd == "add": z.add(body.get("songs", []), bool(body.get("next")))
        elif cmd == "remove": z.remove(int(body["index"]))
        else: raise RuntimeError("Unknown command")


# ---- HTTP adapter ---------------------------------------------------------------------------------
HUB = None

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def _send(self, code, obj):
        data = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers(); self.wfile.write(data)

    def _route(self, method):
        u = urllib.parse.urlparse(self.path)
        q = dict(urllib.parse.parse_qsl(u.query))
        if not authorized(q): return self._send(401, {"error": "Sign in to Crate first"})
        path = re.sub(r"^/hub", "", u.path).rstrip("/")
        body = {}
        if method == "POST":
            n = int(self.headers.get("Content-Length") or 0)
            body = json.loads(self.rfile.read(n) or b"{}") if n else {}
        sp = HUB.spotify
        try:
            if method == "GET" and path == "/zones": return self._send(200, HUB.list())
            if method == "POST" and (m := re.fullmatch(r"/zones/([^/]+)/(\w+)", path)):
                HUB.command(urllib.parse.unquote(m[1]), m[2], body); return self._send(200, {"ok": True})
            if not sp.linked: return self._send(404, {"error": "Spotify isn't connected on the server"})
            if path == "/spotify/playlists":
                return self._send(200, sp.cached("playlists", 300, lambda: [sp_playlist(p) for p in sp.all_pages("/me/playlists") if p]))
            if m := re.fullmatch(r"/spotify/playlist/(\w+)", path):
                def load():
                    p = sp.call("GET", f"/playlists/{m[1]}", fields="id,uri,name,images,owner(display_name),description")
                    items = sp.all_pages(f"/playlists/{m[1]}/items")
                    return {**sp_playlist({**p, "tracks": {"total": len(items)}}), "description": p.get("description"),
                            "tracks": [t for t in (sp_track(i.get("track") or i.get("item")) for i in items) if t]}
                return self._send(200, sp.cached("pl:" + m[1], 120, load))
            if path == "/spotify/liked":
                return self._send(200, sp.cached("liked", 120, lambda: {"id": "liked", "name": "Liked Songs", "tracks": [sp_track(i["track"]) for i in sp.all_pages("/me/tracks")]}))
            if path == "/spotify/search" and q.get("q"):
                r = sp.call("GET", "/search", q=q["q"], type="track,playlist", limit=20)
                return self._send(200, {"tracks": [sp_track(t) for t in r.get("tracks", {}).get("items", []) if t],
                                        "playlists": [sp_playlist(p) for p in r.get("playlists", {}).get("items", []) if p]})
            return self._send(404, {"error": "Not found"})
        except Exception as e:
            return self._send(400, {"error": str(e)})

    def do_GET(self): self._route("GET")
    def do_POST(self): self._route("POST")


def selftest():
    fmt, mime, q = cast_stream({"suffix": "flac", "bitDepth": 24, "samplingRate": 88200, "bitRate": 2822})
    assert (fmt, mime, q["untouched"], q["lossless"]) == ("raw", "audio/flac", True, True) and q["source"] == "FLAC 24-bit / 88.2 kHz", q
    fmt, mime, q = cast_stream({"suffix": "m4a", "bitDepth": 24, "samplingRate": 48000, "bitRate": 2304})  # ALAC
    assert (fmt, q["untouched"], q["lossless"]) == ("flac", False, True), q
    fmt, mime, q = cast_stream({"suffix": "m4a", "bitDepth": 16, "bitRate": 256})  # AAC
    assert (fmt, mime, q["lossless"], q["source"]) == ("raw", "audio/mp4", False, "M4A 256 kbps"), q
    assert cast_stream({"suffix": "mp3", "bitRate": 320})[2]["source"] == "MP3 320 kbps"
    t = sp_track({"uri": "spotify:track:x", "name": "A", "artists": [{"name": "B"}, {"name": "C"}], "duration_ms": 61500, "album": {"name": "D", "images": []}})
    assert t == {"id": "spotify:track:x", "title": "A", "artist": "B, C", "album": "D", "duration": 62, "image": None}, t
    assert sp_playlist({"id": "1", "uri": "u", "name": "n", "items": {"total": 3}})["count"] == 3
    print("selftest ok")


if __name__ == "__main__":
    if sys.argv[1:] == ["selftest"]: selftest(); sys.exit()
    HUB = Hub()
    print(f"crate-hub on :{PORT}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
