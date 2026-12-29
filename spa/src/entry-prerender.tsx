/** The public pages as HTML, for Node: scripts/prerender.mjs builds this and writes each page into its file. */
import { prerender } from "react-dom/static";
import { StaticRouter } from "react-router-dom";

import { AppContent } from "./App";
import { initPlatform } from "./platform";
import { PUBLIC_PAGE_MODULES } from "./routes/publicPageModules";
import { indexablePaths } from "./routes/publicPages";

export async function renderPublicPages() {
  await initPlatform();
  return Promise.all(
    indexablePaths().map(async (path) => {
      const page = PUBLIC_PAGE_MODULES[path as keyof typeof PUBLIC_PAGE_MODULES];
      if (!page) throw new Error(`${path} is indexable but has no module in routes/publicPageModules.ts`);
      return { path, module: page.file, html: await render(path) };
    }),
  );
}

/** One page, once its lazy modules have loaded. A page that fails to render fails the build. */
async function render(path: string): Promise<string> {
  const failures: unknown[] = [];
  const { prelude } = await prerender(
    <StaticRouter location={path}>
      <AppContent />
    </StaticRouter>,
    // Every boundary inline: a large one is otherwise sent as a fallback that only a script swaps in.
    { onError: (error) => void failures.push(error), progressiveChunkSize: Number.POSITIVE_INFINITY },
  );
  const html = await new Response(prelude).text();
  if (failures.length) throw new Error(`Couldn't prerender ${path}`, { cause: failures[0] });
  return html;
}
