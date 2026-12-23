import { describe, expect, it } from "vitest";
import { initialChoice } from "./theme";

describe("initial theme", () => {
  it("keeps a saved choice", () => {
    for (const choice of ["mermaid", "light", "dark", "system"]) expect(initialChoice(choice)).toBe(choice);
  });

  it("starts in Mermaid's colours without a saved choice", () => {
    expect(initialChoice(null)).toBe("mermaid");
    expect(initialChoice("sepia")).toBe("mermaid");
  });
});
