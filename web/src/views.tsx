import { useDeferredValue, useMemo, useState } from 'react'
import * as api from './api'
import { fmtLong, fmtTime, isSmart, type Album, type Song } from './api'
import { addToQueue, jump, playList, playSpotify, removeFromQueue, shuffleList, usePlayer } from './player'
import { AlbumTile, Cover, Failed, Filter, Loading, Shelf, TrackTable, filterSongs, href, useData, useTint, KeyChip } from './ui'

function Hero({ cover, image, kicker, title, children, round = false }: {
  cover?: string; image?: string; kicker?: React.ReactNode; title: string; children?: React.ReactNode; round?: boolean
}) {
  const tint = useTint(cover)
  return (
    <header className="hero" style={tint ? ({ '--tint': tint } as React.CSSProperties) : undefined}>
      {image ? <img className="cover hero-art" src={image} alt="" /> : <Cover id={cover} size={600} className={`hero-art ${round ? 'round' : ''}`} />}
      <div className="hero-text">
        {kicker && <div className="kicker">{kicker}</div>}
        <h1 className={title.length > 38 ? 'long' : ''}>{title}</h1>
        {children}
      </div>
    </header>
  )
}

function Actions({ songs }: { songs: Song[] }) {
  return (
    <div className="actions">
      <button className="btn primary" onClick={() => playList(songs)} disabled={!songs.length}>▶ Play</button>
      <button className="btn" onClick={() => shuffleList(songs)} disabled={!songs.length}>Shuffle</button>
      <button className="btn ghost" onClick={() => addToQueue(songs)} disabled={!songs.length}>Add to queue</button>
    </div>
  )
}

// ---- home -----------------------------------------------------------------------------------------
export function Home() {
  const recent = useData(() => api.albumList('newest', 18), [])
  const rotation = useData(() => api.albumList('frequent', 18), [])
  const random = useData(() => api.albumList('random', 18), [])
  const songs = useData(api.allSongs, [])
  const loved = useMemo(() => songs.data?.filter(s => (s.userRating ?? 0) >= 4)
    .sort((a, b) => (b.userRating! - a.userRating!) || (b.playCount ?? 0) - (a.playCount ?? 0)), [songs.data])
  const hour = new Date().getHours()
  return (
    <div className="page">
      <h1 className="greeting">{hour < 5 ? 'Late night' : hour < 12 ? 'Morning' : hour < 18 ? 'Afternoon' : 'Evening'}, Brian.</h1>
      <Shelf title="On heavy rotation" albums={rotation.data} />
      <Shelf title="Recently added" albums={recent.data} more={href('albums', 'newest')} />
      <Shelf title="Pulled from the crates" albums={random.data} />
      <section className="shelf">
        <header><h2>Five and four stars</h2>{loved && <span className="meta">{loved.length} tracks</span>}</header>
        {loved ? <TrackTable songs={loved} cols={['track', 'title', 'artist', 'bpm', 'key', 'rating', 'plays', 'time']} />
          : songs.error ? <Failed error={songs.error} /> : <Loading label="Reading your library" />}
      </section>
    </div>
  )
}

// ---- albums ---------------------------------------------------------------------------------------
const ALBUM_SORTS: Record<string, { label: string; cmp: (a: Album, b: Album) => number }> = {
  name: { label: 'Name', cmp: (a, b) => a.name.localeCompare(b.name) },
  artist: { label: 'Artist', cmp: (a, b) => a.artist.localeCompare(b.artist) || (a.year ?? 0) - (b.year ?? 0) },
  year: { label: 'Year', cmp: (a, b) => (b.year ?? 0) - (a.year ?? 0) },
  newest: { label: 'Recently added', cmp: (a, b) => (b.created ?? '').localeCompare(a.created ?? '') },
  plays: { label: 'Most played', cmp: (a, b) => (b.playCount ?? 0) - (a.playCount ?? 0) },
}
export function Albums({ sort = 'name' }: { sort?: string }) {
  const { data, error } = useData(api.allAlbums, [])
  const [q, setQ] = useState('')
  const dq = useDeferredValue(q.toLowerCase())
  const list = useMemo(() => data?.filter(a => !dq || `${a.name} ${a.artist} ${a.genre ?? ''} ${a.year ?? ''}`.toLowerCase().includes(dq))
    .sort((ALBUM_SORTS[sort] ?? ALBUM_SORTS.name).cmp), [data, dq, sort])
  return (
    <div className="page">
      <div className="page-head">
        <h1>Albums</h1>
        {data && <span className="meta">{list!.length.toLocaleString()} of {data.length.toLocaleString()}</span>}
        <div className="tools">
          <Filter value={q} onChange={setQ} placeholder="Filter albums" />
          <div className="seg" role="group" aria-label="Sort">
            {Object.entries(ALBUM_SORTS).map(([k, v]) => <a key={k} href={href('albums', k)} aria-current={k === sort}>{v.label}</a>)}
          </div>
        </div>
      </div>
      {error ? <Failed error={error} /> : list ? <div className="grid">{list.map(a => <AlbumTile key={a.id} a={a} />)}</div> : <Loading />}
    </div>
  )
}

