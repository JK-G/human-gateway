import { expect, mock, test } from 'claude-code/testing'
import type { On, RenderSurface } from 'claude-code'

const PANE = {
  plugin: 'hg-probe-panel',
  component: 'Pane',
  requestId: 'hg-probe',
  props: { title: 'hg-probe', isFocused: false, bodyColumns: 58, placement: 'dock', scroll: { offset: 0, bodyRows: 30 }, view: {} },
} as const
const RESULTS = '.hg-probe-panel'
const CARD = 'hg-probe-panel/karta.md'
const EDITED = 'hg-probe-panel/do-edycji.md'

const TYPED = { command: 'hg-probe-panel', args: '', origin: { kind: 'composer' }, presentation: { isFullscreen: true, columns: 160 } } as const
const START = { cwd: 'C:\\Users\\jan\\hg-probe', surface: 'terminal', isInteractive: true } as const

type File = { text: string; mtimeMs: number; version?: number }
type World = { files: Map<string, File>; opened: unknown[]; said: string[]; ran: (readonly string[])[]; now: () => number; isUp: boolean; isHung: boolean; refuses: string; busy: string; isWide: boolean; surfaces: RenderSurface[]; cwd: string; heldRead?: Promise<void> }

// What sits beneath the plugin: files in memory, a clock the test moves, a pane that opens.
function world(on: On, surface: RenderSurface, bash: (argv: readonly string[], files: World['files']) => { exitCode: number; stdout: string; stderr: string }) {
  const clock = mock.clock(on, { now: 1_800_000_000_000 })
  mock.store(on)
  mock.env(on, {})
  const w: World = { files: new Map(), opened: [], said: [], ran: [], now: clock.now, isUp: false, isHung: false, refuses: 'none', busy: 'none', isWide: true, surfaces: [surface], cwd: START.cwd }
  // The engine hands a path down absolute; the tests name files as the plugin does.
  const name = (path: string) => path.replaceAll('\\', '/').replace(/^.*?\/jan\/hg-probe\//, '')
  const missing = { deny: "stat 'C:\\Users\\jan\\hg-probe\\x' failed: ENOENT" }
  let versions = 0
  on('fs.read', async (_, e) => {
    if (name(e.path) === w.busy) return { deny: 'EBUSY: resource busy' }
    const file = w.files.get(name(e.path))
    if (name(e.path) === EDITED) await w.heldRead

    return file ? { value: file.text } : missing
  })
  on('fs.exists', (_, e) => ({ value: w.files.has(name(e.path)) }))
  on('fs.write', (_, e) => {
    if (name(e.path) === w.refuses) return { deny: 'EACCES: C:\\Users\\jan\\hg-probe\\x' }
    const version = w.files.get(name(e.path))?.version ?? 0
    if (e.ifVersion !== undefined && e.ifVersion !== version) return { value: { isSet: false, version } }
    versions += 1
    w.files.set(name(e.path), { text: e.text, mtimeMs: clock.now(), version: versions })

    return { value: e.ifVersion === undefined ? undefined : { isSet: true, version: versions } }
  })
  on('fs.stat', (_, e) => {
    const file = w.files.get(name(e.path))

    return file ? { value: { kind: 'file', size: file.text.length, mtimeMs: file.mtimeMs, isLink: false, version: file.version ?? 0 } } : missing
  })
  on('fs.list', () => ({ value: [] }))
  on('fs.remove', (_, e) => {
    w.files.delete(name(e.path))

    return { value: undefined }
  })
  on('process.run', (_, e) => {
    if (e.argv[0] === 'git') return { value: { exitCode: 0, stdout: 'D:/apps/Git/mingw64/libexec/git-core\n', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
    w.ran.push(e.argv)

    return { value: { ...bash(e.argv, w.files), isStdoutTruncated: false, isStderrTruncated: false } }
  })
  on('session.surfaces', () => ({ value: w.surfaces }))
  on('session.cwd', () => ({ value: w.cwd }))
  on('session.version', () => ({ value: { version: '2.1.346' } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('command.register', () => ({ value: { command: 'hg-probe-panel' } }))
  on('ui.panes', () => ({ value: w.isUp ? [{ id: 'hg-probe', title: 'hg-probe', isShown: true, isFocused: false, isPlaced: true }] : [] }))
  on('ui.open', (_, e) => {
    w.opened.push(e)
    if (!w.isWide) return { value: { isPlaced: false, reason: 'the terminal is 100 columns wide, 144 unasked' } }
    w.isUp = true

    return { value: { isPlaced: true } }
  })
  on('ui.close', () => {
    w.isUp = false

    return { value: undefined }
  })
  on('prompt.submit', (_, e) => {
    if (w.isHung) return new Promise<never>(() => undefined)
    w.said.push(e.text)

    return { text: e.text }
  })
  on('classic.SessionStart', () => ({}))
  on('classic.FileChanged', () => ({}))
  on('skill.prompt', (_, e) => ({ text: e.text }))

  return { w, clock, results: () => w.files.get(RESULTS)?.text ?? '' }
}

const moves = (argv: readonly string[], files: World['files']) => {
  files.set(CARD, { text: `---\netap: ${argv[5]}\n---\n`, mtimeMs: 1 })

  return { exitCode: 0, stdout: 'system=MINGW64_NT-10.0-26300\nwtyczka=tak\npython=python\n', stderr: '' }
}
const fails = () => ({ exitCode: 127, stdout: '', stderr: "bash: C:\\Users\\jan\\x y\\tool: No such file" })
test('a session that asks for nothing gets no pane and no file', async ($, on) => {
  const { w } = world(on, 'terminal', moves)
  await $.session.start(START)
  const started = await $.classic.SessionStart({ source: 'startup', cwd: START.cwd })
  expect(w.opened).toHaveLength(0)
  expect(w.files.size).toBe(0)
  expect(started?.watchPaths).toEqual(['C:\\Users\\jan\\hg-probe\\hg-probe-panel'])
})

test('another skill opens nothing, the hg-probe skill opens the pane and leaves the results file', async ($, on) => {
  const { w, results } = world(on, 'desktop', moves)
  await $.session.start(START)
  await $.skill.prompt({ skill: 'hg:start', text: 'x', pluginName: 'hg' })
  expect(w.opened).toHaveLength(0)
  expect((await $.skill.prompt({ skill: 'hg-probe:sprawdz', text: 'x', pluginName: 'hg-probe' }))?.text).toBe('x')
  expect(w.opened).toHaveLength(1)
  expect(results()).toMatch(/^wejscie: panel otworzyła umiejętność hg-probe/m)
  expect(results()).toMatch(/^komenda: nie sprawdzono$/m)
})

for (const surface of ['terminal', 'desktop', 'vscode', 'mobile'] as const) {
  test(`every step draws and its result is written, on ${surface}`, async ($, on) => {
    const { w, clock, results } = world(on, surface, moves)
    await $.session.start(START)
    await $.classic.SessionStart({ source: 'startup', cwd: START.cwd })
    await $.command.run(TYPED)
    expect(results()).toMatch(/^komenda: działa/m)

    if (surface === 'terminal' || surface === 'desktop') {
      const client = await $.ui.mount({ ...PANE, surface })
      await client.pointer({ type: 'down', x: 4, y: 1, button: 'left' })
      await client.pointer({ type: 'move', x: 4, y: 3, button: 'left' })
      await client.pointer({ type: 'move', x: 4, y: 7, button: 'left' })
      await client.pointer({ type: 'up', x: 4, y: 7, button: 'left' })
      await client.unmount()
      expect(results()).toMatch(/^przeciaganie: działa\. Teraz → Kiedyś, ruchów po drodze: 2, miejsce panelu: dock/m)
    }

    const ui = await $.ui.mount({ ...PANE, surface })
    const title = async () => (await ui.find({ type: 'Text', text: /^Krok / }))?.text ?? 'koniec'
    if (surface === 'vscode' || surface === 'mobile') {
      expect(results()).toMatch(/^przeciaganie: nie dotyczy/m)
    } else {
      expect(await title()).toBe('Krok 2 z 8: Przeciąganie karty')
      await ui.press({ key: 'dalej' })
    }

    expect(await title()).toBe('Krok 3 z 8: Zmiana etapu przyciskiem')
    await ui.press({ key: 'etap' })
    expect(results()).toMatch(/^proces: działa\. bash z PATH: zmienił kartę, system=MINGW64_NT-10\.0-26300, wtyczka=tak, python=python/m)
    expect((await ui.find({ type: 'Text', text: /^Etap karty/ }))?.text).toBe('Etap karty na dysku: Potem')
    await ui.press({ key: 'dalej' })

    await ui.press({ key: 'napisz' })
    expect(w.said).toHaveLength(1)
    expect(results()).toMatch(/^czat: działa/m)
    await ui.press({ key: 'dalej' })

    expect(await title()).toBe('Krok 5 z 8: Zmiana karty w edytorze')
    await clock.advance(2000)
    w.files.set(EDITED, { text: 'Dopisz tu słowo. Jest.\n', mtimeMs: clock.now() })
    await clock.advance(40)
    await $.classic.FileChanged({ file_path: 'C:\\Users\\jan\\hg-probe\\hg-probe-panel\\do-edycji.md', event: 'change' })
    await clock.settle()
    expect(results()).toMatch(/^edytor: działa\. Powiadomienie o zmianie \(change\) po 40 ms/m)
    await ui.press({ key: 'dalej' })

    if (surface === 'desktop') {
      await ui.press({ key: 'zmniejsz' })
      expect(w.opened.at(-1)).toMatchObject({ placement: 'widget' })
      expect(w.isUp).toBe(true)
      await ui.redraw({ ...PANE.props, placement: 'widget', bodyColumns: 24 })
      await ui.press({ key: 'klik' })
      await ui.redraw(PANE.props)
      expect(results()).toMatch(/^okno: działa/m)
      expect(results()).toMatch(/^miejsca: dock \(58 kolumn\), widget \(24 kolumn\)$/m)
    } else {
      expect(results()).toMatch(/^okno: nie dotyczy/m)
    }
    await ui.press({ key: 'dalej' })

    expect(await title()).toBe('Krok 7 z 8: Zamknięcie i ponowne otwarcie')
    expect(results()).toMatch(/^pamiec: nie sprawdzono$/m)
    w.isUp = false
    await clock.advance(1000)
    await $.command.run(TYPED)
    expect(results()).toMatch(/^pamiec: działa\. Po ponownym otwarciu: pamięć wtyczki jest, plik jest/m)
    expect(await title()).toBe('Krok 7 z 8: Zamknięcie i ponowne otwarcie')
    await ui.press({ key: 'dalej' })

    await ui.press({ key: 'zmierz' })
    expect(results()).toMatch(/^daty: działa\. 50 kart/m)
    expect([...w.files.keys()].filter(path => path.includes('/karty/'))).toHaveLength(0)
    await ui.press({ key: 'dalej' })
    expect(await title()).toBe('koniec')
    expect(results()).not.toMatch(/nie sprawdzono/)
    expect(results()).not.toMatch(/Users|jan/)
    await ui.unmount()
  })
}

test('what does not work is written with the reason and without a path', async ($, on) => {
  const { w, clock, results } = world(on, 'desktop', fails)
  await $.session.start(START)
  await $.command.run(TYPED)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'nie' })
  expect(results()).toMatch(/^przeciaganie: nie działa\. Zgłosiła to osoba, panel zauważył: nic/m)
  await ui.press({ key: 'dalej' })
  await ui.press({ key: 'etap' })
  expect(results()).toMatch(/^proces: nie działa\. bash z PATH: kod 127, bash: <ścieżka>: No such file/m)
  await ui.press({ key: 'dalej' })
  await ui.press({ key: 'nie' })
  await ui.press({ key: 'dalej' })

  // The file changes and the engine says nothing: the date on disk is what shows it.
  await clock.advance(2000)
  w.files.set(EDITED, { text: 'inne\n', mtimeMs: clock.now() })
  await clock.advance(8000)
  expect(results()).toMatch(/^edytor: nie działa\. Powiadomienie nie przyszło w 5 s \(start rozmowy nie został usłyszany, plik był przy starcie rozmowy: nie\)\. Zmianę widać po dacie pliku\. Powtórz ten krok w nowej rozmowie/m)
  expect(results()).not.toMatch(/Users|jan/)
  await ui.unmount()
})

test('a message that hangs does not hold the pane', async ($, on) => {
  const { w, results } = world(on, 'desktop', moves)
  w.isHung = true
  await $.session.start(START)
  await $.command.run(TYPED)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'nie' })
  await ui.press({ key: 'dalej' })
  await ui.press({ key: 'nie' })
  await ui.press({ key: 'dalej' })
  void ui.press({ key: 'napisz' })
  await ui.press({ key: 'nie' })
  expect(results()).toMatch(/^czat: nie działa\. Zgłosiła to osoba/m)
  await ui.unmount()
})

test('a folder that refuses the results file is named in the pane', async ($, on) => {
  const { w, results } = world(on, 'desktop', moves)
  w.refuses = RESULTS
  await $.session.start(START)
  await $.command.run(TYPED)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await ui.find({ type: 'Text', text: /^Nie udało się zapisać/ }))?.text).toMatch(/EACCES/)
  expect(results()).toBe('')
  await ui.unmount()
})

