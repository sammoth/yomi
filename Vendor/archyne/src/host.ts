/**
 * Whether Yomi is showing this page, and how to tell it things.
 *
 * A leaf module on purpose: it imports nothing. `workspace.ts` asks it while
 * the modules are still being loaded. Outside Yomi (the tests, `vite`) there
 * is nobody to talk to and the editor keeps its own documents.
 */
interface Handler {
  postMessage(message: unknown): void;
}
declare global {
  interface Window {
    webkit?: { messageHandlers?: { yomi?: Handler } };
  }
}

function handler(): Handler | undefined {
  return window.webkit?.messageHandlers?.yomi;
}

/** The document is a file of Yomi's: it opens and saves it. */
export function hostOwnsFile(): boolean {
  return handler() !== undefined;
}

export function postToHost(message: Record<string, unknown>): void {
  handler()?.postMessage(message);
}
