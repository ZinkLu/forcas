import { memo } from "react";
import { glyphs } from "./glyphs";

export const Glyph = memo(({ name, tone }: { name: keyof typeof glyphs; tone?: string }) => (
  <svg
    className="g"
    viewBox="0 0 24 24"
    fill="none"
    stroke="currentColor"
    strokeWidth="1.85"
    strokeLinecap="round"
    strokeLinejoin="round"
    aria-hidden
    style={tone ? { color: `var(--elyx-${tone})` } : undefined}
  >
    {glyphs[name]}
  </svg>
));
