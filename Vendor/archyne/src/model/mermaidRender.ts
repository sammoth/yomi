/**
 * Drawing with Mermaid's own renderer: the preview tab, the read-only view for
 * families the canvas cannot edit, and the "mermaid" export source.
 */
import { carriedIconPack } from "../iconRefs";
import { CUSTOM } from "./iconLibrary";
import { withMermaid } from "./fromMermaid";

export function renderWithMermaid(id: string, code: string): Promise<{ svg: string }> {
  return withMermaid(async (m) => {
    // Re-registered per render: it is a map assignment, and the icons a
    // document carries change as they are imported.
    m.registerIconPacks([{ name: CUSTOM, icons: carriedIconPack() }]);
    return m.render(id, code);
  });
}
