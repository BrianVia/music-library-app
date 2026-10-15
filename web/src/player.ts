import { useSyncExternalStore } from 'react'
import { browserStream, coverUrl, hubGet, hubPost, scrobble, session, streamUrl, type Quality, type Song } from './api'

type State = {
  queue: Song[]; index: number; playing: boolean; time: number; duration: number
  volume: number; repeat: 'off' | 'all' | 'one'
}
const SAVED = 'crate.player'
const audio = new Audio()
audio.preload = 'auto'

let state: State = { queue: [], index: -1, playing: false, time: 0, duration: 0, volume: 0.9, repeat: 'off' }
try { Object.assign(state, JSON.parse(localStorage.getItem(SAVED) || '{}'), { playing: false }) } catch { /* fresh start */ }
audio.volume = state.volume

const listeners = new Set<() => void>()
function set(patch: Partial<State>) {
  state = { ...state, ...patch }
  emit(); saveLocal()
}
let saveTimer = 0
const saveLocal = () => {
  clearTimeout(saveTimer)
  saveTimer = window.setTimeout(() => {
    // ponytail: queue capped at 2000 in storage; enough to resume, keeps localStorage small.
    const { queue, index, time, volume, repeat } = state
    const start = Math.max(0, index - 1000)
    try {
      localStorage.setItem(SAVED, JSON.stringify({ queue: queue.slice(start, start + 2000), index: index - start, time, volume, repeat }))
    } catch { /* storage full or blocked */ }
  }, 500)
}

export const current = () => state.queue[state.index] as Song | undefined

// ---- zones: where the music comes out. "local" is this browser; anything else is a speaker crate-hub runs.
export type Zone = {
  id: string; name: string; kind: 'cast' | 'spotify'; model?: string; volume: number | null; spotifyId?: string | null
  source: 'library' | 'spotify' | 'other' | null; playing: boolean; time: number; duration: number
  now?: Now | null; queue?: Song[]; index?: number; quality?: Quality
}
/** What's playing: a library Song, or a Spotify track (which has an image URL instead of coverArt). */
export type Now = Partial<Song> & { title: string; image?: string }
export type View = Omit<State, 'queue'> & {
  queue: Song[]; zone: string; zones: Zone[]; spotify: boolean; hubError: string
  now?: Now; quality?: Quality; source?: Zone['source']
}

const ZONE = 'crate.zone'
let zoneId = (() => { try { return localStorage.getItem(ZONE) || 'local' } catch { return 'local' } })()
let zones: Zone[] = [], spotifyLinked = false, fetchedAt = 0, hubError = ''
const remote = () => (zoneId === 'local' ? undefined : zones.find(z => z.id === zoneId))

function snapshot(): View {
  const base = { zones, spotify: spotifyLinked, hubError }
  const z = remote()
  if (!z) {
    const s = current()
    return { ...state, ...base, zone: 'local', now: s, quality: s && browserStream(s).quality, source: s ? 'library' : null }
  }
  const t = z.time + (z.playing ? (performance.now() - fetchedAt) / 1000 : 0)
  return {
    ...base, zone: z.id, queue: z.queue ?? [], index: z.index ?? -1, playing: z.playing, time: z.duration ? Math.min(t, z.duration) : t,
    duration: z.duration, volume: z.volume ?? 0, repeat: 'off', now: z.now ?? undefined, quality: z.quality, source: z.source,
  }
}
let snap = snapshot()
function emit() { snap = snapshot(); listeners.forEach(l => l()) }
export function usePlayer() {
  return useSyncExternalStore(cb => (listeners.add(cb), () => listeners.delete(cb)), () => snap)
}

export async function refreshZones() {
  if (!session()) return
  try {
    const r = await hubGet<{ zones: Zone[]; spotify: boolean }>('/zones')
    zones = r.zones; spotifyLinked = r.spotify; fetchedAt = performance.now(); hubError = ''
  } catch (e) { hubError = (e as Error).message }
  emit()
}
refreshZones()
setInterval(() => { if (!document.hidden) refreshZones() }, 2000)
setInterval(() => { if (remote()?.playing) emit() }, 500) // move the seek bar between polls

export function setZone(id: string) {
  zoneId = id
  try { localStorage.setItem(ZONE, id) } catch { /* ignore */ }
  emit()
}
const send = (cmd: string, body: unknown = {}) =>
  hubPost(`/zones/${encodeURIComponent(remote()!.id)}/${cmd}`, body).then(refreshZones, e => { hubError = (e as Error).message; emit(); throw e })

/** Spotify only plays on a speaker or a Spotify app, never inside Crate itself. */
export function playSpotify(uris: string[], offset = 0) {
  if (!remote()) return Promise.reject(new Error('Pick a speaker first. Spotify can’t play inside the browser.'))
  return send('play', { spotify: { uris: uris.slice(offset, offset + 500), offset: 0 } })
}

// ---- scrobbling: "now playing" on start, a counted play after half the track (or 4 min) ----------
let counted = false
const onPlayed = new Set<(id: string) => void>()
export const whenPlayed = (fn: (id: string) => void) => (onPlayed.add(fn), () => onPlayed.delete(fn))