export function AlbumView({ id }: { id: string }) {
  const { data: a, error } = useData(() => api.album(id), [id])
  if (error) return <Failed error={error} />
  if (!a) return <Loading />
  const songs = a.song ?? []
  const multiDisc = new Set(songs.map(s => s.discNumber ?? 1)).size > 1
  return (
    <div className="page">
      <Hero cover={a.coverArt} kicker="Album" title={a.name}>
        <p className="byline">{a.artistId ? <a href={href('artist', a.artistId)}>{a.artist}</a> : a.artist}</p>
        <p className="meta">{[a.year, a.genre, `${a.songCount} tracks`, fmtLong(a.duration), a.playCount ? `${a.playCount} plays` : ''].filter(Boolean).join(' · ')}</p>
        <Actions songs={songs} />
      </Hero>
      <TrackTable songs={songs} cols={['track', 'title', ...(songs.some(s => s.artist !== a.artist) ? ['artist' as const] : []), 'bpm', 'key', 'rating', 'plays', 'time']} />
      {multiDisc && <p className="meta foot">Tracks are sorted by disc, then number.</p>}
    </div>
  )
}

// ---- artists --------------------------------------------------------------------------------------
export function Artists() {
  const { data, error } = useData(api.artists, [])
  const [q, setQ] = useState('')
  const dq = useDeferredValue(q.toLowerCase())
  const groups = useMemo(() => {
    const g = new Map<string, api.Artist[]>()
    for (const a of data ?? []) {
      if (dq && !a.name.toLowerCase().includes(dq)) continue
      const letter = /^[a-z]/i.test(a.name) ? a.name[0].toUpperCase() : '#'
      g.set(letter, [...(g.get(letter) ?? []), a])
    }
    return [...g].sort(([a], [b]) => (a === '#' ? -1 : b === '#' ? 1 : a.localeCompare(b)))
  }, [data, dq])
  return (
    <div className="page">
      <div className="page-head">
        <h1>Artists</h1>
        {data && <span className="meta">{data.length.toLocaleString()}</span>}
        <div className="tools"><Filter value={q} onChange={setQ} placeholder="Filter artists" /></div>
      </div>
      {!dq && data && <nav className="letters" aria-label="Jump to letter">{groups.map(([l]) => <a key={l} href={`#letter-${l}`} onClick={e => { e.preventDefault(); document.getElementById(`letter-${l}`)?.scrollIntoView() }}>{l}</a>)}</nav>}
      {error ? <Failed error={error} /> : !data ? <Loading /> : (
        <div className="index">
          {groups.map(([letter, list]) => (
            <section key={letter} id={`letter-${letter}`} className="index-group">
              <h2 className="divider">{letter}</h2>
              <ul>{list.map(a => <li key={a.id}><a href={href('artist', a.id)}>{a.name}</a><span>{a.albumCount}</span></li>)}</ul>
            </section>
          ))}
        </div>
      )}
    </div>
  )
}

const stripHtml = (s = '') => new DOMParser().parseFromString(s, 'text/html').body.textContent?.replace(/\s*Read more on Last\.fm\.?\s*$/i, '').trim() ?? ''

