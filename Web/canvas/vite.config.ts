import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";
import { licenseCollectorPlugin } from "../shared/licenses.mjs";

// The find script runs in an isolated WKContentWorld, including in sandboxed previews.
const part = process.env.PART === "find" || process.env.PART === "code" ? process.env.PART : undefined;
const entry = part === "find" ? "src/find.ts" : part === "code" ? "code/index.ts" : "src/main.tsx";
export default defineConfig({
  plugins: [react(), licenseCollectorPlugin(process.env.DEPS_MANIFEST)],
  define: { "process.env.NODE_ENV": '"production"' }, // library mode leaves it in, and it throws in a page
  build: {
    outDir: process.env.OUT ?? "dist",
    emptyOutDir: !part,
    copyPublicDir: false,
    target: "safari17",
    cssCodeSplit: false,
    lib: {
      entry,
      formats: ["iife"],
      name: part === "find" ? "ForcasFind" : part === "code" ? "ForcasCodeBundle" : "ForcasChat",
      fileName: () => `${part ?? "chat"}.js`,
      cssFileName: "chat",
    },
  },
});
