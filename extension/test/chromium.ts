import { globSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

/** Any Playwright Chromium already on this Mac will do; branded Chrome no longer accepts --load-extension. */
export const chromiumPath = (): string => {
  const found = globSync(join(homedir(), "Library/Caches/ms-playwright/chromium-*/chrome-mac*/*.app/Contents/MacOS/*"));
  const newest = found.sort().at(-1);
  if (!newest) throw new Error("No Chromium to test with. Run: npx playwright-core install chromium");
  return newest;
};
