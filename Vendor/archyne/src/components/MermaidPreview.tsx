import { useEffect, useRef, useState } from "react";
import { renderWithMermaid } from "../model/mermaidRender";
import { useThemeStore } from "../theme";
import { t } from "../i18n";

/**
 * How many previews have been mounted, ever — the source of an id per
 * component instance.
 *
 * `mermaid.render(id, …)` opens with `getElementById(id)?.remove()`: the id
 * names a scratch element it expects to own, so anything already carrying it
 * is torn out of the page. The sequence number below is per component, so
 * every preview used to start at `preview-1` — and the second one to draw
 * deleted the first one's SVG, leaving a blank white plate behind. Two are on
 * screen together whenever the expanded preview is open over the panel's, and
 * three when a read-only diagram fills the canvas beside the Preview tab.
 */
let previews = 0;

// Mermaid's dark theme derives these from its background: on black, the first
// slice can't be seen.
const PIE = ["#8ab4f8", "#f6b26b", "#93c98f", "#ea8f8f", "#b9a3e3", "#f2d479", "#a9b4c2", "#e3a3c4"];
const DARK = {
  ...Object.fromEntries(PIE.map((color, i) => [`pie${i + 1}`, color])),
  pieOpacity: "1",
  pieStrokeColor: "#000000",
  pieOuterStrokeWidth: "0px",
  pieSectionTextColor: "#000000",
};

/** The page's theme, unless the diagram names its own; after any front matter. */
function themed(code: string, theme: "dark" | "light"): string {
  const config =
    theme === "dark" ? { theme: "dark", themeVariables: DARK } : { theme: "default" };
  const init = `%%{init: ${JSON.stringify(config)}}%%\n`;
  const front = /^\s*---\n[\s\S]*?\n---[ \t]*\n/.exec(code)?.[0] ?? "";
  return front + init + code.slice(front.length);
}

/**
 * Render Mermaid code with Mermaid's own renderer.
 *
 * Used by the Preview tab, and by the canvas when the diagram is of a family
 * Archyne cannot edit visually — Mermaid is already bundled, so those files
 * can still be viewed rather than rejected.
 */
export function MermaidPreview({ code, className = "" }: { code: string; className?: string }) {
  const ref = useRef<HTMLDivElement>(null);
  const seqRef = useRef(0);
  const theme = useThemeStore((s) => s.resolved);
  // State rather than a ref: this is read while rendering, and it is only
  // ever set once — the initialiser runs on mount and never again.
  const [instance] = useState(() => ++previews);

  useEffect(() => {
    const host = ref.current;
    if (!host) return;
    // Renders are async and racy; only the newest one may write to the DOM.
    const seq = ++seqRef.current;
    renderWithMermaid(`preview-${instance}-${seq}`, themed(code, theme))
      .then(({ svg }) => {
        if (seq === seqRef.current && ref.current) ref.current.innerHTML = svg;
      })
      .catch((err: unknown) => {
        if (seq !== seqRef.current || !ref.current) return;
        const message = err instanceof Error ? err.message : String(err);
        ref.current.textContent = "";
        const div = document.createElement("div");
        div.className = "preview-error";
        div.textContent = t("panel.cannotRender", { message });
        ref.current.appendChild(div);
      });
    // `instance` never changes; it is listed because the effect reads it.
  }, [code, theme, instance]);

  return <div className={className} ref={ref} />;
}