export function ArtistView({ id }: { id: string }) {
  const { data: a, error } = useData(() => api.artist(id), [id])
  const songs = useData(api.allSongs, [])
  const [bioOpen, setBioOpen] = useState(false)
  const top = useMemo(() => songs.data?.filter(s => s.artistId === id).sort((x, y) => (y.playCount ?? 0) - (x.playCount ?? 0) || (y.userRating ?? 0) - (x.userRating ?? 0)), [songs.data, id])
  if (error) return <Failed error={error} />
  if (!a) return <Loading />
  const albums = (a.album ?? []).slice().sort((x, y) => (y.year ?? 0) - (x.year ?? 0))
  const bio = stripHtml(a.info?.biography)
  const plays = top?.reduce((n, s) => n + (s.playCount ?? 0), 0)
  return (
    <div className="page">
      <Hero cover={a.coverArt ?? albums[0]?.coverArt} kicker="Artist" title={a.name} round>
        <p className="meta">{[`${a.albumCount} album${a.albumCount === 1 ? '' : 's'}`, top && `${top.length} tracks`, plays ? `${plays} plays` : ''].filter(Boolean).join(' · ')}</p>
        {bio && <p className={`bio ${bioOpen ? 'open' : ''}`} onClick={() => setBioOpen(o => !o)}>{bio}</p>}
        {top && <Actions songs={top} />}
      </Hero>
      {top && top.length > 0 && (
        <section className="shelf">
          <header><h2>Most played</h2></header>
          <TrackTable songs={top.slice(0, 10)} cols={['track', 'title', 'album', 'bpm', 'key', 'rating', 'plays', 'time']} />
        </section>
      )}
      <section className="shelf">
        <header><h2>Discography</h2></header>
        <div className="grid">{albums.map(al => <AlbumTile key={al.id} a={al} />)}</div>
      </section>
      {top && top.length > 10 && (
        <section className="shelf">
          <header><h2>Every track</h2></header>
          <TrackTable songs={top} cols={['title', 'album', 'year', 'bpm', 'key', 'rating', 'plays', 'time']} />
        </section>
      )}
    </div>
  )
}

// ---- songs ----------------------------------------------------------------------------------------
type Pick = string | null
function Pane({ title, items, value, onPick }: { title: string; items: { key: string; label: string; n: number }[]; value: Pick; onPick: (v: Pick) => void }) {
  return (
    <div className="pane" role="listbox" aria-label={title}>
      <div className="pane-head">{title}</div>
      <div className="pane-list">
        <button role="option" aria-selected={value === null} onClick={() => onPick(null)}>
          All <span className="n">({items.length.toLocaleString()} {title.toLowerCase()})</span>
        </button>
        {items.map(i => (
          <button key={i.key} role="option" aria-selected={value === i.key} onClick={() => onPick(value === i.key ? null : i.key)}>
            {i.label || <em>Unknown</em>} <span className="n">{i.n}</span>
          </button>
        ))}
      </div>
    </div>
  )
}
function tally(songs: Song[], key: (s: Song) => string, label: (s: Song) => string = key) {
  const m = new Map<string, { key: string; label: string; n: number }>()
  for (const s of songs) { const k = key(s); const e = m.get(k); e ? e.n++ : m.set(k, { key: k, label: label(s), n: 1 }) }
  return [...m.values()].sort((a, b) => a.label.localeCompare(b.label, undefined, { sensitivity: 'base' }))
}

