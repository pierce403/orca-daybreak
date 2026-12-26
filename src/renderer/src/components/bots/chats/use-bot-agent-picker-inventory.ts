import { useMemo } from 'react'
import { useChatAgentPickerInventory } from '@/components/agent/use-agent-launch-picker-inventory'
import type { NewTabAgentMenuModel } from '@/lib/agent-session/launch/new-tab/new-tab-agent-menu-model'
import type { AgentPickerEntry } from '#shared/agent-launch/picker/agent-launch-picker'
import type { NewTabAgentMenuRow } from '#shared/agent-launch/picker/agent-launch-picker-rows'
import { isTuiAgent } from '#shared/agent-launch/catalog/tui-agent-config'
import type { BotAgent } from '#shared/bot-types'

export function useBotAgentPickerInventory({
  worktreeId,
  model,
  menuOpen,
  choices,
  selectedAgent,
  program,
  chatDefaultChosen,
  inheritChosen,
  catalogAgent
}: {
  worktreeId?: string
  model: NewTabAgentMenuModel
  menuOpen: boolean
  choices: readonly BotAgent[]
  selectedAgent: BotAgent
  program?: string
  chatDefaultChosen: boolean
  inheritChosen: boolean
  catalogAgent?: AgentPickerEntry['agent']
}) {
  const customAgents = choices.filter((agent) => !isTuiAgent(agent))
  const offered = new Map<string, Extract<NewTabAgentMenuRow, { kind: 'chat' }>>()
  if (model.state === 'settled') {
    for (const row of model.rows) {
      if (row.kind === 'chat' && row.custom && !row.setup) {
        offered.set(row.agent, row)
      }
    }
  }
  const showBlueChoice =
    !menuOpen &&
    !chatDefaultChosen &&
    !inheritChosen &&
    selectedAgent === 'codex' &&
    program === 'daybreakBlue'
  const inventory = useMemo(
    () =>
      showBlueChoice && model.state === 'settled'
        ? { ...model, rows: model.rows.filter((row) => row.agent === 'codex') }
        : model,
    [model, showBlueChoice]
  )
  const { entries: observed, customModels } = useChatAgentPickerInventory(
    worktreeId,
    inventory,
    menuOpen || showBlueChoice,
    selectedAgent,
    customAgents.filter((agent) => offered.has(agent)),
    catalogAgent ?? (showBlueChoice ? 'codex' : undefined)
  )
  return { observed, customModels, customAgents, offered }
}
