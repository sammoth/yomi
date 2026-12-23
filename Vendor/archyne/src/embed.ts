import { useGraphStore } from "./store";
import { parseDiagram } from "./model/diagram";
import { carryOverPositions, readPositions } from "./model/positions";
import { carryOverWaypoints, readWaypoints } from "./model/waypoints";
import { postToHost } from "./host";
import { initialChoice, useThemeStore } from "./theme";

/**
 * What Yomi and the page say to each other:
 *
 *   Yomi → page : { type: "load", doc, code, fresh }
 *       `doc` is a number that stands for the file. With `fresh` it's another
 *       file than before, or the first; without, the same one changed on disk.
 *                 { type: "theme", choice }      chosen in another tab
 *   page → Yomi : { type: "ready" }              it can load
 *                 { type: "loaded", doc }        it's on screen
 *                 { type: "painted", doc }       and has been drawn there
 *                 { type: "change", doc, code }  an edit, sent at once
 *
 * Yomi posts to the window with `postMessage`; nothing else can, as no other
 * page or frame is ever here.
 */
export function initEmbedBridge(): void {
  // Before the first `load`, and while one is applying, the code isn't an
  // edit: Yomi saves every `change`.
  let doc: number | null = null;
  let loading = false;
  // Only the latest `load` may end the loading state.
  let loadToken = 0;
  let last = useGraphStore.getState().code;
  /** The file's text when it last had a layout. */
  let arranged = "";

  async function load(msg: { doc: number; code: string; fresh: boolean }) {
    const token = ++loadToken;
    loading = true;
    let code = msg.code;
    if (msg.fresh) {
      // Undo stays within a file, and so does the drawing: should this one
      // not parse, the previous one's boxes mustn't be here to be edited.
      useGraphStore.getState().swapHistory("", `file-${token}`);
      useGraphStore.setState({ nodes: [], edges: [], seqItems: [], unsupported: null });
      arranged = "";
      if (!code.trim()) code = "flowchart TD\n";
    } else {
      const old = useGraphStore.getState().code;
      if (readPositions(old)) arranged = old;
      code = await withLayout(arranged, code);
      if (token !== loadToken) return;
    }
    try {
      await useGraphStore.getState().applyCode(code, { record: !msg.fresh });
    } finally {
      if (token === loadToken) {
        loading = false;
        doc = msg.doc;
        last = useGraphStore.getState().code;
        if (msg.fresh) useGraphStore.getState().requestFit();
      }
    }
    if (token !== loadToken) return;
    postToHost({ type: "loaded", doc });
    // Boxes are measured, then fitted, then drawn. None of it happens while
    // the page is hidden, so this comes once it's back on screen.
    let frames = 4;
    const frame = () => {
      if (token !== loadToken) return;
      if (--frames > 0) requestAnimationFrame(frame);
      else postToHost({ type: "painted", doc });
    };
    requestAnimationFrame(frame);
    if (!msg.fresh && last !== msg.code) postToHost({ type: "change", doc, code: last });
  }

  window.addEventListener("message", (e: MessageEvent) => {
    const msg = e.data as { type?: unknown; doc?: unknown; code?: unknown; fresh?: unknown; choice?: unknown };
    if (msg?.type === "theme" && typeof msg.choice === "string") {
      const choice = initialChoice(msg.choice);
      if (choice !== useThemeStore.getState().choice) useThemeStore.getState().setTheme(choice);
      return;
    }
    if (msg?.type !== "load" || typeof msg.doc !== "number" || typeof msg.code !== "string") return;
    void load({ doc: msg.doc, code: msg.code, fresh: msg.fresh === true });
  });

  useGraphStore.subscribe((state) => {
    if (state.code === last) return;
    last = state.code;
    if (doc === null || loading) return;
    postToHost({ type: "change", doc, code: last });
  });

  postToHost({ type: "ready" });
}

/**
 * Rewritten without its layout, by a script or another editor: what's still there
 * stays where it was.
 */
async function withLayout(old: string, code: string): Promise<string> {
  if (!old || readPositions(code)) return code;
  try {
    const ids = new Set((await parseDiagram(code)).nodes.map((n) => n.id));
    const bends = Object.keys(readWaypoints(old) ?? {}).filter((key) =>
      key.split("#")[0].split(">").every((id) => ids.has(id)),
    );
    return carryOverWaypoints(old, carryOverPositions(old, code, ids), bends);
  } catch {
    return code;
  }
}
