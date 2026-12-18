import { describe, expect, it } from 'vitest';
import { applySchema } from '../../src/config.js';
import { filterReason, searchUrl } from '../../src/apply/search.js';

describe('searchUrl', () => {
  const base = 'https://www.naukri.com';
  it('builds page 1 without a page suffix', () => {
    expect(searchUrl(base, { keywords: 'dotnet developer', location: 'bangalore', remote: false }, 5, 7)).toBe(
      'https://www.naukri.com/dotnet-developer-jobs-in-bangalore?k=dotnet%20developer&l=bangalore&experience=5&jobAge=7',
    );
  });
  it('appends -N for later pages, keeping the query', () => {
    expect(searchUrl(base, { keywords: 'c# developer', location: 'bangalore', remote: false }, 5, 7, 2)).toBe(
      'https://www.naukri.com/c-sharp-developer-jobs-in-bangalore-2?k=c%23%20developer&l=bangalore&experience=5&jobAge=7',
    );
    expect(searchUrl(base, { keywords: 'dotnet developer', remote: true }, 5, 7, 3)).toBe(
      'https://www.naukri.com/dotnet-developer-jobs-3?k=dotnet%20developer&experience=5&jobAge=7&wfhType=2',
    );
  });
});

describe('filterReason experience', () => {
  const cfg = applySchema.parse({ searches: [{ keywords: 'dotnet developer', location: 'bangalore' }], experienceYears: 5 });
  const card = (experience: string) => ({ id: '1', title: '.NET Developer', company: 'C', url: 'u', experience, location: 'B' });
  it('needs the range to include your years, unless stretched', () => {
    expect(filterReason(card('6-11 Yrs'), cfg)).toMatch(/doesn't include 5/);
    expect(filterReason(card('6-11 Yrs'), { ...cfg, experienceStretchYears: 1 })).toBeNull();
    expect(filterReason(card('7-12 Yrs'), { ...cfg, experienceStretchYears: 1 })).toMatch(/doesn't include/);
    expect(filterReason(card('1-4 Yrs'), { ...cfg, experienceStretchYears: 1 })).toMatch(/doesn't include/);
    expect(filterReason(card('3-6 Yrs'), cfg)).toBeNull();
  });
});
