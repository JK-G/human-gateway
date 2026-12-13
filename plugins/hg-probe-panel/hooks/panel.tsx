// hg-probe panel: eight checks of what a pane beside the chat can do for hg.
//
// It opens only when the person asks: /hg-probe-panel, or the hg-probe skill, which is the way in where a module's
// command does not run. A session that asks for neither gets no pane and no file.
// It writes only in the working folder: .hg-probe-panel (the results, which the hg-probe skill reads) and
// hg-probe-panel/ (the files the checks work on). No path, name or address goes into the results.
import type { EngineInterface, Register, RenderSurface } from 'claude-code'

const VERSION = '0.2.0'
const PANE = 'hg-probe'
const COMMAND = 'hg-probe-panel'
const RESULTS = '.hg-probe-panel'
const DIR = 'hg-probe-panel'
const CARD = `${DIR}/karta.md`
const EDITED = `${DIR}/do-edycji.md`
const DECK = `${DIR}/karty`
const STAGES = ['Teraz', 'Potem', 'Kiedyś']
const CARD_TEXT = `---\netap: ${STAGES[0]}\n---\n\nKarta próbna wtyczki hg-probe-panel.\n`
const EDITED_TEXT = 'Dopisz tu dowolne słowo i zapisz plik.\n'
const EVENT_WAIT_MS = 5000
const DECK_SIZE = 50
const ROUNDS = 5

const CHECKS = [
  ['komenda', 'Otwarcie komendą'],
  ['przeciaganie', 'Przeciąganie karty'],
  ['proces', 'Zmiana etapu przyciskiem'],
  ['czat', 'Przycisk, który pisze do czatu'],
  ['edytor', 'Zmiana karty w edytorze'],
  ['okno', 'Zmniejszony panel'],
  ['pamiec', 'Zamknięcie i ponowne otwarcie'],
  ['daty', 'Czas sprawdzania 50 kart'],
] as const

type Check = (typeof CHECKS)[number][0]
type Key = Check | 'miejsca' | 'wejscie' | 'wersja'
type Lines = Partial<Record<Key, string>>

const KEYS: readonly Key[] = ['wersja', 'wejscie', 'miejsca', ...CHECKS.map(([id]) => id)]
const YES = 'działa'
const NO = 'nie działa'
const NOT_HERE = 'nie dotyczy'
const NOT_YET = 'nie sprawdzono'
const NOT_AT_START = 'plik był przy starcie rozmowy: nie'

// What is known, by surface: read from the file at each opening, then kept in step with it. `changed` holds the keys
// this session found and has not written yet: only those go over what the file holds, so an older chat left open
// never puts its old results back.
const found = new Map<string, Lines>()
const changed = new Map<string, Set<Key>>()
const steps = new Map<string, number>()
const seats = new Map<string, Map<string, number>>()
const seatNow = new Map<string, string>()
const drag = new Map<string, string>()
const faulted = new Set<string>()
const edit = { baseline: 0, changedAt: 0, heardFor: 0, isWatched: false, existedAtStart: false }
let base = ''
let hidden: string[] = []
let opening: string | undefined
let stage = 0
let isBusy = false
let unsaved = ''
let timer: { cancel: () => void } | undefined
let saving: Promise<void> = Promise.resolve()

/** The folder the session started in: a later `cd` of Claude must not split the files. */
const at = (path: string) => `${base}/${path}`

// ---- the results file -----------------------------------------------------------------------------------------------

function parse(text: string): Map<string, Lines> {
  const all = new Map<string, Lines>()
  let lines: Lines | undefined
  for (const raw of text.split(/\r?\n/)) {
    const head = /^\[(\w+)\]$/.exec(raw)
    if (head?.[1]) {
      lines = {}
      all.set(head[1], lines)
      continue
    }
    const row = /^(\w+): (.*)$/.exec(raw)
    const key = KEYS.find(one => one === row?.[1])
    if (lines && key && row?.[2]) lines[key] = row[2]
  }

  return all
}

