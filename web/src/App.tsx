import { useEffect, useRef, useState } from 'react'
import * as api from './api'
import { fmtTime, isSmart, playlistTree, type Folder } from './api'
import { current, cycleRepeat, next, prev, seek, setVolume, toggle, usePlayer } from './player'
import { ContextMenuHost, Cover, KeyChip, Stars, go, href, useData, useRoute, useSongs, useTint } from './ui'
import { AlbumView, Albums, ArtistView, Artists, Home, PlaylistView, Queue, Search, Songs } from './views'

export default function App() {
  const [signedIn, setSignedIn] = useState(!!api.session())
  if (!signedIn) return <Login onDone={() => setSignedIn(true)} />
  return <Shell />
}

function Login({ onDone }: { onDone: () => void }) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const submit = async (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault()
    const f = new FormData(e.currentTarget)
    setBusy(true); setError('')
    try { await api.login(String(f.get('user')), String(f.get('pass'))); onDone() }
    catch (err) { setError((err as Error).message) } finally { setBusy(false) }
  }
  return (
    <main className="login">
      <div className="login-mark" aria-hidden>
        <span className="disc" />
      </div>
      <form onSubmit={submit}>
        <h1>Crate</h1>
        <p className="meta">Your library, 18,000 tracks deep.</p>
        <label>Username<input name="user" autoComplete="username" required autoFocus defaultValue="brian" /></label>
        <label>Password<input name="pass" type="password" autoComplete="current-password" required /></label>
        {error && <p className="error" role="alert">{error}</p>}
        <button className="btn primary" disabled={busy}>{busy ? 'Signing in…' : 'Sign in'}</button>
      </form>
    </main>
  )
}

function Shell() {
  const [view, ...rest] = useRoute()
  useEffect(() => { scrollTo(0, 0) }, [view, rest[0]])
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const typing = (e.target as HTMLElement).closest('input, textarea, [contenteditable]')
      if (e.key === '/' && !typing) { e.preventDefault(); document.getElementById('search')?.focus() }
      if (e.code === 'Space' && !typing && !(e.target as HTMLElement).closest('button, a')) { e.preventDefault(); toggle() }
    }
    addEventListener('keydown', onKey)
    return () => removeEventListener('keydown', onKey)
  }, [])
  let page
  switch (view) {
    case 'albums': page = <Albums sort={rest[0]} />; break
    case 'album': page = <AlbumView id={rest[0]} />; break
    case 'artists': page = <Artists />; break
    case 'artist': page = <ArtistView id={rest[0]} />; break
    case 'songs': page = <Songs />; break
    case 'playlist': page = <PlaylistView id={rest[0]} />; break
    case 'search': page = <Search q={rest[0] ?? ''} />; break
    case 'queue': page = <Queue />; break
    default: page = <Home />
  }
  return (
    <div className="shell">
      <a className="skip" href="#main">Skip to content</a>
      <Sidebar view={view} id={rest[0]} />
      <main id="main" key={view + (rest[0] ?? '')}>{page}</main>
      <PlayerBar />
      <ContextMenuHost />
    </div>
  )
}

// ---- sidebar --------------------------------------------------------------------------------------
const OPEN = 'crate.folders'
function useOpenFolders() {
  const [open, setOpen] = useState<Set<string>>(() => { try { return new Set(JSON.parse(localStorage.getItem(OPEN) || '[]')) } catch { return new Set() } })
  const toggleFolder = (path: string) => setOpen(o => {
    const n = new Set(o); n.has(path) ? n.delete(path) : n.add(path)
    try { localStorage.setItem(OPEN, JSON.stringify([...n])) } catch { /* ignore */ }
    return n
  })
  return [open, toggleFolder] as const
}

function Sidebar({ view, id }: { view: string; id?: string }) {
  const { data } = useData(api.playlists, [])
  const [open, toggleFolder] = useOpenFolders()
  const [q, setQ] = useState(view === 'search' ? id ?? '' : '')
  const timer = useRef(0)
  const onSearch = (v: string) => {
    setQ(v); clearTimeout(timer.current)
    timer.current = window.setTimeout(() => (v.trim() ? go('search', v.trim()) : view === 'search' && go('')), 250)
  }
  const tree = data && playlistTree(data)
  const nav = [['', 'Home'], ['albums', 'Albums'], ['artists', 'Artists'], ['songs', 'Songs'], ['queue', 'Queue']] as const
  return (
    <aside className="sidebar">
      <a className="brand" href="#/"><span className="disc small" aria-hidden />Crate</a>
      <input id="search" className="search" type="search" placeholder="Search  /" value={q} onChange={e => onSearch(e.target.value)} aria-label="Search library" />
      <nav aria-label="Library">
        {nav.map(([v, label]) => <a key={v} href={`#/${v}`} aria-current={(view || '') === v ? 'page' : undefined}>{label}</a>)}
      </nav>
      <h2 className="side-head">Playlists{data && <span>{data.length}</span>}</h2>
      <div className="tree" role="tree" aria-label="Playlists">
        {tree ? <FolderNode f={tree} open={open} toggle={toggleFolder} active={view === 'playlist' ? id : undefined} depth={0} />
          : <div className="meta pad">Loading…</div>}
      </div>
      <button className="signout" onClick={api.logout}>Sign out</button>
    </aside>
  )
}