function load(index: number, autoplay = true, at = 0) {
  const song = state.queue[index]
  if (!song) return
  counted = false
  audio.src = streamUrl(song)
  if (at) audio.addEventListener('loadedmetadata', () => { audio.currentTime = at }, { once: true })
  set({ index, time: at, duration: song.duration })
  if (autoplay) {
    audio.play().catch(() => set({ playing: false }))
    scrobble(song.id, false).catch(() => {})
  }
  if ('mediaSession' in navigator) {
    navigator.mediaSession.metadata = new MediaMetadata({
      title: song.title, artist: song.artist, album: song.album,
      artwork: song.coverArt ? [{ src: coverUrl(song.coverArt, 512), sizes: '512x512' }] : [],
    })
  }
}

export function playList(songs: Song[], start = 0) {
  // ponytail: a speaker gets the next 500 tracks from the one you clicked; keeps the request small
  if (remote()) { send('play', { songs: songs.slice(start, start + 500), start: 0 }).catch(() => {}); return }
  set({ queue: songs.slice(), index: start })
  load(start)
}
export function shuffleList(songs: Song[]) {
  const q = songs.slice()
  for (let i = q.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [q[i], q[j]] = [q[j], q[i]] }
  playList(q, 0)
}
export function playNext(songs: Song[]) {
  if (remote()) { send('add', { songs, next: true }).catch(() => {}); return }
  if (!state.queue.length) return playList(songs)
  const q = state.queue.slice()
  q.splice(state.index + 1, 0, ...songs)
  set({ queue: q })
}
export function addToQueue(songs: Song[]) {
  if (remote()) { send('add', { songs }).catch(() => {}); return }
  if (!state.queue.length) return playList(songs)
  set({ queue: [...state.queue, ...songs] })
}
export function removeFromQueue(i: number) {
  if (remote()) { send('remove', { index: i }).catch(() => {}); return }
  if (i === state.index) return
  const q = state.queue.slice(); q.splice(i, 1)
  set({ queue: q, index: i < state.index ? state.index - 1 : state.index })
}
export function jump(i: number) { if (remote()) send('jump', { index: i }).catch(() => {}); else load(i) }

export function toggle() {
  if (remote()) { send('toggle').catch(() => {}); return }
  if (!current()) return
  if (!audio.src) return load(state.index, true, state.time)
  audio.paused ? audio.play() : audio.pause()
}
export function next(auto = false) {
  if (remote() && !auto) { send('next').catch(() => {}); return }
  if (auto && state.repeat === 'one') return load(state.index)
  if (state.index + 1 < state.queue.length) return load(state.index + 1)
  if (state.repeat === 'all' && state.queue.length) return load(0)
  audio.pause()
}
export function prev() {
  if (remote()) { send('prev').catch(() => {}); return }
  if (audio.currentTime > 3 || state.index === 0) { audio.currentTime = 0; return }
  load(state.index - 1)
}
export function seek(t: number) { if (remote()) { send('seek', { t }).catch(() => {}); return }
  if (audio.src) audio.currentTime = t; set({ time: t }) }
export function setVolume(v: number) { if (remote()) { send('volume', { v }).catch(() => {}); return }
  audio.volume = v; set({ volume: v }) }
export function cycleRepeat() { set({ repeat: state.repeat === 'off' ? 'all' : state.repeat === 'all' ? 'one' : 'off' }) }

// Keep the queue's copy of a song in sync after a rating/play change made elsewhere.
export function patchSong(id: string, patch: Partial<Song>) {
  if (state.queue.some(s => s.id === id)) set({ queue: state.queue.map(s => (s.id === id ? { ...s, ...patch } : s)) })
}

audio.addEventListener('play', () => set({ playing: true }))
audio.addEventListener('pause', () => set({ playing: false }))
audio.addEventListener('ended', () => next(true))
audio.addEventListener('loadedmetadata', () => set({ duration: audio.duration || current()?.duration || 0 }))
let lastTick = 0
audio.addEventListener('timeupdate', () => {
  const t = audio.currentTime, song = current()
  if (song && !counted && (t > Math.min(240, (song.duration || audio.duration) / 2))) {
    counted = true
    scrobble(song.id, true).then(() => {
      const playCount = (song.playCount ?? 0) + 1
      patchSong(song.id, { playCount, played: new Date().toISOString() })
      onPlayed.forEach(fn => fn(song.id))
    }).catch(() => { counted = false })
  }
  if (Math.abs(t - lastTick) >= 0.25) { lastTick = t; set({ time: t }) }
})

if ('mediaSession' in navigator) {
  const ms = navigator.mediaSession
  ms.setActionHandler('play', toggle)
  ms.setActionHandler('pause', toggle)
  ms.setActionHandler('nexttrack', () => next())
  ms.setActionHandler('previoustrack', prev)
  ms.setActionHandler('seekto', d => d.seekTime != null && seek(d.seekTime))
}
