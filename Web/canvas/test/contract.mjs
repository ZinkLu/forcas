/** The page must look like the design. Every line pairs a layer with an element, and what the design sets
 *  must be what the browser computed, in both themes. Needs `elyx`; see design spec 2.2.
 *  Run `npm run build` first, or let `make check-canvas` do both. */
import { execFile } from "node:child_process";
import { readdirSync, readFileSync } from "node:fs";
import { cpus } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { environment, start } from "./browser.mjs";
import { compare, read } from "./contract-core.mjs";
import { item, rows, stack } from "./fixture.mjs";

const here = dirname(fileURLToPath(import.meta.url)),
  design = join(here, "../../../design/elyx/blocks");
const at = (id, rest = "") => `[data-id=${id}] ${rest}`;
/** [component, layer, element, notes]. `.` is the component itself, `a/b` a layer b inside a. */
const pairs = [
  ["activity-stack#activityStack", ".", at("k0", "button")],
  ["activity-stack#activityStackFailed", "failure", at("k1", "[class*=_failed_]")],
  ["activity-stack#activityThought", "line/main/verb", at("k1", "[class*=_event_]:nth-child(1) [class*=_now_] > span")],
  [
    "activity-stack#activityThought",
    "line/result/detail",
    at("k1", "[class*=_event_]:nth-child(1) [class*=_result_] small"),
  ],
  ["activity-stack#activityEdit", "line/main/target", at("k1", "[class*=_event_]:nth-child(3) code")],
  ["activity-stack#activityEdit", "line/result/added", at("k1", "[class*=_event_]:nth-child(3) [class*=_add_]")],
  ["activity-stack#activityEdit", "line/result/removed", at("k1", "[class*=_event_]:nth-child(3) [class*=_del_]")],
  ["activity-stack#activityDiff", ".", at("k1", "figure")],
  ["activity-stack#activityDiff", "d1", at("k1", "[data-sign='-']")],
  ["activity-stack#activityDiff", "d1/number", at("k1", "[data-sign='-'] i")],
  ["activity-stack#activityDiff", "a1", at("k1", "[data-sign='+']")],
  ["activity-stack#activityDiff", "a1/code", at("k1", "[data-sign='+'] code")],
  ["activity-stack#activityDiff", "tools/count", at("k1", "figure footer small")],
  ["activity-stack#activityDiff", "tools/more", at("k1", "figure footer button")],
  ["activity-stack#activityTasks", "entries/done/name", at("k1", "li[data-state=done]")],
  ["activity-stack#activityTasks", "entries/now/name", at("k1", "li[data-state=now]")],
  ["activity-stack#activityOutput", ".", at("k1", "[class*=_output_]"), { skip: ["gap"] }],
  ["activity-stack#activityOutput", "o2", at("k1", "[class*=_output_] b"), { pitch: 2 }],
  ["activity-stack#activityNote", "words", at("k1", "[class*=_words_]:first-child p")],
  ["message-cards#userMessageRow", "bubble", at("m1", "[class*=_user_]")],
  ["message-cards#userMessageRow", "bubble/msgText", at("m1", "[class*=_words_]")],
  ["message-cards#userMessageRow", "bubble/pillMeta/filePill", at("m1", "em"), { skip: ["gap"] }],
  ["message-cards#userMessageRow", "bubble/pillMeta/skillPill/txt", at("m1", "em[data-skill]")],
  ["message-cards#userMessageLong", "bubble/longActions/controls/more", at("m2", "[class*=_long_] button")],
  ["message-cards#dispatchCard", ".", at("d1", "[class*=_dispatch_]")],
  ["message-cards#dispatchCard", "header/action", at("d1", "header > span")],
  ["message-cards#dispatchCard", "header/name", at("d1", "header b")],
  // Header avatar intentionally switched to a 12px bare icon (and moves onto the timeline rail when expanded).
  ["message-cards#dispatchCard", "header/avatar", at("d1", "[class*=_avatar_]"), { skip: ["fill", "height"] }],
  ["message-cards#dispatchCard", "header/item", at("d1", "header em"), { skip: ["gap"] }],
  ["message-cards#dispatchCard", "header/live/label", at("d1", "[class*=_status_]")],
  ["message-cards#dispatchCard", "task", at("d1", "p")],
  ["message-cards#workerCallbackRow", ".", at("w1", "> div")],
  // Worker report bubble intentionally shares UserBubble surface and body typography (94134d7 / c656112).
  [
    "message-cards#workerCallbackRow",
    "bubble",
    at("w1", "[class*=_report_]"),
    { skip: ["fill", "strokeWidth", "strokeColor"] },
  ],
  ["message-cards#workerCallbackRow", "bubble/header", at("w1", "header")],
  ["message-cards#workerCallbackRow", "bubble/header/sender", at("w1", "header b"), { skip: ["size", "line"] }],
  ["message-cards#workerCallbackRow", "bubble/header/source", at("w1", "header small")],
  ["message-cards#workerCallbackRow", "bubble/header/outcome", at("w1", "[class*=_status_]")],
  [
    "message-cards#workerCallbackRow",
    "bubble/result/subject",
    at("w1", "[class*=_said_] b"),
    { skip: ["size", "line"] },
  ],
  [
    "message-cards#workerCallbackRow",
    "bubble/result/summary",
    at("w1", "[class*=_said_] p"),
    { skip: ["size", "line"] },
  ],
  ["message-cards#workerCallbackRow", "bubble/attachment", at("w1", "[class*=_file_]")],
  ["message-cards#workerCallbackRow", "avatar", at("w1", "[class*=_avatar_]")],
  ["message-cards#workerCallbackBlocked", "bubble/header/outcome", at("w3", "[class*=_status_]")],
  ["message-cards#workerCallbackBlocked", "bubble/header/outcome/txt", at("w3", "[class*=_status_]")],
  ["message-cards#agentMailWaiting", "bubble/delivery/send", at("w2", "fieldset button"), { skip: ["gap"] }],
  ["message-cards#agentMailWaiting", "bubble/delivery/send/label", at("w2", "fieldset button")],
  ["message-cards#agentMailWaiting", "bubble/delivery/edit/label", at("w2", "fieldset button + button")],
  ["message-cards#inlineVisualTrigger", ".", at("v1", "button")],
  ["message-cards#inlineVisualTrigger", "name", at("v1", "b")],
  ["message-cards#inlineVisualTrigger", "kind", at("v1", "small")],
  ["message-cards#harnessSwitchedDivider", "mark/lbl", at("h1", "span")],
  ["message-cards#processEvent", "summary/title", at("o1", "button")],
  ["message-cards#turnChanges", "summary", at("c1", "button")],
  ["message-cards#turnChanges", "summary/added", at("c1", "[class*=_add_]")],
  ["message-cards#usageResume", ".", at("e2", "> div")],
  ["message-cards#usageResume", "uBody", at("e2", "> div > div")],
  ["message-cards#usageResume", "uBody/uTitle", at("e2", "b")],
  ["message-cards#usageResume", "uBody/uSub", at("e2", "small")],
  ["message-cards#usageResume", "uActions/resume/label", at("e1", "button")],
  ["message-cards#turnStopped", "outcome", at("n2", "[class*=_notice_]")],
  ["message-cards#turnWorking", "workingBar/statusTxt", at("live", "b")],
  ["message-cards#turnWorking", "duration", at("live", "small")],
  [
    "message-cards#imageReference",
    "media",
    at("i0", "button"),
    { skip: ["fill", "left", "right", "gap", "strokeWidth", "strokeColor"] },
  ],
  [
    "message-cards#imageReference",
    "others/missing",
    at("m2", "[class*=_images_] button"),
    { skip: ["strokeWidth", "strokeColor"] },
  ],
  ["decision-cards#taskItemCard", ".", at("t1", "form")],
  ["decision-cards#taskItemCard", "heading", at("t1", "[class*=_heading_]")],
  ["decision-cards#taskItemCard", "heading/top/name/title", at("t1", "header b")],
  ["decision-cards#taskItemCard", "heading/top/status/label", at("t1", "header [class*=_status_]")],
  ["decision-cards#taskItemCard", "heading/prompt", at("t1", "[class*=_prompt_]")],
  ["decision-cards#taskItemCard", "options", at("t1", "fieldset")],
  ["decision-cards#taskItemCard", "options/o1/words/label", at("t1", "label b")],
  ["decision-cards#taskItemCard", "options/o1/words/detail", at("t1", "label small")],
  ["decision-cards#taskItemCard", "options/o1/key", at("t1", "kbd")],
  ["decision-cards#taskItemCard", "options/reply", at("t1", "label:last-of-type")],
  ["decision-cards#taskItemChosen", "options/o1", at("t3", "label")],
  ["decision-cards#taskItemOlderHost", "footer/hint/words", at("t2", "footer small")],
  ["decision-cards#taskItemOlderHost", "footer/actions/submit/label", at("t2", "footer button")],
  ["decision-cards#approvalCard", ".", at("p1", "> div")],
  ["decision-cards#approvalCard", "heading/prompt", at("p1", "[class*=_why_]")],
  ["decision-cards#approvalCard", "command", at("p1", "pre"), { skip: ["gap"] }],
  ["decision-cards#approvalCard", "command/line1", at("p1", "pre"), { pitch: 4 }],
  ["decision-cards#approvalCard", "footer/actions", at("p1", "[class*=_choices_] > div")],
  ["decision-cards#approvalCard", "footer/actions/submit/label", at("p1", "footer button")],
  // Receipt rows inside an expanded activity timeline use compact 8px right padding (`.answered[data-rail] .receipt`).
  ["decision-cards#approvalReceipt", ".", at("r1", "button"), { skip: ["right"] }],
  ["decision-cards#approvalReceipt", "subject", at("r1", "button span")],
  ["decision-cards#approvalReceipt", "choice", at("r1", "code")],
  ["decision-cards#approvalReceipt", "time", at("r1", "small")],
  ["decision-cards#questionReceipt", "choice", at("r2", "b")],
];

