import { createReadStream, existsSync, statSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import react from "@vitejs/plugin-react";
import { defineConfig, type Plugin } from "vite";

const root = path.dirname(fileURLToPath(import.meta.url));
const renderDir = path.resolve(root, "../../Sources/ForcasChatUI/Resources/Render");
const builtCodeBundle = path.resolve(root, "../../Sources/ForcasChatUI/Resources/Canvas/code.js");

const devHtml = `<!doctype html>
<html lang="en" data-theme="light">
  <head>
    <meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy"
      content="default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; connect-src 'self' ws://127.0.0.1:* ws://localhost:*; img-src data: 'self'; base-uri 'none'">
  </head>
  <body>
    <div id="root"></div>
    <script type="module" src="/code/index.ts"></script>
    <script type="module" src="/dev-entry.ts"></script>
  </body>
</html>
`;

function contentTypeFor(filePath: string): string {
  if (filePath.endsWith(".js") || filePath.endsWith(".mjs")) {
    return "application/javascript; charset=utf-8";
  }
  if (filePath.endsWith(".css")) {
    return "text/css; charset=utf-8";
  }
  if (filePath.endsWith(".txt")) {
    return "text/plain; charset=utf-8";
  }
  return "application/octet-stream";
}

function sendFile(
  filePath: string,
  res: import("node:http").ServerResponse,
  head: boolean,
): boolean {
  if (!existsSync(filePath)) return false;
  const stat = statSync(filePath);
  if (!stat.isFile()) return false;
  res.statusCode = 200;
  res.setHeader("Content-Type", contentTypeFor(filePath));
  res.setHeader("Content-Length", String(stat.size));
  res.setHeader("Cache-Control", "no-store");
  if (head) {
    res.end();
  } else {
    createReadStream(filePath).pipe(res);
  }
  return true;
}

function forcasCanvasDevPlugin(): Plugin {
  return {
    name: "forcas-canvas-dev",
    apply: "serve",
    configureServer(server) {
      server.middlewares.use((req, res, next) => {
        if (!req.url || (req.method !== "GET" && req.method !== "HEAD")) {
          next();
          return;
        }
        const head = req.method === "HEAD";
        const pathname = new URL(req.url, "http://127.0.0.1").pathname;

        // Serve dev HTML instead of the production index.html so Vite HMR and live ESM work.
        if (pathname === "/" || pathname === "/index.html") {
          server
            .transformIndexHtml(req.url, devHtml)
            .then(html => {
              res.statusCode = 200;
              res.setHeader("Content-Type", "text/html; charset=utf-8");
              res.setHeader("Cache-Control", "no-store");
              res.end(head ? undefined : html);
            })
            .catch(next);
          return;
        }

        // Serve KaTeX / Mermaid scripts from Sources/ForcasChatUI/Resources/Render (math.tsx loads ../Render/katex.min.js).
        if (pathname.startsWith("/Render/")) {
          const rel = pathname.slice("/Render/".length);
          const candidate = path.resolve(renderDir, rel);
          if (candidate.startsWith(renderDir + path.sep) && sendFile(candidate, res, head)) {
            return;
          }
        }

        // Classic script fallback for ./code.js (dev HTML also preloads live /code/index.ts as ESM).
        if (pathname === "/code.js" || pathname === "/Canvas/code.js") {
          if (sendFile(builtCodeBundle, res, head)) {
            return;
          }
        }

        next();
      });
    },
  };
}

const port = Number(process.env.PORT ?? 5173);

export default defineConfig({
  root,
  plugins: [react(), forcasCanvasDevPlugin()],
  optimizeDeps: {
    entries: ["dev-entry.ts", "code/index.ts"],
  },
  server: {
    host: "127.0.0.1",
    port,
    strictPort: true,
    cors: false,
    hmr: {
      host: "127.0.0.1",
    },
  },
});
