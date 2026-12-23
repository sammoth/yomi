import { describe, expect, it } from "vitest";
import { BUILTIN_ICON_NAMES, carriedIconPack, getIconHtml, setCarriedIcons } from "./icons";

describe("icon rendering", () => {
  it("renders the built-in architecture icons without any collection", async () => {
    for (const name of BUILTIN_ICON_NAMES) {
      expect(await getIconHtml(name)).toContain("<svg");
    }
  });

  it("falls back to a built-in rather than throwing on a bad name", async () => {
    expect(await getIconHtml("logos:definitely-not-an-icon")).toContain("<svg");
    expect(await getIconHtml("no-such-collection:thing")).toContain("<svg");
  });
});

describe("handing a diagram's icons to mermaid", () => {
  it("packs the carried icons, box and all", () => {
    setCarriedIcons({ vnet: '<svg viewBox="0 0 18 18"><path d="M0 0"/></svg>' });
    try {
      const pack = carriedIconPack();
      expect(pack.prefix).toBe("custom");
      expect(pack.icons.vnet).toEqual({ body: '<path d="M0 0"/>', width: 18, height: 18 });
    } finally {
      setCarriedIcons({});
    }
  });

  it("leaves out what it cannot size rather than drawing it wrong", () => {
    setCarriedIcons({ bad: '<svg><path d="M0 0"/></svg>' });
    try {
      expect(carriedIconPack().icons.bad).toBeUndefined();
    } finally {
      setCarriedIcons({});
    }
  });
});
