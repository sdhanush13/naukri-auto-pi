import { readFile, rename, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import nodemailer from 'nodemailer';
import { loadHistory, type JobRecord } from './apply/history.js';
import type { Config } from './config.js';
import { CredentialName, readCredential } from './credentials.js';
import { ExitCode, type ExitCodeValue } from './exitCodes.js';
import type { Logger } from './logger.js';
import { loadRefreshRuns, type RefreshRun } from './runLog.js';

/**
 * Daily summary (--task digest): every refresh run and every job looked at since the previous
 * summary, sent by email (Gmail SMTP with an App Password) and/or Telegram. No browser.
 */

const STATE_FILE = 'digest-state.json';
const TELEGRAM_LIMIT = 4000; // Telegram caps a message at 4096 characters
const TIMEOUT_MS = 20_000;

export interface Digest {
  subject: string;
  /** Full text with job links and the answers given (email). */
  full: string;
  /** Shorter text without links (Telegram), at most TELEGRAM_LIMIT characters. */
  short: string;
}

const time = (iso: string): string =>
  new Date(iso).toLocaleString('en-GB', { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });

/** Groups filter reasons ("experience 6-11 Yrs doesn't include 5") into a few readable buckets. */
export function filterBucket(reason = ''): string {
  if (/^experience /.test(reason)) return 'experience range outside yours';
  if (/required word/.test(reason)) return 'title not .NET/C#/Azure';
  if (/excluded word/.test(reason)) return 'title has an excluded word (Java, Python, D365...)';
  if (/repost/.test(reason)) return 'repost of a role already applied to';
  return reason || 'other';
}

export function buildDigest(since: Date, now: Date, runs: RefreshRun[], jobs: JobRecord[]): Digest {
  const inWindow = (iso: string): boolean => {
    const t = Date.parse(iso);
    return t > since.getTime() && t <= now.getTime();
  };
  const refresh = runs.filter((r) => inWindow(r.finishedAt) && !r.dryRun);
  const seen = jobs.filter((j) => inWindow(j.at));
  const by = (s: JobRecord['status']): JobRecord[] => seen.filter((j) => j.status === s);
  const applied = by('applied');
  const skipped = by('skipped-question');
  const failed = by('failed');
  const external = by('external');
  const already = by('already-applied');
  const filtered = by('filtered');

  const okRuns = refresh.filter((r) => r.outcome === 'success').length;
  const subject =
    `Naukri: ${applied.length} applied, ${skipped.length + failed.length} not applied` +
    (refresh.length ? `, refresh ${okRuns}/${refresh.length} OK` : ', no refresh runs');

  const full: string[] = [];
  const short: string[] = [];
  const both = (s: string): void => {
    full.push(s);
    short.push(s);
  };
  const job = (j: JobRecord): string => `• ${j.title} @ ${j.company}`;

  both(`Naukri summary, ${time(since.toISOString())} to ${time(now.toISOString())}`);
  both('');
  both(`PROFILE REFRESH: ${refresh.length ? `${okRuns} of ${refresh.length} runs OK` : 'no runs in this period'}`);
  for (const r of refresh) {
    const icon = r.outcome === 'success' ? '✅' : r.outcome === 'manual login required' ? '⚠️' : '❌';
    const msg = r.outcome === 'success' ? r.message : `failed${r.step ? ` at "${r.step}"` : ''}: ${r.message}`;
    both(`${icon} ${time(r.finishedAt)}: ${msg.split(' Artifacts:')[0]}`);
  }
  both('');

  both(`APPLIED (${applied.length})`);
  for (const j of applied) {
    full.push(job(j), `  ${j.url}`);
    if (j.reason) full.push(...j.reason.split(' | ').map((qa) => `    ${qa}`));
    short.push(job(j));
  }
  if (!applied.length) both('  none');
  both('');

  both(`NOT APPLIED`);
  if (skipped.length) {
    both(`Couldn't answer a screening question (${skipped.length}):`);
    for (const j of skipped) {
      // Older records have only "question: why" in reason; newer ones also store the question.
      const question = j.question ?? (j.reason ?? '').replace(/: (local model|personal|saved|no answer).*$/, '');
      const why = j.question && j.reason?.startsWith(j.question) ? j.reason.slice(j.question.length + 2) : (j.reason ?? '').slice(question.length + 2);
      full.push(job(j), `  Q: ${question}`, `  Why: ${why || 'no saved answer'}`, `  ${j.url}`);
      short.push(`${job(j)}\n  Q: ${question}`);
    }
  }
  if (failed.length) {
    both(`Failed (${failed.length}):`);
    for (const j of failed) {
      full.push(job(j), `  ${j.reason ?? ''}`, `  ${j.url}`);
      short.push(`${job(j)}: ${j.reason ?? ''}`);
    }
  }
  if (external.length) {
    both(`Apply on the company's own site, never automated (${external.length}); apply yourself if interested:`);
    for (const j of external) {
      full.push(job(j), `  ${j.url}`);
      short.push(job(j));
    }
  }
  if (already.length) both(`Already applied earlier: ${already.length}`);
  if (filtered.length) {
    const counts = new Map<string, number>();
    for (const j of filtered) counts.set(filterBucket(j.reason), (counts.get(filterBucket(j.reason)) ?? 0) + 1);
    both(`Filtered out (${filtered.length}):`);
    for (const [k, v] of [...counts].sort((a, b) => b[1] - a[1])) both(`  ${v} × ${k}`);
  }
  if (!skipped.length && !failed.length && !external.length && !already.length && !filtered.length) both('  none');

  let shortText = short.join('\n');
  if (shortText.length > TELEGRAM_LIMIT) shortText = `${shortText.slice(0, TELEGRAM_LIMIT - 40)}\n… (cut; full list in the email)`;
  return { subject, full: full.join('\n'), short: shortText };
}

async function readSince(stateDir: string, now: Date): Promise<Date> {
  try {
    const s = JSON.parse(await readFile(join(stateDir, STATE_FILE), 'utf8')) as { lastSentAt?: string };
    if (s.lastSentAt && !Number.isNaN(Date.parse(s.lastSentAt))) return new Date(s.lastSentAt);
  } catch {
    // first run
  }
  return new Date(now.getTime() - 24 * 3_600_000);
}

async function writeSince(stateDir: string, now: Date): Promise<void> {
  const p = join(stateDir, STATE_FILE);
  await writeFile(`${p}.tmp`, JSON.stringify({ lastSentAt: now.toISOString() }), { mode: 0o600 });
  await rename(`${p}.tmp`, p);
}

async function sendEmail(cfg: NonNullable<Config['digest']>['email'] & object, d: Digest, log: Logger): Promise<boolean> {
  // Google shows App Passwords as "abcd efgh ijkl mnop"; the spaces are not part of it.
  const pass = (await readCredential(CredentialName.gmailAppPassword))?.replace(/\s+/g, '');
  if (!pass) {
    log.warn('digest email configured but the gmail-app-password credential is missing');
    return false;
  }
  try {
    const transport = nodemailer.createTransport({
      host: cfg.smtpHost,
      port: cfg.smtpPort,
      secure: cfg.smtpPort === 465,
      auth: { user: cfg.from, pass },
      connectionTimeout: TIMEOUT_MS,
      greetingTimeout: TIMEOUT_MS,
      socketTimeout: TIMEOUT_MS,
    });
    await transport.sendMail({ from: cfg.from, to: cfg.to, subject: d.subject, text: d.full });
    log.info({ to: cfg.to.length }, 'digest email sent');
    return true;
  } catch (err) {
    // SMTP errors can quote the server's reply but never the password; still keep it short.
    log.warn({ error: (err as Error).name, code: (err as { code?: string }).code }, 'digest email failed');
    return false;
  }
}

async function sendTelegram(chatId: string, d: Digest, log: Logger): Promise<boolean> {
  const token = await readCredential(CredentialName.telegramBotToken);
  if (!token) {
    log.warn('digest telegram configured but the telegram-bot-token credential is missing');
    return false;
  }
  try {
    const res = await fetch(`https://api.telegram.org/bot${token}/sendMessage`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ chat_id: chatId, text: `${d.subject}\n\n${d.short}`, link_preview_options: { is_disabled: true } }),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    if (!res.ok) {
      log.warn({ status: res.status }, 'digest telegram message was not accepted');
      return false;
    }
    log.info('digest telegram message sent');
    return true;
  } catch (err) {
    // Only the error name: a fetch error could otherwise echo the bot URL (with the token).
    log.warn({ error: (err as Error).name }, 'digest telegram failed');
    return false;
  }
}

export async function runDigest(cfg: Config, log: Logger, now = new Date()): Promise<ExitCodeValue> {
  const dc = cfg.digest;
  if (!dc || (!dc.email && !dc.telegram)) {
    log.error('no "digest" section (email and/or telegram) in config.json');
    return ExitCode.Failure;
  }
  const since = await readSince(cfg.stateDir, now);
  const history = await loadHistory(cfg.stateDir, now);
  const d = buildDigest(since, now, await loadRefreshRuns(cfg.stateDir), Object.values(history.jobs));
  log.info({ subject: d.subject }, 'digest built');

  const sent: boolean[] = [];
  if (dc.email) sent.push(await sendEmail(dc.email, d, log));
  if (dc.telegram) sent.push(await sendTelegram(dc.telegram.chatId, d, log));
  // Move the window only once something got through, so a failed day is included next time.
  if (sent.some(Boolean)) await writeSince(cfg.stateDir, now);
  return sent.every(Boolean) ? ExitCode.Success : ExitCode.Failure;
}
