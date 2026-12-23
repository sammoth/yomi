/**
 * The page without the editor: Yomi keeps one, out of sight, to draw the
 * diagrams in Markdown notes. (`index.html#draw`)
 */
import { setResolvedTheme } from "./edgeTheme";
import { prepareSvg, wellFormedSvg } from "./export";
import { parseDiagram } from "./model/diagram";
import { renderWithMermaid } from "./model/mermaidRender";
import { themed } from "./model/mermaidTheme";
import { stripPositions } from "./model/positions";
import { render, type RenderResult } from "./render/fromCode";
import { resolveIcons } from "./render/withIcons";

let count = 0;

/** As on the canvas, or as Mermaid draws it if it can't be edited there. */
export async function drawDiagram(
  code: string,
  theme: "mermaid" | "dark" = "mermaid",
): Promise<RenderResult> {
  // What the lines are drawn with is decided as the code is read.
  setResolvedTheme(theme);
  let isEmpty = false;
  try {
    const { nodes } = await parseDiagram(code);
    isEmpty = nodes.length === 0;
    if (isEmpty) throw new Error("This diagram is empty");
    const icons = await resolveIcons(nodes);
    const { svg } = await render(code, { theme, padding: 8, background: false, icons });
    return prepareSvg(wellFormedSvg(svg), undefined);
  } catch (error) {
    if (isEmpty) throw error;
    // Also when it has a mistake: Mermaid's message says where.
    const { svg } = await renderWithMermaid(`note-${++count}`, themed(stripPositions(code), theme));
    return prepareSvg(wellFormedSvg(svg), undefined);
  }
}

/** What's wrong, in a line. */
export function problem(error: unknown): string {
  const message = error instanceof Error ? error.message : String(error);
  return message.split("\n")[0].replace(/[:.\s]+$/, "") || "It can’t be drawn";
}

Object.assign(window, {
  drawDiagram: async (code: string, theme: "mermaid" | "dark") => {
    try {
      return await drawDiagram(code, theme);
    } catch (error) {
      return { problem: problem(error) };
    }
  },
});
