// Per-view teardown registry.
//
// A view that starts observers, scroll listeners or a PDF document must not
// leave them running when the router swaps the page — the registry here is
// how `route()` hands each view a way to be switched off. Kept in its own
// module so both the router and the viewer can use it without importing each
// other (a view importing the router it is loaded by is a cycle).

type Cleanup = () => void;

/// A stack, not a slot: the viewer registers twice (document + controls), and
/// a single slot would have the second write erase the first — which is how
/// the PDF's observer would have survived navigation unnoticed.
const cleanups: Cleanup[] = [];

export function setCleanup(fn: Cleanup | null): void {
  if (fn) cleanups.push(fn);
}

export function runCleanup(): void {
  while (cleanups.length > 0) {
    const fn = cleanups.pop();
    try {
      fn?.();
    } catch {
      // A teardown that throws must not stop the remaining teardowns —
      // the next view is about to render either way.
    }
  }
}
