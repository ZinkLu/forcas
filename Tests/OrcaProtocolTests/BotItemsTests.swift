import Foundation
import OrcaProtocol
import XCTest

final class BotItemsTests: XCTestCase {
  private typealias Decision = BotItemQuestion.Decision
  private typealias Reply = BotItemQuestion.Reply

  func testAnswerTargetFollowsTheAskingChatThenOwnerThenHome() throws {
    func row(_ id: String, closed: Bool = false) -> OrcaBotChatRow {
      OrcaBotChatRow(
        id: id, title: nil, lastActivityAt: 0, lastAsked: nil, lastSaid: nil,
        home: id == "home", closed: closed, liveSessionID: id + "-live")
    }
    let item: JSONValue = [
      "uid": "u1", "number": 12, "title": "Ship", "status": "needs_you",
      "owner": ["botId": "bot"], "chat": ["id": "old", "kind": "chat", "wasHome": true],
      "question": [
        "eventId": "e41", "text": "Ship?",
        "asked": [
          "actor": [
            "kind": "bot", "botId": "bot", "chatId": "ask"
          ]
        ]
      ]
    ]
    let target = try XCTUnwrap(BotItemDetail(["item": item, "events": []])?.answerTarget)
    let chats = [row("home"), row("old"), row("ask")]
    XCTAssertNil(target.session(for: "other", chats: chats))
    XCTAssertNil(target.session(for: "bot", chats: [row("home")]))
    XCTAssertEqual(target.session(for: "bot", chats: chats), "ask-live")
    XCTAssertEqual(target.session(for: "bot", chats: [row("ask", closed: true), row("old")]), "old-live")
    XCTAssertEqual(
      target.session(
        for: "bot",
        chats: [
          row("ask", closed: true), row("old", closed: true), row("home")
        ]), "home-live")
    let reassigned = try XCTUnwrap(
      BotItemDetail([
        "item": item,
        "events": [
          ["id": "e42", "kind": "reassigned", "data": ["to": ["kind": "bot"]]]
        ]
      ])?.answerTarget)
    XCTAssertEqual(reassigned.session(for: "bot", chats: chats), "old-live")
  }

  private var waiting: JSONValue {
    [
      "uid": "u1", "number": 12, "title": "Ship the scroll fix", "status": "needs_you",
      "doneMeans": "The fix is out", "waitingAsk": "e41", "lastEventId": "e41",
      "lastActivityAt": 1_766_390_000_000,
      "question": [
        "eventId": "e41", "text": "Which?\n   - Scroll fix only", "gist": "Two are ready.",
        "decisions": [
          [
            "question": "Which changes go out today?",
            "replies": [
              ["label": "Scroll fix only", "detail": "48 tests pass", "recommended": true],
              ["label": "Wait until Friday", "recommended": false]
            ]
          ]
        ]
      ],
      "links": [
        ["kind": "dispatch", "ref": "ctx_1", "latest": "ctx_3", "state": "completed", "agent": "codex"],
        ["kind": "dispatch", "ref": "ctx_2", "state": "exploded", "neverStarted": true],
        ["kind": "pr", "ref": "acme/app#42", "pr": ["shown": false, "reason": "server"]],
        ["kind": "pr", "ref": "nonsense"], ["kind": "file", "ref": "notes/plan.md:12"],
        ["kind": "url", "ref": "https://example.test/a"], ["kind": "url", "ref": "javascript:alert(1)"],
        ["kind": "hologram", "ref": "x"], ["kind": "file"]
      ]
    ]
  }

  // MARK: - Reading

  func testAnItemKeepsItsQuestionOptionsAndReadableLinks() throws {
    let item = try XCTUnwrap(BotItem(waiting))
    XCTAssertEqual(item.status, .needsYou)
    XCTAssertEqual(item.waitingAsk, "e41")
    XCTAssertEqual(item.question?.gist, "Two are ready.")
    let decision = try XCTUnwrap(item.question?.decisions.first)
    XCTAssertEqual(decision.replies.map(\.label), ["Scroll fix only", "Wait until Friday"])
    XCTAssertEqual(decision.replies.map(\.recommended), [true, false])
    XCTAssertEqual(decision.replies.first?.detail, "48 tests pass")
    XCTAssertFalse(decision.multi)
    XCTAssertEqual(item.links.count, 6)
    guard case .worker(let first) = item.links[0], case .worker(let second) = item.links[1],
      case .pullRequest(let ref, let pull) = item.links[2]
    else { return XCTFail("Unexpected links") }
    XCTAssertEqual(first.address, "dispatch:ctx_3")
    XCTAssertEqual(second.state, .unknown)
    XCTAssertNil(second.address)
    XCTAssertEqual(ref, "acme/app#42")
    XCTAssertEqual(pull?.number, 42)
    XCTAssertNil(pull?.state)
    XCTAssertEqual(pull?.url?.absoluteString, "https://github.com/acme/app/pull/42")
    XCTAssertEqual(item.links[3], .pullRequest(ref: "nonsense", nil))
    XCTAssertEqual(item.links[4], .file("notes/plan.md:12"))
  }

