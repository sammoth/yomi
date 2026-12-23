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
    webkit?: {
      messageHandlers?: {
        yomi?: Handler;
        /** Answers with a data URL. */
        yomiDraw?: { postMessage(message: unknown): Promise<string> };
      };
    };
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

/** A drawing for Yomi to make a file of. */
export interface HostDrawing {
  svg: string;
  width: number;
  height: number;
  format: "png" | "pdf";
  /** Pixels per unit (PNG). */
  scale: number;
  /** Paper (PDF). */
  page: "fit" | "a4" | "letter";
  /** `#rrggbb`, or null for none. */
  background: string | null;
}

/** The drawing as a data URL, or undefined outside Yomi. */
export function drawByHost(drawing: HostDrawing): Promise<string> | undefined {
  return window.webkit?.messageHandlers?.yomiDraw?.postMessage(drawing);
}

/**
 * Keep a preference. The page's own storage is gone when Yomi quits, so Yomi
 * keeps these and puts them back before the page starts.
 */
export function remember(key: string, value: string | null): void {
  if (value === null) localStorage.removeItem(key);
  else localStorage.setItem(key, value);
  postToHost({ type: "remember", key, value });
}
