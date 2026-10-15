import { useEffect, useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore, type ReactNode } from 'react'
import { useWindowVirtualizer } from '@tanstack/react-virtual'
import { camelot, coverUrl, fmtTime, keyColor, setRating, type Album, type Song } from './api'
import { addToQueue, patchSong, playList, playNext, usePlayer, whenPlayed } from './player'

// ---- tiny shared hooks ----------------------------------------------------------------------------
export function useData<T>(load: () => Promise<T>, deps: unknown[]): { data?: T; error?: Error } {
  const [res, setRes] = useState<{ data?: T; error?: Error; key: string }>({ key: '' })
  const key = JSON.stringify(deps)
  useEffect(() => {
    let live = true
    load().then(data => live && setRes({ data, key }), error => live && setRes({ error, key }))
    return () => { live = false }
  }, [key]) // eslint-disable-line react-hooks/exhaustive-deps
  return res.key === key ? res : {}
}

export function useRoute() {
  const hash = useSyncExternalStore(cb => (addEventListener('hashchange', cb), () => removeEventListener('hashchange', cb)), () => location.hash)
  return hash.replace(/^#\/?/, '').split('/').map(decodeURIComponent)
}
export const go = (...parts: string[]) => { location.hash = '/' + parts.map(encodeURIComponent).join('/') }
export const href = (...parts: string[]) => '#/' + parts.map(encodeURIComponent).join('/')

// Ratings and play counts change while you listen; views merge these patches over their cached lists.
const patches = new Map<string, Partial<Song>>()
const patchListeners = new Set<() => void>()
let patchVersion = 0
function patch(id: string, p: Partial<Song>) {
  patches.set(id, { ...patches.get(id), ...p }); patchVersion++
  patchListeners.forEach(l => l()); patchSong(id, p)
}
const playsAdded = new Map<string, number>() // plays counted by the player this session
whenPlayed(id => { playsAdded.set(id, (playsAdded.get(id) ?? 0) + 1); patchVersion++; patchListeners.forEach(l => l()) })
export function useSongs(songs: Song[] | undefined) {
  const v = useSyncExternalStore(cb => (patchListeners.add(cb), () => patchListeners.delete(cb)), () => patchVersion)
  return useMemo(() => songs?.map(s => {
    const p = patches.get(s.id), added = playsAdded.get(s.id)
    if (!p && !added) return s
    return { ...s, ...p, playCount: (s.playCount ?? 0) + (added ?? 0) }
  }), [songs, v])
}

// ---- cover art + its colour -----------------------------------------------------------------------
export function Cover({ id, size = 300, className = '', alt = '' }: { id?: string; size?: number; className?: string; alt?: string }) {
  const [failed, setFailed] = useState(false)
  if (!id || failed) return <div className={`cover cover-empty ${className}`} aria-hidden />
  return <img className={`cover ${className}`} src={coverUrl(id, size)} alt={alt} loading="lazy" decoding="async" onError={() => setFailed(true)} />
}

const tints = new Map<string, string>()
/** Dominant-ish colour of a cover, for the warm glow behind page headers. */
export function useTint(id?: string) {
  const [tint, setTint] = useState(id ? tints.get(id) : undefined)
  useEffect(() => {
    if (!id) return setTint(undefined)
    if (tints.has(id)) return setTint(tints.get(id))
    const img = new Image()
    img.onload = () => {
      const c = document.createElement('canvas'); c.width = c.height = 12
      const ctx = c.getContext('2d', { willReadFrequently: true }); if (!ctx) return
      ctx.drawImage(img, 0, 0, 12, 12)
      const d = ctx.getImageData(0, 0, 12, 12).data
      let r = 0, g = 0, b = 0, w = 0
      for (let i = 0; i < d.length; i += 4) {
        const max = Math.max(d[i], d[i + 1], d[i + 2]), min = Math.min(d[i], d[i + 1], d[i + 2])
        const weight = 1 + (max - min) / 32 // favour saturated pixels over grey
        r += d[i] * weight; g += d[i + 1] * weight; b += d[i + 2] * weight; w += weight
      }
      const col = `rgb(${Math.round(r / w)} ${Math.round(g / w)} ${Math.round(b / w)})`
      tints.set(id, col); setTint(col)
    }
    img.src = coverUrl(id, 64)
  }, [id])
  return tint
}

// ---- rating --------------------------------------------------------------------------------------
export function Stars({ song }: { song: Song }) {
  const [hover, setHover] = useState(0)
  const value = song.userRating ?? 0
  const rate = (n: number) => {
    const next = n === value ? 0 : n
    patch(song.id, { userRating: next })
    setRating(song.id, next).catch(() => patch(song.id, { userRating: value }))
  }
  return (
    <span className="stars" onMouseLeave={() => setHover(0)} role="radiogroup" aria-label="Rating">
      {[1, 2, 3, 4, 5].map(n => (
        <button key={n} type="button" role="radio" aria-checked={value === n} aria-label={`${n} star${n > 1 ? 's' : ''}`}
          className={n <= (hover || value) ? 'on' : ''} data-preview={hover ? '' : undefined}
          onMouseEnter={() => setHover(n)} onClick={e => { e.stopPropagation(); rate(n) }}>★</button>
      ))}
    </span>
  )
}

export const KeyChip = ({ song }: { song: Song }) => {
  const k = camelot(song)
  return k ? <span className="key" style={{ '--k': keyColor(k) } as React.CSSProperties}>{k}</span> : null
}

// ---- context menu ---------------------------------------------------------------------------------
type MenuItem = { label: string; run: () => void }
let openMenu: (m: { x: number; y: number; items: MenuItem[] } | null) => void = () => {}
export function ContextMenuHost() {
  const [menu, setMenu] = useState<{ x: number; y: number; items: MenuItem[] } | null>(null)
  openMenu = setMenu
  const ref = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (!menu) return
    ref.current?.querySelector('button')?.focus()
    const close = () => setMenu(null)
    const onKey = (e: KeyboardEvent) => e.key === 'Escape' && close()
    addEventListener('pointerdown', close); addEventListener('keydown', onKey); addEventListener('scroll', close, true)
    return () => { removeEventListener('pointerdown', close); removeEventListener('keydown', onKey); removeEventListener('scroll', close, true) }
  }, [menu])
  if (!menu) return null
  const x = Math.min(menu.x, innerWidth - 220), y = Math.min(menu.y, innerHeight - menu.items.length * 36 - 16)
  return (
    <div ref={ref} className="menu" role="menu" style={{ left: x, top: y }} onPointerDown={e => e.stopPropagation()}>
      {menu.items.map(i => <button key={i.label} role="menuitem" onClick={() => { setMenu(null); i.run() }}>{i.label}</button>)}
    </div>
  )
}
export const showMenu = (e: React.MouseEvent, items: MenuItem[]) => { e.preventDefault(); openMenu({ x: e.clientX, y: e.clientY, items }) }

