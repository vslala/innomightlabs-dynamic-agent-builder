import { renderToStaticMarkup } from 'react-dom/server';
import { MemoryRouter } from 'react-router-dom';
import { describe, expect, it, vi } from 'vitest';

vi.mock('../components/Navbar', () => ({ Navbar: () => null }));
vi.mock('../components/Footer', () => ({ Footer: () => null }));
vi.mock('../services/http', () => ({ httpClient: { post: vi.fn() }, HttpError: Error }));

import { BookDemo } from './BookDemo';

describe('AI discovery session', () => {
  it('prerenders an accessible qualification form and the full one-hour agenda', () => {
    const html = renderToStaticMarkup(<MemoryRouter><BookDemo /></MemoryRouter>);
    expect(html).toContain('60 minutes');
    expect(html).toContain('55–60 min');
    expect(html).toContain('Request my free session');
    for (const field of ['name', 'email', 'company', 'website', 'industry', 'challenge']) {
      expect(html).toContain('for="demo-' + field + '"');
      expect(html).toContain('id="demo-' + field + '"');
    }
    expect(html).toContain('inert=""');
    expect(html).toContain('href="/legal/privacy"');
    expect(html).not.toContain('Request received');
  });
});