/** `a/b`: the first layer b anywhere inside a. */
const deep = (n, name) => {
  const queue = [...n.children];
  for (let c = queue.shift(); c; c = queue.shift()) {
    if (c.name === name) return c;
    queue.push(...c.children);
  }
};
const layer = (tree, path) => (path === "." ? tree : path.split("/").reduce((n, name) => n && deep(n, name), tree));
const components = [...new Set(pairs.map((p) => p[0]))];
const elyx = async (component, appearance) => {
  const [file, ref] = component.split("#");
  const args = ["tree", `${file}.elyx`, "--ref", ref, "--depth", "full", "--context", `appearance=${appearance}`];
  const { stdout } = await promisify(execFile)("elyx", args, { cwd: design, maxBuffer: 1 << 28 });
  return JSON.parse(stdout).tree;
};
/** A few at a time, so the design tool never takes the whole computer. */
async function each(list, work) {
  const rest = [...list.entries()],
    out = [];
  await Promise.all(
    Array.from({ length: Math.min(6, cpus().length) }, async () => {
      for (let next = rest.shift(); next; next = rest.shift()) out[next[0]] = await work(next[1]);
    }),
  );
  return out;
}

const wrong = [],
  sample = [
    stack("k0", {
      steps: stack("k")
        .steps.slice(0, 3)
        .map((s) => ({ ...s, state: undefined })),
    }),
    ...rows,
    { kind: "images", id: "i0", images: [{ alt: "One" }] },
    { ...item, id: "t3", uid: "u3", questionId: "e3" },
    { ...rows.find((r) => r.id === "w1"), id: "w3", badge: { label: "Blocked", mark: "failed" } },
    { kind: "notice", id: "n2", icon: "check", text: "Stopped after 8s" },
  ];
