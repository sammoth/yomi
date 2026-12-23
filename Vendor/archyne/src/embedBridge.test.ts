import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { useGraphStore } from "./store";

const sent: Record<string, unknown>[] = [];
const types = () => sent.map((m) => m.type);
const changes = () => sent.filter((m) => m.type === "change");
const loads = () => sent.filter((m) => m.type === "loaded").length;

let store: typeof useGraphStore;
/** Bridges of earlier tests still listen; each test's store is its own. */
function send(doc: number, code: string, fresh: boolean) {
  window.dispatchEvent(new MessageEvent("message", { data: { type: "load", doc, code, fresh } }));
}

beforeEach(async () => {
  vi.resetModules();
  // Those bridges keep the handler they had, so they don't answer here.
  sent.length = 0;
  window.webkit = { messageHandlers: { yomi: { postMessage: (m) => sent.push(m as never) } } };
  store = (await import("./store")).useGraphStore;
});
afterEach(() => {
  delete window.webkit;
});

const A = 'flowchart TD\n  a["One"] --> b["Two"]\n';

describe("the bridge to Yomi", () => {
  it("says what was edited, in which file, and nothing for what was loaded", async () => {
    (await import("./embed")).initEmbedBridge();
    expect(types()).toEqual(["ready"]);
    // Not a file of Yomi's yet.
    await store.getState().applyCode(A);
    expect(changes()).toEqual([]);

    send(7, A, true);
    await vi.waitFor(() => expect(loads()).toBe(1));
    expect(changes()).toEqual([]);

    const edited = A.replace("Two", "Three");
    await store.getState().applyCode(edited);
    expect(changes()).toEqual([{ type: "change", doc: 7, code: edited }]);

    sent.length = 0;
    // Another file: nothing to undo into the first.
    send(8, "flowchart TD\n  c --> d\n", true);
    await vi.waitFor(() => expect(loads()).toBeGreaterThan(0));
    expect(store.getState().canUndo).toBe(false);
    expect(store.getState().nodes.map((n) => n.id)).toEqual(["c", "d"]);
  });

  it("leaves nothing of the file before when the next can't be read", async () => {
    (await import("./embed")).initEmbedBridge();
    send(1, A, true);
    await vi.waitFor(() => expect(store.getState().nodes).toHaveLength(2));
    send(2, "flowchart TD\n  a[[[ -->\n", true);
    await vi.waitFor(() => expect(store.getState().parseError).toBeTruthy());
    expect(store.getState().nodes).toEqual([]);
    // Nor is what's drawn put in place of the text.
    store.getState().addNode({ type: "shape", shape: "square" }, { x: 0, y: 0 });
    expect(store.getState().code).toBe("flowchart TD\n  a[[[ -->\n");
  });

  it("keeps boxes in place when the file is rewritten without its layout", async () => {
    (await import("./embed")).initEmbedBridge();
    const placed = `${A}\n%% graph:positions {"a":{"x":300,"y":40},"b":{"x":12,"y":340}}\n`;
    send(1, placed, true);
    await vi.waitFor(() => expect(store.getState().nodes).toHaveLength(2));
    // Half-way through the rewrite it doesn't parse.
    send(1, "flowchart TD\n  a[[[\n", false);
    await vi.waitFor(() => expect(store.getState().parseError).toBeTruthy());
    send(1, 'flowchart TD\n  a["One"] --> c["New"]\n', false);
    await vi.waitFor(() => expect(store.getState().code).toContain("New"));
    expect(store.getState().nodes.find((n) => n.id === "a")?.position).toEqual({ x: 300, y: 40 });
    await vi.waitFor(() => expect(changes()).not.toEqual([]));
    const code = String(changes().at(-1)?.code);
    expect(code).toContain('"a":{"x":300,"y":40}');
    expect(code).not.toContain('"b"');
  });
});