test('with no bash on the PATH the one in the folder of Git is tried', async ($, on) => {
  const { w, results } = world(on, 'desktop', (argv, files) => (argv[0] === 'bash' ? fails() : moves(argv, files)))
  await $.session.start(START)
  await $.command.run(TYPED)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'nie' })
  await ui.press({ key: 'dalej' })
  await ui.press({ key: 'etap' })
  expect(w.ran.map(argv => argv[0])).toEqual(['bash', 'D:/apps/Git/bin/bash.exe'])
  expect(results()).toMatch(/^proces: działa\. bash z PATH: kod 127, .* \| bash z folderu Gita: zmienił kartę/m)
  await ui.unmount()
})

test('the bash of WSL is named and the one of Git is used', async ($, on) => {
  const { results } = world(on, 'desktop', (argv, files) => {
    const ran = moves(argv, files)

    return argv[0] === 'bash' ? { ...ran, stdout: 'system=Linux\nwtyczka=nie\npython=python3\n' } : ran
  })
  await $.session.start(START)
  await $.command.run(TYPED)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'nie' })
  await ui.press({ key: 'dalej' })
  await ui.press({ key: 'etap' })
  expect(results()).toMatch(/^proces: działa\. bash z PATH: zmienił kartę, ale to WSL, system=Linux, wtyczka=nie, python=python3 \| bash z folderu Gita: zmienił kartę, system=MINGW64/m)
  await ui.unmount()
})

