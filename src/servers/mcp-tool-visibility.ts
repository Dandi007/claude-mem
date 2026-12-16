import type { SelectedRuntime } from '../services/hooks/runtime-selector.js';
import { loadFromFileOnce } from '../shared/hook-settings.js';
import { logger } from '../utils/logger.js';

export const SERVER_BETA_ONLY_TOOL_NAMES = [
  'observation_add',
  'observation_record_event',
  'observation_search',
  'observation_context',
  'observation_generation_status',
  'memory_add',
  'memory_search',
  'memory_context',
] as const;

export const WORK_STATE_TOOL_NAMES = [
  'work_state_write',
  'work_state_read',
] as const;

const serverBetaOnlyToolNameSet = new Set<string>(SERVER_BETA_ONLY_TOOL_NAMES);
const workStateToolNameSet = new Set<string>(WORK_STATE_TOOL_NAMES);

export function isWorkStateToolName(name: string): boolean {
  return workStateToolNameSet.has(name);
}

export function isWorkStateEnabled(rawOverride?: unknown): boolean {
  const raw = rawOverride !== undefined
    ? rawOverride
    : ((process.env.CLAUDE_MEM_WORK_STATE_ENABLED || undefined) ?? loadFromFileOnce().CLAUDE_MEM_WORK_STATE_ENABLED);
  const normalized = String(raw ?? 'true').trim().toLowerCase();
  return normalized !== 'false' && normalized !== '0';
}

export function filterWorkStateMcpTools<T extends { name: string }>(
  tools: readonly T[],
  workStateEnabled: boolean = isWorkStateEnabled()
): T[] {
  if (workStateEnabled) {
    return [...tools];
  }
  return tools.filter((tool) => !workStateToolNameSet.has(tool.name));
}

export function getAdvertisedMcpToolsForRuntime<T extends { name: string }>(
  allTools: readonly T[],
  runtime: SelectedRuntime
): T[] {
  if (runtime === 'server') {
    return [...allTools];
  }
  logger.debug('SYSTEM', 'Filtering server-beta-only MCP tools from worker runtime advertisement', {
    runtime,
    hiddenToolCount: SERVER_BETA_ONLY_TOOL_NAMES.length,
  });
  return allTools.filter((tool) => !serverBetaOnlyToolNameSet.has(tool.name));
}
