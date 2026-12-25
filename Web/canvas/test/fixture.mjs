/** One of every row, reusing real Swift-projected samples from `swift-samples.ts` alongside Elyx contract fixtures. */
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
function loadSwiftSample() {
  const raw = readFileSync(join(here, "swift-samples.ts"), "utf8");
  const start = "/* @swift-sample-start */";
  const end = "/* @swift-sample-end */";
  const from = raw.indexOf(start);
  const to = raw.indexOf(end, from + start.length);
  if (from < 0 || to < 0) throw new Error("Missing swift-sample markers in swift-samples.ts");
  return JSON.parse(raw.slice(from + start.length, to));
}

export const swiftBatch = loadSwiftSample();
export const swiftRows = swiftBatch.ops.find((o) => o.op === "reset").rows;
const fromSwift = (id, overrides = {}) => {
  const found = swiftRows.find((r) => r.id === id);
  if (!found) throw new Error(`Missing Swift sample row '${id}'`);
  return { ...structuredClone(found), ...overrides };
};

const chips = [{ number: 3, title: "Make scrolling smooth" }];
const step = (id, kind, verb, more = {}) => ({ id, kind, verb, ...more });
export const patch = [
  "@@ -118,2 +118,3 @@",
  "-  .scrollTargetBehavior(.viewAligned)",
  "+  .onScrollGeometryChange(for: CGFloat.self) {",
  "+    $0.contentOffset.y",
  "+  } action: { _, y in follow(y) }",
  ...Array.from({ length: 20 }, (_, i) => `+  // line ${i}`),
].join("\n");
export const steps = [
  step("s1", "thought", "Thought", {
    target: "The tail moves when a row grows, so the anchor has to follow.",
    detail: "8s",
    body: { type: "thought", text: "The tail moves when a row grows, so the anchor **has to follow**." },
  }),
  step("s2", "read", "Read", { target: "ChatTranscript.swift", detail: "312 lines", more: true }),
  step("s3", "edit", "Edited", {
    target: "ChatTranscript.swift",
    add: 23,
    del: 1,
    path: "Sources/ChatTranscript.swift",
    body: { type: "diff", files: [{ path: "ChatTranscript.swift", patch }] },
  }),
  step("s4", "tasks", "Tasks", {
    target: "Run the tests",
    detail: "2/3",
    body: {
      type: "tasks",
      tasks: [
        { title: "Read the transcript", state: "done" },
        { title: "Run the tests", state: "now" },
        { title: "Write it down", state: "next" },
      ],
    },
  }),
  step("s5", "text", "Note", { body: { type: "text", text: "Now I run the tests." } }),
  step("s6", "run", "Ran", {
    target: "swift test",
    state: "failed",
    detail: "Exit 1 · 12s",
    body: { type: "output", text: "Test Case 'testFollow' started.\nerror: expected 0, got 4" },
  }),
];
export const stack = (id, more = {}) => ({
  kind: "stack",
  id,
  steps,
  summary: "6 steps · 42s",
  totals: "Thought 8s · Read 1 · Edited 1 · Ran 1",
  ...more,
});
export const ask = {
  id: "a",
  prompt: "Which changes go out today?",
  text: true,
  options: [
    { label: "Scroll fix only", detail: "48 tests pass", recommended: true },
    { label: "Scroll fix and search" },
    { label: "Wait until Monday" },
  ],
};
export const item = {
  kind: "taskItem",
  id: "t1",
  uid: "u1",
  number: 12,
  title: "Ship the scroll fix",
  questionId: "e41",
  asks: [ask],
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
  fromSwift("m1", { images: [], rewind: "Rewind" }),
  stack("k1"),
  { kind: "answer", id: "x1", markdown: answer },
  {
    kind: "changes",
    id: "c1",
    summary: "2 files changed",
    add: 39,
    del: 8,
    files: [
      { path: "Sources/A.swift", name: "A.swift", add: 30, del: 8 },
      { path: "Sources/B.swift", name: "B.swift", add: 9, del: 0 },
    ],
  },
  {
    kind: "user",
    id: "m2",
    text: Array.from({ length: 14 }, (_, i) => `Line ${i + 1} of a long message`).join("\n"),
    images: [
      { key: "i1", alt: "Before" },
      { key: "i2", alt: "After" },
    ],
    time: "14:05",
  },
  item,
  { ...item, id: "t2", uid: "u2", phase: "host", note: "Update Orca to answer here." },
  fromSwift("p1", {
    prompt: "Push the branch to origin.",
    choices: [
      { id: "a", label: "Allow Once", primary: true },
      { id: "b", label: "Always Allow" },
      { id: "c", label: "Deny" },
    ],
  }),
  {
    kind: "question",
    id: "q1",
    phase: "open",
    asks: [
      {
        id: "x",
        prompt: "Which tests?",
        header: "Tests",
        multiple: true,
        text: true,
        skippable: true,
        options: [{ label: "Scroll" }, { label: "Keyboard" }],
      },
      { id: "y", prompt: "Where?", header: "Tests", options: [{ label: "Here" }, { label: "On the Mac" }] },
    ],
  },
  fromSwift("r1", { time: "14:32" }),
  fromSwift("r2", {
    strong: "2 questions",
    time: "14:33",
    lines: [
      { ask: "Which tests?", reply: "Scroll" },
      { ask: "Where?", reply: "Here" },
    ],
  }),
  fromSwift("start", {
    id: "d1",
    chips,
    badge: { label: "Working", mark: "working" },
    time: "2:14",
    text: "Measure how long opening a chat takes.",
    link: { address: "dispatch:d1" },
  }),
  {
    kind: "report",
    id: "w1",
    label: "Report · #3",
    name: "Atlas",
    agent: "codex",
    chips,
    older: [],
    badge: { label: "Completed", mark: "done" },
    subject: "Opening is four times faster",
    link: { address: "dispatch:d1" },
    text: "Median 90 ms, before 420 ms.",
    report: { dispatchId: "d1", name: "timings.md" },
  },
  fromSwift("\u001fqueued:w2", {
    id: "w2",
    label: "Agent mail",
    name: "Vega",
    agent: "claude",
    subject: undefined,
    payload: undefined,
    report: undefined,
    link: undefined,
    text: "The port is in use.",
  }),
  fromSwift("\u001fagent:sub1", {
    id: "g1",
    agentId: "g1",
    agent: undefined,
    fallbackAgent: undefined,
    detail: "Reading",
    badge: { label: "Working", mark: "working" },
  }),
  fromSwift("x1#1", { id: "v1" }),
  { kind: "divider", id: "h1", text: "Switched from Codex to Claude", agent: "claude" },
  fromSwift("o1"),
  fromSwift("o2", { lines: [], state: undefined }),
  {
    kind: "attention",
    id: "e1",
    name: "approvalFailed",
    tone: "error",
    title: "Approval failed",
    detail: "The decision was not saved.",
    buttons: [{ id: "retry", label: "Retry", primary: true }],
  },
  fromSwift("e2", { detail: "Resets 18:00", buttons: [{ id: "openOrca", label: "Open in Orca" }] }),
  fromSwift("n1", { icon: "minus" }),
  fromSwift("\u001fworking", { id: "live", tokens: undefined }),
];