test('results of another surface stay, and a new session goes on where the last one stopped', async ($, on) => {
  const { w, results } = world(on, 'desktop', moves)
  w.files.set(RESULTS, {
    text: 'hg-probe-panel 0.2.0: wyniki sprawdzenia panelu\n\n[terminal]\nkomenda: działa. X\nczat: nie sprawdzono\n\n[desktop]\nkomenda: działa. Y\nprzeciaganie: nie działa. Z\nproces: nie sprawdzono\n',
    mtimeMs: 1,
  })
  await $.session.start(START)
  await $.command.run(TYPED)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await ui.find({ type: 'Text', text: /^Krok / }))?.text).toBe('Krok 3 z 8: Zmiana etapu przyciskiem')
  expect(results()).toMatch(/\[terminal\]\nkomenda: działa\. X\n/)
  expect(results()).toMatch(/^przeciaganie: nie działa\. Z$/m)
  await ui.unmount()
})

test('the pane the skill opened can be walked from its first step', async ($, on) => {
  const { results } = world(on, 'desktop', moves)
  await $.session.start(START)
  await $.skill.prompt({ skill: 'hg-probe:sprawdz', text: 'x', pluginName: 'hg-probe' })
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await ui.find({ type: 'Text', text: /^Krok / }))?.text).toBe('Krok 1 z 8: Otwarcie komendą')
  await ui.press({ key: 'nie' })
  expect(results()).toMatch(/^komenda: nie działa\. Zgłosiła to osoba/m)
  await ui.press({ key: 'dalej' })
  expect((await ui.find({ type: 'Text', text: /^Krok / }))?.text).toBe('Krok 2 z 8: Przeciąganie karty')
  await ui.unmount()
})

