import { describe, expect, it } from 'vitest';
import { searchUrl } from '../../src/apply/search.js';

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
