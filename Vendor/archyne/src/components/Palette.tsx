import { useGraphStore } from "../store";
import { ACTOR_PATH } from "./ActorGlyph";
import { REQ_TYPES, SHAPES, type NodeSeed, type Shape } from "../model/types";
import { BUILTIN_ICON_NAMES } from "../icons";
import { useAddNodeAtCenter } from "../placement";
import { useT, type MessageKey } from "../i18n";
import { IconView } from "./ArchView";

const GROUP_PREVIEW = "M4,3 h40 v18 h-40 Z M4,3 v4 M8,3 h6";

const GROUP_ITEM: Item = {
  labelKey: "shape.group",
  seed: { type: "group" },
  preview: GROUP_PREVIEW,
};

const SHAPE_PREVIEW: Record<Shape, string> = {
  square: "M2,2 h44 v20 h-44 Z",
  round: "M8,2 h32 a6,6 0 0 1 6,6 v8 a6,6 0 0 1 -6,6 h-32 a6,6 0 0 1 -6,-6 v-8 a6,6 0 0 1 6,-6",
  stadium: "M12,2 h24 a10,10 0 0 1 0,20 h-24 a10,10 0 0 1 0,-20",
  subroutine: "M2,2 h44 v20 h-44 Z M7,2 v20 M41,2 v20",
  cylinder: "M2,6 a22,4 0 0 1 44,0 v12 a22,4 0 0 1 -44,0 Z M2,6 a22,4 0 0 0 44,0",
  circle: "M24,2 a10,10 0 1 1 0,20 a10,10 0 1 1 0,-20",
  doublecircle:
    "M24,2 a10,10 0 1 1 0,20 a10,10 0 1 1 0,-20 M24,5 a7,7 0 1 1 0,14 a7,7 0 1 1 0,-14",
  diamond: "M24,1 L46,12 L24,23 L2,12 Z",
  hexagon: "M10,2 h28 l8,10 l-8,10 h-28 l-8,-10 Z",
  odd: "M2,12 L10,2 h36 v20 h-36 Z",
  trapezoid: "M10,2 h28 l8,20 h-44 Z",
  inv_trapezoid: "M2,2 h44 l-8,20 h-28 Z",
  lean_right: "M9,2 h37 l-7,20 h-37 Z",
  lean_left: "M2,2 h37 l7,20 h-37 Z",
};

interface Item {
  /** Catalogue key, resolved at render so the palette follows the locale. */
  labelKey: MessageKey;
  seed: NodeSeed;
  preview: string;
}

const STATE_ITEMS: Item[] = [
  {
    labelKey: "item.state",
    seed: { type: "state", stateType: "normal" },
    preview: SHAPE_PREVIEW.round,
  },
  {
    labelKey: "item.start",
    seed: { type: "state", stateType: "start" },
    preview: "M24,4 a8,8 0 1 1 0,16 a8,8 0 1 1 0,-16 Z",
  },
  {
    labelKey: "item.end",
    seed: { type: "state", stateType: "end" },
    preview:
      "M24,2 a10,10 0 1 1 0,20 a10,10 0 1 1 0,-20 M24,7 a5,5 0 1 1 0,10 a5,5 0 1 1 0,-10 Z",
  },
  {
    labelKey: "item.choice",
    seed: { type: "state", stateType: "choice" },
    preview: "M24,1 L46,12 L24,23 L2,12 Z",
  },
  {
    labelKey: "item.forkJoin",
    seed: { type: "state", stateType: "fork" },
    preview: "M6,9 h36 v6 h-36 Z",
  },
];
const ER_ITEMS: Item[] = [
  {
    labelKey: "item.entity",
    seed: { type: "entity" },
    preview: "M2,2 h44 v20 h-44 Z M2,10 h44",
  },
];
const CLASS_ITEMS: Item[] = [
  {
    labelKey: "item.class",
    seed: { type: "class" },
    preview: "M2,2 h44 v20 h-44 Z M2,9 h44 M2,16 h44",
  },
  {
    labelKey: "item.note",
    seed: { type: "note" },
    preview: "M4,2 h32 l8,8 v12 h-40 Z M36,2 v8 h8",
  },
];
const C4_ITEMS: Item[] = [
  {
    labelKey: "item.person",
    seed: { type: "c4", c4Shape: "person" },
    preview: "M24,3 a4,4 0 1 1 0,8 a4,4 0 1 1 0,-8 M14,22 v-3 a10,7 0 0 1 20,0 v3",
  },
  {
    labelKey: "item.system",
    seed: { type: "c4", c4Shape: "system" },
    preview: "M4,4 h40 v16 h-40 Z",
  },
  {
    labelKey: "item.systemExt",
    seed: { type: "c4", c4Shape: "external_system" },
    preview: "M4,4 h40 v16 h-40 Z M8,8 h6",
  },
  {
    labelKey: "item.systemDb",
    seed: { type: "c4", c4Shape: "system_db" },
    preview: "M6,7 a18,4 0 0 1 36,0 v10 a18,4 0 0 1 -36,0 Z",
  },
  {
    labelKey: "item.container",
    seed: { type: "c4", c4Shape: "container" },
    preview:
      "M6,4 h36 a4,4 0 0 1 4,4 v8 a4,4 0 0 1 -4,4 h-36 a4,4 0 0 1 -4,-4 v-8 a4,4 0 0 1 4,-4",
  },
  {
    labelKey: "item.component",
    seed: { type: "c4", c4Shape: "component" },
    preview: "M8,4 h36 v16 h-36 Z M4,8 h8 M4,14 h8",
  },
];

/**
 * The SysML requirement kinds, and the element that answers them. Each kind is
 * a box with a title band; a design constraint is marked by a bar across the
 * top, an element by its missing rows — enough to tell them apart at 48×24.
 */
