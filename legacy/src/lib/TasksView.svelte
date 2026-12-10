<script lang="ts">
  import { tick, untrack } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import Icon from "./Icon.svelte";
  import { TERMINAL_TAB, runCommand, ui } from "./state.svelte";
  import {
    absolute, byDue, editDue, isOverdue, isToday, loadTasks, nextPriority, plain, relative as rel, taskCall as call, taskStore, urgency as urg,
    type Priority, type Task,
  } from "./tasks.svelte";

  type Filter = "active" | "today" | "overdue" | "done" | "all";

  let { active }: { active: boolean } = $props();

  let filter = $state<Filter>("active");
  let query = $state("");
  let label = $state<string | null>(null); // "#tag" or "@context"
  let selectedId = $state<number | null>(null);
  let draft = $state({ title: "", body: "", priority: "Medium" as Priority, due: "" });
  let editError = $state("");
  let notice = $state<{ text: string; undo: boolean } | null>(null);
  let adding = $state({ title: "", due: "", priority: "Medium" as Priority, error: "" });
  let busy = $state(false);

  let root = $state<HTMLDivElement>();
  let addInput = $state<HTMLInputElement>();
  let searchInput = $state<HTMLInputElement>();
  let titleInput = $state<HTMLInputElement>();

  const data = $derived(taskStore.data);
  const loadError = $derived(taskStore.error);
  const now = $derived(taskStore.now);
  const load = loadTasks;

  // After every reload: drop a selection that's gone, refresh the draft unless it has edits.
  $effect(() => {
    const list = taskStore.data;
    untrack(() => {
      const sel = list?.tasks.find((t) => t.id === selectedId);
      if (!sel) selectedId = null;
      else if (!dirty) resetDraft(sel);
    });
  });

  $effect(() => {
    if (active) tick().then(() => { if (!root?.contains(document.activeElement)) root?.focus(); });
  });

  // ── Derived views ──
  const tasks = $derived(data?.tasks ?? []);
  const overdue = (t: Task) => isOverdue(t, now);
  const today = (t: Task) => isToday(t, now);
  const relative = (t: Task) => rel(t, now);
  const urgency = (t: Task) => urg(t, now);

  const counts = $derived({
    active: tasks.filter((t) => !t.completed).length,
    today: tasks.filter(today).length,
    overdue: tasks.filter(overdue).length,
    done: tasks.filter((t) => t.completed).length,
    all: tasks.length,
  });

  const labels = $derived.by(() => {
    const n = new Map<string, number>();
    for (const t of tasks) if (!t.completed) for (const l of [...t.tags.map((x) => "#" + x), ...t.contexts.map((x) => "@" + x)]) n.set(l, (n.get(l) ?? 0) + 1);
    return [...n].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]));
  });

  const shown = $derived.by(() => {
    const q = query.trim().toLowerCase();
    return tasks
      .filter((t) =>
        filter === "all" ? true : filter === "done" ? t.completed : filter === "today" ? today(t) : filter === "overdue" ? overdue(t) : !t.completed)
      .filter((t) => !label || (label[0] === "#" ? t.tags : t.contexts).includes(label.slice(1)))
      .filter((t) => !q || t.title.toLowerCase().includes(q) || t.body.toLowerCase().includes(q))
      .sort(byDue);
  });

  const selected = $derived(tasks.find((t) => t.id === selectedId) ?? null);

  // ── Selection and editing ──
  function resetDraft(t: Task) {
    draft = { title: t.title, body: t.body, priority: t.priority, due: editDue(t) };
    editError = "";
  }
  const dirty = $derived(
    !!selected && (draft.title !== selected.title || draft.body !== selected.body || draft.priority !== selected.priority || draft.due !== editDue(selected)),
  );

  async function select(id: number | null) {
    if (id === selectedId) return;
    if (dirty && !(await save())) return; // keep the edits on screen if they can't be saved
    selectedId = id;
    const t = tasks.find((x) => x.id === id);
    if (t) resetDraft(t);
  }

  async function save(): Promise<boolean> {
    if (!selected || !dirty) return true;
    editError = await call("task_update", { id: selected.id, ...draft });
    if (!editError && selected) resetDraft(selected);
    return !editError;
  }

  async function add() {
    if (busy || !adding.title.trim()) return;
    busy = true;
    adding.error = await call("task_add", { title: adding.title, body: "", priority: adding.priority, due: adding.due });
    busy = false;
    if (!adding.error) { adding.title = ""; adding.due = ""; if (filter === "done") filter = "active"; }
  }

  async function toggle(t: Task) {
    const err = await call("task_set_completed", { id: t.id, completed: !t.completed });
    notice = err ? { text: err, undo: false } : null;
  }

  async function cyclePriority(t: Task) {
    const next = nextPriority(t.priority);
    if (t.id === selectedId) { draft.priority = next; return; }
    const err = await call("task_update", { id: t.id, title: t.title, body: t.body, priority: next, due: editDue(t) });
    if (err) notice = { text: err, undo: false };
  }

  async function remove(t: Task) {
    const i = shown.findIndex((x) => x.id === t.id);
    const err = await call("task_delete", { id: t.id });
    if (err) { notice = { text: err, undo: false }; return; }
    notice = { text: `Moved "${plain(t.title)}" to the bin.`, undo: true };
    if (selectedId === t.id) { selectedId = null; const next = shown[i + 1] ?? shown[i - 1]; if (next && next.id !== t.id) select(next.id); }
  }

  async function undo() {
    try {
      const id = await invoke<number | null>("task_undo_delete");
      notice = id === null ? { text: "The bin is empty.", undo: false } : null;
      await load();
      if (id !== null) select(id);
    } catch (e) { notice = { text: String(e), undo: false }; }
  }

  async function openGetItDone() {
    if (await runCommand("get_it_done")) ui.tab = TERMINAL_TAB;
    else notice = { text: "The terminal is busy. Quit the running program, then run get_it_done.", undo: false };
  }

  // ── Keyboard: Get It Done's keys, when no field has focus ──
  function move(by: number) {
    if (!shown.length) return;
    const i = shown.findIndex((t) => t.id === selectedId);
    const next = shown[Math.max(0, Math.min(shown.length - 1, i < 0 ? 0 : i + by))];
    select(next.id);
    tick().then(() => root?.querySelector(`[data-id="${next.id}"]`)?.scrollIntoView({ block: "nearest" }));
  }

  function onKey(e: KeyboardEvent) {
    const field = (e.target as HTMLElement).closest("input, textarea, select");
    if (field) {
      if (e.key === "Escape") { e.preventDefault(); root?.focus(); }
      if (e.key === "s" && e.metaKey && (e.target as HTMLElement).closest(".detail")) { e.preventDefault(); save(); }
      return;
    }
    if (e.metaKey || e.ctrlKey || e.altKey) {
      if (e.key === "s" && e.metaKey) { e.preventDefault(); save(); }
      return;
    }
    const t = selected;
    const keys: Record<string, () => void> = {
      j: () => move(1), ArrowDown: () => move(1), k: () => move(-1), ArrowUp: () => move(-1),
      a: () => addInput?.focus(), n: () => addInput?.focus(), "/": () => searchInput?.focus(),
      e: () => titleInput?.focus(), Enter: () => titleInput?.focus(),
      " ": () => t && toggle(t), p: () => t && cyclePriority(t), d: () => t && remove(t), u: () => undo(),
      Escape: () => { if (label || query) { label = null; query = ""; } else select(null); },
    };
    const f = keys[e.key];
    if (f) { e.preventDefault(); f(); }
  }

  const FILTERS: [Filter, string][] = [["active", "Open"], ["today", "Due today"], ["overdue", "Overdue"], ["done", "Done"], ["all", "All"]];
  const PRIORITIES: Priority[] = ["High", "Medium", "Low"];