/** MediaMonkey 4 style: Genre | Artist | Album column browser over one dense track list. */
export function Songs() {
  const { data, error } = useData(api.allSongs, [])
  const [q, setQ] = useState('')
  const [genre, setGenre] = useState<Pick>(null)
  const [artistSel, setArtist] = useState<Pick>(null)
  const [albumSel, setAlbum] = useState<Pick>(null)
  const [panes, setPanes] = useState(() => localStorage.getItem('crate.panes') !== 'off')
  const dq = useDeferredValue(q)
  const base = useMemo(() => data && filterSongs(data, dq), [data, dq])
  const byGenre = useMemo(() => base && (genre === null ? base : base.filter(s => (s.genre ?? '') === genre)), [base, genre])
  const byArtist = useMemo(() => byGenre && (artistSel === null ? byGenre : byGenre.filter(s => s.artist === artistSel)), [byGenre, artistSel])
  const list = useMemo(() => byArtist && (albumSel === null ? byArtist : byArtist.filter(s => s.albumId === albumSel)), [byArtist, albumSel])
  const genres = useMemo(() => base && tally(base, s => s.genre ?? ''), [base])
  const artistItems = useMemo(() => byGenre && tally(byGenre, s => s.artist), [byGenre])
  const albumItems = useMemo(() => byArtist && tally(byArtist, s => s.albumId, s => s.album), [byArtist])
  const total = useMemo(() => list?.reduce((n, s) => n + (s.duration || 0), 0), [list])
  const pickGenre = (g: Pick) => { setGenre(g); setArtist(null); setAlbum(null) }
  const pickArtist = (a: Pick) => { setArtist(a); setAlbum(null) }
  const togglePanes = () => setPanes(p => { try { localStorage.setItem('crate.panes', p ? 'off' : 'on') } catch { /* ignore */ } return !p })
  return (
    <div className="page">
      <div className="page-head">
        <h1>Songs</h1>
        {list && <span className="meta">{list.length.toLocaleString()} songs · {fmtLong(total)}</span>}
        <div className="tools">
          <Filter value={q} onChange={setQ} placeholder="Filter — try bpm:124-128 key:8A rating:4" />
          <button className="btn ghost" onClick={togglePanes} aria-pressed={panes}>{panes ? 'Hide browser' : 'Show browser'}</button>
        </div>
      </div>
      {error ? <Failed error={error} /> : !list ? <Loading label="Reading all 18,000 songs" /> : <>
        {panes && (
          <div className="panes">
            <Pane title="Genres" items={genres!} value={genre} onPick={pickGenre} />
            <Pane title="Artists" items={artistItems!} value={artistSel} onPick={pickArtist} />
            <Pane title="Albums" items={albumItems!} value={albumSel} onPick={setAlbum} />
          </div>
        )}
        <TrackTable dense songs={list} cols={['track', 'title', 'artist', 'album', 'genre', 'year', 'bpm', 'key', 'rating', 'plays', 'time']} empty="No songs match. Clear the filter or pick All." />
      </>}
    </div>
  )
}

// ---- playlists ------------------------------------------------------------------------------------
export function PlaylistView({ id }: { id: string }) {
  const { data: p, error } = useData(() => api.playlist(id), [id])
  const [q, setQ] = useState('')
  const dq = useDeferredValue(q)
  const songs = useMemo(() => p && filterSongs(p.entry ?? [], dq), [p, dq])
  if (error) return <Failed error={error} />
  if (!p) return <Loading />
  const parts = p.name.split('/').map(s => s.trim())
  return (
    <div className="page">
      <Hero cover={p.coverArt ?? p.entry?.[0]?.coverArt} title={parts.at(-1)!}
        kicker={<>{isSmart(p) ? <span className="badge">Smart</span> : 'Playlist'}{parts.length > 1 && <span className="crumbs">{parts.slice(0, -1).join(' / ')}</span>}</>}>
        <p className="meta">{[`${p.songCount} tracks`, fmtLong(p.duration)].join(' · ')}</p>
        <Actions songs={songs ?? []} />
      </Hero>
      {(p.entry?.length ?? 0) > 12 && <div className="page-tools"><Filter value={q} onChange={setQ} placeholder="Filter this playlist" /></div>}
      <TrackTable songs={songs ?? []} empty={isSmart(p) ? 'Nothing matches this smart playlist yet. It fills itself as you play music.' : 'This playlist is empty.'} />
    </div>
  )
}

// ---- search ---------------------------------------------------------------------------------------
export function Search({ q }: { q: string }) {
  const { data, error } = useData(() => api.search(q), [q])
  if (error) return <Failed error={error} />
  if (!data) return <Loading label="Searching" />
  const none = !data.song?.length && !data.album?.length && !data.artist?.length
  return (
    <div className="page">
      <div className="page-head"><h1>“{q}”</h1></div>
      {none && <div className="empty">Nothing found. Try fewer words, or filter Songs by bpm:/key:.</div>}
      {!!data.artist?.length && (
        <section className="shelf"><header><h2>Artists</h2></header>
          <div className="chips">{data.artist.map(a => <a key={a.id} className="chip" href={href('artist', a.id)}>{a.name}</a>)}</div>
        </section>
      )}
      {!!data.album?.length && <Shelf title="Albums" albums={data.album} />}
      {!!data.song?.length && <section className="shelf"><header><h2>Songs</h2></header><TrackTable songs={data.song} /></section>}
    </div>
  )
}

