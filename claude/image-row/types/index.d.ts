/** One pasted image: `file` and `ratio` (width / height) are absent when it is not a PNG. */
export type Picture = { n: number; file?: string; ratio?: number }

declare module 'claude-code' {
  interface PluginState {
    'image-row': { pictures: Picture[] }
  }
}