  func testAPageDropsOnlyBrokenRowsAndReadsUnknownStatusesAsInProgress() throws {
    let page = try XCTUnwrap(
      BotItemPage([
        "items": [
          waiting, ["uid": "broken"],
          ["uid": "u2", "number": 3, "title": "Later", "status": "someday"]
        ],
        "counts": ["needs_you": 1, "working": 2, "someday": 1], "nextClosedCursor": "176:7",
        "seenEventId": "e38"
      ]))
    XCTAssertEqual(page.items.map(\.uid), ["u1", "u2"])
    XCTAssertEqual(page.items.last?.status, .working)
    XCTAssertEqual(page.counts, [.needsYou: 1, .working: 3])
    XCTAssertEqual(page.nextClosed, "176:7")
    XCTAssertNil(BotItemPage(["error": "gone"]))
  }

  func testASnoozeHidesAnOpenItemAndItsEndCountsAsActivity() throws {
    let raw: JSONValue = [
      "uid": "u", "number": 1, "title": "t", "status": "planned", "lastActivityAt": 1000,
      "snoozedUntil": 5000
    ]
    let item = try XCTUnwrap(BotItem(raw))
    XCTAssertTrue(item.isSnoozed(at: Date(timeIntervalSince1970: 4)))
    XCTAssertEqual(item.activity(at: Date(timeIntervalSince1970: 4)), Date(timeIntervalSince1970: 1))
    XCTAssertFalse(item.isSnoozed(at: Date(timeIntervalSince1970: 6)))
    XCTAssertEqual(item.activity(at: Date(timeIntervalSince1970: 6)), Date(timeIntervalSince1970: 5))
  }

  func testAQuestionThatIsNotTheItemsOwnIsReadFromItsComment() throws {
    let ask: JSONValue = [
      "context": "**Two** are ready.\nMore below.",
      "questions": [
        [
          "prompt": "Which branch?", "recommended": 1, "multi": true,
          "options": [["label": "main"], ["label": "next", "detail": "safer"]]
        ]
      ]
    ]
    func detail(waitingAsk: JSONValue) -> BotItemDetail? {
      BotItemDetail([
        "item": [
          "uid": "u", "number": 1, "title": "t", "status": "needs_you", "waitingAsk": waitingAsk,
          "question": ["eventId": "e50", "text": "Newer"]
        ],
        "events": [
          [
            "id": "e41", "kind": "commented", "actor": ["kind": "bot"], "at": 1,
            "data": ["text": "Which branch?", "ask": ask]
          ],
          ["id": "e42", "kind": "hologram", "data": [:]]
        ]
      ])
    }
    let older = try XCTUnwrap(detail(waitingAsk: "e41"))
    XCTAssertEqual(older.waiting?.eventId, "e41")
    XCTAssertEqual(older.waiting?.gist, "Two are ready.")
    XCTAssertEqual(older.waitingContext, "**Two** are ready.\nMore below.")
    XCTAssertEqual(older.waiting?.decisions.first?.replies.map(\.recommended), [false, true])
    XCTAssertEqual(older.waiting?.decisions.first?.multi, true)
    XCTAssertEqual(older.events.count, 1)
    let unloaded = try XCTUnwrap(detail(waitingAsk: "e12"))
    XCTAssertNil(unloaded.waiting)
    XCTAssertTrue(unloaded.asksElsewhere)
    XCTAssertEqual(detail(waitingAsk: .null)?.waiting?.eventId, "e50")
  }

