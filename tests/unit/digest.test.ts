import { describe, expect, it } from 'vitest';
import type { JobRecord } from '../../src/apply/history.js';
import { buildDigest, filterBucket } from '../../src/digest.js';
import type { RefreshRun } from '../../src/runLog.js';

const since = new Date('2026-12-17T06:30:00Z');
const now = new Date('2026-12-18T06:30:00Z');
const job = (status: JobRecord['status'], title: string, extra: Partial<JobRecord> = {}): JobRecord => ({
  status, title, company: 'Acme', url: `https://www.naukri.com/job-listings-${title.length}`, at: '2026-12-18T05:40:00Z', ...extra,
});

const runs: RefreshRun[] = [
  { finishedAt: '2026-12-17T03:30:00Z', outcome: 'success', dryRun: false, message: 'too old' },
  { finishedAt: '2026-12-17T07:32:00Z', outcome: 'failure', dryRun: false, step: 'headline', message: 'Failed at step "headline": timeout. Artifacts: /var/x' },
  { finishedAt: '2026-12-18T04:05:00Z', outcome: 'success', dryRun: false, message: 'resume uploaded, headline updated' },
  { finishedAt: '2026-12-18T04:10:00Z', outcome: 'success', dryRun: true, message: 'dry run' },
];
const jobs: JobRecord[] = [
  job('applied', 'Senior .NET Developer', { reason: 'Notice period? → 60 days (rule) | Current CTC? → 2808000 (rule)' }),
  job('skipped-question', 'Full Stack .NET', {
    question: 'Frontend: Experience with Angular?',
    reason: 'Frontend: Experience with Angular?: local model: profile does not answer it',
  }),
  job('skipped-question', 'Old record', { reason: 'How many years in Angular?: local model: profile does not answer it' }),
  job('failed', 'Broken', { reason: 'Apply button did nothing (3 clicks)' }),
  job('external', 'Azure Developer'),
  job('filtered', 'A', { reason: "experience 6-11 Yrs doesn't include 5" }),
  job('filtered', 'B', { reason: "experience 7-12 Yrs doesn't include 5" }),
  job('filtered', 'C', { reason: 'title lacks a required word' }),
  job('applied', 'Outside window', { at: '2026-12-16T05:40:00Z' }),
];

describe('buildDigest', () => {
  const d = buildDigest(since, now, runs, jobs);

  it('summarises counts in the subject, only for the window and real runs', () => {
    expect(d.subject).toBe('Naukri: 1 applied, 3 not applied, refresh 1/2 OK');
  });

  it('lists refresh runs, applied jobs with answers, and why others were not applied', () => {
    expect(d.full).toContain('PROFILE REFRESH: 1 of 2 runs OK');
    expect(d.full).toContain('failed at "headline"');
    expect(d.full).not.toContain('Artifacts:');
    expect(d.full).toContain('• Senior .NET Developer @ Acme');
    expect(d.full).toContain('    Current CTC? → 2808000 (rule)');
    expect(d.full).toContain('  Q: Frontend: Experience with Angular?');
    expect(d.full).toContain('  Why: local model: profile does not answer it');
    expect(d.full).toContain('  Q: How many years in Angular?');
    expect(d.full).toContain('• Broken @ Acme');
    expect(d.full).toContain("Apply on the company's own site");
    expect(d.full).toContain('  2 × experience range outside yours');
    expect(d.full).not.toContain('Outside window');
  });

  it('keeps answers and links out of the Telegram text', () => {
    expect(d.short).not.toContain('2808000');
    expect(d.short).not.toContain('https://');
    expect(d.short).toContain('• Senior .NET Developer @ Acme');
  });

  it('cuts a long Telegram text', () => {
    const many = Array.from({ length: 300 }, (_, i) => job('external', `Some quite long job title number ${i}`));
    expect(buildDigest(since, now, [], many).short.length).toBeLessThanOrEqual(4000);
  });

  it('buckets filter reasons', () => {
    expect(filterBucket('title has an excluded word')).toMatch(/excluded/);
    expect(filterBucket('same role already applied to (repost)')).toMatch(/repost/);
  });
});

describe('digest config', () => {
  it('accepts a numeric chat id and an email, rejects junk', async () => {
    const { digestSchema } = await import('../../src/config.js');
    const ok = digestSchema.parse({ email: { from: 'a@gmail.com', to: ['a@gmail.com'] }, telegram: { chatId: '123456789' } });
    expect(ok.telegram?.chatId).toBe('123456789');
    expect(ok.schedule).toBe('Mon..Fri 12:00');
    expect(() => digestSchema.parse({ telegram: { chatId: 'abc' } })).toThrow();
    expect(() => digestSchema.parse({})).toThrow();
  });
});
