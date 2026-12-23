import type { AnyNode } from "./model/types";
import type { ClassDefs, DiagramKind, FlowEdge, SeqItem } from "./model/types";
import { drawByHost } from "./host";
import { stripPositions } from "./model/positions";
import { renderWithMermaid } from "./model/mermaidRender";
import { resolvedTheme } from "./edgeTheme";
import { themed } from "./model/mermaidTheme";
import { render } from "./render/fromCode";
import { renderSvgWithIcons } from "./render/withIcons";

export interface ExportOptions {
  /** What to render: the canvas as-is, or mermaid's own renderer. */
  source: "canvas" | "mermaid";
  format: "png" | "svg" | "pdf";
  background: "dark" | "light" | "transparent";
  /** PNG pixel density. */
  scale: 2 | 4 | 8;
  /** Margin around the diagram (canvas source only). */
  padding: number;
  /** mermaid theme (mermaid source only). */
  theme: "mermaid" | "default" | "dark" | "neutral" | "forest" | "base";
  /** Paper to place the diagram on (PDF only). */
  page: "fit" | "a4" | "letter";
}

export const DEFAULT_EXPORT_OPTIONS: ExportOptions = {
  source: "canvas",
  format: "png",
  background: "dark",
  scale: 4,
  padding: 48,
  theme: "mermaid",
  page: "fit",
};

/** The MIME type and file extension each format is delivered as. */
export const FORMAT_INFO: Record<ExportOptions["format"], { mime: string; extension: string }> =
  {
    png: { mime: "image/png", extension: "png" },
    svg: { mime: "image/svg+xml", extension: "svg" },
    pdf: { mime: "application/pdf", extension: "pdf" },
  };

const BG: Record<ExportOptions["background"], string | undefined> = {
  dark: "#000000",
  light: "#ffffff",
  transparent: undefined,
};

/* ---------- mermaid source ---------- */

/**
 * The SVG mermaid returns, as a document an image can be loaded from.
 *
 * mermaid builds its labels as HTML inside `<foreignObject>` and hands the
 * drawing back serialised as HTML: a label of two lines holds a bare `<br>`.
 * Put in the page that is fine; as a file, or as an `<img>` source on the way
 * to a PNG, it is XML, and one `<br>` with no end tag made the whole document
 * unreadable — "could not rasterize the mermaid SVG", and an .svg that
 * opened nowhere. Read as HTML and written out as XML, every element is
 * closed and the labels keep their XHTML namespace.
 */
export function wellFormedSvg(svg: string): string {
  const doc = new DOMParser().parseFromString(svg, "text/html");
  const root = doc.querySelector("svg");
  if (!root) return svg;
  // The HTML reader keeps a label's `xmlns="…xhtml"` as a plain attribute as
  // well as putting the element in that namespace, and some serialisers then
  // write it twice — a duplicate attribute, unreadable again. The serialiser
  // declares the namespace itself.
  for (const el of root.querySelectorAll("[xmlns]")) {
    if (el.namespaceURI !== root.namespaceURI) el.removeAttribute("xmlns");
  }
  return new XMLSerializer().serializeToString(root);
}

export function prepareSvg(svg: string, background: string | undefined) {
  let width = 800;
  let height = 600;
  const vb = svg.match(/viewBox="([\d.\s-]+)"/);
  if (vb) {
    const p = vb[1].trim().split(/\s+/).map(Number);
    if (p.length === 4 && p[2] > 0 && p[3] > 0) {
      width = Math.ceil(p[2]);
      height = Math.ceil(p[3]);
    }
  }
  const out = svg.replace(/<svg([^>]*)>/, (_m, attrs: string) => {
    const cleaned = attrs
      .replace(/\s(width|height)="[^"]*"/g, "")
      .replace(/\sstyle="[^"]*"/g, "");
    const bgStyle = background ? ` style="background:${background}"` : "";
    return `<svg${cleaned} width="${width}" height="${height}"${bgStyle}>`;
  });
  return { svg: out, width, height };
}

