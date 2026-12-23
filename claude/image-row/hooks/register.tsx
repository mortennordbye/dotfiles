import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { Picture } from '../types'

const pictures = atom({ plugin: 'image-row', key: 'pictures' } as const, [])

const CELL_RATIO = 2.1 // a terminal cell is about twice as high as it is wide
const HEIGHTS = [6, 4, 3] // rows of picture, the first that fits
const FRAME = 2 // a border on each side
const LABEL_ROW = 1

// The draft's images now, so a slow scan of an older draft does not win.
let current = ''
let shown: number[] = []

const numbersIn = (text: string) => [
  ...new Set([...text.matchAll(/\[Image #(\d+)\]/g)].map(m => Number(m[1]))),
]

// Claude Code saves a pasted image as <temp>/claude-<uid>/<project>/<session>/images/<n>.png
async function imagesFolder($: EngineInterface) {
  const { transcriptPath, scratchpadDir } = await $.session.info()
  const project = transcriptPath.split('/').at(-2)
  const root = scratchpadDir?.match(/^.*?\/claude-\d+(?=\/)/)?.[0]

  return root && project ? `${root}/${project}/${await $.session.id()}/images` : undefined
}

async function load($: EngineInterface, folder: string, n: number): Promise<Picture | undefined> {
  const file = `${folder}/${n}.png`

  if (!(await $.fs.exists(file))) {
    return undefined
  }

  const { base64 } = await $.fs.read(file, { as: 'bytes', length: 24 })
  const bytes = Uint8Array.from(atob(base64), c => c.charCodeAt(0))

  if (bytes.length < 24) {
    return undefined
  }

  const header = new DataView(bytes.buffer)
  const isPng = header.getUint32(0) === 0x89504e47

  return isPng ? { n, file, ratio: header.getUint32(16) / header.getUint32(20) } : { n }
}

async function scan($: EngineInterface, text: string) {
  const numbers = numbersIn(text)
  const key = numbers.join()

  if (key === current) {
    return
  }

  current = key
  shown = numbers
  const folder = numbers.length > 0 ? await imagesFolder($) : undefined

  // The tag is in the draft a moment before its file is on disk.
  for (let attempt = 0; attempt < 15; attempt += 1) {
    const found = folder ? await Promise.all(numbers.map(n => load($, folder, n))) : []

    if (key !== current) {
      return
    }

    await update($, pictures, () => numbers.map((n, i) => found[i] ?? { n }))

    if (!folder || found.every(Boolean)) {
      return
    }

    await $.clock.sleep(200)
  }
}

const columnsOf = (p: Picture, rows: number, max: number) =>
  Math.max(`Image #${p.n}`.length, Math.min(max, Math.round(rows * CELL_RATIO * (p.ratio ?? 1))))

/** How many lines of frames the pictures take when they wrap at `width`. */
function linesOf(list: readonly Picture[], rows: number, width: number) {
  let lines = 1
  let used = 0

  for (const p of list) {
    const columns = columnsOf(p, rows, width - FRAME) + FRAME

    if (used > 0 && used + 1 + columns > width) {
      lines += 1
      used = 0
    }

    used += (used > 0 ? 1 : 0) + columns
  }

  return lines
}

export const register: Register = on => {
  // Not awaited: typing must not wait for the disk.
  on('prompt.edit', async ($, e, next) => {
    const result = await next(e)
    void scan($, result.text)

    return result
  })

  on('prompt.change', async ($, e, next) => {
    const isPasted = numbersIn(e.text).some(n => !shown.includes(n))
    void scan($, e.text)
    const result = await next(e)

    // Claude's own preview shows while the cursor touches a tag, which would
    // draw a new picture twice. A space moves the cursor off it.
    if (isPasted && e.origin.kind !== 'plugin' && /\[Image #\d+\]$/.test(e.text.slice(0, e.cursor))) {
      void $.prompt.fill({ text: ' ', mode: 'insert' })
    }

    return result
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    const list = await read($, pictures)

    if (e.surface !== 'terminal' || e.props.hasSurvey || list.length === 0) {
      return next(e)
    }

    const { Box, Image, Text } = $.ui.resolve(e)
    const width = e.props.bodyColumns
    const isFitting = (rows: number) =>
      linesOf(list, rows, width) * (rows + LABEL_ROW + FRAME) <= e.props.maxRows
    const rows = HEIGHTS.find(isFitting) ?? HEIGHTS[HEIGHTS.length - 1]!

    return (
      <Box flexDirection="row" flexWrap="wrap" columnGap={1}>
        {list.map(p => (
          <Box key={String(p.n)} flexDirection="column" borderStyle="round" borderColor="promptBorder">
            <Text bold>{`Image #${p.n}`}</Text>
            {p.file ? (
              <Image
                source={{ file: p.file, format: 'png' }}
                columns={columnsOf(p, rows, width - FRAME)}
                rows={rows}
                alt={`Image #${p.n}`}
              />
            ) : (
              <Text dimColor>no preview</Text>
            )}
          </Box>
        ))}
      </Box>
    )
  })
}
