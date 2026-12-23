import { describe, expect, it } from "vitest";
import { initialChoice } from "./theme";

describe("initial theme", () => {
  it("keeps a saved choice", () => {
    for (const choice of ["light", "dark", "system"]) expect(initialChoice(choice)).toBe(choice);
  });

  it("starts dark without a saved choice", () => {
    expect(initialChoice(null)).toBe("dark");
    expect(initialChoice("sepia")).toBe("dark");
  });
});
