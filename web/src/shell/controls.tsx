import { useState } from 'react'
import { clockText } from '../library/models'
import { player } from '../player/player'
import { useStore } from '../state/store'
import { settings } from '../state/settings'
import { IconButton } from '../ui/controls'
import { Icon } from '../ui/Icon'
import { openMenu, type MenuItem } from '../ui/Menu'
import { Slider } from '../ui/Slider'

export function PlayPause({ size, className = '' }: { size: number; className?: string }) {
  const playing = useStore(player.state, (s) => s.playing)
  const buffering = useStore(player.state, (s) => s.playing && s.buffering)
  const label = playing ? '暂停' : '播放'
  return (
    <button type="button" className={`play-pause ${className}`} aria-label={label} title={label} data-buffering={buffering || undefined} onClick={() => player.toggle()}>
      <Icon name={playing ? 'pause' : 'play'} size={size} filled />
    </button>
  )
}

const REPEAT_LABEL = { off: '循环：关', all: '列表循环', one: '单曲循环' }

export function Transport({ size }: { size: 'bar' | 'large' }) {
  const shuffled = useStore(player.state, (s) => s.queue.unshuffled !== null)
  const repeat = useStore(player.state, (s) => s.queue.repeat)
  const [side, skip, main] = size === 'bar' ? [17, 19, 18] : [22, 32, 32]
  return (
    <div className={`transport ${size}`}>
      <IconButton icon="shuffle" size={side} label="随机播放" active={shuffled} onClick={() => player.toggleShuffle()} />
      <IconButton icon="previous" size={skip} filled label="上一首" onClick={() => player.previous()} />
      <PlayPause size={main} />
      <IconButton icon="next" size={skip} filled label="下一首" onClick={() => player.next()} />
      <IconButton icon={repeat === 'one' ? 'repeatOne' : 'repeat'} size={side} label={REPEAT_LABEL[repeat]} active={repeat !== 'off'} onClick={() => player.cycleRepeat()} />
    </div>
  )
}

export function Seek({ note }: { note?: string }) {
  const position = useStore(player.position, (p) => Math.floor(p / 250) * 250)
  const duration = useStore(player.state, (s) => s.duration)
  const [held, setHeld] = useState<number | null>(null)
  const shown = held ?? position
  return (
    <div className="seek">
      <span className="time">{clockText(shown)}</span>
      <Slider label="播放进度" value={position} max={duration} step={5_000} onDrag={setHeld} onChange={(value) => player.seek(value)}
        describe={(value) => `${clockText(value)}，共 ${clockText(duration)}`} />
      <span className="time">{clockText(duration)}</span>
      {note && <span className="note">{note}</span>}
    </div>
  )
}

export function Volume() {
  const volume = useStore(settings, (s) => (s.muted ? 0 : s.volume))
  return (
    <div className="volume" onWheel={(event) => player.setVolume(volume + (event.deltaY < 0 ? 0.04 : -0.04))}>
      <IconButton icon={volume === 0 ? 'volumeOff' : volume < 0.5 ? 'volumeLow' : 'volumeHigh'} size={18} label={volume === 0 ? '取消静音' : '静音'} onClick={() => player.toggleMute()} />
      <Slider label="音量" value={volume} max={1} step={0.05} onDrag={(value) => { if (value !== null) player.setVolume(value) }}
        onChange={(value) => player.setVolume(value)} describe={(value) => `${Math.round(value * 100)}%`} />
    </div>
  )
}

const SLEEP_CHOICES: [label: string, minutes: number][] = [
  ['15 分钟', 15], ['30 分钟', 30], ['45 分钟', 45], ['1 小时', 60], ['2 小时', 120], ['4 小时', 240], ['6 小时', 360], ['8 小时', 480],
]

export function sleepMenu(): MenuItem[] {
  const { sleep } = player.state.get()
  return [
    ...SLEEP_CHOICES.map(([label, minutes]) => ({ label, checked: sleep?.minutes === minutes, action: () => player.sleepIn(minutes) })),
    ...(sleep ? ['separator' as const, { label: '关闭睡眠定时', icon: 'close' as const, action: () => player.sleepIn(null) }] : []),
  ]
}

export const minutesLeft = (at: number): number => Math.max(1, Math.ceil((at - Date.now()) / 60_000))

export function SleepButton({ size = 18 }: { size?: number }) {
  const sleep = useStore(player.state, (s) => s.sleep)
  const title = () => (sleep ? `睡眠定时：剩余 ${minutesLeft(sleep.at)} 分钟` : '睡眠定时')
  return <IconButton icon="moon" size={size} label="睡眠定时" active={sleep !== null} onClick={(event) => openMenu(event, title(), sleepMenu())} />
}
