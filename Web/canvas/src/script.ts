const loading = new Map<string, Promise<void>>();

/** A plain <script> on purpose: modules, import() and fetch() are blocked on file:// pages in WebKit.
 *  A failed load can be tried again. */
export function script(src: string) {
  const known = loading.get(src);
  if (known) return known;
  const load = new Promise<void>((done) => {
    const e = document.createElement("script");
    e.src = src;
    e.onload = () => done();
    e.onerror = () => {
      loading.delete(src);
      done();
    };
    document.head.append(e);
  });
  loading.set(src, load);
  return load;
}
