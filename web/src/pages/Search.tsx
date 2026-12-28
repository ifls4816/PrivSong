import { useDeferredValue, useEffect, useMemo, useRef, useState } from 'react'
import type { Track } from '../../shared/types'
import { api } from '../api'
import { artistLine } from '../library/models'
import { searchLibrary, type BestMatch } from '../library/search'
import { player } from '../player/player'
import { navigate, paths, useRoute } from '../router'
import { activity, forgetSearch, forgetSearches, recordSearch } from '../state/activity'
import { library } from '../state/library'
import { useStore } from '../state/store'
import { Button, EmptyState, IconButton, Spinner } from '../ui/controls'
import { Card, Shelf } from '../ui/cards'
import { Cover } from '../ui/Cover'
import { Icon } from '../ui/Icon'
import { SongList, SongRow } from '../ui/songs'

const FIRST_SONGS = 6

type Answer = { term: string; songs: Track[]; failed: boolean }

/** Asks the server when the library itself has no such song, once typing has paused. */
function useServerSearch(term: string, wanted: boolean): Answer | null {
  const [answer, setAnswer] = useState<Answer | null>(null)
  useEffect(() => {
    if (!wanted) return
    const request = new AbortController()
    const timer = setTimeout(() => {
      api.search(term, request.signal).then(
        (songs) => setAnswer({ term, songs, failed: false }),
        () => { if (!request.signal.aborted) setAnswer({ term, songs: [], failed: true }) },
      )
    }, 300)
    return () => { clearTimeout(timer); request.abort() }
  }, [term, wanted])
  return wanted && answer?.term === term ? answer : null
}

export function SearchPage() {
  const { query } = useRoute()
  const text = query.get('q') ?? ''
  const all = query.has('all')
  const term = useDeferredValue(text.trim())
  const l = useStore(library)
  const results = useMemo(() => searchLibrary(l, term), [l, term])
  const useServer = term !== '' && !results.songs.length
  const answer = useServerSearch(term, useServer)
  const input = useRef<HTMLInputElement>(null)

  useEffect(() => { if (!text) input.current?.focus({ preventScroll: true }) }, []) // eslint-disable-line react-hooks/exhaustive-deps -- on arriving only

  const type = (value: string) => navigate(value ? `/search?q=${encodeURIComponent(value)}` : '/search', { replace: true })
  const songs = results.songs.length ? results.songs : answer?.songs ?? []
  const play = (at: number) => { recordSearch(term); player.play(songs, at) }

  return (
    <div className="page search-page">
      <header className="page-header">
        <h1 className="unseen">搜索</h1>
        <form className="search-box" role="search" onSubmit={(event) => { event.preventDefault(); recordSearch(term); input.current?.blur() }}>
          <Icon name="search" size={18} />
          <input ref={input} type="search" value={text} onChange={(event) => type(event.target.value)} aria-label="搜索资料库" placeholder="歌曲、专辑、艺人" enterKeyHint="search" autoCapitalize="none" autoComplete="off" spellCheck={false} />
          {text && <IconButton icon="close" size={16} label="清除搜索词" onClick={() => { type(''); input.current?.focus() }} />}
        </form>
      </header>
      {!term ? <History onPick={type} /> : all ? (
        <>
          <div className="search-all"><IconButton icon="left" label="返回" onClick={() => navigate(`/search?q=${encodeURIComponent(term)}`, { replace: true })} /><h2>歌曲 · {term}</h2></div>
          <SongList tracks={songs} label="歌曲" onPlay={play} />
        </>
      ) : (
        <>
          {results.suggestions.length > 0 && (
            <div className="chips" aria-label="搜索建议" role="group">
              {results.suggestions.map((s) => <button key={s} type="button" onClick={() => { type(s); recordSearch(s) }}>{s}</button>)}
            </div>
          )}
          {results.best && <><h2 className="section">最佳匹配</h2><Best match={results.best} term={term} play={() => play(0)} /></>}
          {songs.length > 0 && (
            <>
              <div className="section-row">
                <h2 className="section">歌曲</h2>
                {songs.length > FIRST_SONGS && <button type="button" className="text-button" onClick={() => { recordSearch(term); navigate(`/search?q=${encodeURIComponent(term)}&all`, { replace: true }) }}>查看全部</button>}
              </div>
              <div className="songs">{songs.slice(0, FIRST_SONGS).map((track, i) => <SongRow key={track.id} track={track} onPlay={() => play(i)} />)}</div>
            </>
          )}
          {results.artists.length > 0 && (
            <Shelf title="艺人">
              {results.artists.map((a) => <Card key={a.name} title={a.name} detail={`${a.tracks.length} 首`} cover={a.tracks[0]?.cover} icon="person" round to={paths.artist(a.name)} />)}
            </Shelf>
          )}
          {results.albums.length > 0 && (
            <Shelf title="专辑">
              {results.albums.map((a) => <Card key={a.id} title={a.title} detail={a.artist} cover={a.tracks[0]?.cover} icon="album" to={paths.album(a.id)} play={() => player.play(a.tracks)} />)}
            </Shelf>
          )}
          {!songs.length && !results.albums.length && !results.artists.length && (
            useServer && !answer ? <Spinner label="正在搜索服务器" /> : <EmptyState icon="search">{answer?.failed ? '搜索服务器失败，请稍后重试' : `没有找到「${term}」`}</EmptyState>
          )}
        </>
      )}
    </div>
  )
}

function Best({ match, term, play }: { match: BestMatch; term: string; play: () => void }) {
  const { title, detail, cover, open } = match.kind === 'song'
    ? { title: match.song.title, detail: `歌曲 · ${artistLine(match.song)}`, cover: match.song.cover, open: play }
    : match.kind === 'album'
      ? { title: match.album.title, detail: `专辑 · ${match.album.artist}`, cover: match.album.tracks[0]?.cover, open: () => navigate(paths.album(match.album.id)) }
      : { title: match.artist.name, detail: '艺人', cover: match.artist.tracks[0]?.cover, open: () => navigate(paths.artist(match.artist.name)) }
  return (
    <button type="button" className="best" onClick={() => { recordSearch(term); open() }}>
      <Cover cover={cover} size={72} round={match.kind === 'artist'} />
      <span className="song-text"><span className="best-title ellipsis">{title}</span><span className="song-detail">{detail}</span></span>
      {match.kind === 'song' ? <Icon name="play" size={20} filled /> : <Icon name="right" size={20} />}
    </button>
  )
}

function History({ onPick }: { onPick: (term: string) => void }) {
  const searches = useStore(activity, (a) => a.searches)
  if (!searches.length) return <EmptyState icon="search">输入关键字搜索资料库</EmptyState>
  return (
    <>
      <div className="section-row"><h2 className="section">搜索历史</h2><Button look="plain" onClick={forgetSearches}>清空历史</Button></div>
      <ul className="plain-list">
        {searches.map((term) => (
          <li key={term}>
            <button type="button" onClick={() => onPick(term)}><Icon name="history" size={18} /><span className="ellipsis">{term}</span></button>
            <IconButton icon="close" size={16} label={`移除搜索记录：${term}`} onClick={() => forgetSearch(term)} />
          </li>
        ))}
      </ul>
    </>
  )
}
