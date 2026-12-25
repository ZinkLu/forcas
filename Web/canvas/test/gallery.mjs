/** node test/gallery.mjs <folder>: a picture of every row in both themes, for a look by eye. */
import { join } from "node:path";
import { rows, stack } from "./fixture.mjs";
import { environment, start } from "./browser.mjs";

const out = process.argv[2] ?? "/tmp",
  run = await start();
const shots = [
  ["light", {}],
  ["dark", {}],
  ["light", { contrast: true, solid: true }],
];
await Promise.all(
  shots.map(async ([theme, more], i) => {
    const page = await run.open({ height: 3600, deviceScaleFactor: 1 });
    await page.apply(
      { op: "reset", rows, open: ["k1", "step:s1", "step:s3", "step:s4", "c1", "o1"], older: true },
      environment(theme, more),
    );
    const paint = theme === "dark" ? "#1c1f27" : "#fff";
    await page.evaluate((c) => {
      document.body.style.background = c;
    }, paint);
    await page.waitForTimeout(500);
    const height = await page.evaluate(() => document.querySelector("#stream").getBoundingClientRect().bottom);
    for (let part = 0; part * 1000 < height; part++) {
      await page.screenshot({
        path: join(out, `canvas-${i}-${part}.png`),
        clip: { x: 0, y: part * 1000, width: 624, height: 1000 },
      });
    }
    if (page.problems.length) console.log(page.problems);
  }),
);
await run.stop();
