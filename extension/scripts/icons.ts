import { readFileSync } from "node:fs";
import { join } from "node:path";
import { chromium } from "playwright-core";
import { chromiumPath } from "../test/chromium.ts";

const extension = join(import.meta.dirname, "..");
const drawing = readFileSync(join(extension, "../design/icon.svg")).toString("base64");

const browser = await chromium.launch({ executablePath: chromiumPath() });
const page = await browser.newPage();
for (const size of [16, 32, 48, 128]) {
  await page.setViewportSize({ width: size, height: size });
  await page.setContent(`<style>*{margin:0} img{display:block}</style><img width="${size}" src="data:image/svg+xml;base64,${drawing}">`);
  await page.screenshot({ path: join(extension, `static/icons/${size}.png`) });
}
await browser.close();
