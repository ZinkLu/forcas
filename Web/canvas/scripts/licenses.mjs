/** node scripts/licenses.mjs <file>: the license of every package the page can contain.
 *  A package without its text would ship unnoticed, so it stops the build. */
import { execFileSync } from "node:child_process";
import { readdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const workspaceRoot = join(root, "..");
const folders = execFileSync("npm", ["ls", "--omit=dev", "--all", "--parseable", "--workspace=forcas-canvas"], {
  cwd: workspaceRoot,
  encoding: "utf8",
})
  .trim()
  .split("\n")
  .filter((f) => f.includes("node_modules"));
const texts = new Map();
for (const folder of [...new Set(folders)].sort()) {
  const {
    name,
    version,
    license,
    author,
    private: isPrivate,
  } = JSON.parse(readFileSync(join(folder, "package.json"), "utf8"));
  if (isPrivate || name.startsWith("@types/")) continue; // local workspaces and types never reach the page
  const file = readdirSync(folder).find((f) => /^(licen[cs]e|copying)/i.test(f));
  let text = file && readFileSync(join(folder, file), "utf8").trim();
  // A few publish only the word. Their terms are the standard text under the author's name.
  if (!text && license === "MIT") {
    const by =
      typeof author === "string"
        ? author.replace(/\s*<.*?>|\s*\(.*?\)/g, "")
        : (author?.name ?? `The authors of ${name}`);
    text = `MIT License\n\nCopyright (c) ${by}\n\n${mit()}`;
  }
  if (!text) throw Error(`${name} has no license text`);
  if (!/^(MIT|ISC|BSD-[23]-Clause|Apache-2\.0|0BSD|CC0-1\.0)$/.test(license)) throw Error(`${name}: ${license}`);
  const known = texts.get(text) ?? [];
  texts.set(text, [...known, `${name} ${version} (${license})`]);
}
function mit() {
  return `Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.`;
}
const parts = [...texts].map(([text, names]) => `${names.join("\n")}\n\n${text}\n`);
writeFileSync(process.argv[2], `Third-party software in the chat canvas\n\n${parts.join(`\n${"-".repeat(72)}\n\n`)}`);
console.log(`${[...texts.values()].flat().length} packages, ${texts.size} texts`);
