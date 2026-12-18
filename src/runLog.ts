import { readFile, rename, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

/** One finished refresh run, kept so the daily digest can list every run since the last one. */
export interface RefreshRun {
  finishedAt: string;
  outcome: string; // success | failure | manual login required
  dryRun: boolean;
  step?: string;
  message: string;
}

const FILE = 'refresh-history.json';
const KEEP_DAYS = 30;

export async function loadRefreshRuns(stateDir: string): Promise<RefreshRun[]> {
  try {
    const runs = JSON.parse(await readFile(join(stateDir, FILE), 'utf8')) as RefreshRun[];
    return Array.isArray(runs) ? runs : [];
  } catch {
    return [];
  }
}

export async function appendRefreshRun(stateDir: string, run: RefreshRun, now = new Date()): Promise<void> {
  const cutoff = now.getTime() - KEEP_DAYS * 86_400_000;
  const runs = (await loadRefreshRuns(stateDir)).filter((r) => Date.parse(r.finishedAt) >= cutoff);
  runs.push(run);
  const p = join(stateDir, FILE);
  await writeFile(`${p}.tmp`, JSON.stringify(runs, null, 2), { mode: 0o600 });
  await rename(`${p}.tmp`, p);
}
