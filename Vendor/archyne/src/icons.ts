import { CUSTOM } from "./model/iconLibrary";
import { carriedIcons } from "./iconRefs";
import { BUILTIN } from "./builtinIcons";

export { carriedIconPack, setCarriedIcons } from "./iconRefs";

/**
 * Render an icon name: a built-in ("database"), or one the diagram brought
 * with it ("custom:pump"). Any other name — a vendor pack's, "logos:aws-s3" —
 * draws as the plain server; the name stays in the file as it was written.
 */
export async function getIconHtml(name: string): Promise<string> {
  if (name.startsWith(`${CUSTOM}:`)) {
    // Already sanitised on the way into the library; nothing unchecked
    // reaches the page.
    return carriedIcons()[name.slice(CUSTOM.length + 1)] ?? BUILTIN.server;
  }
  return BUILTIN[name] ?? BUILTIN.server;
}

export const BUILTIN_ICON_NAMES = Object.keys(BUILTIN);
