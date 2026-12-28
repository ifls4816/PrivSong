const TYPES = { m3u8: 'application/vnd.apple.mpegurl', mp4: 'audio/mp4', m4s: 'audio/iso.segment' }

export const contentType = (name) => TYPES[name.split('.').pop()] ?? 'application/octet-stream'

/** The files of a prepared HLS transcode. */
export const FORMATS_BY_NAME = new Set(['preset.m3u8', 'init.mp4', ...Array.from({ length: 5 }, (_, i) => `seg${i}.m4s`)])
