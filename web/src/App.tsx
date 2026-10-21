import { useEffect, useRef, useState } from 'react'
import * as api from './api'
import { fmtTime, isSmart, playlistTree, type Folder } from './api'
import { cycleRepeat, next, prev, seek, setVolume, setZone, toggle, usePlayer, type Now, type View } from './player'
import { ContextMenuHost, Cover, KeyChip, Stars, go, href, useData, useRoute, useSongs, useTint } from './ui'
import { AlbumView, Albums, ArtistView, Artists, Home, PlaylistView, Queue, Search, Songs, SpotifyView } from './views'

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
    case 'spotify': page = <SpotifyView id={rest[0]} />; break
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
        <a role="treeitem" className="node" style={{ '--depth': 0 } as React.CSSProperties} href={href('playlist', api.RECENT)} aria-current={view === 'playlist' && id === api.RECENT ? 'page' : undefined}><span className="glyph" aria-hidden>✦</span>Recently Added</a>
        {tree ? <FolderNode f={tree} open={open} toggle={toggleFolder} active={view === 'playlist' ? id : undefined} depth={0} />
          : <div className="meta pad">Loading…</div>}
      </div>
      <SpotifyLists active={view === 'spotify' ? id : undefined} />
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
function SpotifyLists({ active }: { active?: string }) {
  const { spotify } = usePlayer()
  const { data } = useData(() => (spotify ? api.spotifyPlaylists() : Promise.resolve(null)), [spotify])
  const [open, setOpen] = useState(() => { try { return localStorage.getItem('crate.spotifyOpen') !== '0' } catch { return true } })
  if (!spotify) return null
  const flip = () => { setOpen(!open); try { localStorage.setItem('crate.spotifyOpen', open ? '0' : '1') } catch { /* ignore */ } }
  return (
    <>
      <h2 className="side-head"><button className="side-toggle" onClick={flip} aria-expanded={open}>
        <span className={`caret ${open ? 'open' : ''}`} aria-hidden>▸</span>Spotify</button>{data && <span>{data.length}</span>}</h2>
      {open && <div className="tree" role="tree" aria-label="Spotify playlists">
        <a role="treeitem" className="node" style={{ '--depth': 0 } as React.CSSProperties} href={href('spotify', 'liked')} aria-current={active === 'liked' ? 'page' : undefined}><span className="glyph sp" aria-hidden>♡</span>Liked Songs</a>
        {data ? data.map(p => (
          <a key={p.id} role="treeitem" className="node" style={{ '--depth': 0 } as React.CSSProperties} href={href('spotify', p.id)} aria-current={active === p.id ? 'page' : undefined}>
            <span className="glyph sp" aria-hidden>≡</span>{p.name}
          </a>)) : <div className="meta pad">Loading…</div>}
      </div>}
    </>
  )
}

const count = (f: Folder): number => f.lists.length + f.folders.reduce((n, s) => n + count(s), 0)
const contains = (f: Folder, id: string): boolean => f.lists.some(p => p.id === id) || f.folders.some(s => contains(s, id))

// ---- player bar -----------------------------------------------------------------------------------
function PlayerBar() {
  const p = usePlayer()
  const [song] = useSongs(p.now?.id && p.source === 'library' ? [p.now as api.Song] : []) ?? []
  const now: Now | undefined = song ?? p.now
  const tint = useTint(now?.coverArt)
  const [scrub, setScrub] = useState<number | null>(null)
  if (!now) return (
    <footer className="player idle">
      <span className="meta">{p.zone === 'local' ? 'Double-click a track to start playing.' : `Nothing playing on ${p.zones.find(z => z.id === p.zone)?.name}.`}</span>
      <div className="np-side"><ZonePicker p={p} /></div>
    </footer>)
  const dur = p.duration || now.duration || 0
  const t = scrub ?? p.time
  const art = now.image ? <img className="cover" src={now.image} alt="" /> : <Cover id={now.coverArt} size={160} />
  return (
    <footer className="player" style={tint ? ({ '--tint': tint } as React.CSSProperties) : undefined}>
      <div className="np">
        {now.albumId ? <a href={href('album', now.albumId)} aria-label="Go to album">{art}</a> : art}
        <div className="np-text">
          <span className="np-title">{now.title}</span>
          <span className="np-sub">{now.artistId ? <a href={href('artist', now.artistId)}>{now.artist}</a> : now.artist}</span>
          {p.quality && <Chain q={p.quality} />}
        </div>
      </div>
      <div className="transport">
        <div className="buttons">
          <button className="icon" onClick={prev} aria-label="Previous"><Icon d={ICONS.prev} /></button>
          <button className="icon play" onClick={toggle} aria-label={p.playing ? 'Pause' : 'Play'}><Icon d={p.playing ? ICONS.pause : ICONS.play} /></button>
          <button className="icon" onClick={() => next()} aria-label="Next"><Icon d={ICONS.next} /></button>
          {p.zone === 'local' && <button className={`icon repeat ${p.repeat}`} onClick={cycleRepeat} aria-label={`Repeat: ${p.repeat}`} title={`Repeat: ${p.repeat}`}><Icon d={p.repeat === 'one' ? ICONS.repeatOne : ICONS.repeat} /></button>}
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
        {song?.bpm ? <span className="bpm num">{song.bpm}<small>BPM</small></span> : null}
        {song && <KeyChip song={song} />}
        {song && <Stars song={song} />}
        <a className="icon" href="#/queue" aria-label="Queue" title="Queue"><Icon d={ICONS.queue} /></a>
        <ZonePicker p={p} />
        <input className="vol" type="range" min={0} max={1} step={0.01} value={p.volume} aria-label="Volume"
          style={{ '--pct': `${p.volume * 100}%` } as React.CSSProperties} onChange={e => setVolume(+e.target.value)} />
      </div>
    </footer>
  )
}

