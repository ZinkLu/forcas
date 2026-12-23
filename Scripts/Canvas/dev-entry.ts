/** Dev-only entry loaded by `vite.dev.config.ts`. Never included in the production bundle. */
import "./src/main";
import { post } from "./src/bridge";

// Notify Swift's DEBUG CanvasBridge that the React canvas mounted (initial load or Vite full-reload)
// so Swift immediately replays the full chat state without losing messages or showing a blank screen.
post({ action: "ready" } as never);