test('an opening nobody saw, and a folder made again, are no closing and opening', async ($, on) => {
  const { w, results } = world(on, 'terminal', moves)
  await $.session.start(START)
  w.isWide = false
  await $.skill.prompt({ skill: 'hg-probe:sprawdz', text: 'x', pluginName: 'hg-probe' })
  w.isWide = true
  await $.command.run(TYPED)
  expect(results()).toMatch(/^pamiec: nie sprawdzono$/m)

  // The plugin's store stays when the folder goes.
  w.files.clear()
  w.isUp = false
  await $.command.run(TYPED)
  expect(results()).toMatch(/^pamiec: nie sprawdzono$/m)
  w.isUp = false
  await $.command.run(TYPED)
  expect(results()).toMatch(/^pamiec: działa/m)
})

test('a results file that cannot be read for a moment keeps what it holds', async ($, on) => {
  const { w, results } = world(on, 'desktop', moves)
  w.files.set(RESULTS, { text: 'x\n\n[terminal]\nkomenda: działa. X\n', mtimeMs: 1 })
  await $.session.start(START)
  w.busy = RESULTS
  await $.command.run(TYPED)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await ui.find({ type: 'Text', text: /^Nie udało się zapisać/ }))?.text).toMatch(/EBUSY/)
  expect(results()).toBe('x\n\n[terminal]\nkomenda: działa. X\n')
  w.busy = 'none'
  await ui.press({ key: 'nie' })
  expect(results()).toMatch(/^\[terminal\]\nkomenda: działa\. X$/m)
  expect(results()).toMatch(/^\[desktop\]$/m)
  expect(results()).toMatch(/^komenda: działa\. Panel się narysował/m)
  expect(await ui.find({ type: 'Text', text: /^Nie udało się zapisać/ })).toBe(undefined)
  await ui.unmount()
})

