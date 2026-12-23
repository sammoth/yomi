import { create } from "zustand";
import { remember } from "./host";

/**
 * Which panels are beside the canvas, and the width of the side panel.
 *
 * Null until the person shows or hides one: then it goes by the tab's width
 * (`usePanels`).
 *
 * `sideWidth` is the one part of that the user owns. It stays `null` until
 * somebody drags the divider, and while it is null the stylesheet decides —
 * which is what keeps the responsive steps (380 → 320 → drawer) working for
 * everyone who never touches it.
 */
const STORAGE_KEY = "graph:layout";

/**
 * Both floors are also written into `.side` in the stylesheet, which is what
 * enforces them at paint time — keep the two in step.
 *
 * Narrower than the first and the code editor is a column of broken lines;
 * past the second, the canvas the app exists for is a sliver.
 */
export const MIN_SIDE_WIDTH = 260;
const MIN_CANVAS_WIDTH = 520;

/**
 * What the panel may be right now, given the window it has to fit in.
 *
 * Used while dragging, so the divider stops where the panel stops instead of
 * banking hundreds of unusable pixels you then have to drag back. A window
 * that later gets narrower is *not* clamped through here: that would rewrite
 * the stored preference, and closing a laptop lid should not cost you the
 * width you chose on the big screen. The stylesheet fits it to the window.
 */
export function clampSideWidth(px: number, viewport = window.innerWidth): number {
  const max = Math.max(viewport - MIN_CANVAS_WIDTH, MIN_SIDE_WIDTH);
  return Math.round(Math.min(Math.max(px, MIN_SIDE_WIDTH), max));
}

interface LayoutState {
  paletteOpen: boolean | null;
  sideOpen: boolean | null;
  /** User-chosen width in px, or null to follow the stylesheet. */
  sideWidth: number | null;
  showPalette: (open: boolean) => void;
  showSide: (open: boolean) => void;
  setSideWidth: (px: number) => void;
  resetSideWidth: () => void;
}

function load(): number | null {
  try {
    const raw = localStorage.getItem(STORAGE_KEY);
    if (!raw) return null;
    const value = (JSON.parse(raw) as { sideWidth?: unknown }).sideWidth;
    return typeof value === "number" && Number.isFinite(value) ? value : null;
  } catch {
    return null;
  }
}

function persist(sideWidth: number | null) {
  try {
    if (sideWidth === null) remember(STORAGE_KEY, null);
    else remember(STORAGE_KEY, JSON.stringify({ sideWidth }));
  } catch {
    // Storage unavailable; the width still holds for this session.
  }
}

const PANELS_KEY = "graph:panels";

function loadPanels(): Pick<LayoutState, "paletteOpen" | "sideOpen"> {
  try {
    const v = JSON.parse(localStorage.getItem(PANELS_KEY) ?? "{}") as Record<string, unknown>;
    const read = (x: unknown) => (typeof x === "boolean" ? x : null);
    return { paletteOpen: read(v.paletteOpen), sideOpen: read(v.sideOpen) };
  } catch {
    return { paletteOpen: null, sideOpen: null };
  }
}

function persistPanels({ paletteOpen, sideOpen }: LayoutState) {
  try {
    remember(PANELS_KEY, JSON.stringify({ paletteOpen, sideOpen }));
  } catch {
    // Storage unavailable; it still holds for this tab.
  }
}

export const useLayoutStore = create<LayoutState>((set, get) => ({
  ...loadPanels(),
  sideWidth: load(),
  showPalette: (paletteOpen) => {
    set({ paletteOpen });
    persistPanels(get());
  },
  showSide: (sideOpen) => {
    set({ sideOpen });
    persistPanels(get());
  },
  setSideWidth: (px) => {
    const width = clampSideWidth(px);
    set({ sideWidth: width });
    persist(width);
  },
  resetSideWidth: () => {
    set({ sideWidth: null });
    persist(null);
  },
}));
