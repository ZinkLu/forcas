import { build } from "esbuild";
import { join, dirname } from "node:path";
import { existsSync, readFileSync, writeFileSync } from "node:fs";

const out = process.argv[2];
const result = await build({
  entryPoints: ["editor.js"],
  bundle: true,
  minify: true,
  target: "safari17",
  outfile: join(out, "editor.js"),
  metafile: true,
  legalComments: "inline",
});
const packages = new Set();
for (const source of Object.keys(result.metafile.inputs)) {
  if (!source.includes("node_modules/")) continue;
  let root = dirname(source);
  while (root !== "." && root !== dirname(root) && !existsSync(join(root, "package.json"))) root = dirname(root);
  packages.add(root);
}
const licenses = Array.from(packages)
  .sort()
  .map((root) => {
    const pkg = JSON.parse(readFileSync(join(root, "package.json"), "utf8"));
    const license = ["LICENSE", "LICENSE.md", "LICENSE.txt", "LICENCE"].find((file) => existsSync(join(root, file)));
    if (!license) throw new Error("License missing for " + pkg.name);
    return pkg.name + " " + pkg.version + "\n" + readFileSync(join(root, license), "utf8");
  });
writeFileSync(join(out, "Licenses.txt"), licenses.join("\n\n"));
