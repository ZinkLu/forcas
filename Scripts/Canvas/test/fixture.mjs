/** One of every row, as Swift sends them. The contract test, the behavior test and the gallery share it. */
const chips = [{ number: 3, title: "Make scrolling smooth" }];
const step = (id, kind, verb, more = {}) => ({ id, kind, verb, ...more });
export const patch = [
  "@@ -118,2 +118,3 @@", "-  .scrollTargetBehavior(.viewAligned)", "+  .onScrollGeometryChange(for: CGFloat.self) {",
  "+    $0.contentOffset.y", "+  } action: { _, y in follow(y) }",
  ...Array.from({ length: 20 }, (_, i) => `+  // line ${i}`),
].join("\n");
export const steps = [
  step("s1", "thought", "Thought", { target: "The tail moves when a row grows, so the anchor has to follow.", detail: "8s",
    body: { type: "thought", text: "The tail moves when a row grows, so the anchor **has to follow**." } }),
  step("s2", "read", "Read", { target: "ChatTranscript.swift", detail: "312 lines", more: true }),
  step("s3", "edit", "Edited", { target: "ChatTranscript.swift", add: 23, del: 1, path: "Sources/ChatTranscript.swift",
    body: { type: "diff", files: [{ path: "ChatTranscript.swift", patch }] } }),
  step("s4", "tasks", "Tasks", { target: "Run the tests", detail: "2/3", body: { type: "tasks", tasks: [
    { title: "Read the transcript", state: "done" }, { title: "Run the tests", state: "now" },
    { title: "Write it down", state: "next" }] } }),
  step("s5", "text", "Note", { body: { type: "text", text: "Now I run the tests." } }),
  step("s6", "run", "Ran", { target: "swift test", state: "failed", detail: "Exit 1 · 12s",
    body: { type: "output", text: "Test Case 'testFollow' started.\nerror: expected 0, got 4" } }),
];
export const stack = (id, more = {}) => ({
  kind: "stack", id, steps, summary: "6 steps · 42s", totals: "Thought 8s · Read 1 · Edited 1 · Ran 1", ...more,
});
export const ask = {
  id: "a", prompt: "Which changes go out today?", text: true,
  options: [{ label: "Scroll fix only", detail: "48 tests pass", recommended: true },
    { label: "Scroll fix and search" }, { label: "Wait until Monday" }],
};
export const item = {
  kind: "taskItem", id: "t1", uid: "u1", number: 12, title: "Ship the scroll fix", questionId: "e41", asks: [ask],
  phase: "open",
};
export const answer = `Scrolling is **smooth** now. See [the notes](https://example.com).

- One fix in \`follow()\`
- An \`Array<String>\` stays whole

| Test | Before | After |
| --- | --- | --- |
| Open | 420 ms | 90 ms |

> [!NOTE]
> Only on macOS 15 and later.

\`\`\`swift
let end = view.maxY // the tail
\`\`\`

The mean is $\\bar{x} = \\frac{1}{n}\\sum x_i$.`;
export const rows = [
  { kind: "user", id: "m1", text: "Fix the scrolling", refs: [{ label: "@ChatTranscript.swift" }, { label: "$review", skill: true }],
    images: [], time: "14:02", rewind: "Rewind" },
  stack("k1"),
  { kind: "answer", id: "x1", markdown: answer },
  { kind: "changes", id: "c1", summary: "2 files changed", add: 39, del: 8, files: [
    { path: "Sources/A.swift", name: "A.swift", add: 30, del: 8 }, { path: "Sources/B.swift", name: "B.swift", add: 9, del: 0 }] },
  { kind: "user", id: "m2", text: Array.from({ length: 14 }, (_, i) => `Line ${i + 1} of a long message`).join("\n"),
    images: [{ key: "i1", alt: "Before" }, { key: "i2", alt: "After" }], time: "14:05" },
  item,
  { ...item, id: "t2", uid: "u2", phase: "host", note: "Update Orca to answer here." },
  { kind: "approval", id: "p1", icon: "shield", title: "Run a command", prompt: "Push the branch to origin.",
    code: [{ text: "git push origin main", mono: true }], notes: [], phase: "open",
    choices: [{ id: "a", label: "Allow Once", primary: true }, { id: "b", label: "Always Allow" }, { id: "c", label: "Deny" }] },
  { kind: "question", id: "q1", phase: "open", asks: [
    { id: "x", prompt: "Which tests?", header: "Tests", multiple: true, text: true, skippable: true,
      options: [{ label: "Scroll" }, { label: "Keyboard" }] },
    { id: "y", prompt: "Where?", header: "Tests", options: [{ label: "Here" }, { label: "On the Mac" }] }] },
  { kind: "receipt", id: "r1", icon: "check", lead: "Allowed once", code: "git push origin main", time: "14:32" },
  { kind: "receipt", id: "r2", icon: "check", lead: "Answered", strong: "2 questions", time: "14:33",
    lines: [{ ask: "Which tests?", reply: "Scroll" }, { ask: "Where?", reply: "Here" }] },
  { kind: "dispatch", id: "d1", label: "Started", name: "Atlas", agent: "codex", chips, older: [],
    badge: { label: "Working", mark: "working" }, time: "2:14", text: "Measure how long opening a chat takes.",
    link: { address: "dispatch:d1" } },
  { kind: "report", id: "w1", label: "Report · #3", name: "Atlas", agent: "codex", chips, older: [],
    badge: { label: "Completed", mark: "done" }, subject: "Opening is four times faster", link: { address: "dispatch:d1" },
    text: "Median 90 ms, before 420 ms.", report: { dispatchId: "d1", name: "timings.md" } },
  { kind: "report", id: "w2", label: "Agent mail", name: "Vega", agent: "claude", chips: [], older: [],
    badge: { label: "Awaiting delivery", mark: "needsYou" }, text: "The port is in use.",
    queue: [{ id: "send", label: "Steer", primary: true }, { id: "edit", label: "Edit" }, { id: "delete", label: "Delete" }] },
  { kind: "subagent", id: "g1", agentId: "g1", title: "Focus review", detail: "Reading", tokens: "12.4k tok",
    badge: { label: "Working", mark: "working" } },
  { kind: "visual", id: "v1", file: "timings.html", title: "Open times", format: "HTML" },
  { kind: "divider", id: "h1", text: "Switched from Codex to Claude", agent: "claude" },
  { kind: "card", id: "o1", icon: "history", title: "Automation · Nightly", lines: ["Runs at 02:00"] },
  { kind: "card", id: "o2", icon: "plug", title: "Connect · Linear", lines: [], host: true },
  { kind: "attention", id: "e1", tone: "error", title: "Approval failed", detail: "The decision was not saved.",
    buttons: [{ id: "retry", label: "Retry", primary: true }] },
  { kind: "attention", id: "e2", tone: "needs", title: "Rate limit reached", detail: "Resets 18:00",
    buttons: [{ id: "openOrca", label: "Open in Orca" }] },
  { kind: "notice", id: "n1", icon: "minus", text: "Stopped after 8s" },
  { kind: "working", id: "live", label: "Working · Running tests", ms: 42000 },
];