function FolderNode({ f, open, toggle, active, depth }: {
  f: Folder; open: Set<string>; toggle: (p: string) => void; active?: string; depth: number
}) {
  const style = { '--depth': depth } as React.CSSProperties
  return (
    <>
      {f.folders.map(sub => {
        const isOpen = open.has(sub.path) || (!!active && contains(sub, active))
        return (
          <div key={sub.path} role="treeitem" aria-expanded={isOpen}>
            <button className="node folder" style={style} onClick={() => toggle(sub.path)}>
              <span className={`caret ${isOpen ? 'open' : ''}`} aria-hidden>▸</span>{sub.name}
              <span className="count">{count(sub)}</span>
            </button>
            {isOpen && <div role="group"><FolderNode f={sub} open={open} toggle={toggle} active={active} depth={depth + 1} /></div>}
          </div>
        )
      })}
      {f.lists.map(p => (
        <a key={p.id} role="treeitem" className="node" style={style} href={href('playlist', p.id)} aria-current={active === p.id ? 'page' : undefined}>
          <span className="glyph" aria-hidden>{isSmart(p) ? '✦' : '≡'}</span>{p.leaf}
        </a>
      ))}
    </>
  )
}
const count = (f: Folder): number => f.lists.length + f.folders.reduce((n, s) => n + count(s), 0)
const contains = (f: Folder, id: string): boolean => f.lists.some(p => p.id === id) || f.folders.some(s => contains(s, id))

// ---- player bar -----------------------------------------------------------------------------------
function PlayerBar() {
  const p = usePlayer()
  const raw = current()
  const [song] = useSongs(raw ? [raw] : []) ?? []
  const tint = useTint(song?.coverArt)
  const [scrub, setScrub] = useState<number | null>(null)
  if (!song) return <footer className="player idle"><span className="meta">Double-click a track to start playing.</span></footer>
  const dur = p.duration || song.duration
  const t = scrub ?? p.time
  return (
    <footer className="player" style={tint ? ({ '--tint': tint } as React.CSSProperties) : undefined}>
      <div className="np">
        <a href={href('album', song.albumId)} aria-label="Go to album"><Cover id={song.coverArt} size={160} /></a>
        <div className="np-text">
          <span className="np-title">{song.title}</span>
          <span className="np-sub">{song.artistId ? <a href={href('artist', song.artistId)}>{song.artist}</a> : song.artist}</span>
        </div>
      </div>
      <div className="transport">
        <div className="buttons">
          <button className="icon" onClick={prev} aria-label="Previous"><Icon d={ICONS.prev} /></button>
          <button className="icon play" onClick={toggle} aria-label={p.playing ? 'Pause' : 'Play'}><Icon d={p.playing ? ICONS.pause : ICONS.play} /></button>
          <button className="icon" onClick={() => next()} aria-label="Next"><Icon d={ICONS.next} /></button>
          <button className={`icon repeat ${p.repeat}`} onClick={cycleRepeat} aria-label={`Repeat: ${p.repeat}`} title={`Repeat: ${p.repeat}`}><Icon d={p.repeat === 'one' ? ICONS.repeatOne : ICONS.repeat} /></button>
        </div>
        <div className="seek">
          <span className="num">{fmtTime(t)}</span>
          <input type="range" min={0} max={dur || 1} step={0.5} value={Math.min(t, dur)} aria-label="Seek"
            style={{ '--pct': `${dur ? (t / dur) * 100 : 0}%` } as React.CSSProperties}
            onChange={e => setScrub(+e.target.value)} onPointerUp={e => { seek(+(e.target as HTMLInputElement).value); setScrub(null) }}
            onKeyUp={e => { seek(+(e.target as HTMLInputElement).value); setScrub(null) }} />
          <span className="num">{fmtTime(dur)}</span>
        </div>
      </div>
      <div className="np-side">
        {song.bpm ? <span className="bpm num">{song.bpm}<small>BPM</small></span> : null}
        <KeyChip song={song} />
        <Stars song={song} />
        <a className="icon" href="#/queue" aria-label="Queue" title="Queue"><Icon d={ICONS.queue} /></a>
        <input className="vol" type="range" min={0} max={1} step={0.01} value={p.volume} aria-label="Volume"
          style={{ '--pct': `${p.volume * 100}%` } as React.CSSProperties} onChange={e => setVolume(+e.target.value)} />
      </div>
    </footer>
  )
}

const ICONS = {
  play: 'M7 4.5v15l13-7.5z',
  pause: 'M6 4h4.5v16H6zM13.5 4H18v16h-4.5z',
  prev: 'M5 5h2.5v14H5zM20 5v14L8.5 12z',
  next: 'M16.5 5H19v14h-2.5zM4 5l11.5 7L4 19z',
  repeat: 'M7 7h10v3l4-4-4-4v3H5v6h2zm10 10H7v-3l-4 4 4 4v-3h12v-6h-2z',
  repeatOne: 'M7 7h10v3l4-4-4-4v3H5v6h2zm10 10H7v-3l-4 4 4 4v-3h12v-6h-2zM11 9.5h1.6V15h-1.4v-3.8l-.9.4V10.3z',
  queue: 'M3 5h13v2H3zm0 6h13v2H3zm0 6h9v2H3zm15-4v6l5-3z',
}
const Icon = ({ d }: { d: string }) => <svg viewBox="0 0 24 24" aria-hidden><path d={d} /></svg>
