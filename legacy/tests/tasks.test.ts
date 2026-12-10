import { describe, expect, it } from "vitest";
import { byDue, editDue, isOverdue, isToday, nextPriority, plain, urgency, type Task } from "../src/lib/tasks.svelte";

const now = new Date(2026, 10, 26, 12, 0).getTime();
const task = (over: Partial<Task>): Task => ({
  id: 1, title: "t", body: "", priority: "Medium", due: "2026-11-26T17:00:00", completed: false, tags: [], contexts: [], ...over,
});

describe("task helpers", () => {
  it("overdue, today and urgency", () => {
    const late = task({ due: "2026-11-26T09:00:00" });
    const later = task({ due: "2026-11-26T17:00:00" });
    const nextWeek = task({ due: "2026-12-03T09:00:00" });
    expect([isOverdue(late, now), isToday(late, now)]).toEqual([true, false]);
    expect([isOverdue(later, now), isToday(later, now)]).toEqual([false, true]);
    expect([urgency(late, now), urgency(later, now), urgency(nextWeek, now)]).toEqual(["overdue", "soon", ""]);
    expect(isOverdue({ ...late, completed: true }, now)).toBe(false);
  });
  it("sorts open tasks first, then by due date", () => {
    const a = task({ id: 1, due: "2026-11-27T09:00:00" });
    const b = task({ id: 2, due: "2026-11-26T09:00:00" });
    const done = task({ id: 3, due: "2026-11-20T09:00:00", completed: true });
    expect([done, a, b].sort(byDue).map((t) => t.id)).toEqual([2, 1, 3]);
  });
  it("strips tags and contexts from titles", () => {
    expect(plain("Call the dentist #health @phone")).toBe("Call the dentist");
    expect(plain("#only")).toBe("#only");
  });
  it("cycles priority and formats due dates for editing", () => {
    expect(["High", "Low", "Medium"].map((p) => nextPriority(p as Task["priority"]))).toEqual(["Low", "Medium", "High"]);
    expect(editDue(task({ due: "2026-11-26T17:00:00" }))).toBe("2026-11-26 17:00");
  });
});