/** Roon-style signal path: the file, what happened to it on the way, and where it came out. */
function Chain({ q }: { q: api.Quality }) {
  const grade = q.lossless && q.untouched ? 'pure' : q.lossless ? 'lossless' : q.untouched ? 'lossy' : 'degraded'
  const why = { pure: 'Bit-perfect: the original lossless file, untouched.', lossless: 'Lossless all the way, but converted on the way.', lossy: 'Original file, but the file itself is lossy.', degraded: 'Converted to a lossy format on the way.' }[grade]
  return (
    <span className={`chain ${grade}`} title={why}>
      <span className="dot" aria-hidden />{q.source}<span className="sep" aria-hidden>›</span>{q.untouched ? 'original' : q.stream}<span className="sep" aria-hidden>›</span>{q.output}
    </span>
  )
}

function ZonePicker({ p }: { p: View }) {
  const [open, setOpen] = useState(false)
  const ref = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (!open) return
    const close = (e: PointerEvent) => !ref.current?.contains(e.target as Node) && setOpen(false)
    const esc = (e: KeyboardEvent) => e.key === 'Escape' && setOpen(false)
    addEventListener('pointerdown', close); addEventListener('keydown', esc)
    return () => { removeEventListener('pointerdown', close); removeEventListener('keydown', esc) }
  }, [open])
  const here = p.zones.find(z => z.id === p.zone)
  const pick = (id: string) => { setZone(id); setOpen(false) }
  return (
    <div className="zones" ref={ref}>
      <button className={`zone-btn ${here ? 'remote' : ''}`} onClick={() => setOpen(!open)} aria-expanded={open} aria-haspopup="menu" title="Where the music plays">
        <Icon d={ICONS.speaker} /><span>{here?.name ?? 'This browser'}</span>
      </button>
      {open && (
        <div className="zone-menu" role="menu">
          <h3>Play on</h3>
          <ZoneRow name="This browser" sub="Your computer’s speakers or headphones" on={p.zone === 'local'} onPick={() => pick('local')} />
          {p.zones.map(z => (
            <ZoneRow key={z.id} name={z.name} on={p.zone === z.id} onPick={() => pick(z.id)}
              sub={z.playing && z.now ? `▶ ${z.now.title}${z.now.artist ? ' — ' + z.now.artist : ''}` : z.kind === 'spotify' ? `Spotify · ${z.model}` : z.model} live={z.playing} />
          ))}
          {p.hubError && <p className="meta zone-err">{p.hubError}</p>}
          {!p.zones.length && !p.hubError && <p className="meta zone-err">Looking for speakers…</p>}
        </div>
      )}
    </div>
  )
}
const ZoneRow = ({ name, sub, on, live, onPick }: { name: string; sub?: string; on: boolean; live?: boolean; onPick: () => void }) => (
  <button role="menuitemradio" aria-checked={on} className={`zone-row ${on ? 'on' : ''}`} onClick={onPick}>
    <span className={`zone-dot ${live ? 'live' : ''}`} aria-hidden />
    <span className="zone-text"><span>{name}</span>{sub && <small>{sub}</small>}</span>
  </button>
)

const ICONS = {
  play: 'M7 4.5v15l13-7.5z',
  pause: 'M6 4h4.5v16H6zM13.5 4H18v16h-4.5z',
  prev: 'M5 5h2.5v14H5zM20 5v14L8.5 12z',
  next: 'M16.5 5H19v14h-2.5zM4 5l11.5 7L4 19z',
  repeat: 'M7 7h10v3l4-4-4-4v3H5v6h2zm10 10H7v-3l-4 4 4 4v-3h12v-6h-2z',
  repeatOne: 'M7 7h10v3l4-4-4-4v3H5v6h2zm10 10H7v-3l-4 4 4 4v-3h12v-6h-2zM11 9.5h1.6V15h-1.4v-3.8l-.9.4V10.3z',
  queue: 'M3 5h13v2H3zm0 6h13v2H3zm0 6h9v2H3zm15-4v6l5-3z',
  speaker: 'M6 2h12a1 1 0 0 1 1 1v18a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1V3a1 1 0 0 1 1-1zm6 3.2a1.6 1.6 0 1 0 0 3.2 1.6 1.6 0 0 0 0-3.2zM12 11a4.5 4.5 0 1 0 0 9 4.5 4.5 0 0 0 0-9zm0 2.4a2.1 2.1 0 1 1 0 4.2 2.1 2.1 0 0 1 0-4.2z',
}
const Icon = ({ d }: { d: string }) => <svg viewBox="0 0 24 24" aria-hidden><path d={d} /></svg>
