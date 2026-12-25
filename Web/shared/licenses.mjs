/** Shared per-entry license collection across the Web workspace.
 *  - Vite plugin (`licenseCollectorPlugin`) walks the actual bundled module graph so workspace hoisting
 *    never leaks dependencies between Canvas and Editor or pulls in devDependencies.
 *  - CLI (`node shared/licenses.mjs <title> <outFile> <manifest...>`) merges one or more bundle manifests
 *    and writes `Licenses.txt` with package names, versions, SPDX ids, and texts (never local paths). */
import { existsSync, readdirSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import { dirname, join, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";

const ALLOWED_SPDX = /^(MIT|ISC|BSD-[23]-Clause|Apache-2\.0|0BSD|CC0-1\.0)$/;
const NODE_MODULES_SEG = `${sep}node_modules${sep}`;

function stripQuery(id) {
  const q = id.indexOf("?");
  return q === -1 ? id : id.slice(0, q);
}

function findPackageRoot(modulePath) {
  if (!modulePath || modulePath.startsWith("\0")) return null;
  const clean = stripQuery(modulePath);
  if (!clean.includes(NODE_MODULES_SEG) && !clean.startsWith(`node_modules${sep}`)) return null;
  if (!existsSync(clean)) return null;
  let dir = dirname(realpathSync(clean));
  while (true) {
    const pkgPath = join(dir, "package.json");
    if (existsSync(pkgPath)) {
      try {
        const pkg = JSON.parse(readFileSync(pkgPath, "utf8"));
        if (typeof pkg.name === "string" && typeof pkg.version === "string") {
          return { dir, pkg };
        }
      } catch {
        // Ignore malformed nested metadata files and continue walking up.
      }
    }
    const parent = dirname(dir);
    if (parent === dir || !dir.includes("node_modules")) return null;
    dir = parent;
  }
}

export function licenseCollectorPlugin(manifestPath) {
  return {
    name: "forcas-license-collector",
    apply: "build",
    generateBundle(_options, bundle) {
      if (!manifestPath) return;
      const moduleIds = new Set();
      if (typeof this.getModuleIds === "function") {
        for (const id of this.getModuleIds()) moduleIds.add(id);
      }
      for (const item of Object.values(bundle)) {
        if (item && item.type === "chunk" && Array.isArray(item.moduleIds)) {
          for (const id of item.moduleIds) moduleIds.add(id);
        }
      }
      const roots = new Map();
      for (const id of moduleIds) {
        const found = findPackageRoot(id);
        if (!found) continue;
        const { dir, pkg } = found;
        if (pkg.private || pkg.name.startsWith("@types/")) continue;
        roots.set(`${pkg.name}@${pkg.version}`, dir);
      }
      writeFileSync(manifestPath, `${JSON.stringify([...roots.entries()].sort(), null, 2)}\n`);
    },
  };
}

function mitText() {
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

function normalizeSpdx(license) {
  if (typeof license === "string") return license.trim();
  if (license && typeof license.type === "string") return license.type.trim();
  return "";
}

export function writeLicenses({ title, outFile, manifestPaths }) {
  const packages = new Map();
  for (const manifestPath of manifestPaths) {
    const entries = JSON.parse(readFileSync(manifestPath, "utf8"));
    for (const [key, dir] of entries) {
      if (!packages.has(key)) packages.set(key, dir);
    }
  }
  const texts = new Map();
  for (const [, folder] of [...packages.entries()].sort(([a], [b]) => a.localeCompare(b))) {
    const {
      name,
      version,
      license: rawLicense,
      author,
      private: isPrivate,
    } = JSON.parse(readFileSync(join(folder, "package.json"), "utf8"));
    if (isPrivate || name.startsWith("@types/")) continue;
    const license = normalizeSpdx(rawLicense);
    const file = readdirSync(folder).find((f) => /^(licen[cs]e|copying)/i.test(f));
    let text = file && readFileSync(join(folder, file), "utf8").trim();
    if (!text && license === "MIT") {
      const by =
        typeof author === "string"
          ? author.replace(/\s*<.*?>|\s*\(.*?\)/g, "")
          : (author?.name ?? `The authors of ${name}`);
      text = `MIT License\n\nCopyright (c) ${by}\n\n${mitText()}`;
    }
    if (!text) throw Error(`${name} has no license text`);
    if (!ALLOWED_SPDX.test(license)) throw Error(`${name}: unsupported license ${license || "(missing)"}`);
    const known = texts.get(text) ?? [];
    texts.set(text, [...known, `${name} ${version} (${license})`]);
  }
  const parts = [...texts].map(([text, names]) => `${names.join("\n")}\n\n${text}\n`);
  writeFileSync(outFile, `${title}\n\n${parts.join(`\n${"-".repeat(72)}\n\n`)}`);
  console.log(`${[...texts.values()].flat().length} packages, ${texts.size} texts`);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [title, outFile, ...manifestPaths] = process.argv.slice(2);
  if (!title || !outFile || manifestPaths.length === 0) {
    console.error("Usage: node shared/licenses.mjs <title> <outFile> <manifest...>");
    process.exit(1);
  }
  writeLicenses({ title, outFile, manifestPaths });
}