const REQ_ITEMS: Item[] = REQ_TYPES.map((reqType) => ({
  labelKey: `req.${reqType}` as MessageKey,
  seed: { type: "requirement", reqType },
  preview:
    reqType === "element"
      ? "M2,4 h44 v16 h-44 Z M2,11 h44"
      : reqType === "designConstraint"
        ? "M2,2 h44 v20 h-44 Z M2,8 h44 M6,13 h28 M6,17 h20 M2,5 h44"
        : "M2,2 h44 v20 h-44 Z M2,8 h44 M6,13 h28 M6,17 h20",
}));

const SEQ_ITEMS: Item[] = [
  {
    labelKey: "item.participant",
    seed: { type: "participant", ptype: "participant" },
    preview: "M6,2 h36 v12 h-36 Z M24,14 v8",
  },
  {
    labelKey: "item.actor",
    seed: { type: "participant", ptype: "actor" },
    preview: ACTOR_PATH,
  },
  {
    labelKey: "item.note",
    seed: { type: "seqnote" },
    preview: "M4,2 h32 l8,8 v12 h-40 Z M36,2 v8 h8",
  },
  {
    labelKey: "item.loop",
    seed: { type: "seqblock", op: "loop" },
    preview: "M2,2 h44 v20 h-44 Z M2,9 h16 M2,2 v7",
  },
  {
    labelKey: "item.altElse",
    seed: { type: "seqblock", op: "alt" },
    preview: "M2,2 h44 v20 h-44 Z M2,9 h14 M2,13 h44",
  },
  {
    labelKey: "item.opt",
    seed: { type: "seqblock", op: "opt" },
    preview: "M2,2 h44 v20 h-44 Z M2,9 h12",
  },
];

function PaletteItem({ item }: { item: Item }) {
  const addAtCenter = useAddNodeAtCenter();
  const t = useT();
  const label = t(item.labelKey);
  return (
    // A button, not a div: dragging is the pointer shortcut, but activating
    // it with Enter or Space has to work too.
    <button
      type="button"
      className="palette-item"
      title={t("palette.add", { name: label })}
      draggable
      onClick={() => addAtCenter(item.seed)}
      onDragStart={(e) => {
        e.dataTransfer.setData("application/x-graph-node", JSON.stringify(item.seed));
        e.dataTransfer.effectAllowed = "move";
      }}
    >
      <svg width={48} height={24} viewBox="0 0 48 24" aria-hidden="true">
        <path d={item.preview} className="palette-shape" />
      </svg>
      <span>{label}</span>
    </button>
  );
}

function ArchPalette() {
  const t = useT();
  return (
    <aside className="palette palette-arch" aria-label={t("palette.architecture")}>
      <div className="panel-title">{t("palette.sectionBase")}</div>
      <div className="palette-grid">
        {BUILTIN_ICON_NAMES.map((name) => (
          <div
            key={name}
            className="palette-item"
            title={name}
            draggable
            onDragStart={(e) => {
              e.dataTransfer.setData(
                "application/x-graph-node",
                JSON.stringify({ type: "service", icon: name } satisfies NodeSeed),
              );
            }}
          >
            <span className="palette-icon-slot">
              <IconView name={name} size={22} />
            </span>
            <span>{name}</span>
          </div>
        ))}
        <div
          className="palette-item"
          title="junction"
          draggable
          onDragStart={(e) => {
            e.dataTransfer.setData(
              "application/x-graph-node",
              JSON.stringify({ type: "junction" } satisfies NodeSeed),
            );
          }}
        >
          <span className="palette-icon-slot">
            <span className="junction-preview" />
          </span>
          <span>{t("item.junction")}</span>
        </div>
        <PaletteItem item={GROUP_ITEM} />
      </div>
    </aside>
  );
}

export function Palette() {
  const kind = useGraphStore((s) => s.kind);
  const unsupported = useGraphStore((s) => s.unsupported);
  const t = useT();

  if (unsupported) {
    // Offering shapes here would imply an editing path that does not exist.
    return (
      <aside className="palette" aria-label={t("palette.shapes")}>
        <div className="panel-title">{t("palette.sectionShapes")}</div>
        <div className="palette-hint">{t("unsupported.paletteHint")}</div>
      </aside>
    );
  }

  if (kind === "architecture") return <ArchPalette />;

  const base: Item[] =
    kind === "flowchart"
      ? SHAPES.map((shape) => ({
          labelKey: `shape.${shape}` as MessageKey,
          seed: { type: "shape", shape },
          preview: SHAPE_PREVIEW[shape],
        }))
      : kind === "state"
        ? STATE_ITEMS
        : kind === "er"
          ? ER_ITEMS
          : kind === "class"
            ? CLASS_ITEMS
            : kind === "c4"
              ? C4_ITEMS
              : kind === "requirement"
                ? REQ_ITEMS
                : SEQ_ITEMS;

  const groupLabel =
    kind === "flowchart"
      ? "item.subgraph"
      : kind === "state"
        ? "item.compositeState"
        : kind === "c4"
          ? "item.boundary"
          : kind === "class"
            ? "item.namespace"
            : null;
  const items: Item[] = groupLabel ? [...base, { ...GROUP_ITEM, labelKey: groupLabel }] : base;

  return (
    <aside
      className={`palette${kind === "flowchart" ? " palette-arch" : ""}`}
      aria-label={t("palette.shapes")}
    >
      <div className="panel-title">{t("palette.sectionShapes")}</div>
      <div className="palette-hint">{t("palette.hint")}</div>
      <div className="palette-grid">
        {items.map((item) => (
          <PaletteItem key={item.labelKey} item={item} />
        ))}
      </div>
    </aside>
  );
}
