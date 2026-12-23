import { PALETTE } from "../render/boxModel";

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

// The colours of the canvas's Mermaid theme, for what Mermaid draws itself.
const OWN = PALETTE.mermaid;
const MERMAID = {
  ...DARK,
  pie1: "#8b8fee",
  pie5: "#8ab4f8",
  darkMode: true,
  background: OWN.bg,
  mainBkg: OWN.nodeFill,
  primaryColor: OWN.nodeFill,
  primaryBorderColor: OWN.nodeStroke,
  primaryTextColor: OWN.text,
  secondaryColor: "#2f2a55",
  tertiaryColor: OWN.groupFill,
  textColor: OWN.text,
  titleColor: OWN.text,
  lineColor: OWN.edge,
  clusterBkg: OWN.groupFill,
  clusterBorder: OWN.groupStroke,
  edgeLabelBackground: OWN.edgeLabelBg,
};

/**
 * With a theme, unless the diagram names its own; after any front matter. Not
 * on a line of its own: Mermaid's messages say which line a mistake is on.
 */
export function themed(code: string, theme: string): string {
  const config =
    theme === "mermaid"
      ? { theme: "base", themeVariables: MERMAID }
      : theme === "dark"
        ? { theme, themeVariables: DARK }
        : { theme };
  const init = `%%{init: ${JSON.stringify(config)}}%%`;
  const front = /^\s*---\n[\s\S]*?\n---[ \t]*\n/.exec(code)?.[0] ?? "";
  return front + init + code.slice(front.length);
}
