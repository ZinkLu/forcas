/** Opens the built page the way the app does: from a file, with `Render` beside it and no server. */
import { cpSync, existsSync, mkdtempSync, readdirSync, rmSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { chromium, webkit } from "playwright-core";

const here = dirname(fileURLToPath(import.meta.url)),
  root = join(here, "../../..");
const resources = join(root, "Sources/ForcasChatUI/Resources");
/** `BROWSER=webkit` where Playwright has it. Otherwise any Chromium it has installed. */
function installed() {
  const cache =
    process.env.PLAYWRIGHT_BROWSERS_PATH ??
    join(homedir(), process.platform === "darwin" ? "Library/Caches/ms-playwright" : ".cache/ms-playwright");
  const shells = existsSync(cache) ? readdirSync(cache).filter((n) => n.startsWith("chromium_headless_shell")) : [];
  for (const shell of shells)
    for (const folder of readdirSync(join(cache, shell))) {
      const file = join(cache, shell, folder, "chrome-headless-shell");
      if (existsSync(file)) return file;
    }
}
export async function start(dist = process.env.CANVAS ?? join(resources, "Canvas")) {
  const temp = mkdtempSync(join(tmpdir(), "forcas-canvas-"));
  cpSync(dist, join(temp, "Canvas"), { recursive: true });
  if (!existsSync(join(temp, "Canvas/index.html")))
    cpSync(join(here, "../index.html"), join(temp, "Canvas/index.html"));
  cpSync(join(resources, "Render"), join(temp, "Render"), { recursive: true });
  const browser =
    process.env.BROWSER === "webkit"
      ? await webkit.launch()
      : await chromium.launch({ executablePath: process.env.CHROMIUM ?? installed() });
  const url = pathToFileURL(join(temp, "Canvas/index.html")).href;
  return {
    async open({ width = 624, height = 700, ...options } = {}) {
      const page = await browser.newPage({ viewport: { width, height }, ...options });
      page.problems = [];
      page.on("pageerror", (e) => page.problems.push(String(e)));
      page.on("console", (m) => {
        if (m.type() === "error") page.problems.push(m.text());
      });
      page.on("request", (r) => {
        if (!/^(file|data):/.test(r.url())) page.problems.push(`network: ${r.url()}`);
      });
      await page.addInitScript(() => {
        window.sent = [];
        window.webkit = { messageHandlers: { canvas: { postMessage: (m) => window.sent.push(JSON.parse(m)) } } };
      });
      await page.goto(url);
      let rev = 0,
        session = "s";
      page.apply = (...ops) => page.evaluate((m) => window.forcas.apply(m), { session, rev: rev++, ops });
      page.raw = (m) => page.evaluate((x) => window.forcas.apply(x), m);
      page.reset = (rows, more = {}) => page.apply({ op: "reset", rows, ...more });
      page.taken = async (action) => {
        const all = await page.evaluate(() => window.sent.splice(0));
        return action ? all.filter((a) => a.action === action) : all;
      };
      page.sync = (s, r) => {
        session = s;
        rev = r;
      };
      return page;
    },
    async stop() {
      await browser.close();
      rmSync(temp, { recursive: true, force: true });
    },
  };
}
export const environment = (theme = "light", more = {}) => ({
  op: "environment",
  theme,
  contrast: false,
  solid: false,
  paused: false,
  ...more,
});