  func testContextWithoutTheEventExcludesTheFormattedQuestions() throws {
    func detail(_ text: String, decisions: JSONValue) throws -> BotItemDetail {
      try XCTUnwrap(
        BotItemDetail([
          "item": [
            "uid": "u1", "number": 12, "title": "Ship", "status": "needs_you",
            "question": [
              "eventId": "e41", "text": .string(text), "gist": "Ready", "decisions": decisions
            ]
          ]
        ]))
    }
    let many: JSONValue = [["question": "When?"], ["question": "Where?"]]
    let ask = try detail("Ready\nAll checks passed.\n\n1. When?\n\n2. Where?", decisions: many)
    XCTAssertEqual(ask.waitingContext, "Ready\nAll checks passed.")
    XCTAssertEqual(try detail("When?", decisions: many).waitingContext, "Ready")
    XCTAssertNil(try detail("Ready\nWhen?", decisions: []).waitingContext)
  }

  func testAnOlderWaitingAskIsFetchedWithoutReplacingTheActivityPage() async throws {
    let item: JSONValue = [
      "uid": "u1", "number": 12, "title": "Ship", "status": "needs_you", "waitingAsk": "e41",
      "question": ["eventId": "e100", "text": "Another comment"]
    ]
    let message: JSONValue = [
      "id": "e41", "kind": "commented", "actor": ["kind": "bot"],
      "data": [
        "text": "Ready\n\nWhen?",
        "ask": ["context": "Ready", "questions": [["prompt": "When?", "options": []]]]
      ]
    ]
    let transport = CompanionRPCFixture([
      "bots.items.owner.show": [
        ["item": item, "events": [["id": "e51", "kind": "made", "data": [:]]], "earlierCursor": "e51"],
        ["item": item, "events": [message]]
      ]
    ])
    let page = try await BotItemsClient(transport).show("u1", bot: "b")
    XCTAssertEqual(page.waiting?.eventId, "e41")
    XCTAssertEqual(page.waitingContext, "Ready")
    XCTAssertEqual(page.events.map(\.id), ["e51"])
    let calls = await transport.calls
    XCTAssertEqual(calls.last?.params, ["item": "u1", "newest": true, "botId": "b", "before": "e42"])
  }

  func testSharedActorsKeepTheirIdentityAndCannotClaimTheOwnersAnswer() throws {
    func detail(_ actor: JSONValue) throws -> BotItemDetail {
      try XCTUnwrap(
        BotItemDetail([
          "item": ["uid": "u", "number": 1, "title": "Note", "status": "working"],
          "events": [
            [
              "id": "e9", "kind": "commented", "actor": actor,
              "data": [
                "text": "Friday", "answers": "e8", "decisions": []
              ]
            ]
          ]
        ]))
    }
    let shared = try detail(["kind": "owner", "person": ["accountId": "other", "name": "Casey"]])
    guard case .collaborator(let person) = shared.events.first?.actor else { return XCTFail("Lost person") }
    XCTAssertEqual(person.accountId, "other")
    XCTAssertEqual(person.name, "Casey")
    XCTAssertNil(shared.events.first?.question)
    XCTAssertEqual(shared.outcome(of: "e8"), .answeredElsewhere(name: "Casey", reply: "Friday"))
    let unnamed = try detail(["kind": "owner", "person": ["accountId": "other"]])
    XCTAssertEqual(unnamed.outcome(of: "e8"), .answeredElsewhere(name: "Collaborator", reply: "Friday"))
    let future = try detail(["kind": "future"])
    XCTAssertEqual(future.events.first?.actor, .unknown(kind: "future", person: nil))
    XCTAssertEqual(future.outcome(of: "e8"), .answeredElsewhere(name: nil, reply: "Friday"))
    XCTAssertEqual(try detail(["kind": "owner"]).outcome(of: "e8"), .answered("Friday"))
  }

  func testWhatBecameOfAQuestion() throws {
    func outcome(status: JSONValue, asks: JSONValue, answers: JSONValue) -> BotItemQuestionOutcome? {
      BotItemDetail([
        "item": ["uid": "u", "number": 1, "title": "t", "status": status, "waitingAsk": asks],
        "events": [
          [
            "id": "e42", "kind": "commented", "actor": ["kind": "owner"],
            "data": ["text": "main", "answers": answers]
          ]
        ]
      ])?.outcome(of: "e41")
    }
    XCTAssertEqual(outcome(status: "needs_you", asks: "e41", answers: .null), .waiting)
    XCTAssertEqual(outcome(status: "working", asks: .null, answers: "e41"), .answered("main"))
    XCTAssertEqual(outcome(status: "needs_you", asks: "e50", answers: .null), .replaced)
    XCTAssertEqual(outcome(status: "done", asks: "e41", answers: .null), .closed)
  }