function svgToPng(
  svgText: string,
  width: number,
  height: number,
  scale: number,
  background: string | undefined,
): Promise<string> {
  return new Promise((resolve, reject) => {
    const img = new Image();
    img.onload = () => {
      const canvas = document.createElement("canvas");
      canvas.width = Math.ceil(width * scale);
      canvas.height = Math.ceil(height * scale);
      const ctx = canvas.getContext("2d")!;
      if (background) {
        ctx.fillStyle = background;
        ctx.fillRect(0, 0, canvas.width, canvas.height);
      }
      ctx.drawImage(img, 0, 0, canvas.width, canvas.height);
      resolve(canvas.toDataURL("image/png"));
    };
    img.onerror = () => reject(new Error("could not rasterize the SVG"));
    img.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svgText)}`;
  });
}

/* ---------- public API ---------- */

interface Drawing {
  svg: string;
  width: number;
  height: number;
}

/** What the canvas shows besides its boxes. */
export interface ExportGraph {
  edges: FlowEdge[];
  kind: DiagramKind;
  classDefs?: ClassDefs;
  seqItems?: SeqItem[];
}

/**
 * The options to render a preview with: nothing shows a PDF in an `<img>`, so
 * the preview is the same drawing as a PNG.
 */
export function previewOptions(opts: ExportOptions): ExportOptions {
  return opts.format === "pdf" ? { ...opts, format: "png", scale: 4 } : opts;
}

/**
 * Build the export as a data URL, per the given options.
 *
 * Every format starts as the same SVG, with shapes and real text. Yomi makes
 * the PDF, which keeps both, and the PNG, drawn at its full size rather than
 * enlarged from the screen's.
 */
export async function buildExport(
  opts: ExportOptions,
  nodes: AnyNode[],
  code: string,
  graph: ExportGraph,
): Promise<string> {
  const ground = opts.format === "svg" ? BG[opts.background] : undefined;
  let drawing: Drawing;
  if (opts.source === "mermaid" || nodes.length === 0) {
    const id = `export-${Date.now()}`;
    const raw = (await renderWithMermaid(id, themed(stripPositions(code), opts.theme))).svg;
    drawing = prepareSvg(wellFormedSvg(raw), ground);
  } else {
    const svg = await renderSvgWithIcons(nodes, graph.edges, graph.kind, {
      theme:
        opts.background === "light" ? "light" : resolvedTheme() === "mermaid" ? "mermaid" : "dark",
      padding: opts.padding,
      background: ground !== undefined,
      // Without these every `class a,b hot` in the document is ignored and
      // the export comes back in the default palette.
      classDefs: graph.classDefs,
      // And without these a sequence diagram is its participants only.
      seqItems: graph.seqItems,
    });
    drawing = prepareSvg(svg, undefined);
  }
  if (opts.format === "svg") return svgDataUrl(drawing.svg);
  return raster(drawing, opts.format, opts.scale, BG[opts.background], opts.page);
}

function raster(
  drawing: Drawing,
  format: "png" | "pdf",
  scale: number,
  background: string | undefined,
  page: ExportOptions["page"] = "fit",
): Promise<string> {
  const { svg, width, height } = drawing;
  const drawn = drawByHost({ ...drawing, format, scale, page, background: background ?? null });
  if (drawn) return drawn;
  if (format === "pdf") return Promise.reject(new Error("only Yomi can make a PDF"));
  return svgToPng(svg, width, height, scale, background);
}

/** An SVG string as the data URL every other export path here returns. */
function svgDataUrl(svg: string): string {
  return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
}

/* ---------- clipboard ---------- */

/**
 * Turn a data URL into a blob without `fetch`.
 *
 * `fetch("data:…")` would be the one-liner, but the Content Security Policy
 * names the handful of hosts `connect-src` allows and `data:` is not among
 * them — and widening it for a clipboard convenience is not a trade worth
 * making. Both shapes the exports produce are handled: base64 for the raster
 * formats, percent-encoded text for SVG.
 */
export function dataUrlToBlob(dataUrl: string): Blob {
  const comma = dataUrl.indexOf(",");
  if (!dataUrl.startsWith("data:") || comma < 0) throw new Error("not a data URL");
  const header = dataUrl.slice(5, comma);
  const payload = dataUrl.slice(comma + 1);
  const mime = header.split(";")[0] || "application/octet-stream";

  if (header.endsWith(";base64")) {
    const binary = atob(payload);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    return new Blob([bytes], { type: mime });
  }
  return new Blob([decodeURIComponent(payload)], { type: mime });
}

/**
 * Whether this browser can be handed an image. Firefox only gained
 * `ClipboardItem` in 127 and the desktop shell can be older still, so the
 * button is hidden rather than offered and then failing.
 */
export function canCopyImage(): boolean {
  return (
    typeof ClipboardItem !== "undefined" && typeof navigator.clipboard?.write === "function"
  );
}

/**
 * Put the export on the clipboard, ready to paste into a document.
 *
 * SVG goes across as its markup: pasted into an editor it is the source, and
 * the applications that accept vector from the clipboard read the text too.
 * Everything else goes as a PNG image — including PDF, which no application
 * accepts as pasted content, so the picture is what the user meant.
 */
export async function copyExport(dataUrl: string): Promise<void> {
  if (dataUrl.startsWith("data:image/svg+xml")) {
    await navigator.clipboard.writeText(await dataUrlToBlob(dataUrl).text());
    return;
  }
  await navigator.clipboard.write([new ClipboardItem({ "image/png": dataUrlToBlob(dataUrl) })]);
}

export function readDataUrl(blob: Blob): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result));
    reader.onerror = () => reject(reader.error ?? new Error("could not read the picture"));
    reader.readAsDataURL(blob);
  });
}

/**
 * Part of the diagram as a PNG, for the clipboard: what a copy on the canvas
 * hands to a slide or a document.
 *
 * Drawn by the renderer from the part alone, so whatever else lies inside its
 * frame stays out of the picture.
 *
 * With no ground of its own: pasted onto a slide or into a document, the
 * diagram sits on the page as drawn shapes do, rather than in a dark or white
 * block of the app's colour.
 */
export async function picturePng(
  nodes: AnyNode[],
  edges: FlowEdge[],
  kind: DiagramKind,
  theme: "dark" | "light",
  classDefs: ClassDefs | undefined,
  /** The part as Mermaid, which has a sequence's messages. */
  code: string,
): Promise<{ dataUrl: string; width: number; height: number }> {
  const look = { theme, padding: 16, background: false, classDefs };
  const raw =
    kind === "sequence"
      ? (await render(code, look)).svg
      : await renderSvgWithIcons(nodes, edges, kind, look);
  const drawing = prepareSvg(raw, undefined);
  const { width, height } = drawing;
  return { dataUrl: await raster(drawing, "png", 4, undefined), width, height };
}

export function downloadDataUrl(dataUrl: string, filename: string) {
  const a = document.createElement("a");
  a.href = dataUrl;
  a.download = filename;
  a.click();
}
