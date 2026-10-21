// Navidrome over the Subsonic API. Login uses Navidrome's /auth/login once to get a Subsonic token,
// so the password itself is never stored.

export type Song = {
  id: string; title: string; artist: string; artistId?: string; album: string; albumId: string
  track?: number; discNumber?: number; year?: number; genre?: string; duration: number; bitRate?: number
  suffix?: string; coverArt?: string; bpm?: number; userRating?: number; playCount?: number; played?: string
  created?: string; comment?: string; samplingRate?: number; bitDepth?: number
}
export type Album = {
  id: string; name: string; artist: string; artistId?: string; year?: number; genre?: string
  coverArt?: string; songCount: number; duration: number; playCount?: number; created?: string; song?: Song[]
}
export type Artist = { id: string; name: string; albumCount: number; coverArt?: string; artistImageUrl?: string }
export type Playlist = {
  id: string; name: string; songCount: number; duration: number; comment?: string; coverArt?: string
  readonly?: boolean; entry?: Song[]
}

type Session = { user: string; salt: string; token: string }
const KEY = 'crate.session'

export function session(): Session | null {
  try { return JSON.parse(localStorage.getItem(KEY) || 'null') } catch { return null }
}

export async function login(username: string, password: string) {
  const r = await fetch('/auth/login', {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ username, password }),
  })
  if (!r.ok) throw new Error(r.status === 401 ? 'Wrong username or password' : `Server said ${r.status}`)
  const a = await r.json()
  const s: Session = { user: a.username, salt: a.subsonicSalt, token: a.subsonicToken }
  localStorage.setItem(KEY, JSON.stringify(s))
  return s
}

export function logout() { localStorage.removeItem(KEY); location.hash = ''; location.reload() }

function params(extra: Record<string, string | number | undefined> = {}) {
  const s = session()
  if (!s) throw new Error('Not signed in')
  const p = new URLSearchParams({ u: s.user, t: s.token, s: s.salt, v: '1.16.1', c: 'crate', f: 'json' })
  for (const [k, v] of Object.entries(extra)) if (v !== undefined) p.set(k, String(v))
  return p
}

export async function call<T = any>(endpoint: string, extra?: Record<string, string | number | undefined>): Promise<T> {
  const r = await fetch(`/rest/${endpoint}?${params(extra)}`)
  const body = (await r.json())['subsonic-response']
  if (body.status !== 'ok') {
    if (body.error?.code === 40) logout()
    throw new Error(body.error?.message || endpoint)
  }
  return body
}

export const streamUrl = (s: Song) => `/rest/stream?${params({ id: s.id, format: browserStream(s).format })}`
export const coverUrl = (id: string | undefined, size = 300) => (id ? `/rest/getCoverArt?${params({ id, size })}` : '')

