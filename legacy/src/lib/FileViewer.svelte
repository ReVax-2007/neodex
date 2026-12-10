<script lang="ts">
  import { onMount, untrack } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { EditorView, basicSetup } from "codemirror";
  import { Compartment, EditorState } from "@codemirror/state";
  import { keymap } from "@codemirror/view";
  import { LanguageDescription } from "@codemirror/language";
  import { languages } from "@codemirror/language-data";
  import { marked } from "marked";
  import DOMPurify from "dompurify";
  import { neodexEditorTheme } from "./editorTheme";
  import { bytes } from "./format";
  import Icon from "./Icon.svelte";
  import { requestClose, savers, setDirty, tabs } from "./state.svelte";

  let { path, active }: { path: string; active: boolean } = $props();

  const IMAGE = /\.(png|jpe?g|gif|webp|bmp|ico|avif|svg)$/i;
  const MARKDOWN = /\.(md|markdown|mdx)$/i;
  const name = $derived(path.split("/").pop() ?? path);

  let mode = $state<"loading" | "text" | "image" | "unsupported">("loading");
  let note = $state("");
  let imageUrl = $state("");
  let dirty = $state(false);
  let saving = $state(false);
  let preview = $state(false);
  let markdown = $state("");
  let editorHost = $state<HTMLDivElement>();
  let view: EditorView | undefined;
  let editorReady = $state(false);
  let saved = "";
  let disposed = false;

  // Open at a line (⌘-click on `file.ts:42` in the terminal): markdown switches to the editor.
  $effect(() => {
    const line = tabs.goto[path];
    if (!line) return;
    if (preview) { preview = false; return; }
    if (!editorReady || !view) return;
    untrack(() => {
      delete tabs.goto[path];
      const l = view!.state.doc.line(Math.min(Math.max(1, line), view!.state.doc.lines));
      view!.dispatch({ selection: { anchor: l.from }, effects: EditorView.scrollIntoView(l.from, { y: "center" }) });
      view!.focus();
    });
  });

  const rendered = $derived(preview ? DOMPurify.sanitize(marked.parse(markdown, { async: false }) as string) : "");

  /** Resolves true when the file ends up with no unsaved edits. */
  async function save(): Promise<boolean> {
    if (!view) return !dirty;
    if (saving) return false;
    if (!dirty) return true;
    saving = true;
    const text = view.state.doc.toString();
    try {
      await invoke("write_text_file", { path, text });
      saved = text;
      // Edits typed while the write was in flight are still unsaved.
      dirty = view ? view.state.doc.toString() !== saved : false;
      note = "";
      return !dirty;
    } catch (e) {
      note = `Couldn't save: ${e}. Your edits are still here; press ⌘S to try again.`;
      return false;
    } finally {
      saving = false;
    }
  }

  async function mountEditor(text: string) {
    const lang = new Compartment();
    view = new EditorView({
      parent: editorHost!,
      state: EditorState.create({
        doc: text,
        extensions: [
          basicSetup,
          neodexEditorTheme,
          lang.of([]),
          // Prose wraps; code keeps long lines and scrolls sideways.
          /\.(md|markdown|mdx|txt|text|log|rst)$/i.test(path) ? EditorView.lineWrapping : [],
          keymap.of([{ key: "Mod-s", preventDefault: true, run: () => (save(), true) }]),
          EditorView.updateListener.of((u) => {
            if (!u.docChanged) return;
            const doc = u.state.doc.toString();
            dirty = doc !== saved;
            markdown = doc;
            setDirty(path, dirty);
          }),
        ],
      }),
    });
    // Compare future edits against the editor's own copy (it normalises CRLF line endings),
    // so a freshly opened file never shows as modified.
    saved = markdown = view.state.doc.toString();
    editorReady = true;
    const desc = LanguageDescription.matchFilename(languages, name);
    if (!desc) return;
    const support = await desc.load();
    if (!disposed) view.dispatch({ effects: lang.reconfigure(support) });
  }

  onMount(() => {
    let url = "";
    savers.set(path, save);
    (async () => {
      try {
        if (IMAGE.test(path)) {
          const buf = await invoke<ArrayBuffer>("read_binary_file", { path });
          if (disposed) return; // tab closed while loading
          const type = /\.svg$/i.test(path) ? "image/svg+xml" : "";
          url = imageUrl = URL.createObjectURL(new Blob([buf], type ? { type } : {}));
          mode = "image";
          return;
        }
        const f = await invoke<{ text: string | null; size: number; tooLarge: boolean }>("read_text_file", { path });
        if (disposed) return;
        if (f.text === null) {
          note = f.tooLarge ? `This file is ${bytes(f.size)}, too large to open here.` : "This file isn't text, so it can't be shown here.";
          mode = "unsupported";
          return;
        }
        saved = markdown = f.text;
        preview = MARKDOWN.test(path); // markdown opens rendered; "Edit" switches to the editor
        mode = "text";
        await Promise.resolve();
        if (!disposed) await mountEditor(f.text);
      } catch (e) {
        note = `Couldn't open ${name}: ${e}.`;
        mode = "unsupported";
      }
    })();
    return () => {
      disposed = true;
      savers.delete(path);
      view?.destroy();
      if (url) URL.revokeObjectURL(url);
    };
  });

  $effect(() => {
    if (active && !preview) view?.focus();
  });

  // Keep the shared dirty list in step with saves (edits are reported by the editor listener).
  $effect(() => {
    const d = dirty;
    untrack(() => setDirty(path, d));
  });


  // Links in rendered markdown: open web links in the browser, never navigate the app.
  function onPreviewClick(e: MouseEvent) {
    const a = (e.target as HTMLElement).closest("a");
    if (!a) return;
    e.preventDefault();
    const href = a.getAttribute("href") ?? "";
    if (/^https?:\/\//i.test(href)) invoke("open_path", { path: href });
  }
</script>

<div class="viewer">
  <div class="bar">
    <span class="path" title={path}>{path}{#if dirty}<b>unsaved</b>{/if}</span>
    {#if tabs.confirming === path}<span class="note">Unsaved changes. Close again to discard them.</span>
    {:else if note && mode === "text"}<span class="note">{note}</span>{/if}
    {#if mode === "text" && MARKDOWN.test(path)}
      <button onclick={() => (preview = !preview)}>{preview ? "Edit" : "Preview"}</button>
    {/if}
    {#if mode === "text"}<button disabled={!dirty || saving} onclick={save}>Save ⌘S</button>{/if}
    <button onclick={() => invoke("open_path", { path })}>Open in default app</button>
    <button class="icon-btn" onclick={() => requestClose(path)} aria-label="Close file" title="Close"><Icon name="close" size={12} /></button>
  </div>

  <div class="body">
    {#if mode === "loading"}
      <p class="msg">Opening {name}…</p>
    {:else if mode === "image"}
      <div class="image"><img src={imageUrl} alt={name} /></div>
    {:else if mode === "unsupported"}
      <div class="msg">
        <p>{note}</p>
        <button onclick={() => invoke("open_path", { path })}>Open in default app</button>
        <button onclick={() => requestClose(path)}>Close tab</button>
      </div>
    {/if}
    <!-- Editor stays mounted while previewing markdown so edits and undo history survive. -->
    <div class="editor" class:hidden={mode !== "text" || preview} bind:this={editorHost}></div>
    {#if mode === "text" && preview}
      <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
      <article class="markdown" onclick={onPreviewClick}>{@html rendered}</article>
    {/if}
  </div>
</div>

<style>
  .viewer { flex: 1; display: flex; flex-direction: column; min-height: 0; min-width: 0; }
  .bar { flex-shrink: 0; display: flex; align-items: center; gap: 8px; min-height: 32px; padding: 4px 10px; border-bottom: 1px solid var(--line); font: var(--fs-meta) var(--label); }
  .path { flex: 1; color: var(--muted); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-family: var(--mono); }
  .path b { margin-left: 10px; padding: 1px 6px; border: 1px solid var(--warn); color: var(--warn); font: var(--fs-label) var(--label); letter-spacing: .1em; text-transform: uppercase; }
  .note { color: var(--warn); }
  button { background: none; border: 1px solid var(--line-hi); color: var(--text); font: var(--fs-meta) var(--label); padding: 3px 8px; cursor: pointer; white-space: nowrap; }
  button:disabled { opacity: .4; cursor: default; }
  .icon-btn { display: flex; align-items: center; padding: 3px 5px; }
  button:hover:not(:disabled) { border-color: var(--accent); color: var(--accent); }
  .body { flex: 1; min-height: 0; position: relative; }
  .editor { height: 100%; }
  .hidden { display: none; }
  .msg { padding: 16px; color: var(--muted); font: var(--fs-body) var(--label); }
  .msg p { margin: 0 0 12px; }
  .msg button + button { margin-left: 6px; }
  .image { height: 100%; display: flex; align-items: center; justify-content: center; padding: 16px; overflow: auto;
    background: repeating-conic-gradient(var(--accent-faint) 0 25%, transparent 0 50%) 0 0 / 16px 16px; }
  .image img { max-width: 100%; max-height: 100%; object-fit: contain; }
  .markdown { height: 100%; overflow: auto; padding: 20px 28px 32px; font: 14px/1.6 var(--label); color: var(--text);
    -webkit-user-select: text; user-select: text; }
  .markdown > :global(*) { max-width: 72ch; }
  .markdown > :global(:first-child) { margin-top: 0; }
  .markdown :global(h1), .markdown :global(h2), .markdown :global(h3) { color: var(--accent); font-weight: 500; line-height: 1.25; margin: 1.6em 0 .5em; text-wrap: balance; }
  .markdown :global(h1) { font-size: 24px; }
  .markdown :global(h2) { font-size: 19px; }
  .markdown :global(h3) { font-size: 16px; }
  .markdown :global(h1) { border-bottom: 1px solid var(--line); padding-bottom: .3em; }
  .markdown :global(a) { color: var(--accent); text-underline-offset: 3px; text-decoration-color: var(--line-hi); }
  .markdown :global(a:hover) { text-decoration-color: var(--accent); }
  .markdown :global(code) { font: 12px var(--mono); background: var(--accent-faint); padding: 1px 4px; }
  .markdown :global(pre) { background: var(--accent-faint); padding: 10px 12px; overflow: auto; border: 1px solid var(--line); }
  .markdown :global(pre code) { background: none; padding: 0; }
  .markdown :global(table) { border-collapse: collapse; }
  .markdown :global(th), .markdown :global(td) { border: 1px solid var(--line); padding: 4px 8px; }
  .markdown :global(blockquote) { margin: 0; padding-left: 12px; border-left: 2px solid var(--accent-dim); color: var(--muted); }
  .markdown :global(img) { max-width: 100%; }
</style>
