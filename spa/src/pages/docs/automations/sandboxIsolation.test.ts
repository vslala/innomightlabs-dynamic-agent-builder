import { existsSync, readFileSync, statSync } from "node:fs";
import { dirname, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

/** Everything a module imports at run time, itself included. */
function reachableFrom(entry: string, seen = new Map<string, string>()): Map<string, string> {
  if (seen.has(entry)) return seen;
  const source = readFileSync(entry, "utf8");
  seen.set(entry, source);
  for (const [, specifier] of source.matchAll(/^(?:import|export)\s(?!type\s)(?:[^;]*?\sfrom\s)?["'](\.[^"']+)["']/gm)) {
    const base = resolve(dirname(entry), specifier);
    const file = ["", ".ts", ".tsx", "/index.ts", "/index.tsx"]
      .map((suffix) => base + suffix)
      .find((candidate) => existsSync(candidate) && statSync(candidate).isFile());
    if (file && /\.tsx?$/.test(file)) reachableFrom(file, seen);
  }
  return seen;
}

describe("the public automation sandbox", () => {
  it("uses a shared workspace that never calls the automation API itself", () => {
    // A signed-out visitor who calls the API gets a 401, and is sent to the home page
    const src = fileURLToPath(new URL("../../..", import.meta.url));
    const workspace = resolve(src, "pages/dashboard/automations/AutomationWorkspace.tsx");
    const callers = [...reachableFrom(workspace)]
      .filter(([, source]) => /^import \{[^}]*\bautomationApiService\b/m.test(source))
      .map(([file]) => relative(src, file))
      .filter((file) => !file.startsWith("services/"));

    // The dashboard passes its API calls in; so anything listed here would also run on the public docs page
    expect(callers).toEqual([]);
  });
});