export function songMenu(songs: Song[], i: number): MenuItem[] {
  const s = songs[i]
  return [
    { label: 'Play from here', run: () => playList(songs, i) },
    { label: 'Play next', run: () => playNext([s]) },
    { label: 'Add to queue', run: () => addToQueue([s]) },
    { label: 'Go to album', run: () => go('album', s.albumId) },
    ...(s.artistId ? [{ label: 'Go to artist', run: () => go('artist', s.artistId!) }] : []),
  ]
}

// ---- the track table ------------------------------------------------------------------------------
type Col = 'track' | 'title' | 'artist' | 'album' | 'genre' | 'year' | 'bpm' | 'key' | 'rating' | 'plays' | 'time'
const COLS: Record<Col, { label: string; width: string; get: (s: Song) => string | number | undefined; num?: boolean }> = {
  track: { label: '#', width: '2.75rem', get: s => (s.discNumber ?? 1) * 1000 + (s.track ?? 0), num: true },
  title: { label: 'Title', width: 'minmax(12rem, 2.2fr)', get: s => s.title },
  artist: { label: 'Artist', width: 'minmax(8rem, 1.3fr)', get: s => s.artist },
  album: { label: 'Album', width: 'minmax(8rem, 1.3fr)', get: s => s.album },
  genre: { label: 'Genre', width: 'minmax(6rem, .8fr)', get: s => s.genre },
  year: { label: 'Year', width: '3.5rem', get: s => s.year, num: true },
  bpm: { label: 'BPM', width: '3.5rem', get: s => s.bpm || undefined, num: true },
  key: { label: 'Key', width: '3.5rem', get: s => { const k = camelot(s); return k ? parseInt(k) * 2 + (k.endsWith('B') ? 1 : 0) : undefined }, num: true },
  rating: { label: 'Rating', width: '5.75rem', get: s => s.userRating || undefined, num: true },
  plays: { label: 'Plays', width: '3.5rem', get: s => s.playCount || undefined, num: true },
  time: { label: 'Time', width: '3.75rem', get: s => s.duration, num: true },
}
export const ALL_COLS: Col[] = ['track', 'title', 'artist', 'album', 'genre', 'bpm', 'key', 'rating', 'plays', 'time']
export type { Col }

