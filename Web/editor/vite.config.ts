import { defineConfig } from "vite";
import { licenseCollectorPlugin } from "../shared/licenses.mjs";

export default defineConfig({
  plugins: [licenseCollectorPlugin(process.env.DEPS_MANIFEST)],
  define: { "process.env.NODE_ENV": '"production"' },
  build: {
    outDir: process.env.OUT ?? "dist",
    emptyOutDir: true,
    copyPublicDir: false,
    target: "safari17",
    cssCodeSplit: false,
    lib: {
      entry: "src/editor.ts",
      formats: ["iife"],
      name: "ForcasEditor",
      fileName: () => "editor.js",
      cssFileName: "editor",
    },
  },
});