  func testAnUnreadableOptionLeavesTheQuestionAsPlainText() throws {
    let reply: JSONValue = ["label": "Yes"]
    func question(_ replies: [JSONValue], count: Int = 1) -> BotItemQuestion? {
      let decision: JSONValue = ["question": "Go?", "replies": .array(replies)]
      return BotItem([
        "uid": "u", "number": 1, "title": "t", "status": "needs_you",
        "question": [
          "eventId": "e1", "text": "Go?", "decisions": .array(Array(repeating: decision, count: count))
        ]
      ])?.question
    }
    XCTAssertEqual(question([reply, ["detail": "no label"]])?.decisions, [])
    XCTAssertEqual(question([reply, ["detail": "no label"]])?.text, "Go?")
    let many = try XCTUnwrap(question(Array(repeating: reply, count: 9), count: 6))
    XCTAssertEqual(many.decisions.count, 5)
    XCTAssertEqual(many.decisions.first?.replies.count, 8)
  }

  // MARK: - Answering. The expected words come from Orca's own tests.

  func testAQuestionsFirstLineIsWrittenAsOrcaWritesIt() {
    let lines = [
      "##\n\n**Merge** `__init__` now?": "Merge __init__ now?",
      "Rename *update_config*?": "Rename *update_config*?",
      "Keep `__init__.py` as *the_entry*?": "Keep __init__.py as *the_entry*?",
      "Is _2 * 3 = 6_ right?": "Is 2  3 = 6_ right?",
      "Use _*both*_ here?": "Use _*both*_ here?",
      "Use ` npm ` here?": "Use  npm  here?",
      "Run `` `git status` `` now?": "Run  git status  now?",
      "Use ` *foo* ` here?": "Use  *foo*  here?",
      "1. [Read](https://example.test) this\r\nnow": "Read this"
    ]
    for (text, expected) in lines { XCTAssertEqual(BotItemAnswerText.questionLine(text), expected) }
  }

  func testPickedLabelsKeepTheBotsOrderAndOwnWordsComeLast() {
    let replies = ["A", "C", "B"].map { Reply(label: $0) }
    XCTAssertEqual(BotItemAnswerText.picksText(replies, checked: ["B", "A"]), "A, B")
    XCTAssertEqual(
      BotItemAnswerText.picksText(replies, checked: ["B", "A"], other: "  extra note  "), "A, B, extra note")
    XCTAssertEqual(BotItemAnswerText.picksText(replies, checked: []), "")
  }

  func testAnswersToSeveralQuestionsKeepTheirPlaces() {
    let shared = [
      Decision(question: "# Target?\nStaging hosts"), Decision(question: "Target?\nProduction hosts")
    ]
    XCTAssertEqual(BotItemAnswerText.answersText(shared, [nil, "none yet"]), "Target? →\nTarget? → none yet")
    XCTAssertEqual(
      BotItemAnswerText.answersText(shared, ["the internal ones", nil]), "Target? → the internal ones")
    XCTAssertEqual(BotItemAnswerText.answersText(shared, [nil, nil]), "")
    let nested = ["Keep", "Keep → x?", "Keep →  x?"].map { Decision(question: $0) }
    XCTAssertEqual(BotItemAnswerText.answersText(nested, ["x? → No", nil, nil]), "Keep →   x? → No")
  }

  func testEveryWayToAnswerOneQuestion() {
    let replies = [
      Reply(label: "Scroll tests"), Reply(label: "Search tests"), Reply(label: "Keyboard tests")
    ]
    let single = BotItemQuestion(
      eventId: "e1", text: "", decisions: [Decision(question: "Which?", replies: replies)])
    let several = BotItemQuestion(
      eventId: "e1", text: "", decisions: [Decision(question: "Which?", replies: replies, multi: true)])
    let plain = BotItemQuestion(eventId: "e1", text: "Why?")
    XCTAssertEqual(BotItemAnswer(single, picks: [.init(picks: [1])])?.text, "Search tests")
    XCTAssertEqual(BotItemAnswer(single, picks: [.init(reply: "Neither,\nwait")])?.text, "Neither,\nwait")
    XCTAssertEqual(
      BotItemAnswer(several, picks: [.init(picks: [2, 0])])?.text, "Scroll tests, Keyboard tests")
    XCTAssertEqual(
      BotItemAnswer(several, picks: [.init(picks: [0], reply: "and mine")])?.text, "Scroll tests, and mine")
    XCTAssertEqual(BotItemAnswer(plain, picks: [.init(reply: "Because")])?.text, "Because")
    XCTAssertNil(BotItemAnswer(single, picks: [.init()]))
    XCTAssertNil(BotItemAnswer(single, picks: [.init(picks: [9], reply: " \n")]))
    XCTAssertNil(BotItemAnswer(plain, picks: []))
  }