/** Free text plus DJ filters: "bpm:120-128", "key:8A", "key:8" (8A or 8B), "rating:4" (4+ stars). */
export function filterSongs(songs: Song[], q: string) {
  const tokens = q.toLowerCase().split(/\s+/).filter(Boolean)
  if (!tokens.length) return songs
  return songs.filter(s => tokens.every(t => {
    let m
    if ((m = t.match(/^bpm:(\d+)(?:-(\d+))?$/))) { const lo = +m[1], hi = +(m[2] ?? m[1]); return !!s.bpm && s.bpm >= lo && s.bpm <= hi }
    if ((m = t.match(/^key:(\d{1,2})([ab]?)$/))) { const k = camelot(s)?.toLowerCase(); return !!k && parseInt(k) === +m[1] && (!m[2] || k.endsWith(m[2])) }
    if ((m = t.match(/^rating:(\d)$/))) return (s.userRating ?? 0) >= +m[1]
    return `${s.title} ${s.artist} ${s.album} ${s.genre ?? ''}`.toLowerCase().includes(t)
  }))
}

/** onPlay replaces the library player (Spotify tracks aren't library songs: no queue menu, no ratings). */
export function TrackTable({ songs: raw, cols = ALL_COLS, empty, dense = false, onPlay }: {
  songs: Song[]; cols?: Col[]; empty?: ReactNode; dense?: boolean; onPlay?: (songs: Song[], i: number) => void
}) {
  const songs = useSongs(raw)!
  const [sort, setSort] = useState<{ col: Col; dir: 1 | -1 } | null>(null)
  const sorted = useMemo(() => {
    if (!sort) return songs
    const get = COLS[sort.col].get
    return songs.slice().sort((a, b) => {
      const x = get(a), y = get(b)
      if (x === undefined || x === '') return 1 // blanks always last
      if (y === undefined || y === '') return -1
      return (typeof x === 'number' ? x - (y as number) : String(x).localeCompare(String(y), undefined, { numeric: true })) * sort.dir
    })
  }, [songs, sort])

  const listRef = useRef<HTMLDivElement>(null)
  const [margin, setMargin] = useState(0)
  useLayoutEffect(() => { // headers above can grow (bio, filters), so re-measure every render
    const m = listRef.current ? listRef.current.getBoundingClientRect().top + scrollY : 0
    if (Math.abs(m - margin) > 1) setMargin(m)
  })
  const v = useWindowVirtualizer({ count: sorted.length, estimateSize: () => (dense ? 27 : 36), overscan: 12, scrollMargin: margin })
  const { queue, index } = usePlayer()
  const playingId = queue[index]?.id
  const template = cols.map(c => COLS[c].width).join(' ')
  const play = onPlay ?? playList

  const clickHeader = (c: Col) =>
    setSort(s => (!s || s.col !== c ? { col: c, dir: COLS[c].num && c !== 'track' && c !== 'year' ? -1 : 1 } : s.dir === (COLS[c].num && c !== 'track' && c !== 'year' ? -1 : 1) ? { col: c, dir: (s.dir * -1) as 1 | -1 } : null))

  if (!sorted.length) return <div className="empty">{empty ?? 'Nothing here yet.'}</div>
  return (
    <div className={`tracks ${dense ? 'dense' : ''}`} role="table" aria-rowcount={sorted.length} style={{ '--cols': template } as React.CSSProperties}>
      <div className="tr th" role="row">
        {cols.map(c => (
          <button key={c} role="columnheader" className={`c-${c} ${COLS[c].num ? 'num' : ''}`} onClick={() => clickHeader(c)}
            aria-sort={sort?.col === c ? (sort.dir === 1 ? 'ascending' : 'descending') : 'none'}>
            {COLS[c].label}{sort?.col === c && <span className="sort">{sort.dir === 1 ? '↑' : '↓'}</span>}
          </button>
        ))}
      </div>
      <div ref={listRef} style={{ height: v.getTotalSize(), position: 'relative' }}>
        {v.getVirtualItems().map(row => {
          const s = sorted[row.index]
          return (
            <div key={s.id + row.index} role="row" tabIndex={0} aria-rowindex={row.index + 1}
              className={`tr ${row.index % 2 ? 'odd' : ''} ${s.id === playingId ? 'now' : ''}`}
              style={{ position: 'absolute', inset: 0, height: row.size, transform: `translateY(${row.start - margin}px)` }}
              onDoubleClick={() => play(sorted, row.index)}
              onKeyDown={e => e.key === 'Enter' && play(sorted, row.index)}
              onContextMenu={e => showMenu(e, onPlay ? [{ label: 'Play from here', run: () => play(sorted, row.index) }] : songMenu(sorted, row.index))}>
              {cols.map(c => <Cell key={c} col={c} s={s} i={row.index} play={() => play(sorted, row.index)} />)}
            </div>
          )
        })}
      </div>
    </div>
  )
}