</script>

<!-- Keyboard shortcuts for the whole view (Get It Done's keys) -->
<!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_noninteractive_element_interactions -->
<div class="tasks" bind:this={root} tabindex="0" onkeydown={onKey} role="application" aria-label="Tasks">
  {#if loadError}
    <div class="empty"><p class="err">Couldn't read tasks: {loadError}.</p><button onclick={load}>Try again</button></div>
  {:else if data && !data.exists}
    <div class="empty">
      <p>Get It Done hasn't created its task list yet.</p>
      <p class="muted">Run it once and neoDEX will use the same tasks.</p>
      <button class="primary" onclick={openGetItDone}>Run get_it_done in the terminal</button>
    </div>
  {:else if data}
    <form class="add" onsubmit={(e) => { e.preventDefault(); add(); }}>
      <input class="grow" bind:this={addInput} bind:value={adding.title} placeholder="New task (a): use #tag and @context" aria-label="New task title" />
      <input class="due" bind:value={adding.due} placeholder="due: eod" aria-label="Due date: eod, eow, eom, a weekday, tomorrow, or YYYY-MM-DD HH:MM" title="eod · eow · eom · friday · tomorrow · YYYY-MM-DD HH:MM" />
      <select bind:value={adding.priority} aria-label="Priority">{#each PRIORITIES as p}<option>{p}</option>{/each}</select>
      <button class="primary" disabled={busy || !adding.title.trim()}>Add</button>
    </form>
    {#if adding.error}<p class="err line">{adding.error}.</p>{/if}

    <div class="filters">
      {#each FILTERS as [f, name]}
        <button class:on={filter === f} class:alert={f === "overdue" && counts.overdue > 0} onclick={() => (filter = f)}>{name}<span>{counts[f]}</span></button>
      {/each}
      <input class="search" bind:this={searchInput} bind:value={query} placeholder="Search (/)" aria-label="Search tasks" />
    </div>
    {#if labels.length}
      <div class="labels">
        {#each labels as [l, n] (l)}
          <button class="chip" class:ctx={l[0] === "@"} class:on={label === l} onclick={() => (label = label === l ? null : l)}>{l}<span>{n}</span></button>
        {/each}
      </div>
    {/if}

    <div class="split">
      <ul class="list">
        {#each shown as t (t.id)}
          <li data-id={t.id} class:sel={t.id === selectedId} class:done={t.completed}>
            <button class="check" class:on={t.completed} onclick={() => toggle(t)} aria-label={t.completed ? "Mark not done" : "Mark done"}></button>
            <button class="row" onclick={() => select(t.id)}>
              <span class="prio {t.priority.toLowerCase()}" title="{t.priority} priority"></span>
              <span class="name">{plain(t.title)}</span>
              {#each t.tags as tag}<span class="tag">#{tag}</span>{/each}
              {#each t.contexts as c}<span class="tag ctx">@{c}</span>{/each}
              {#if t.body.trim()}<span class="has-notes" title="Has notes"><Icon name="file" size={10} /></span>{/if}
              <span class="when {urgency(t)}" title={absolute(t)}>{relative(t)}</span>
            </button>
          </li>
        {:else}
          <li class="none">{tasks.length ? "No tasks match." : "No tasks yet. Add one above."}</li>
        {/each}
      </ul>

      <aside class="detail">
        {#if selected}
          <label>Title<input bind:this={titleInput} bind:value={draft.title} onkeydown={(e) => e.key === "Enter" && save()} /></label>
          <div class="pair">
            <label>Due<input bind:value={draft.due} onkeydown={(e) => e.key === "Enter" && save()} title="eod · eow · eom · friday · tomorrow · YYYY-MM-DD HH:MM" /></label>
            <div class="prios" role="radiogroup" aria-label="Priority">
              {#each PRIORITIES as p}
                <button role="radio" aria-checked={draft.priority === p} class="{p.toLowerCase()}" class:on={draft.priority === p} onclick={() => (draft.priority = p)}>{p}</button>
              {/each}
            </div>
          </div>
          <p class="when-line"><span class="when {urgency(selected)}">{relative(selected)}</span> · {absolute(selected)}</p>
          <label class="notes">Notes<textarea bind:value={draft.body} placeholder="Details, links, checklists. #tags and @contexts work here too."></textarea></label>
          {#if editError}<p class="err">{editError}.</p>{/if}
          <div class="actions">
            <button onclick={() => toggle(selected)}>{selected.completed ? "Mark not done" : "Mark done"}</button>
            <button class="danger" onclick={() => remove(selected)}>Move to bin</button>
            <span class="gap"></span>
            {#if dirty}<button onclick={() => resetDraft(selected)}>Revert</button>{/if}
            <button class="primary" disabled={!dirty} onclick={save}>Save <kbd>⌘S</kbd></button>
          </div>
        {:else}
          <div class="hint">
            <p>Select a task to see its notes and edit it.</p>
            <dl>
              <dt>j k</dt><dd>move</dd><dt>space</dt><dd>done / not done</dd><dt>a</dt><dd>add</dd>
              <dt>e</dt><dd>edit</dd><dt>p</dt><dd>priority</dd><dt>d</dt><dd>move to bin</dd>
              <dt>u</dt><dd>restore last deleted</dd><dt>/</dt><dd>search</dd>
            </dl>
          </div>
        {/if}
      </aside>
    </div>

    <footer>
      {#if notice}
        <span class:err={!notice.undo}>{notice.text}</span>
        {#if notice.undo}<button class="link" onclick={undo}>Undo <kbd>u</kbd></button>{/if}
      {:else}
        <span class="muted">Shared with Get It Done · {data.deleted} in bin</span>
      {/if}
      <span class="path" title={data.path}>&lrm;{data.path}</span>
    </footer>
  {/if}
</div>

<style>
  .tasks { flex: 1; display: flex; flex-direction: column; min-height: 0; padding: 12px; gap: 8px; font: var(--fs-body) var(--label); color: var(--text); }
  .tasks:focus-visible { outline: none; }
  input, textarea, select {
    background: var(--bg); color: var(--text); border: 1px solid var(--line-hi); font: var(--fs-body) var(--label); padding: 6px 8px;
    -webkit-user-select: text; user-select: text;
  }
  input:focus, textarea:focus, select:focus { border-color: var(--accent); outline: none; }
  input::placeholder, textarea::placeholder { color: var(--muted); }
  button { font: var(--fs-body) var(--label); padding: 6px 12px; cursor: pointer; background: transparent; border: 1px solid var(--line-hi); color: var(--text); }
  button:hover:not(:disabled) { border-color: var(--accent); }
  button:disabled { opacity: .5; cursor: default; }
  button.primary { background: var(--accent); border-color: var(--accent); color: var(--bg); }
  button.primary:hover:not(:disabled) { filter: brightness(1.1); }
  button.danger:hover { border-color: var(--danger); color: var(--danger); }
  kbd { font: var(--fs-label) var(--mono); opacity: .7; margin-left: 4px; }
  .muted { color: var(--muted); }
  .err { color: var(--danger); margin: 0; }
  .err.line { margin-top: -4px; }

  .add { display: flex; gap: 8px; }
  .grow { flex: 1; min-width: 0; }
  .due { width: 120px; }

  .filters { display: flex; align-items: center; gap: 4px; }
  .filters button { padding: 4px 10px; border-color: transparent; color: var(--muted); }
  .filters button span { margin-left: 6px; font: var(--fs-meta) var(--mono); font-variant-numeric: tabular-nums; }
  .filters button.on { color: var(--accent); border-color: var(--line-hi); background: var(--accent-faint); }
  .filters button.alert span { color: var(--danger); }
  .search { margin-left: auto; width: 200px; padding: 4px 8px; }

  .labels { display: flex; flex-wrap: wrap; gap: 4px; }
  .chip { padding: 2px 8px; font: var(--fs-meta) var(--mono); color: var(--accent-dim); border-color: var(--line); }
  .chip.ctx { color: var(--text); }
  .chip span { margin-left: 6px; color: var(--muted); }
  .chip.on { border-color: var(--accent); color: var(--accent); background: var(--accent-faint); }

  .split { flex: 1; display: grid; grid-template-columns: minmax(0, 1fr) minmax(280px, 38%); gap: 12px; min-height: 0; }
  .list { list-style: none; margin: 0; padding: 0; overflow-y: auto; border-top: 1px solid var(--line); }
  .list li { display: flex; align-items: center; gap: 8px; padding: 0 8px; border-bottom: 1px solid var(--line); }
  .list li.sel { background: var(--accent-faint); box-shadow: inset 2px 0 var(--accent); }
  .list li.none { padding: 16px 8px; color: var(--muted); border: 0; }
  .check { width: 14px; height: 14px; padding: 0; flex-shrink: 0; border: 1px solid var(--line-hi); }
  .check.on { background: var(--accent); border-color: var(--accent); box-shadow: inset 0 0 0 2px var(--bg); }
  .row { flex: 1; min-width: 0; display: flex; align-items: center; gap: 8px; padding: 8px 0; border: 0; text-align: left; }
  .row:hover .name { color: var(--accent); }
  .prio { width: 3px; height: 14px; flex-shrink: 0; background: var(--line-hi); }
  .prio.high { background: var(--danger); }
  .prio.medium { background: var(--warn); }
  .name { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; }
  li.done .name { color: var(--muted); text-decoration: line-through; }
  .tag { font: var(--fs-meta) var(--mono); color: var(--accent-dim); white-space: nowrap; }
  .tag.ctx { color: var(--muted); }
  .has-notes { display: flex; color: var(--muted); }
  .when { margin-left: auto; padding-left: 8px; font: var(--fs-meta) var(--mono); color: var(--muted); white-space: nowrap; font-variant-numeric: tabular-nums; }
  .when.soon { color: var(--warn); }
  .when.overdue { color: var(--danger); }

  .detail { display: flex; flex-direction: column; gap: 10px; min-height: 0; padding: 10px 12px; background: var(--panel); border-top: 1px solid var(--line-hi); }
  label { display: flex; flex-direction: column; gap: 4px; font: var(--fs-label) var(--label); letter-spacing: .14em; text-transform: uppercase; color: var(--muted); }
  label input, label textarea { letter-spacing: 0; text-transform: none; }
  .pair { display: flex; gap: 8px; align-items: flex-end; }
  .pair label { flex: 1; min-width: 0; }
  .prios { display: flex; }
  .prios button { padding: 6px 8px; color: var(--muted); }
  .prios button + button { border-left: 0; }
  .prios button.on.high { color: var(--danger); border-color: var(--danger); }
  .prios button.on.medium { color: var(--warn); border-color: var(--warn); }
  .prios button.on.low { color: var(--text); border-color: var(--accent); }
  .when-line { margin: -4px 0 0; font: var(--fs-meta) var(--mono); color: var(--muted); }
  .when-line .when { margin: 0; padding: 0; }
  .notes { flex: 1; min-height: 0; }
  textarea { flex: 1; min-height: 80px; resize: none; font: var(--fs-body)/1.5 var(--mono); }
  .actions { display: flex; flex-wrap: wrap; gap: 8px; }
  .gap { flex: 1; }
  .hint { color: var(--muted); }
  .hint p { margin: 0 0 12px; }
  dl { display: grid; grid-template-columns: auto 1fr; gap: 4px 12px; margin: 0; font-size: var(--fs-meta); }
  dt { font-family: var(--mono); color: var(--accent-dim); }
  dd { margin: 0; }

  footer { display: flex; align-items: center; gap: 8px; font-size: var(--fs-meta); min-height: 22px; }
  footer .link { padding: 0 4px; border: 0; color: var(--accent); font-size: var(--fs-meta); }
  .path { margin-left: auto; color: var(--muted); font-family: var(--mono); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; direction: rtl; min-width: 0; }

  .empty { margin: auto; text-align: center; display: flex; flex-direction: column; align-items: center; gap: 8px; }
  .empty p { margin: 0; }
  .empty button { margin-top: 8px; }
</style>
