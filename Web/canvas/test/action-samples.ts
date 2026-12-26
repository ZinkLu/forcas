/** Exhaustive TS -> Swift action samples checked at compile time by `tsc` and decoded by Swift `CanvasBridgeContractTests`. */
import type { Action, DevAction } from "../src/types";

type ActionByKind = { [K in Action["action"]]: Extract<Action, { action: K }> };

export const actionSamplesByKind = /* @ts-actions-start */ {
  "answerItem": {
    "action": "answerItem",
    "uid": "u1",
    "questionId": "e41",
    "answers": [{ "picks": [0], "reply": "Ship it" }]
  },
  "decide": {
    "action": "decide",
    "itemId": "p1",
    "optionId": "allow_once"
  },
  "answerQuestion": {
    "action": "answerQuestion",
    "itemId": "q1",
    "answers": [{ "picks": [0, 1], "reply": "Looks good" }]
  },
  "cancelPrompt": {
    "action": "cancelPrompt",
    "itemId": "p1"
  },
  "openWorker": {
    "action": "openWorker",
    "address": "dispatch:d1",
    "messageIds": ["m1"]
  },
  "openReport": {
    "action": "openReport",
    "dispatchId": "d1"
  },
  "openAgent": {
    "action": "openAgent",
    "agentId": "g1"
  },
  "openPreview": {
    "action": "openPreview",
    "file": "timings.html",
    "title": "Open times"
  },
  "openDiagram": {
    "action": "openDiagram",
    "text": "graph TD; A-->B"
  },
  "openImage": {
    "action": "openImage",
    "key": "image:0:m1"
  },
  "openFile": {
    "action": "openFile",
    "path": "file:s3"
  },
  "openLink": {
    "action": "openLink",
    "url": "https://example.com/notes"
  },
  "openOrca": {
    "action": "openOrca",
    "itemId": "t2"
  },
  "copy": {
    "action": "copy",
    "text": "Copied text"
  },
  "loadOlder": {
    "action": "loadOlder",
    "session": "contract-session"
  },
  "asset": {
    "action": "asset",
    "key": "image:0:m1",
    "kind": "image",
    "text": "shots/plot.png",
    "width": 640
  },
  "detail": {
    "action": "detail",
    "itemId": "s2"
  },
  "rewind": {
    "action": "rewind",
    "itemId": "m1"
  },
  "choose": {
    "action": "choose",
    "itemId": "w2",
    "choice": "send"
  },
  "disclosure": {
    "action": "disclosure",
    "key": "k1",
    "open": true
  },
  "menu": {
    "action": "menu",
    "open": true
  },
  "latest": {
    "action": "latest",
    "show": true,
    "gap": 120
  },
  "painted": {
    "action": "painted",
    "session": "contract-session",
    "rev": 1
  },
  "resync": {
    "action": "resync",
    "session": "contract-session"
  }
} /* @ts-actions-end */ satisfies ActionByKind;

export const extraActionSamples = /* @ts-extra-actions-start */ [
  { "action": "openLink", "url": "mailto:test@example.com" },
  { "action": "openLink", "url": "item:12" },
  { "action": "openLink", "url": "bot:atlas" },
  { "action": "openLink", "url": "bot-chat:atlas/main" },
  { "action": "openLink", "url": "conversation:c1" },
  { "action": "openLink", "url": "orca://open/chat" },
  { "action": "openLink", "url": "Sources/A.swift:12" },
  { "action": "openLink", "url": "file:///srv/work/a.md" },
  { "action": "openReport" },
  { "action": "asset", "key": "mermaid:light:1", "kind": "mermaid", "text": "graph TD; A-->B", "width": 520 },
  { "action": "asset", "key": "agent:codex", "kind": "icon", "text": "codex" }
] /* @ts-extra-actions-end */ satisfies Action[];

export const devActionSamples = /* @ts-dev-actions-start */ [
  { "action": "ready" }
] /* @ts-dev-actions-end */ satisfies DevAction[];
