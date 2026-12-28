/** From package.json: "1.0.21" stands for version 1.0, build 21. */
declare const __APP_VERSION__: string

/** hls.js without the subtitles, alternate audio and DRM a music player has no use for. It ships no types of its own. */
declare module 'hls.js/light' {
  export { default } from 'hls.js'
}
