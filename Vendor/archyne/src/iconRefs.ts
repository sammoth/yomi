import type { IconifyJSON } from "@iconify/types";
import { CUSTOM, type IconLibrary } from "./model/iconLibrary";
import { svgToIcon } from "./model/svg";

/**
 * Icons the open document brought with it.
 *
 * Module state rather than a parameter because every caller would otherwise
 * thread the same library through three layers to reach one call. The store
 * hands it over whenever the document changes.
 */
let carried: IconLibrary = {};

export function setCarriedIcons(library: IconLibrary): void {
  carried = library;
}

/**
 * The carried icons as an icon pack, for handing to mermaid.
 *
 * The canvas renders `custom:` icons from the markup directly, but mermaid only
 * knows *packs* — so the preview drew its "?" box for every imported icon while
 * the canvas beside it drew the icon. One diagram, two answers.
 *
 * Memoised on the library object, which the store replaces whenever the icons
 * change, so this converts once per change rather than once per render.
 */
let packed: { from: IconLibrary; pack: IconifyJSON } | null = null;

export function carriedIconPack(): IconifyJSON {
  if (packed?.from === carried) return packed.pack;
  const icons: IconifyJSON["icons"] = {};
  for (const [name, svg] of Object.entries(carried)) {
    const icon = svgToIcon(svg);
    if (icon) icons[name] = icon;
  }
  const pack: IconifyJSON = { prefix: CUSTOM, icons };
  packed = { from: carried, pack };
  return pack;
}

/** What the carried library currently holds, for `icons.ts` to render from. */
export function carriedIcons(): IconLibrary {
  return carried;
}