// ---- queue ----------------------------------------------------------------------------------------
export function Queue() {
  const { queue, index } = usePlayer()
  if (!queue.length) return <div className="page"><div className="page-head"><h1>Queue</h1></div><div className="empty">Nothing queued. Double-click any track to start.</div></div>
  const left = queue.slice(index + 1).reduce((n, s) => n + (s.duration || 0), 0)
  const from = Math.max(0, index - 20), to = Math.min(queue.length, index + 300)
  return (
    <div className="page">
      <div className="page-head"><h1>Queue</h1><span className="meta">{queue.length - index - 1} up next · {fmtLong(left)}</span></div>
      <ol className="queue" start={from + 1}>
        {/* ponytail: renders a window around the current track; virtualize if 18k-track queues get common */}
        {queue.slice(from, to).map((s, j) => { const i = from + j; return (
          <li key={s.id + i} className={i === index ? 'now' : i < index ? 'past' : ''}>
            <button className="q-main" onClick={() => jump(i)}>
              <Cover id={s.coverArt} size={80} />
              <span className="q-text"><span className="q-title">{s.title}</span><span className="q-sub">{s.artist}</span></span>
            </button>
            <span className="q-dj">{s.bpm ? <span className="num">{s.bpm}</span> : null}<KeyChip song={s} /></span>
            <span className="num q-time">{fmtTime(s.duration)}</span>
            {i !== index && <button className="q-x" aria-label={`Remove ${s.title}`} onClick={() => removeFromQueue(i)}>×</button>}
          </li>
        ) })}
      </ol>
      {to < queue.length && <p className="meta foot">…and {(queue.length - to).toLocaleString()} more.</p>}
    </div>
  )
}

// ---- spotify --------------------------------------------------------------------------------------
export function SpotifyView({ id }: { id: string }) {
  const { data: p, error } = useData(() => api.spotifyPlaylist(id), [id])
  const { zone, zones } = usePlayer()
  const [msg, setMsg] = useState('')
  const [q, setQ] = useState('')
  const dq = useDeferredValue(q)
  const songs = useMemo(() => p && filterSongs(p.tracks.map(t => ({ ...t, albumId: '' }) as Song), dq), [p, dq])
  if (error) return <Failed error={error} />
  if (!p || !songs) return <Loading />
  const here = zones.find(z => z.id === zone)
  const play = (list: Song[], i: number) => { setMsg(''); playSpotify(list.map(s => s.id), i).catch(e => setMsg(e.message)) }
  const total = p.tracks.reduce((n, t) => n + t.duration, 0)
  return (
    <div className="page">
      <Hero image={p.image ?? p.tracks[0]?.image} title={p.name} kicker={<><span className="badge sp">Spotify</span>{p.owner && <span className="crumbs">by {p.owner}</span>}</>}>
        <p className="meta">{p.tracks.length} tracks · {fmtLong(total)}{here ? ` · plays on ${here.name}` : ''}</p>
        <div className="actions">
          <button className="btn primary" onClick={() => play(songs, 0)} disabled={!songs.length}>▶ Play</button>
          <button className="btn" onClick={() => play(songs.slice().sort(() => Math.random() - 0.5), 0)} disabled={!songs.length}>Shuffle</button>
        </div>
        {(msg || !here) && <p className="meta sp-note" role="status">{msg || 'Spotify plays on a speaker or a Spotify app. Pick one with the speaker button at the bottom right.'}</p>}
      </Hero>
      {p.tracks.length > 12 && <div className="page-tools"><Filter value={q} onChange={setQ} placeholder="Filter this playlist" /></div>}
      <TrackTable songs={songs} cols={['track', 'title', 'artist', 'album', 'time']} onPlay={play} empty="This playlist is empty." />
    </div>
  )
}