function print(all: Map<string, Lines>): string {
  const out = [`hg-probe-panel ${VERSION}: wyniki sprawdzenia panelu`]
  for (const [surface, lines] of all) {
    out.push('', `[${surface}]`)
    for (const key of KEYS) {
      const value = lines[key]
      if (value !== undefined) out.push(`${key}: ${value}`)
      else if (CHECKS.some(([id]) => id === key)) out.push(`${key}: ${NOT_YET}`)
    }
  }

  return `${out.join('\n')}\n`
}

type Stored = { all: Map<string, Lines>; version: number | undefined }

/** Only a file that is not there reads as empty. Any other failure rejects, or a save would drop what it holds. */
async function stored($: EngineInterface): Promise<Stored> {
  const stat = await $.fs.stat(at(RESULTS)).catch(error => {
    if (/ENOENT/.test(String(error))) return undefined
    throw error
  })

  return stat ? { all: parse(await $.fs.read(at(RESULTS))), version: stat.version } : { all: new Map(), version: 0 }
}

function of(surface: string): Lines {
  const lines = found.get(surface) ?? {}
  found.set(surface, lines)

  return lines
}

function put(surface: string, key: Key, text: string): void {
  if (of(surface)[key] === text) return
  of(surface)[key] = text
  changed.set(surface, (changed.get(surface) ?? new Set<Key>()).add(key))
}

function take(all: Map<string, Lines>): void {
  for (const [surface, lines] of all) {
    const mine = of(surface)
    for (const key of KEYS) {
      const value = lines[key]
      if (value !== undefined && value !== NOT_YET && !changed.get(surface)?.has(key)) mine[key] = value
    }
  }
}

async function write($: EngineInterface): Promise<void> {
  // Another session may write between the read and the write: the version tells, and the merge is made again.
  for (let round = 0; round < 8; round += 1) {
    const { all, version } = await stored($)
    // No file: the first write, or the person removed it while the chat was open. Everything known goes in.
    const news = version === 0 ? [...found].map(([surface, lines]) => [surface, KEYS.filter(key => lines[key] !== undefined)] as const) : [...changed]
    const sent = news.flatMap(([surface, keys]) => [...keys].map(key => [surface, key, found.get(surface)?.[key]] as const))
    for (const [surface, key, value] of sent) all.set(surface, { ...all.get(surface), [key]: value })
    const isSet = version === undefined
      ? await $.fs.write(at(RESULTS), print(all)).then(() => true)
      : (await $.fs.write(at(RESULTS), print(all), { ifVersion: version })).isSet
    if (!isSet) continue
    for (const [surface, key, value] of sent) if (found.get(surface)?.[key] === value) changed.get(surface)?.delete(key)
    take(all)

    return
  }
  throw new Error('plik zmienia inna rozmowa')
}

function save($: EngineInterface): Promise<void> {
  saving = saving.then(() => write($)).then(
    () => {
      unsaved = ''
    },
    error => {
      // The pane still shows each result and says that the file does not hold it.
      unsaved = `Nie udało się zapisać pliku ${RESULTS}: ${short(error)}. Zrób zrzut ekranu z wynikiem.`
      $.ui.invalidate('ui.render')
    },
  )

  return saving
}

async function record($: EngineInterface, surface: string, key: Check | 'wejscie', text: string): Promise<void> {
  const when = new Date(await $.clock.now()).toISOString().slice(0, 16).replace('T', ' ')
  put(surface, key, `${text} (${when} UTC)`)
  $.ui.invalidate('ui.render')
  await save($)
}

/**
 * One line of an error with every path taken out: the file goes to another person. A path runs to its closing quote,
 * to ": " or to the end of the line, so a name with a space or an apostrophe goes whole; taking out too much is fine.
 */
