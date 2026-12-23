import { Modal } from "./Modal";
import { useT } from "../i18n";
import type { MessageKey } from "../i18n";

/** Shown on `?`. Keys are literal and deliberately not translated. */
const GROUPS: Array<{ title: MessageKey; rows: Array<[string, MessageKey]> }> = [
  {
    title: "shortcuts.edit",
    rows: [
      ["⌘Z", "toolbar.undo"],
      ["⇧⌘Z", "toolbar.redo"],
      ["⌘C", "menu.copy"],
      ["⌘V", "menu.paste"],
      ["⌘A", "shortcuts.selectAll"],
      ["Delete", "menu.delete"],
    ],
  },
  {
    title: "shortcuts.canvas",
    rows: [
      ["Tab", "shortcuts.nextNode"],
      ["C", "shortcuts.connect"],
      ["↩", "shortcuts.completeConnect"],
      ["⇧↩", "shortcuts.labelBreak"],
      ["Esc", "shortcuts.cancel"],
      ["↑ ↓ ← →", "shortcuts.nudge"],
      ["⇧ ↑ ↓ ← →", "shortcuts.nudgeFar"],
      ["V", "shortcuts.toolSelect"],
      ["H", "shortcuts.toolPan"],
      ["Space", "shortcuts.panHold"],
    ],
  },
  {
    // These fire while the Mermaid editor has focus, which is why they are
    // their own group rather than filed under Edit.
    title: "shortcuts.editor",
    rows: [
      ["⇧⌥F", "editor.formatCommand"],
      ["⌘= / ⌘-", "editor.fontSize"],
      ["⌘0", "editor.fontReset"],
    ],
  },
  {
    title: "shortcuts.view",
    rows: [
      ["⌘K", "shortcuts.commandPalette"],
      ["?", "shortcuts.title"],
    ],
  },
];

export function ShortcutsDialog({ onClose }: { onClose: () => void }) {
  const t = useT();
  return (
    <Modal title={t("shortcuts.title")} onClose={onClose} className="shortcuts">
      <div className="modal-body shortcuts-body">
        {GROUPS.map((group) => (
          <section key={group.title}>
            <h3 className="panel-title">{t(group.title)}</h3>
            <dl className="shortcut-list">
              {group.rows.map(([keys, label]) => (
                <div key={keys} className="shortcut-row">
                  <dt>
                    <kbd>{keys}</kbd>
                  </dt>
                  <dd>{t(label)}</dd>
                </div>
              ))}
            </dl>
          </section>
        ))}
      </div>
      <div className="modal-actions">
        <button onClick={onClose}>{t("common.close")}</button>
      </div>
    </Modal>
  );
}
