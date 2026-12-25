import { shift } from "./shift";

/** Set once the stream is on the page. */
export const tail = { stop() {} };
/** The reader opened or closed something. The view must not run to the end for that. */
export const fold = (update: () => void) => {
  tail.stop();
  shift(update);
};
