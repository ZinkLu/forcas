// Generated from real Swift CanvasProjection & CanvasDiff output. Do not edit by hand.
// Regenerate via: UPDATE_BRIDGE_SAMPLES=1 swift test --filter CanvasBridgeContractTests
import type { Batch } from "../src/types";

export const swiftBatchSample = /* @swift-sample-start */ {
  "ops" : [
    {
      "older" : true,
      "op" : "reset",
      "open" : [
        "k1"
      ],
      "rows" : [
        {
          "id" : "m1",
          "images" : [
            {
              "alt" : "Before",
              "key" : "image:0:m1"
            }
          ],
          "kind" : "user",
          "refs" : [
            {
              "label" : "@ChatTranscript.swift"
            },
            {
              "label" : "$review",
              "skill" : true
            }
          ],
          "rewind" : "Rewind…",
          "text" : "Fix the scrolling",
          "time" : "14:02"
        },
        {
          "id" : "stack:s1",
          "kind" : "stack",
          "steps" : [
            {
              "id" : "s1",
              "kind" : "thought",
              "more" : true,
              "target" : "Checking scroll anchor.",
              "verb" : "Thought"
            },
            {
              "detail" : "312 lines",
              "id" : "s2",
              "kind" : "read",
              "path" : "file:s2",
              "target" : "A.swift",
              "verb" : "Read"
            },
            {
              "add" : 2,
              "del" : 1,
              "id" : "s3",
              "kind" : "edit",
              "more" : true,
              "path" : "file:s3",
              "target" : "A.swift",
              "verb" : "Edited"
            },
            {
              "body" : {
                "text" : "error: expected 0, got 1",
                "type" : "output"
              },
              "detail" : "Exit 1",
              "id" : "s4",
              "kind" : "run",
              "state" : "failed",
              "target" : "swift test",
              "verb" : "Ran"
            }
          ],
          "summary" : "4 steps",
          "totals" : "Thought · Read 1 · Edited 1 · Ran 1"
        },
        {
          "id" : "x1",
          "kind" : "answer",
          "markdown" : "Scrolling is **smooth** now."
        },
        {
          "file" : "timings.html",
          "format" : "HTML",
          "id" : "x1#1",
          "kind" : "visual",
          "title" : "Open times"
        },
        {
          "id" : "i0",
          "images" : [
            {
              "alt" : "Plot",
              "key" : "image:0:i0"
            }
          ],
          "kind" : "images"
        },
        {
          "asks" : [
            {
              "id" : "0",
              "options" : [
                {
                  "detail" : "48 tests pass",
                  "label" : "Scroll fix only",
                  "recommended" : true
                },
                {
                  "label" : "Wait until Monday"
                }
              ],
              "prompt" : "Which changes go out today?",
              "text" : true
            }
          ],
          "id" : "t1#q0",
          "kind" : "taskItem",
          "number" : 12,
          "phase" : "open",
          "questionId" : "e41",
          "title" : "Ship the scroll fix",
          "uid" : "u1"
        },
        {
          "entries" : [
            {
              "comment" : "Archived after release.",
              "number" : 13,
              "status" : "Done",
              "title" : "Archive notes"
            }
          ],
          "icon" : "list-checks",
          "id" : "t1#e1",
          "kind" : "card",
          "lines" : [
            "Archived after release."
          ],
          "name" : "bot-item-note",
          "number" : 13,
          "state" : {
            "label" : "Done",
            "mark" : "idle"
          },
          "title" : "#13 · Archive notes"
        },
        {
          "icon" : "check",
          "id" : "t2#q0",
          "kind" : "receipt",
          "lead" : "Publish checksums",
          "number" : 14,
          "outcome" : "answered",
          "strong" : "Answered",
          "time" : "14:02"
        },
        {
          "cancel" : true,
          "choices" : [
            {
              "id" : "a",
              "label" : "Allow Once",
              "primary" : true
            },
            {
              "id" : "c",
              "label" : "Deny"
            }
          ],
          "code" : [
            {
              "mono" : true,
              "text" : "git push origin main"
            }
          ],
          "icon" : "shield",
          "id" : "p1",
          "kind" : "approval",
          "notes" : [

          ],
          "phase" : "open",
          "title" : "Run a command"
        },
        {
          "code" : "git push origin main",
          "icon" : "check",
          "id" : "r1",
          "kind" : "receipt",
          "lead" : "Allowed once",
          "time" : "14:02"
        },
        {
          "asks" : [
            {
              "header" : "Tests",
              "id" : "x",
              "multiple" : true,
              "options" : [
                {
                  "label" : "Scroll"
                },
                {
                  "label" : "Keyboard"
                }
              ],
              "prompt" : "Which tests?",
              "skippable" : true,
              "text" : true
            }
          ],
          "cancel" : true,
          "id" : "q1",
          "kind" : "question",
          "phase" : "open"
        },
        {
          "icon" : "check",
          "id" : "r2",
          "kind" : "receipt",
          "lead" : "Answered",
          "lines" : [
            {
              "ask" : "Which tests?",
              "reply" : "Scroll"
            }
          ],
          "outcome" : "answered",
          "strong" : "Scroll",
          "time" : "14:02"
        },
        {
          "agent" : "codex",
          "agentId" : "sub1",
          "badge" : {
            "label" : "Running",
            "mark" : "working"
          },
          "detail" : "Read",
          "fallbackAgent" : "claude",
          "id" : "\u001fagent:sub1",
          "kind" : "subagent",
          "title" : "Focus review",
          "tokens" : "12.4k tok"
        },
        {
          "icon" : "refresh",
          "id" : "h1",
          "kind" : "divider",
          "text" : "Context cleared"
        },
        {
          "icon" : "skip-forward",
          "id" : "h2",
          "kind" : "divider",
          "text" : "Compaction skipped"
        },
        {
          "icon" : "history",
          "id" : "o1",
          "kind" : "card",
          "lines" : [
            "Runs at 02:00"
          ],
          "name" : "automation-saved",
          "title" : "Automation · Nightly"
        },
        {
          "host" : true,
          "icon" : "plug",
          "id" : "o2",
          "kind" : "card",
          "lines" : [
            "Forcas"
          ],
          "name" : "connectorOffer",
          "state" : {
            "label" : "Add Access",
            "mark" : "idle"
          },
          "title" : "Connect · Linear"
        },
        {
          "buttons" : [
            {
              "id" : "openOrca",
              "label" : "Open in Orca",
              "primary" : true
            }
          ],
          "detail" : "Rate limit reached",
          "id" : "e2",
          "kind" : "attention",
          "name" : "usageLimit",
          "title" : "Rate limit reached",
          "tone" : "needs"
        },
        {
          "id" : "n1",
          "kind" : "notice",
          "text" : "Stopped after 8s"
        },
        {
          "id" : "stream1",
          "kind" : "answer",
          "markdown" : "Hello",
          "streaming" : true
        },
        {
          "id" : "temp1",
          "kind" : "notice",
          "text" : "Temporary"
        },
        {
          "add" : 2,
          "del" : 1,
          "files" : [
            {
              "add" : 2,
              "del" : 1,
              "name" : "A.swift",
              "path" : "changed:0:s3"
            }
          ],
          "id" : "changes:s3",
          "kind" : "changes",
          "summary" : "1 file changed"
        },
        {
          "id" : "m-reply",
          "itemReply" : {
            "number" : 12,
            "title" : "Ship the scroll fix"
          },
          "kind" : "user",
          "text" : "Which changes go out today? → Scroll fix only",
          "time" : "14:02"
        },
        {
          "agent" : "codex",
          "chips" : [

          ],
          "id" : "start",
          "kind" : "dispatch",
          "label" : "Started",
          "link" : {
            "address" : "dispatch:d"
          },
          "name" : "Atlas",
          "older" : [

          ],
          "text" : "Run the **protocol tests** and report any failures.",
          "time" : "14:02"
        },
        {
          "agent" : "claude",
          "badge" : {
            "label" : "Blocked",
            "mark" : "failed"
          },
          "chips" : [

          ],
          "id" : "w1",
          "kind" : "report",
          "label" : "Agent mail",
          "link" : {
            "address" : "dispatch:r",
            "messageIds" : [
              "m2"
            ]
          },
          "name" : "Rune",
          "older" : [
            {
              "agent" : "codex",
              "badge" : {
                "label" : "Completed",
                "mark" : "done"
              },
              "label" : "Report",
              "link" : {
                "address" : "dispatch:d",
                "messageIds" : [
                  "m"
                ]
              },
              "name" : "Atlas",
              "payload" : "{\"outcome\":\"succeeded\",\"dispatchId\":\"d\",\"reportPath\":\"/tmp/results/checks.md\"}",
              "report" : {
                "dispatchId" : "d",
                "name" : "checks.md"
              },
              "subject" : "Protocol check completed",
              "text" : "All **12 fixtures** passed, including emoji 🧑🏽‍💻 and folded mail."
            }
          ],
          "subject" : "Which branch should I use?",
          "text" : "The build on the release branch failed.",
          "time" : "14:02"
        },
        {
          "id" : "\u001fworking",
          "kind" : "working",
          "label" : "Working · Running tests",
          "ms" : 42000,
          "tokens" : "3.2k tok"
        },
        {
          "agent" : "codex",
          "badge" : {
            "label" : "Awaiting delivery",
            "mark" : "needsYou"
          },
          "chips" : [

          ],
          "id" : "\u001fqueued:w2",
          "kind" : "report",
          "label" : "Report",
          "link" : {
            "address" : "dispatch:d",
            "messageIds" : [
              "m"
            ]
          },
          "name" : "Atlas",
          "older" : [

          ],
          "payload" : "{\"outcome\":\"succeeded\",\"dispatchId\":\"d\",\"reportPath\":\"/tmp/results/checks.md\"}",
          "queue" : [
            {
              "id" : "send",
              "label" : "Steer",
              "primary" : true
            },
            {
              "id" : "edit",
              "label" : "Edit"
            },
            {
              "id" : "delete",
              "label" : "Delete"
            }
          ],
          "report" : {
            "dispatchId" : "d",
            "name" : "checks.md"
          },
          "subject" : "Protocol check completed",
          "text" : "All **12 fixtures** passed, including emoji 🧑🏽‍💻 and folded mail."
        }
      ]
    },
    {
      "compact" : true,
      "contrast" : true,
      "op" : "environment",
      "paused" : false,
      "solid" : true,
      "theme" : "dark"
    },
    {
      "bottom" : 108,
      "op" : "insets",
      "top" : 52
    },
    {
      "height" : 1,
      "key" : "image:0:m1",
      "op" : "asset",
      "src" : "data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==",
      "width" : 1
    },
    {
      "key" : "agent:missing",
      "op" : "asset",
      "src" : null
    },
    {
      "id" : "temp1",
      "op" : "remove"
    },
    {
      "older" : true,
      "op" : "prepend",
      "rows" : [
        {
          "id" : "m0",
          "kind" : "user",
          "text" : "Earlier prompt"
        }
      ]
    },
    {
      "base" : 5,
      "id" : "stream1",
      "op" : "append",
      "text" : " world"
    },
    {
      "after" : "stream1",
      "op" : "upsert",
      "row" : {
        "icon" : "check",
        "id" : "n2",
        "kind" : "notice",
        "text" : "Verified"
      }
    },
    {
      "failed" : true,
      "older" : true,
      "op" : "prepend",
      "rows" : [

      ]
    },
    {
      "id" : "m1",
      "op" : "reveal"
    },
    {
      "id" : "t1#q0",
      "op" : "focus"
    },
    {
      "op" : "latest"
    },
    {
      "op" : "closeMenu"
    },
    {
      "hidden" : false,
      "op" : "background"
    }
  ],
  "rev" : 1,
  "session" : "contract-session"
} /* @swift-sample-end */ satisfies Batch;