test('an older chat does not put its old results over newer ones', async ($, on) => {
  const { w, results } = world(on, 'desktop', moves)
  await $.session.start(START)
  await $.command.run(TYPED)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'nie' })
  // Another chat in this folder writes a later answer.
  const file = w.files.get(RESULTS)
  w.files.set(RESULTS, { text: results().replace(/^przeciaganie: .*$/m, 'przeciaganie: działa. Później'), mtimeMs: 1, version: (file?.version ?? 0) + 1000 })
  await ui.redraw({ ...PANE.props, bodyColumns: 40 })
  await ui.press({ key: 'dalej' })
  await ui.press({ key: 'nie' })
  expect(results()).toMatch(/^przeciaganie: działa\. Później$/m)
  expect(results()).toMatch(/^proces: nie działa/m)
  expect(results()).toMatch(/^miejsca: dock \(40 kolumn\)$/m)
  await ui.unmount()
})

test('a pane drawn on a second surface gets the result of the command', async ($, on) => {
  const { w, results } = world(on, 'terminal', moves)
  w.surfaces = ['terminal', 'desktop']
  await $.session.start(START)
  await $.command.run(TYPED)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await ui.find({ type: 'Text', text: /^Krok / }))?.text).toBe('Krok 2 z 8: Przeciąganie karty')
  await ui.press({ key: 'nie' })
  expect(results().split('[desktop]')[1]).toMatch(/^komenda: działa/m)
  await ui.unmount()
})

