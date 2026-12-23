import { en, type MessageKey, type Messages } from "./en";

/** Substitute `{name}` placeholders. Unknown placeholders are left alone. */
function format(template: string, params?: Record<string, string | number>): string {
  if (!params) return template;
  return template.replace(/\{(\w+)\}/g, (match, key: string) =>
    key in params ? String(params[key]) : match,
  );
}

export type Translate = (key: MessageKey, params?: Record<string, string | number>) => string;

/** The words of a message, outside React (event handlers, stores, announcements). */
export const t: Translate = (key, params) => format(en[key], params);

/** The same inside a component. */
export function useT(): Translate {
  return t;
}

export type { MessageKey, Messages };
