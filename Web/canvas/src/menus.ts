import { post } from "./bridge";

let close: (() => void) | undefined;

/** Swift lets ⌘W close an open card before it closes the chat, so it has to know about one. */
export function menu(open: boolean, dismiss: () => void) {
  if (open) {
    if (close && close !== dismiss) close();
    close = dismiss;
  } else if (close === dismiss) close = undefined;
  else return;
  post({ action: "menu", open });
}
export const closeMenu = () => {
  const dismiss = close;
  close = undefined;
  dismiss?.();
};