const run = await start();
let values = 0;
for (const theme of ["light", "dark"]) {
  const page = await run.open({ height: 5200, reducedMotion: "reduce" });
  const [trees] = await Promise.all([
    each(components, (c) => elyx(c, theme)),
    (async () => {
      await page.apply(
        {
          op: "reset",
          rows: sample,
          open: [
            "k1",
            "step:s1",
            "step:s3",
            "step:s4",
            "c1",
            "o1",
            "activity:c1",
            "activity:r1",
            "activity:o1",
            "activity:n2",
          ],
          older: true,
        },
        environment(theme),
      );
      await page.click("[data-id=t3] label");
      await page.mouse.move(0, 0);
      await page.waitForTimeout(300);
    })(),
  ]);
  const seen = await page.evaluate(
    read,
    pairs.map((p) => p[2]),
  );
  for (const [i, [component, path, selector, notes]] of pairs.entries()) {
    const node = layer(trees[components.indexOf(component)], path);
    if (!node || !seen[i]) {
      wrong.push(`${component} ${path}: no such ${node ? `element ${selector}` : "layer"}`);
      continue;
    }
    for (const r of compare(node, seen[i], notes)) {
      values++;
      if (!r.equal) wrong.push(`${theme} ${component} ${path} ${r.key}: design ${r.want}, page ${r.got}`);
    }
  }
  await page.close();
}
await run.stop();

// Design to code and back: every comment names something that exists, every pair has its comment.
const source = join(here, "../src");
const named = new Set();
for (const file of readdirSync(source).filter((f) => f.endsWith(".tsx"))) {
  for (const [, board, names] of readFileSync(join(source, file), "utf8").matchAll(
    /^\/\/ elyx: blocks\/([\w-]+)\.elyx(.*)$/gm,
  )) {
    const text = readFileSync(join(design, `${board}.elyx`), "utf8");
    for (const [, name] of names.matchAll(/#(\w+)/g)) {
      named.add(`${board}#${name}`);
      if (!new RegExp(`^(export )?${name} = `, "m").test(text))
        wrong.push(`${file} names ${board}#${name}, which is not in the design`);
    }
  }
}
for (const c of components) if (!named.has(c)) wrong.push(`${c} has no "// elyx:" comment in src`);

if (wrong.length) {
  console.error(wrong.join("\n"));
  process.exit(1);
}
console.log(`${pairs.length} elements, ${values} values equal to the design in light and dark`);
