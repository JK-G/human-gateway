// The area of check 2: three stages, one under another, and a card the person drags between them.
// It runs on the drawing side, with no access to files: what it saw goes to panel.tsx as a message.
import type { ClientModule } from 'claude-code'

const ROWS = 3

type Props = { stages: string[]; card: string }
// One object for the life of the area: two moves in one frame both count.
type Live = { at: number; over: number; isHeld: boolean; moves: number }
type State = { live: Live }

const Board: ClientModule<Props, State> = ({ stages, card }, surface) => {
  const { Box, Text } = surface.elements
  const live: Live = surface.state?.live ?? { at: 0, over: 0, isHeld: false, moves: 0 }
  if (surface.state === undefined) surface.setState({ live })

  surface.onPointer(e => {
    const row = Math.min(stages.length - 1, Math.max(0, Math.floor(e.y / ROWS)))
    if (e.type === 'down' && row === live.at) {
      Object.assign(live, { isHeld: true, over: row, moves: 0 })
      surface.post({ phase: 'down' })
    } else if (e.type === 'move' && live.isHeld) {
      live.over = row
      live.moves += 1
    } else if (e.type === 'up' && live.isHeld) {
      surface.post({ phase: 'up', from: live.at, to: row, moves: live.moves })
      Object.assign(live, { isHeld: false, at: row, over: row })
    } else {
      return
    }
    surface.setState({ live })
  })

  const shown = live.isHeld ? live.over : live.at

  return (
    <Box flexDirection="column">
      {stages.map((name, at) => (
        <Box flexDirection="column" height={ROWS}>
          <Text bold={at === shown} dimColor={at !== shown}>{name}</Text>
          {at === shown ? <Text inverse={live.isHeld}>{`  [ ${card} ]`}</Text> : <Text dimColor>  ·</Text>}
        </Box>
      ))}
    </Box>
  )
}

export default Board
