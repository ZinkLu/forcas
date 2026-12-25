import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";
import { licenseCollectorPlugin } from "../shared/licenses.mjs";

// vite build && PART=code vite build
const code = process.env.PART === "code";
export default defineConfig({
  plugins: [react(), licenseCollectorPlugin(process.env.DEPS_MANIFEST)],
  define: { "process.env.NODE_ENV": '"production"' }, // library mode leaves it in, and it throws in a page
  build: {
    outDir: process.env.OUT ?? "dist",
    emptyOutDir: !code,
    copyPublicDir: false,
    target: "safari17",
    cssCodeSplit: false,
    lib: {
      entry: code ? "code/index.ts" : "src/main.tsx",
      formats: ["iife"],
      name: code ? "ForcasCodeBundle" : "ForcasChat",
      fileName: () => (code ? "code.js" : "chat.js"),
      cssFileName: "chat",
    },
  },
});