const earlier = (edytor: string) => ({
  text: `x\n\n[desktop]\nkomenda: działa. A\nprzeciaganie: działa. B\nproces: działa. C\nczat: działa. D\nedytor: ${edytor}\n`,
  mtimeMs: 1,
})

test('a change heard while its date is being read stays heard', async ($, on) => {
  const { w, clock, results } = world(on, 'desktop', moves)
  w.files.set(RESULTS, earlier('nie sprawdzono'))
  await $.session.start(START)
  await $.classic.SessionStart({ source: 'startup', cwd: START.cwd })
  await $.command.run(TYPED)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await ui.find({ type: 'Text', text: /^Krok / }))?.text).toBe('Krok 5 z 8: Zmiana karty w edytorze')
  w.files.set(EDITED, { text: 'inne\n', mtimeMs: clock.now() + 1 })
  let release = () => {}
  w.heldRead = new Promise<void>(done => {
    release = done
  })
  await clock.advance(1000)
  w.heldRead = undefined
  await $.classic.FileChanged({ file_path: `${START.cwd}\\hg-probe-panel\\do-edycji.md`, event: 'change' })
  await clock.settle()
  expect(results()).toMatch(/^edytor: działa/m)
  release()
  await clock.advance(9000)
  expect(results()).toMatch(/^edytor: działa/m)
  await ui.unmount()
})

test('a file that was not there at the start of the chat is asked about again in the next one', async ($, on) => {
  const { w } = world(on, 'desktop', moves)
  w.files.set(RESULTS, earlier('nie działa. Powiadomienie nie przyszło w 5 s (folder zgłoszony do obserwowania, plik był przy starcie rozmowy: nie). Y'))
  w.files.set(EDITED, { text: 'inne\n', mtimeMs: 1 })
  await $.session.start(START)
  await $.classic.SessionStart({ source: 'startup', cwd: START.cwd })
  await $.command.run(TYPED)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await ui.find({ type: 'Text', text: /^Krok / }))?.text).toBe('Krok 5 z 8: Zmiana karty w edytorze')
  expect(w.files.get(EDITED)?.text).toBe('Dopisz tu dowolne słowo i zapisz plik.\n')
  await ui.unmount()
})

test('on a Mac git is not asked, and a path of any shape stays out of the results', async ($, on) => {
  const paths = [
    "'\\\\\\\\FIRMA-SRV01\\home\\jan.kowalski\\hg-probe\\x'",
    "'//FIRMA-SRV01/home/jan.kowalski/x'",
    "'/Volumes/Praca/Jan Kowalski/hg-probe/x'",
    "'C:\\Users\\O'Kowalski\\hg-probe\\x'",
    '/d/Praca/Jan Kowalski/x',
    '/opt/jan/x: brak',
    '/Users/jan/hg-probe',
    '~/Kowalski/x',
    'C:\\Users\\Jan Kowalski\\x: brak',
  ]
  let at = 0
  const { w, results } = world(on, 'terminal', () => ({ exitCode: 1, stdout: '', stderr: `EPERM: nie wolno, open ${paths[at]}` }))
  w.cwd = '/Users/jan/hg-probe'
  await $.session.start({ ...START, cwd: w.cwd })
  await $.command.run(TYPED)
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  await ui.press({ key: 'nie' })
  await ui.press({ key: 'dalej' })
  for (at = 0; at < paths.length; at += 1) {
    await ui.press({ key: 'etap' })
    expect(results()).toMatch(/^proces: nie działa\. bash z PATH: kod 1, EPERM: nie wolno, open <ścieżka>(: brak)? \(/m)
    expect(results()).not.toMatch(/kowalski|FIRMA|jan|Praca|opt/i)
  }
  expect(w.ran.every(argv => argv[0] === 'bash')).toBe(true)
  await ui.unmount()
})