function Cell({ col, s, i, play }: { col: Col; s: Song; i: number; play: () => void }) {
  switch (col) {
    case 'track': return (
      <span className="td c-track num">
        <span className="n">{s.track || i + 1}</span>
        <button className="rowplay" aria-label={`Play ${s.title}`} onClick={play}>▶</button>
      </span>)
    case 'title': return <span className="td c-title" title={s.title}>{s.title}</span>
    case 'artist': return <span className="td c-artist">{s.artistId ? <a href={href('artist', s.artistId)}>{s.artist}</a> : s.artist}</span>
    case 'album': return <span className="td c-album">{s.albumId ? <a href={href('album', s.albumId)}>{s.album}</a> : s.album}</span>
    case 'genre': return <span className="td c-genre">{s.genre}</span>
    case 'year': return <span className="td num">{s.year || ''}</span>
    case 'bpm': return <span className="td num c-bpm">{s.bpm || ''}</span>
    case 'key': return <span className="td c-key"><KeyChip song={s} /></span>
    case 'rating': return <span className="td c-rating"><Stars song={s} /></span>
    case 'plays': return <span className="td num c-plays">{s.playCount || ''}</span>
    case 'time': return <span className="td num c-time">{fmtTime(s.duration)}</span>
  }
}

// ---- album tiles ----------------------------------------------------------------------------------
export function AlbumTile({ a }: { a: Album }) {
  return (
    <a className="tile" href={href('album', a.id)}>
      <Cover id={a.coverArt} size={300} alt="" />
      <span className="tile-name">{a.name}</span>
      <span className="tile-sub">{a.artist}{a.year ? ` · ${a.year}` : ''}</span>
    </a>
  )
}

export function Shelf({ title, albums, more }: { title: string; albums?: Album[]; more?: string }) {
  if (albums && !albums.length) return null
  return (
    <section className="shelf">
      <header><h2>{title}</h2>{more && <a href={more}>See all</a>}</header>
      <div className="shelf-row">{albums ? albums.map(a => <AlbumTile key={a.id} a={a} />) : <div className="shelf-loading" />}</div>
    </section>
  )
}

export function Filter({ value, onChange, placeholder }: { value: string; onChange: (v: string) => void; placeholder: string }) {
  return <input className="filter" type="search" value={value} placeholder={placeholder} onChange={e => onChange(e.target.value)} aria-label={placeholder} />
}

export const Loading = ({ label = 'Loading' }: { label?: string }) => <div className="loading" role="status">{label}…</div>
export const Failed = ({ error }: { error: Error }) => <div className="empty" role="alert">Couldn’t load this: {error.message}</div>
