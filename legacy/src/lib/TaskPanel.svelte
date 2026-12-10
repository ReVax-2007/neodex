<script lang="ts">
  import { tick } from "svelte";
  import { TASKS_TAB, ui } from "./state.svelte";
  import { byDue, editDue, isOverdue, plain, relative, taskCall, taskStore, urgency, type Task } from "./tasks.svelte";

  // Always-visible open tasks in the right rail: check off, add, and edit title / due in place.
  // Notes, priority and the full list live on the TASKS tab.
  const now = $derived(taskStore.now);
  const open = $derived((taskStore.data?.tasks ?? []).filter((t) => !t.completed).sort(byDue));
  const overdue = $derived(open.filter((t) => isOverdue(t, now)).length);

  let newTitle = $state("");
  let error = $state("");
  let editing = $state<{ id: number; title: string; due: string } | null>(null);
  let editTitle = $state<HTMLInputElement>();

  async function add() {
    if (!newTitle.trim()) return;
    error = await taskCall("task_add", { title: newTitle, body: "", priority: "Medium", due: "" });
    if (!error) newTitle = "";
  }

  async function done(t: Task) {
    error = await taskCall("task_set_completed", { id: t.id, completed: true });
  }

  async function edit(t: Task) {
    editing = { id: t.id, title: t.title, due: editDue(t) };
    error = "";
    await tick();
    editTitle?.focus();
  }

  async function saveEdit() {
    const e = editing;
    const t = open.find((x) => x.id === e?.id);
    if (!e || !t) return (editing = null);
    if (e.title !== t.title || e.due !== editDue(t)) {
      error = await taskCall("task_update", { id: t.id, title: e.title, body: t.body, priority: t.priority, due: e.due });
      if (error) return;
    }
    editing = null;
  }

  function editKeys(e: KeyboardEvent) {
    if (e.key === "Enter") { e.preventDefault(); saveEdit(); }
    else if (e.key === "Escape") { e.preventDefault(); editing = null; error = ""; }
  }

  // Leaving the edit row (click elsewhere) saves it; moving between its two fields doesn't.
  function editBlur(e: FocusEvent) {
    if (!(e.currentTarget as HTMLElement).contains(e.relatedTarget as Node)) saveEdit();
  }
</script>

<section class="panel tasks">
  <div class="title">
    Tasks
    <button class="open" onclick={() => (ui.tab = TASKS_TAB)} title="Open the TASKS tab">
      {#if overdue}<span class="late">{overdue} overdue</span> · {/if}{open.length} open
    </button>
  </div>

  {#if taskStore.error}
    <p class="err">Couldn't read tasks: {taskStore.error}.</p>
  {:else if taskStore.data && !taskStore.data.exists}
    <p class="muted">Run <code>get_it_done</code> once to create the task list. <button class="link" onclick={() => (ui.tab = TASKS_TAB)}>Set up</button></p>
  {:else if taskStore.data}
    <form onsubmit={(e) => { e.preventDefault(); add(); }}>
      <input bind:value={newTitle} placeholder="Add a task, due today" aria-label="New task, due end of today" />
    </form>
    <ul>
      {#each open as t (t.id)}
        <li>
          {#if editing?.id === t.id}
            <div class="edit" onfocusout={editBlur}>
              <input bind:this={editTitle} bind:value={editing.title} onkeydown={editKeys} aria-label="Title" />
              <input class="due" bind:value={editing.due} onkeydown={editKeys} aria-label="Due date" title="eod · eow · eom · friday · tomorrow · YYYY-MM-DD HH:MM" />
            </div>
          {:else}
            <button class="check" onclick={() => done(t)} aria-label="Mark {plain(t.title)} done"></button>
            <span class="prio {t.priority.toLowerCase()}" title="{t.priority} priority"></span>
            <button class="name" onclick={() => edit(t)} title="Edit: {t.title}">{plain(t.title)}</button>
            <span class="when {urgency(t, now)}">{relative(t, now)}</span>
          {/if}
        </li>
      {:else}
        <li class="none">Nothing open.</li>
      {/each}
    </ul>
    {#if error}<p class="err">{error}.</p>{/if}
  {/if}
</section>

<style>
  .tasks { display: flex; flex-direction: column; min-height: 0; }
  .open { padding: 0; border: 0; background: none; cursor: pointer; font: var(--fs-meta) var(--label); letter-spacing: .02em; text-transform: none; color: var(--muted); }
  .open:hover { color: var(--accent); }
  .late { color: var(--danger); }
  input {
    width: 100%; background: var(--bg); color: var(--text); border: 1px solid var(--line-hi); padding: 4px 6px;
    font: var(--fs-body) var(--label); -webkit-user-select: text; user-select: text;
  }
  input:focus { border-color: var(--accent); outline: none; }
  input::placeholder { color: var(--muted); }
  ul { list-style: none; margin: 6px 0 0; padding: 0; max-height: 228px; overflow-y: auto; }
  li { display: flex; align-items: center; gap: 6px; min-height: 26px; border-bottom: 1px solid var(--line); }
  li.none { color: var(--muted); border: 0; font: var(--fs-body) var(--label); }
  .check { width: 12px; height: 12px; padding: 0; flex-shrink: 0; background: transparent; border: 1px solid var(--line-hi); cursor: pointer; }
  .check:hover { border-color: var(--accent); background: var(--accent-faint); }
  .prio { width: 2px; height: 12px; flex-shrink: 0; background: var(--line-hi); }
  .prio.high { background: var(--danger); }
  .prio.medium { background: var(--warn); }
  .name {
    flex: 1; min-width: 0; padding: 4px 0; border: 0; background: none; cursor: text; text-align: left; color: var(--text);
    font: var(--fs-body) var(--label); overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
  }
  .name:hover { color: var(--accent); }
  .when { font: var(--fs-meta) var(--mono); color: var(--muted); white-space: nowrap; font-variant-numeric: tabular-nums; }
  .when.soon { color: var(--warn); }
  .when.overdue { color: var(--danger); }
  .edit { flex: 1; display: flex; gap: 4px; padding: 3px 0; min-width: 0; }
  .edit .due { width: 108px; flex-shrink: 0; font-family: var(--mono); font-size: var(--fs-meta); }
  .err { margin: 6px 0 0; color: var(--danger); font: var(--fs-meta) var(--label); }
  .muted { margin: 0; color: var(--muted); font: var(--fs-body) var(--label); }
  code { font: var(--fs-meta) var(--mono); color: var(--text); }
  .link { padding: 0; border: 0; background: none; color: var(--accent); cursor: pointer; font: inherit; }
</style>