  func testSeveralQuestionsGoOutTogetherAndNameTheOnesSkipped() throws {
    let question = BotItemQuestion(
      eventId: "e1", text: "",
      decisions: [
        Decision(question: "**Branch?**", replies: [Reply(label: "main"), Reply(label: "next")]),
        Decision(question: "When?"), Decision(question: "Who?", replies: [Reply(label: "Ann")])
      ])
    let answer = try XCTUnwrap(
      BotItemAnswer(question, picks: [.init(picks: [1]), .init(), .init(reply: "the\nteam")]))
    XCTAssertEqual(answer.text, "Branch? → next\nWho? → the team")
    XCTAssertEqual(answer.skipped, [1])
    XCTAssertNil(BotItemAnswer(question, picks: [.init(), .init(), .init()]))
  }

  // MARK: - Requests

  func testAnAnswerSendsOnlyFieldsTheHostKnows() async throws {
    let transport = CompanionRPCFixture([
      "bots.items.owner.comment": [["eventId": "e42"], ["eventId": "e42"]]
    ])
    let client = BotItemsClient(transport)
    let question = BotItemQuestion(
      eventId: "e41", text: "", decisions: [Decision(question: "A?"), Decision(question: "B?")])
    let answer = try XCTUnwrap(BotItemAnswer(question, picks: [.init(reply: "yes"), .init()]))
    let event = try await client.answer(
      answer, item: "u1", question: "e41", request: "forcas:e41:1", skips: true)
    XCTAssertEqual(event, "e42")
    try await client.answer(answer, item: "u1", question: "e41", request: nil, skips: false)
    let calls = await transport.calls
    XCTAssertEqual(
      calls.first?.params,
      [
        "item": "u1", "text": "A? → yes", "questionId": "e41", "requestId": "forcas:e41:1", "skipped": [1]
      ])
    XCTAssertEqual(calls.last?.params, ["item": "u1", "text": "A? → yes", "questionId": "e41"])
  }

  func testListRequestsPageOnlyClosedItems() async throws {
    let empty: JSONValue = ["items": [], "counts": [:]]
    let transport = CompanionRPCFixture(["bots.items.owner.list": [empty, empty, empty]])
    let client = BotItemsClient(transport)
    _ = try await client.list(bot: "b")
    _ = try await client.closed(bot: "b", after: "176:7")
    _ = try await client.items(["u1", "u2"], bot: "b")
    let calls = await transport.calls
    XCTAssertEqual(
      calls.map(\.params),
      [
        ["botId": "b", "summary": true],
        ["botId": "b", "summary": true, "closedOnly": true, "closedCursor": "176:7"],
        ["botId": "b", "summary": true, "uids": ["u1", "u2"]]
      ])
  }

  func testStatusesReadAsOrcaWritesThem() {
    XCTAssertEqual(
      BotItemStatus.allCases.map(\.label),
      ["Needs You", "In Progress", "Waiting", "Planned", "Done", "Canceled"])
  }

  func testAnsweringNeedsAPairedConnectionAndANewEnoughHost() {
    func access(_ flags: [JSONValue], paired: Bool = true) -> BotItemAccess {
      BotItemAccess(OrcaHostCapabilities(status: ["capabilities": .array(flags)]), paired: paired)
    }
    let all: [JSONValue] = [
      "bots.items.v1", "bots.item-comment-question-id.v1", "bots.item-comment-request-id.v1",
      "bots.item-comment-skipped.v1"
    ]
    XCTAssertEqual(access(all), .answers(namesRequest: true, skips: true))
    XCTAssertEqual(access(Array(all.prefix(2))), .answers(namesRequest: false, skips: false))
    XCTAssertEqual(access(Array(all.prefix(1))), .readOnly)
    XCTAssertEqual(access([]), .hidden)
    XCTAssertEqual(access(all, paired: false), .hidden)
    XCTAssertEqual(BotItemAccess(nil, paired: true), .hidden)
  }
}
