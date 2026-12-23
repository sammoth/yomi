import { describe, expect, it } from "vitest";
import { drawDiagram, problem } from "./draw";

describe("drawing for a note", () => {
  it("draws what the canvas can edit", async () => {
    const { svg, width, height } = await drawDiagram("flowchart LR\n  a[One] --> b[Two]");
    expect(svg).toContain("One");
    expect(width).toBeGreaterThan(height);
  });

  it("says where a mistake is", async () => {
    const error = await drawDiagram("flowchart LR\n  a --> ]\n  b --> c\n").catch((e: unknown) => e);
    expect(problem(error)).toMatch(/line 2\b/);
  });

  it("says so for the kinds only Mermaid draws, too", async () => {
    const error = await drawDiagram("pie\n  \"One\" : 1\n  Two : x\n  \"Three\" : 3\n").catch((e: unknown) => e);
    expect(problem(error)).toMatch(/line:? 3/);
  });

  it("doesn't draw nothing", async () => {
    const error = await drawDiagram("flowchart TD\n").catch((e: unknown) => e);
    expect(problem(error)).toBe("This diagram is empty");
  });

  it("needs no more than a line for it", () => {
    expect(problem(new Error("Parse error on line 3:\n...a[One\n---^"))).toBe("Parse error on line 3");
    expect(problem("")).toBe("It can’t be drawn");
  });
});
