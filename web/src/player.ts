import { useSyncExternalStore } from 'react'
import { coverUrl, scrobble, streamUrl, type Song } from './api'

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
  listeners.forEach(l => l())
}
let saveTimer = 0
listeners.add(() => {
  clearTimeout(saveTimer)
  saveTimer = window.setTimeout(() => {
    // ponytail: queue capped at 2000 in storage; enough to resume, keeps localStorage small.
    const { queue, index, time, volume, repeat } = state
    const start = Math.max(0, index - 1000)
    try {
      localStorage.setItem(SAVED, JSON.stringify({ queue: queue.slice(start, start + 2000), index: index - start, time, volume, repeat }))
    } catch { /* storage full or blocked */ }
  }, 500)
})

export const current = () => state.queue[state.index] as Song | undefined
export function usePlayer() {
  return useSyncExternalStore(cb => (listeners.add(cb), () => listeners.delete(cb)), () => state)
}

// ---- scrobbling: "now playing" on start, a counted play after half the track (or 4 min) ----------
let counted = false
const onPlayed = new Set<(id: string) => void>()
export const whenPlayed = (fn: (id: string) => void) => (onPlayed.add(fn), () => onPlayed.delete(fn))

function load(index: number, autoplay = true, at = 0) {
  const song = state.queue[index]
  if (!song) return
  counted = false
  audio.src = streamUrl(song.id)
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
  set({ queue: songs.slice(), index: start })
  load(start)
}
export function shuffleList(songs: Song[]) {
  const q = songs.slice()
  for (let i = q.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [q[i], q[j]] = [q[j], q[i]] }
  playList(q, 0)
}
export function playNext(songs: Song[]) {
  if (!state.queue.length) return playList(songs)
  const q = state.queue.slice()
  q.splice(state.index + 1, 0, ...songs)
  set({ queue: q })
}
export function addToQueue(songs: Song[]) {
  if (!state.queue.length) return playList(songs)
  set({ queue: [...state.queue, ...songs] })
}
export function removeFromQueue(i: number) {
  if (i === state.index) return
  const q = state.queue.slice(); q.splice(i, 1)
  set({ queue: q, index: i < state.index ? state.index - 1 : state.index })
}
export function jump(i: number) { load(i) }

export function toggle() {
  if (!current()) return
  if (!audio.src) return load(state.index, true, state.time)
  audio.paused ? audio.play() : audio.pause()
}
export function next(auto = false) {
  if (auto && state.repeat === 'one') return load(state.index)
  if (state.index + 1 < state.queue.length) return load(state.index + 1)
  if (state.repeat === 'all' && state.queue.length) return load(0)
  audio.pause()
}
export function prev() {
  if (audio.currentTime > 3 || state.index === 0) { audio.currentTime = 0; return }
  load(state.index - 1)
}
export function seek(t: number) { if (audio.src) audio.currentTime = t; set({ time: t }) }
export function setVolume(v: number) { audio.volume = v; set({ volume: v }) }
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