function short(error: unknown): string {
  let text = error instanceof Error ? error.message : String(error)
  for (const path of hidden) text = text.replaceAll(path, '<ścieżka>')
  const noPaths = text
    .replace(/(['"])(?:[A-Za-z]:[\\/]|[\\/~]|<ścieżka>).*\1/g, '<ścieżka>')
    .replace(/(^|[\s(=,;:|>])(?:[A-Za-z]:[\\/]|[\\/]+(?=[^\s\\/])|~[\\/])[^\n]*?(?=['"]|: |$)/gm, '$1<ścieżka>')
    .replace(/<ścieżka>[\\/][^\n]*?(?=['"]|: |$)/gm, '<ścieżka>')

  return noPaths.replace(/\s+/g, ' ').trim().slice(0, 200)
}

// ---- opening --------------------------------------------------------------------------------------------------------

/** The two checks a surface has nothing for: their answer is known before anyone clicks. */
function skip(surface: string): void {
  if (surface === 'vscode' || surface === 'mobile') put(surface, 'przeciaganie', `${NOT_HERE}. Ta aplikacja nie ma obszaru do przeciągania`)
  if (surface !== 'desktop') put(surface, 'okno', `${NOT_HERE}. Panel zmniejsza się tylko w aplikacji Claude na komputerze`)
}

function isDone(surface: string, id: Check): boolean {
  const text = of(surface)[id]
  // Where the folder was not there yet, that may be the reason: hg's cards are there, so a new chat asks again.
  if (id === 'edytor' && text?.startsWith(NO) && text.includes(NOT_AT_START) && edit.existedAtStart) return false

  return text !== undefined
}

function firstOpen(surface: string, from = 0): number {
  const at = CHECKS.findIndex(([id], index) => index >= from && !isDone(surface, id))

  return at < 0 ? CHECKS.length : at
}

/** The files the checks work on. The edited file goes back to its first text until its check has a result here. */
async function prepare($: EngineInterface, surface: string): Promise<void> {
  const card = await $.fs.read(at(CARD)).catch(() => undefined)
  if (card === undefined) await $.fs.write(at(CARD), CARD_TEXT)
  stage = Math.max(0, STAGES.findIndex(name => (card ?? CARD_TEXT).includes(`etap: ${name}`)))
  const text = await $.fs.read(at(EDITED)).catch(() => undefined)
  if (text === undefined || (text !== EDITED_TEXT && !isDone(surface, 'edytor'))) await $.fs.write(at(EDITED), EDITED_TEXT)
  edit.baseline = (await $.fs.stat(at(EDITED))).mtimeMs
  edit.changedAt = 0
}

const tokenFile = (surface: string) => at(`${DIR}/pamiec-${surface}.txt`)
const tokenKey = (surface: string) => `otwarcie ${surface} ${base}`

/** Check 7, read before the pane opens: is what the last opening wrote still in the plugin's store and in a file? */
async function recall($: EngineInterface, surface: string, isKnown: boolean): Promise<string | undefined> {
  const held = await $.store.get(tokenKey(surface)).catch(() => undefined)
  const kept = await $.fs.read(tokenFile(surface)).catch(() => undefined)
  // The store outlives the folder: with no results here, this is a first opening in a folder made again.
  if (kept === undefined && (held === undefined || !isKnown)) return undefined
  const isHeld = held !== undefined && (kept === undefined || held === kept)

  return `${isHeld && kept !== undefined ? YES : NO}. Po ponownym otwarciu: pamięć wtyczki ${isHeld ? 'jest' : 'nie ma'}, plik ${kept === undefined ? 'nie ma' : 'jest'}`
}

/** Check 7, after the pane is drawn: only an opening the person saw can be closed and opened again. */
async function remember($: EngineInterface, surface: string): Promise<void> {
  const token = String(await $.clock.now())
  const refused: string[] = []
  await $.store.set(tokenKey(surface), token).catch(error => refused.push(`pamięć wtyczki: ${short(error)}`))
  await $.fs.write(tokenFile(surface), token).catch(error => refused.push(`plik: ${short(error)}`))
  if (refused.length > 0) await record($, surface, 'pamiec', `${NO}. Zapis odrzucony: ${refused.join('; ')}`)
}

function tick($: EngineInterface): void {
  timer?.cancel()
  timer = $.clock.every(1000, () => void watchDates($).catch(() => undefined))
}

async function settle($: EngineInterface): Promise<void> {
  if (base === '') base = (await $.session.cwd()).replace(/[\\/]+$/, '')
  const known = [base, $.plugin.root]
  hidden = known.flatMap(path => [path, path.replaceAll('\\', '/'), path.replaceAll('/', '\\'), path.replaceAll('\\', '\\\\')])
    .filter(path => path.length > 3).sort((a, b) => b.length - a.length)
}

async function open($: EngineInterface, how: 'komenda' | 'umiejętność'): Promise<string> {
  await settle($)
  const surface = (await $.session.surfaces().catch(() => []))[0] ?? 'brak'
  const earlier = await stored($).then(one => one.all, () => new Map<string, Lines>())
  take(earlier)
  if (surface !== 'brak') skip(surface)
  const version = await $.session.version().catch(() => undefined)
  put(surface, 'wersja', `Claude Code ${version?.version ?? 'nieznana'}`)
  const isUp = (await $.ui.panes().catch(() => [])).some(pane => pane.id === PANE && pane.isPlaced)
  await prepare($, surface).catch(error => record($, surface, 'wejscie', `pliki próbne: ${short(error)}`))
  const again = isUp || surface === 'brak' ? undefined : await recall($, surface, earlier.has(surface))
  if (!steps.has(surface) || steps.get(surface) === 0) steps.set(surface, firstOpen(surface, how === 'komenda' ? 1 : 0))

  const answer = await $.ui.open({ id: PANE, title: 'hg-probe', columns: 60 }).then(
    result => (result.isPlaced ? '' : short(result.reason)),
    error => `odmowa: ${short(error)}`,
  )
  if (surface !== 'brak') tick($)
  if (how === 'komenda') {
    opening = answer === '' ? `${YES}. Panel się narysował` : `${NO}. Panel się nie narysował: ${answer}`
    await record($, surface, 'komenda', opening)
  } else {
    await record($, surface, 'wejscie', answer === '' ? 'panel otworzyła umiejętność hg-probe' : `umiejętność hg-probe nie otworzyła panelu: ${answer}`)
  }
  if (answer === '' && !isUp) {
    if (again !== undefined) await record($, surface, 'pamiec', again)
    await remember($, surface)
  }

  return answer
}

// ---- the checks -----------------------------------------------------------------------------------------------------

// The card changes on disk only when bash starts, the working folder is the session's and the plugin's files are
// visible to it: what hg-tool needs. $1 the card, $2 the stage, $3 a file of this plugin.
// One line: where Windows reaches bash through cmd.exe, an argument with a line end is refused.
const MOVE = [
  'test -f "$1" || { echo "folder=nie"; exit 3; }',
  'sed "s/^etap: .*/etap: $2/" "$1" > "$1.tmp" && mv "$1.tmp" "$1" || exit 4',
  'echo "system=$(uname -s)"',
  'if test -f "$3"; then echo "wtyczka=tak"; else echo "wtyczka=nie"; fi',
  // On a Mac with no developer tools python3 opens Apple's installer, so it is not asked there.
  'if test "$(uname -s)" = Darwin && ! xcode-select -p >/dev/null 2>&1; then echo "python=nie-sprawdzono"; exit 0; fi',
  'p=nie; for c in python3 python py; do if "$c" -c "import sys; sys.exit(sys.version_info < (3, 9))" >/dev/null 2>&1; then p=$c; break; fi; done; echo "python=$p"',
].join('; ')

/** Where bash may be. Git for Windows often puts only git on the PATH, so its own folder is asked for too. */
async function shells($: EngineInterface, isWindows: boolean): Promise<[string, string][]> {
  const list: [string, string][] = [['bash z PATH', 'bash']]
  const named = await $.env.get('CLAUDE_CODE_GIT_BASH_PATH').catch(() => undefined)
  if (named) list.push(['bash z ustawienia Claude Code', named])
  if (!isWindows) return list // and git alone opens the same installer on a Mac
  const git = await $.process.run(['git', '--exec-path'], { timeoutMs: 10000 }).then(one => one.stdout.trim(), () => '')
  const root = /^([A-Za-z]:[\\/].*?)[\\/](?:mingw|clangarm)\w*[\\/]/.exec(git)?.[1]
  if (root) list.push(['bash z folderu Gita', `${root}/bin/bash.exe`])

  return list
}

async function move($: EngineInterface, surface: string): Promise<void> {
  const next = (stage + 1) % STAGES.length
  const name = STAGES[next] ?? ''
  const tried: string[] = []
  const isWindows = /^([A-Za-z]:|\\\\)/.test(base)
  let isMoved = false
  for (const [label, bash] of await shells($, isWindows)) {
    const ran = await $.process.run([bash, '-c', MOVE, 'hg-probe', CARD, name, `${$.plugin.root}/hooks/hooks.json`], { cwd: base, timeoutMs: 20000 })
      .then(one => ({ code: one.exitCode, text: one.stdout, error: one.stderr }), error => ({ code: -1, text: '', error: short(error) }))
    const text = await $.fs.read(at(CARD)).catch(() => '')
    const didMove = ran.code === 0 && text.includes(`etap: ${name}`)
    // On Windows "bash" may be the one of WSL: it moves the card, but hg's tools would run in another system.
    const isOther = isWindows && /^system=Linux$/m.test(ran.text)
    isMoved = didMove && !isOther
    const facts = ran.text.trim().split(/\r?\n/).filter(line => /^[a-z]+=[\w.-]+$/.test(line)).join(', ')
    tried.push(`${label}: ${didMove ? `zmienił kartę${isOther ? ', ale to WSL' : ''}` : `kod ${ran.code}`}${facts ? `, ${facts}` : ''}${didMove ? '' : `, ${short(ran.error) || 'bez komunikatu'}`}`)
    if (isMoved) break
  }
  if (isMoved) stage = next
  await record($, surface, 'proces', `${isMoved ? YES : NO}. ${tried.join(' | ')}`)
}

async function say($: EngineInterface, surface: string): Promise<void> {
  await $.prompt.submit({ text: 'To próba przycisku z panelu hg-probe. Odpowiedz jednym słowem: działa.' }).then(
    result => record($, surface, 'czat', 'text' in result && result.drop === undefined ? `${YES}. Wiadomość weszła do rozmowy` : `${NO}. Wiadomość została zatrzymana`),
    error => record($, surface, 'czat', `${NO}. Odmowa: ${short(error)}`),
  )
}

async function editedNow($: EngineInterface): Promise<number | undefined> {
  const text = await $.fs.read(at(EDITED)).catch(() => undefined)
  if (text === undefined || text === EDITED_TEXT) return undefined

  return (await $.fs.stat(at(EDITED))).mtimeMs
}

const startNote = () => (edit.existedAtStart ? 'plik był przy starcie rozmowy: tak' : NOT_AT_START)

/** The surfaces whose pane stands at the step of the edited file. */
const editing = () => [...seatNow.keys()].filter(surface => CHECKS[steps.get(surface) ?? -1]?.[0] === 'edytor')

/** The engine said a watched file changed. */
async function onChanged($: EngineInterface, kind: string): Promise<void> {
  const heardAt = await $.clock.now()
  const date = await editedNow($)
  if (date === undefined) return
  edit.heardFor = date
  edit.baseline = date
  edit.changedAt = 0
  for (const surface of editing()) {
    await record($, surface, 'edytor', `${YES}. Powiadomienie o zmianie (${kind}) po ${Math.max(0, Math.round(heardAt - date))} ms od zapisu, ${startNote()}`)
  }
}

/** Once a second while the pane is up: the fallback, which asks the disk for the file's date. */
async function watchDates($: EngineInterface): Promise<void> {
  if (editing().length === 0) return
  const now = await $.clock.now()
  if (edit.changedAt === 0) {
    const date = (await $.fs.stat(at(EDITED))).mtimeMs
    if (date === edit.baseline || (await editedNow($)) === undefined || edit.heardFor === date) return
    edit.baseline = date
    edit.changedAt = now

    return
  }
  if (now - edit.changedAt < EVENT_WAIT_MS) return
  edit.changedAt = 0
  if (edit.heardFor === edit.baseline) return
  const why = edit.isWatched ? 'folder zgłoszony do obserwowania' : 'start rozmowy nie został usłyszany'
  const next = edit.existedAtStart ? '' : '. Powtórz ten krok w nowej rozmowie w tym folderze'
  for (const surface of editing()) {
    await record($, surface, 'edytor', `${NO}. Powiadomienie nie przyszło w ${EVENT_WAIT_MS / 1000} s (${why}, ${startNote()}). Zmianę widać po dacie pliku${next}`)
  }
}

/** A pane takes the small form when it is first shown, so one that stands is closed and opened again. */
async function shrink($: EngineInterface): Promise<void> {
  await $.ui.close({ id: PANE })
  await $.ui.open({ id: PANE, title: 'hg-probe', placement: 'widget' })
  tick($)
}

function median(values: number[]): number {
  return [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)] ?? 0
}

async function measure($: EngineInterface, surface: string): Promise<void> {
  const paths = Array.from({ length: DECK_SIZE }, (_, one) => at(`${DECK}/${String(one + 1).padStart(2, '0')}.md`))
  const body = `---\netap: ${STAGES[0]}\n---\n\n${'Wiersz karty próbnej.\n'.repeat(40)}`
  try {
    for (const path of paths) await $.fs.write(path, body)
    const ways: [string, () => Promise<unknown>][] = [
      ['data każdej karty po kolei', async () => { for (const path of paths) await $.fs.stat(path) }],
      ['data każdej karty naraz', () => Promise.all(paths.map(path => $.fs.stat(path)))],
      ['lista folderu z datami', () => $.fs.list(at(DECK))],
      ['treść wszystkich kart naraz', () => Promise.all(paths.map(path => $.fs.read(path)))],
    ]
    const said: string[] = []
    for (const [label, run] of ways) {
      const times: number[] = []
      for (let round = 0; round < ROUNDS; round += 1) {
        const from = await $.clock.now()
        await run()
        times.push((await $.clock.now()) - from)
      }
      said.push(`${label} ${Math.round(median(times))} ms`)
    }
    await record($, surface, 'daty', `${YES}. ${DECK_SIZE} kart, środkowy z ${ROUNDS} pomiarów: ${said.join(', ')}`)
  } catch (error) {
    await record($, surface, 'daty', `${NO}. ${short(error)}`)
  } finally {
    for (const path of paths) await $.fs.remove(path).catch(() => undefined)
    await $.fs.remove(at(DECK)).catch(() => undefined)
  }
}

/** The person says a check does not work here; what the module itself saw goes beside it. */
function refusal(surface: string, id: Check): string {
  const seen = id === 'przeciaganie'
    ? `panel zauważył: ${drag.get(surface) ?? 'nic'}`
    : id === 'okno' ? `zmniejszony panel się narysował: ${seats.get(surface)?.has('widget') ? 'tak' : 'nie'}`
      : id === 'edytor' ? startNote() : ''

  return `${NO}. Zgłosiła to osoba${seen ? `, ${seen}` : ''}`
}

/** Never waits for a check under way: a message that hangs is one of the things the person reports here. */
function giveUp($: EngineInterface, surface: string, id: Check): Promise<void> {
  isBusy = false

  return record($, surface, id, refusal(surface, id))
}

function go($: EngineInterface, surface: string, to: number): void {
  steps.set(surface, Math.min(CHECKS.length, Math.max(0, to)))
  $.ui.invalidate('ui.render')
}

// ---- hooks ----------------------------------------------------------------------------------------------------------

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.command.register({ name: COMMAND, description: 'Otwiera panel próbny hg obok czatu i prowadzi przez osiem sprawdzeń' })

    return next(e)
  })

  // The only moment a session takes paths to watch. Nothing is written and nothing opens. The folder is named, not the
  // file: seen on Windows (2.1.346), a folder is watched even when it is made later, a file only when it was there.
  on('classic.SessionStart', async ($, e, next) => {
    const result = await next(e)
    base = e.cwd.replace(/[\\/]+$/, '')
    edit.isWatched = true
    edit.existedAtStart = await $.fs.exists(at(EDITED)).catch(() => false)
    const path = base.includes('\\') ? at(DIR).replaceAll('/', '\\') : at(DIR)

    return { ...result, watchPaths: [...(result?.watchPaths ?? []), path] }
  })

  on('classic.FileChanged', async ($, e, next) => {
    if (e.file_path.replaceAll('\\', '/').toLowerCase().endsWith(`/${EDITED}`)) void onChanged($, e.event).catch(() => undefined)

    return next(e)
  })

  on('command.run', { command: COMMAND }, async $ => {
    const refused = await open($, 'komenda')

    return { text: refused === '' ? 'Panel hg-probe jest otwarty obok czatu.' : `Panel się nie otworzył: ${refused}. Wynik zapisałem w pliku ${RESULTS}.` }
  })

  on('skill.prompt', async ($, e, next) => {
    if (/^(hg-probe:)?sprawdz$/.test(e.skill) && (e.pluginName === undefined || e.pluginName === 'hg-probe')) {
      await open($, 'umiejętność').catch(() => undefined)
    }

    return next(e)
  })

  on('ui.close', async ($, e, next) => {
    if (e.id === PANE) {
      timer?.cancel()
      timer = undefined
    }

    return next(e)
  })

  on('ui.message', async ($, e, next) => {
    const data = e.data as { phase?: string; from?: number; to?: number; moves?: number }
    if (data.phase === 'down') drag.set(e.surface, 'naciśnięcie karty')
    if (data.phase === 'up') {
      const { from = 0, to = 0, moves = 0 } = data
      const path = `${STAGES[from]} → ${STAGES[to]}, ruchów po drodze: ${moves}`
      drag.set(e.surface, `upuszczenie karty, ${path}`)
      if (from !== to) await record($, e.surface, 'przeciaganie', `${YES}. ${path}, miejsce panelu: ${seatNow.get(e.surface) ?? 'nieznane'}`)
    }

    return next(e)
  })

  on('ui.fault', async ($, e, next) => {
    // The area is left out of the next drawing, or it would fail again; a drag that worked before stays the result.
    faulted.add(e.surface)
    if (of(e.surface).przeciaganie?.startsWith(YES)) $.ui.invalidate('ui.render')
    else await record($, e.surface, 'przeciaganie', `${NO}. Obszar do przeciągania zawiódł (${e.phase}): ${short(e.reason)}`)

    return next(e)
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const { Box, Text, Button } = $.ui.resolve(e)
    const surface: RenderSurface = e.surface
    const { placement, bodyColumns } = e.props
    seatNow.set(surface, placement)
    const drawn = seats.get(surface) ?? seatsOf(of(surface).miejsca)
    seats.set(surface, drawn)
    if (drawn.get(placement) !== bodyColumns) {
      drawn.set(placement, bodyColumns)
      put(surface, 'miejsca', [...drawn].map(([seat, columns]) => `${seat} (${columns} kolumn)`).join(', '))
      skip(surface)
      void save($)
    }
    if (opening !== undefined && of(surface).komenda === undefined) {
      // A session may draw on several surfaces, and the command's result went to the first of them.
      put(surface, 'komenda', opening)
      void save($)
    }

    if (placement === 'widget') {
      return (
        <Box flexDirection="column">
          <Button key="klik" variant="primary" onPress={() => record($, surface, 'okno', `${YES}. Kliknięcie w zmniejszonym panelu doszło`)}>Kliknij mnie</Button>
          <Text dimColor>{isDone(surface, 'okno') ? 'Wynik zapisany. Rozwiń panel.' : 'Panel jest zmniejszony.'}</Text>
        </Box>
      )
    }

    const index = steps.get(surface) ?? firstOpen(surface)
    steps.set(surface, index)
    const step = CHECKS[index]
    const result = step && of(surface)[step[0]]

    if (!step) {
      return (
        <Box flexDirection="column">
          <Text bold>Wszystkie kroki za Tobą</Text>
          {CHECKS.map(([id, label]) => (
            <Text>{`${mark(of(surface)[id])} ${label}`}</Text>
          ))}
          <Text> </Text>
          <Text>{unsaved === '' ? `Wyniki są w pliku ${RESULTS} w tym folderze.` : unsaved}</Text>
          <Text>Jeśli masz wtyczkę hg-probe, wpisz w czacie /hg-probe:sprawdz, a Claude dołączy je do raportu.</Text>
          <Button key="wstecz" hotkey="w" onPress={() => go($, surface, index - 1)}>Wstecz</Button>
        </Box>
      )
    }

    const [id, label] = step
    const press = (run: () => Promise<void>) => () => {
      if (isBusy) return
      isBusy = true
      $.ui.invalidate('ui.render')
      void run().catch(error => record($, surface, id, `${NO}. ${short(error)}`)).finally(() => {
        isBusy = false
        $.ui.invalidate('ui.render')
      })
    }

    let board
    if (id === 'przeciaganie' && !faulted.has(surface) && (e.surface === 'terminal' || e.surface === 'desktop')) {
      const { Client } = $.ui.resolve(e)
      board = <Client key="tablica" module="./board.tsx" width="100%" height={STAGES.length * 3} props={{ stages: STAGES, card: 'Karta próbna' }} />
    }

    return (
      <Box flexDirection="column">
        <Text bold>{`Krok ${index + 1} z ${CHECKS.length}: ${label}`}</Text>
        <Text> </Text>
        {!result?.startsWith(NOT_HERE) && <Text>{TEXTS[id]}</Text>}
        {id === 'proces' && <Text>{`Etap karty na dysku: ${STAGES[stage]}`}</Text>}
        {board !== undefined && <Text> </Text>}
        {board}
        <Text> </Text>
        {id === 'proces' && <Button key="etap" hotkey="t" variant="primary" onPress={press(() => move($, surface))}>Zmień etap</Button>}
        {id === 'czat' && <Button key="napisz" hotkey="t" variant="primary" onPress={press(() => say($, surface))}>Napisz do czatu</Button>}
        {id === 'okno' && surface === 'desktop' && (
          <Button key="zmniejsz" hotkey="t" variant="primary" onPress={press(() => shrink($))}>Zmniejsz panel</Button>
        )}
        {id === 'daty' && <Button key="zmierz" hotkey="t" variant="primary" onPress={press(() => measure($, surface))}>Zmierz</Button>}
        {isBusy && <Text dimColor>Sprawdzam...</Text>}
        {unsaved !== '' && <Text color="error">{unsaved}</Text>}
        {result !== undefined && <Text color={result.startsWith(NO) ? 'error' : 'success'}>{`Wynik: ${result}`}</Text>}
        <Text> </Text>
        <Box flexDirection="row" columnGap={1}>
          {index > 0 && <Button key="wstecz" hotkey="w" onPress={() => go($, surface, index - 1)}>Wstecz</Button>}
          {result === undefined && <Button key="nie" hotkey="n" onPress={() => giveUp($, surface, id)}>Nie działa</Button>}
          {result !== undefined && <Button key="dalej" hotkey="d" variant="primary" onPress={() => go($, surface, index + 1)}>Dalej</Button>}
        </Box>
        {surface === 'terminal' && <Text dimColor>Gdy kliknięcia nie działają: ctrl+x, potem tab, potem litera przycisku (t, w, n, d).</Text>}
      </Box>
    )
  })
}

/** The seats an earlier session drew in, from the line it left. */
function seatsOf(line: string | undefined): Map<string, number> {
  return new Map([...(line ?? '').matchAll(/(\w+) \((\d+) kolumn\)/g)].map(one => [one[1] ?? '', Number(one[2])]))
}

function mark(result: string | undefined): string {
  if (result === undefined) return '?'
  if (result.startsWith(NO)) return '✗'

  return result.startsWith(NOT_HERE) ? '-' : '✓'
}

const TEXTS: Record<Check, string> = {
  komenda: 'Wpisz w czacie /hg-probe-panel i naciśnij Enter.',
  przeciaganie: 'Złap kartę i przeciągnij ją na inny etap.',
  proces: 'Kliknij „Zmień etap”. Etap karty poniżej ma się zmienić.',
  czat: 'Kliknij „Napisz do czatu”. W rozmowie pojawi się wiadomość, a Claude odpowie jednym słowem.',
  edytor: `Otwórz plik ${EDITED} z tego folderu w edytorze tekstu (Notatnik, TextEdit), dopisz dowolne słowo i zapisz. Wynik pojawi się tu po kilku sekundach.`,
  okno: 'Kliknij „Zmniejsz panel” albo zmniejsz go samodzielnie w aplikacji. W małym panelu kliknij „Kliknij mnie”, a potem go rozwiń.',
  pamiec: 'Zamknij ten panel, a potem wpisz w czacie /hg-probe-panel.',
  daty: 'Kliknij „Zmierz”. Wtyczka utworzy 50 małych plików, zmierzy czas i je usunie.',
}
