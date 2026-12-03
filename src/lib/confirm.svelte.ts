// A yes/no question shown by ConfirmPrompt.svelte (window.confirm does nothing in the macOS
// webview). One question at a time: asking again while one is open answers the old one "no".

export interface Question { title: string; detail: string; ok: string; danger?: boolean }

export const asking = $state<{ q: Question | null }>({ q: null });
let settle: ((ok: boolean) => void) | null = null;

export function confirm(q: Question): Promise<boolean> {
  settle?.(false);
  asking.q = q;
  return new Promise((resolve) => { settle = resolve; });
}

export function answer(ok: boolean) {
  const s = settle;
  settle = null;
  asking.q = null;
  s?.(ok);
}