// ---- crate-hub: speakers (zones) + Spotify, same origin under /hub ------------------------------------
async function hubFetch<T>(path: string, body?: unknown): Promise<T> {
  const r = await fetch(`/hub${path}${path.includes('?') ? '&' : '?'}${params()}`, body === undefined ? undefined
    : { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
  const j = await r.json().catch(() => ({ error: `Hub said ${r.status}` }))
  if (!r.ok) throw new Error(j.error || `Hub said ${r.status}`)
  return j
}
export const hubGet = <T = any>(path: string) => hubFetch<T>(path)
export const hubPost = (path: string, body: unknown = {}) => hubFetch(path, body)

export type SpPlaylist = { id: string; uri: string; name: string; image?: string; count: number; owner?: string; description?: string }
export type SpTrack = { id: string; title: string; artist: string; album: string; duration: number; image?: string }
export const spotifyPlaylists = () => cached('sp:lists', () => hubGet<SpPlaylist[]>('/spotify/playlists'))
export const spotifyPlaylist = (id: string) => cached(`sp:${id}`, () =>
  hubGet<SpPlaylist & { tracks: SpTrack[] }>(id === 'liked' ? '/spotify/liked' : `/spotify/playlist/${id}`))

// ---- quality: what the file is, and what reaches your ears (same rules as hub/hub.py) ------------------
export type Quality = { source: string; stream: string; lossless: boolean; untouched: boolean; output?: string }
export function lossless(s: Song) {
  const suf = (s.suffix ?? '').toLowerCase()
  // m4a is AAC (lossy, ~256 kbps) or ALAC (lossless, 1000+ kbps); Navidrome doesn't expose the codec.
  return ['flac', 'wav', 'aif', 'aiff'].includes(suf) || (['m4a', 'alac'].includes(suf) && (s.bitRate ?? 0) > 500)
}
export function sourceLabel(s: Song) {
  const suf = (s.suffix ?? '?').toUpperCase()
  if (lossless(s) && s.bitDepth && s.samplingRate) return `${suf} ${s.bitDepth}-bit / ${s.samplingRate / 1000} kHz`
  return s.bitRate ? `${suf} ${s.bitRate} kbps` : suf
}
/** Browsers play everything as-is except AIFF and ALAC; those become FLAC so they stay lossless. */
export function browserStream(s: Song): { format: string; quality: Quality } {
  const suf = (s.suffix ?? '').toLowerCase(), ll = lossless(s)
  const convert = suf === 'aif' || suf === 'aiff' || (suf === 'm4a' && ll)
  return { format: convert ? 'flac' : 'raw', quality: { source: sourceLabel(s), stream: convert ? 'Converted to FLAC (lossless)' : 'Original file', lossless: ll, untouched: !convert, output: 'This browser' } }
}

// ---- cached reads -------------------------------------------------------------------------------
const cache = new Map<string, Promise<any>>()
export function cached<T>(key: string, load: () => Promise<T>): Promise<T> {
  if (!cache.has(key)) cache.set(key, load().catch(e => { cache.delete(key); throw e }))
  return cache.get(key)!
}
export const invalidate = (prefix: string) => { for (const k of cache.keys()) if (k.startsWith(prefix)) cache.delete(k) }

async function pages<T>(fetchPage: (offset: number) => Promise<T[]>, size: number): Promise<T[]> {
  const out: T[] = []
  for (let offset = 0; ; offset += size * 4) {
    const batch = await Promise.all([0, 1, 2, 3].map(i => fetchPage(offset + i * size)))
    for (const b of batch) out.push(...b)
    if (batch.some(b => b.length < size)) return out
  }
}

export const allSongs = () => cached('songs', () => pages<Song>(async offset =>
  (await call('search3', { query: '', songCount: 500, songOffset: offset, artistCount: 0, albumCount: 0 }))
    .searchResult3.song ?? [], 500))

export const allAlbums = () => cached('albums', () => pages<Album>(async offset =>
  (await call('getAlbumList2', { type: 'alphabeticalByName', size: 500, offset })).albumList2.album ?? [], 500))

export const albumList = (type: string, size = 24) =>
  cached(`list:${type}`, async () => (await call('getAlbumList2', { type, size })).albumList2.album as Album[] ?? [])

export const album = (id: string) => cached(`album:${id}`, async () => (await call('getAlbum', { id })).album as Album)

export const artists = () => cached('artists', async () =>
  ((await call('getArtists')).artists.index ?? []).flatMap((i: any) => i.artist) as Artist[])

export const artist = (id: string) => cached(`artist:${id}`, async () => {
  const [a, info] = await Promise.all([call('getArtist', { id }), call('getArtistInfo2', { id }).catch(() => null)])
  return { ...(a.artist as Artist & { album: Album[] }), info: info?.artistInfo2 as { biography?: string; largeImageUrl?: string } | undefined }
})

export const playlists = () => cached('playlists', async () => (await call('getPlaylists')).playlists.playlist as Playlist[] ?? [])
export const playlist = (id: string) => id === RECENT ? recentlyAdded()
  : cached(`playlist:${id}`, async () => (await call('getPlaylist', { id })).playlist as Playlist)

/** Built-in "Recently Added": every song, newest first. `created` is the real date added (see mm_migrate.py dates). */
export const RECENT = 'recent'
const recentlyAdded = async (): Promise<Playlist> => {
  const entry = [...await allSongs()].sort((a, b) => (b.created ?? '').localeCompare(a.created ?? ''))
  return { id: RECENT, name: 'Recently Added', songCount: entry.length, duration: entry.reduce((n, s) => n + (s.duration || 0), 0), entry } as Playlist
}

export const search = (query: string) => call('search3', { query, songCount: 100, albumCount: 24, artistCount: 12 })
  .then(r => r.searchResult3 as { song?: Song[]; album?: Album[]; artist?: Artist[] })

// ---- writes ---------------------------------------------------------------------------------------
export const setRating = (id: string, rating: number) => call('setRating', { id, rating })
export const scrobble = (id: string, submission: boolean) => call('scrobble', { id, submission: String(submission) })

// ---- playlist folders -----------------------------------------------------------------------------
// Folders live in the playlist name, "/"-separated (see mm_migrate.py). One playlist = one leaf.
export type Folder = { name: string; path: string; folders: Folder[]; lists: (Playlist & { leaf: string })[] }

export function playlistTree(all: Playlist[]): Folder {
  const root: Folder = { name: '', path: '', folders: [], lists: [] }
  for (const p of all) {
    const parts = p.name.split('/').map(s => s.trim()).filter(Boolean)
    let node = root
    for (const part of parts.slice(0, -1)) {
      let next = node.folders.find(f => f.name === part)
      if (!next) node.folders.push(next = { name: part, path: node.path + '/' + part, folders: [], lists: [] })
      node = next
    }
    node.lists.push({ ...p, leaf: parts.at(-1) ?? p.name })
  }
  const sort = (f: Folder) => {
    f.folders.sort((a, b) => a.name.localeCompare(b.name, undefined, { numeric: true }))
    f.lists.sort((a, b) => a.leaf.localeCompare(b.leaf, undefined, { numeric: true }))
    f.folders.forEach(sort)
  }
  sort(root)
  return root
}

export const isSmart = (p: Playlist) => p.id === RECENT || /auto-playlist/i.test(p.comment ?? '')

export function fmtTime(sec = 0) {
  const h = Math.floor(sec / 3600), m = Math.floor((sec % 3600) / 60), s = Math.floor(sec % 60)
  return h ? `${h}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}` : `${m}:${String(s).padStart(2, '0')}`
}
export const fmtLong = (sec = 0) => {
  const h = Math.floor(sec / 3600), m = Math.round((sec % 3600) / 60)
  return h ? `${h} hr ${m} min` : `${m} min`
}

// Mixed In Key writes the Camelot key ("8A", "11B - Energy 6") into the comment tag.
export function camelot(s: Song): string | undefined {
  return s.comment?.match(/^\s*(1[0-2]|[1-9])([AB])\b/i)?.slice(1, 3).join('').toUpperCase()
}
// Camelot wheel position -> hue, so harmonically close keys look close. A (minor) sits darker than B.
export function keyColor(key: string) {
  const n = parseInt(key), minor = key.endsWith('A')
  return `oklch(${minor ? 0.72 : 0.82} 0.11 ${((n - 1) * 30 + 15) % 360})`
}
