/** What the page promises to Swift, and what it does under the hands of a person. */
import assert from "node:assert/strict";
import { after, before, describe, test } from "node:test";
import { environment, start } from "./browser.mjs";
import { answer, ask, item, rows, stack, steps, swiftBatch } from "./fixture.mjs";

let run;
before(async () => {
  run = await start();
});
after(() => run.stop());
/** Every test has a page of its own, so they can run side by side. */
const on = (name, body, options) =>
  test(name, { concurrency: true }, async () => {
    const page = await run.open(options);
    try {
      await body(page);
      assert.deepEqual(page.problems, []);
    } finally {
      await page.close();
    }
  });
const user = (id, text = id) => ({ kind: "user", id, text });
const text = (id, markdown, more = {}) => ({ kind: "answer", id, markdown, ...more });
const ids = (page) => page.$$eval("[data-id]", (all) => all.map((e) => e.dataset.id));
const turns = (n, from = 0) =>
  Array.from({ length: n }, (_, i) => [
    user(`u${from + i}`),
    text(`a${from + i}`, `Answer ${from + i}\n\nwith a second paragraph.`),
  ]).flat();
const gap = (page) => page.$eval("#scroll", (e) => e.scrollHeight - e.clientHeight - e.scrollTop);
const settle = (page) => page.waitForTimeout(450);

describe("floating chat", () => {
  const panel = { width: 384, height: 400 };
  const dock = (bottom) => ({ op: "insets", top: 50, bottom });
  const park = (hidden) => ({ op: "background", hidden });
  const open = async (page) => {
    await page.apply({ op: "reset", rows: turns(8) }, environment("light", { compact: true }), dock(102));
    await settle(page);
  };
  const checkTail = async (page, bottom) => {
    const [padding, space, width] = await page.evaluate(() => {
      const stream = document.getElementById("stream");
      const box = document.getElementById("scroll");
      return [
        parseFloat(getComputedStyle(stream).paddingBottom),
        innerHeight - stream.lastElementChild.getBoundingClientRect().bottom,
        box.scrollWidth - box.clientWidth,
      ];
    });
    assert.equal(padding, bottom);
    assert.ok(Math.abs(space - bottom) <= 1, `Last message has ${space}px clear, expected ${bottom}px`);
    assert.equal(width, 0);
    assert.ok(Math.abs(await gap(page)) <= 1);
  };

  on(
    "a returning panel follows its measured composer and the next reply at the same width",
    async (page) => {
      await open(page);
      await checkTail(page, 102);
      await page.apply(park(true));
      await page.apply(dock(190), park(false));
      await settle(page);
      await checkTail(page, 190);
      await page.apply(park(true));
      await page.apply({ op: "upsert", row: text("new", "Reply while folded") }, dock(238), park(false));
      await settle(page);
      await checkTail(page, 238);
    },
    panel,
  );

  on(
    "resizing during multiline growth keeps the last message above the dock",
    async (page) => {
      await open(page);
      await page.apply(dock(202));
      const maskDelta = await page.evaluate(() => {
        const mask = getComputedStyle(document.getElementById("scroll")).getPropertyValue("--fx-fade-bottom-end");
        const padding = getComputedStyle(document.getElementById("stream")).paddingBottom;
        return Math.abs(parseFloat(mask) - parseFloat(padding));
      });
      assert.ok(maskDelta < 1, "The fade must not cover the last message during growth");
      await page.setViewportSize({ width: 500, height: 450 });
      await settle(page);
      await checkTail(page, 202);
      await page.apply(dock(102));
      await page.setViewportSize({ width: 360, height: 360 });
      await settle(page);
      await checkTail(page, 102);
    },
    panel,
  );

  const scrollUp = (page, pixels) =>
    page.$eval(
      "#scroll",
      (box, dy) => {
        box.scrollTop -= dy;
        box.dispatchEvent(new Event("scroll"));
      },
      pixels,
    );
  const send = async (page, ...ops) => {
    await page.apply(...ops, { op: "upsert", row: user("echo", "Send now") }, { op: "latest" });
    await page.waitForFunction(
      () => {
        const box = document.getElementById("scroll");
        return box.scrollHeight - box.clientHeight - box.scrollTop <= 1;
      },
      null,
      { timeout: 2500 },
    );
    await checkTail(page, 102);
    await page.apply({ op: "upsert", row: text("reply", "Streaming", { streaming: true }) });
    await settle(page);
    await checkTail(page, 102);
  };
  for (const pixels of [240, 20]) {
    on(
      `sending resumes follow from ${pixels}px above the end only once`,
      async (page) => {
        await open(page);
        await scrollUp(page, pixels);
        assert.equal(await gap(page), pixels);
        assert.equal(
          (await page.taken("latest")).some((event) => event.show),
          pixels > 48,
        );
        await send(page);
        await scrollUp(page, 160);
        const at = await page.$eval("#scroll", (box) => box.scrollTop);
        await page.apply({ op: "append", id: "reply", base: 9, text: " more".repeat(100) });
        await settle(page);
        assert.equal(await page.$eval("#scroll", (box) => box.scrollTop), at);
      },
      panel,
    );
  }
  on(
    "sending after expanding a card restores follow",
    async (page) => {
      await open(page);
      await page.apply({ op: "upsert", row: stack("tools") });
      await settle(page);
      await page.locator("[data-id=tools] > button[aria-expanded]").click();
      await settle(page);
      assert.ok((await gap(page)) > 48);
      await send(page);
    },
    panel,
  );
  on(
    "sending clears a lingering selection and survives a late history page",
    async (page) => {
      await open(page);
      await page.evaluate(() => getSelection().selectAllChildren(document.querySelector("[data-id=a7]")));
      assert.ok(await page.evaluate(() => getSelection().toString()));
      await send(page, { op: "prepend", rows: turns(1, 30), older: true });
      assert.ok(await page.evaluate(() => getSelection().isCollapsed));
      await page.apply({ op: "prepend", rows: turns(2, 31), older: false });
      await settle(page);
      await page.apply({ op: "append", id: "reply", base: 9, text: " more".repeat(100) });
      await settle(page);
      await checkTail(page, 102);
    },
    panel,
  );
  on(
    "a late page during a send glide cannot stop follow or replay Latest",
    async (page) => {
      await open(page);
      await scrollUp(page, 340);
      await page.apply({ op: "upsert", row: user("echo") }, { op: "latest" });
      await page.apply({ op: "prepend", rows: turns(13, 30), older: false });
      await page.waitForFunction(() => document.querySelectorAll("[data-id]").length === 43);
      await page.waitForFunction(() => {
        const box = document.getElementById("scroll");
        return box.scrollHeight - box.clientHeight - box.scrollTop <= 1;
      });
      await checkTail(page, 102);
      await scrollUp(page, 180);
      const before = await gap(page);
      await page.apply({ op: "prepend", rows: turns(1, 60), older: false });
      await settle(page);
      assert.equal(await gap(page), before);
    },
    panel,
  );
  on(
    "sending while Find is moving cancels the old scroll",
    async (page) => {
      await open(page);
      await page.addScriptTag({ url: new URL("find.js", page.url()).href });
      await page.evaluate(() => {
        window.webkit.messageHandlers.forcasFind = { postMessage() {} };
        window.forcasFind("Answer", 0, 1);
        window.forcasFind("Answer", -1, 2);
      });
      await send(page);
    },
    panel,
  );
  on(
    "a long send stays above the shrinking composer after the bubble folds",
    async (page) => {
      await open(page);
      await page.apply(dock(190));
      await settle(page);
      await page.apply({ op: "upsert", row: user("long", "Line\n".repeat(100)) }, dock(102), { op: "latest" });
      await settle(page);
      await checkTail(page, 102);
      assert.ok(await page.getByRole("button", { name: "Show More" }).isVisible());
    },
    panel,
  );

  on(
    "composer and queue changes leave a reader in history until Latest",
    async (page) => {
      await open(page);
      const position = () => page.$eval("#scroll", (box) => box.scrollTop);
      await page.$eval("#scroll", (box) => {
        box.scrollTop -= 240;
        box.dispatchEvent(new Event("scroll"));
      });
      const before = await position();
      await page.apply(park(true));
      await page.apply(dock(150), park(false));
      await page.apply(dock(238), { op: "upsert", row: text("new", "Incoming reply") });
      await settle(page);
      assert.equal(await position(), before);
      assert.equal((await page.taken("latest")).at(-1).show, true);
      await page.apply({ op: "latest" });
      await page.waitForFunction(() => {
        const box = document.getElementById("scroll");
        return box.scrollHeight - box.clientHeight - box.scrollTop <= 1;
      });
      await checkTail(page, 238);
    },
    panel,
  );
});

on("Find navigates rendered text without changing the stream, its selection or scrollbars", async (page) => {
  await page.reset([
    user("first", "Prefix a+b test"),
    ...turns(6),
    text("last", "A+B **test**"),
    text("live", "Streaming", { streaming: true }),
  ]);
  await settle(page);
  await page.evaluate(() => {
    window.webkit.messageHandlers.forcasFind = { postMessage: (result) => (window.matches = result) };
    const selection = new Range();
    selection.selectNodeContents(document.querySelector("[data-id=u1]"));
    getSelection().addRange(selection);
  });
  await page.addScriptTag({ url: new URL("find.js", page.url()).href });
  const geometry = () =>
    page.$eval("#scroll", (box) => [
      box.scrollWidth,
      box.scrollHeight,
      box.clientWidth,
      box.clientHeight,
      getSelection().toString(),
    ]);
  const before = await geometry();
  const find = (query, step = 0) =>
    page.evaluate(
      ([q, delta]) => {
        window.forcasFind(q, delta, 1);
        return window.matches;
      },
      [query, step],
    );
  const current = () =>
    page.evaluate(() => {
      const range = [...CSS.highlights.get("forcas-current")][0];
      const rect = range.getBoundingClientRect();
      return [range.toString(), rect.top >= 51 && rect.bottom <= innerHeight - 107];
    });
  assert.deepEqual(await find("a+b test"), [1, 1, 2]);
  assert.deepEqual(await current(), ["a+b test", true]);
  assert.deepEqual(await find("a+b test", -1), [1, 2, 2]);
  await settle(page);
  assert.deepEqual(await current(), ["A+B test", true]);
  assert.deepEqual(await geometry(), before);
  await page.apply({ op: "append", id: "live", base: 9, text: " a+b test" });
  await page.waitForFunction(() => window.matches[2] === 3);
  assert.deepEqual(await find("a+b test", 1), [1, 3, 3]);
  assert.deepEqual(await find("a+b test", 1), [1, 1, 3]);
  assert.deepEqual(await find("not in the transcript"), [1, 0, 0]);
  await find("");
  assert.equal(await page.evaluate(() => CSS.highlights.size), 0);
});

describe("messages from Swift", { concurrency: 6 }, () => {
  on("every kind of row is drawn, in both themes, without an error", async (page) => {
    await page.apply({ op: "reset", rows, older: true }, environment("dark", { contrast: true, solid: true }));
    assert.deepEqual(await ids(page), [
      "m1",
      "k1",
      "s5",
      "x1",
      "activity:c1",
      "m2",
      "t1",
      "t2",
      "p1",
      "q1",
      "activity:r1",
      "d1",
      "w1",
      "w2",
      "activity:g1",
      "v1",
      "h1",
      "activity:o1",
      "e2",
      "n1",
      "live",
    ]);
    const flags = await page.evaluate(() => ({ ...document.documentElement.dataset }));
    assert.deepEqual(flags, { theme: "dark", contrast: "more", material: "solid", motion: "", compact: "" });
    await page.waitForFunction(() => window.sent.some((a) => a.action === "painted" && a.rev === 0));
    await page.apply(environment("light", { compact: true }));
    assert.equal(await page.evaluate(() => document.documentElement.dataset.compact), "true");
    await page.reset([]);
    await page.apply({ op: "reset", rows, open: ["activity:c1", "activity:r1", "activity:g1", "activity:o1"] });
    const drawn = new Set(await ids(page));
    for (const row of rows) assert.ok(drawn.has(row.id), `missing row ${row.id}`);
  });
  on("real Swift-projected batch applies all 18 row kinds and 13 op kinds without resync", async (page) => {
    await page.raw(swiftBatch);
    await page.waitForFunction(() => window.sent.some((a) => a.action === "painted" && a.rev === 1));
    await settle(page);
    const sent = await page.taken();
    assert.deepEqual(
      sent.filter((a) => a.action === "resync"),
      [],
    );
    assert.ok(sent.some((a) => a.action === "painted" && a.session === swiftBatch.session && a.rev === 1));
    assert.match(await page.innerText("[data-id=stream1]"), /Hello world/);
    assert.equal(await page.$("[data-id=temp1]"), null);
    assert.ok(await page.$("[data-id=m0]"));
    await page.evaluate(() => window.forcas?.wheel(0, -2, 200, 200, false));
  });
  on("semantic card names and structured entries drive grouping and UI regardless of display title", async (page) => {
    await page.reset(
      [
        {
          kind: "card",
          id: "ctx",
          name: "botContext",
          title: "Renamed Context Heading",
          lines: [],
        },
        {
          kind: "card",
          id: "fail-auto",
          name: "automation-run-not-started",
          title: "Completely Localized Failure Title",
          lines: ["Queue full"],
        },
        {
          kind: "card",
          id: "note-1",
          name: "bot-item-note",
          title: "Arbitrary Item Title",
          number: 42,
          lines: [],
          entries: [{ number: 42, title: "Clean dead code", status: "In Progress", comment: "Wave 2 ready" }],
        },
        {
          kind: "card",
          id: "mail-1",
          name: "mail",
          title: "Localized Prefix · Vega",
          lines: ["Build green."],
        },
        {
          kind: "user",
          id: "reply-1",
          itemReply: { number: 42, title: "Clean dead code" },
          text: "Proceed? → Yes, ship it\nWhen? → Today\nWhy? →",
        },
      ],
      { open: ["activity:fail-auto", "note-1"] },
    );
    // botContext card stays top-level as a divider (not folded into activity).
    assert.ok(await page.$("[data-id=ctx]"));
    // automation-run-not-started marks its activity run failed even with a non-English title.
    assert.match(await page.innerText("[data-id='activity:fail-auto']"), /1 failed/);
    // Structured entries render item number, title, status, and comment without parsing middot strings.
    const noteText = await page.innerText("[data-id=note-1]");
    assert.match(noteText, /#42/);
    assert.match(noteText, /Clean dead code/);
    assert.match(noteText, /In Progress/);
    assert.match(noteText, /Wave 2 ready/);
    // mail card renders as a conversation WorkerReport regardless of title prefix.
    assert.match(await page.innerText("[data-id=mail-1]"), /Build green\./);
    // Structured itemReply user bubble renders Answered context link and Q->A pairs.
    assert.match(await page.innerText("[data-id=reply-1]"), /Answered ·\s*Clean dead code/);
    const reply = await page.innerText("[data-id=reply-1]");
    assert.match(reply, /Yes, ship it/);
    assert.match(reply, /Today/);
    assert.doesNotMatch(reply, /Why/);
    await page.locator('[data-id=reply-1] [title="Go to item #42"]').click();
    assert.ok(await page.$("[data-id=note-1][data-flash]"));
    assert.deepEqual(await page.taken("openLink"), []);
    await page.apply({ op: "remove", id: "note-1" });
    await page.locator('[data-id=reply-1] [title="Go to item #42"]').click();
    assert.deepEqual(await page.taken("openLink"), [{ action: "openLink", url: "item:42" }]);
  });
  on("repeated item updates in one activity run show only the newest card per item when collapsed", async (page) => {
    await page.reset([
      stack("s-run", { steps: steps.slice(0, 1) }),
      {
        kind: "card",
        id: "item-1-planned",
        name: "bot-item-note",
        title: "Item",
        number: 42,
        lines: [],
        entries: [{ number: 42, title: "Fix duplicate cards", status: "Planned" }],
      },
      {
        kind: "card",
        id: "item-2-working",
        name: "bot-item-note",
        title: "Item",
        number: 43,
        lines: [],
        entries: [{ number: 43, title: "Keep other item visible", status: "In Progress" }],
      },
      {
        kind: "card",
        id: "item-1-working",
        name: "bot-item-note",
        title: "Item",
        number: 42,
        lines: [],
        entries: [{ number: 42, title: "Fix duplicate cards", status: "In Progress" }],
      },
      {
        kind: "card",
        id: "item-1-done",
        name: "bot-item-note",
        title: "Item",
        number: 42,
        lines: [],
        entries: [
          { number: 42, title: "Fix duplicate cards", status: "Done", comment: "Merged" },
          { number: 42, title: "Fix duplicate cards", status: "Done", comment: "Verified" },
        ],
      },
    ]);
    // Collapsed: only the newest card per item (#43 In Progress and #42 Done) hangs visibly below the strip.
    assert.equal(await page.$("[data-id=item-1-planned]"), null);
    assert.equal(await page.$("[data-id=item-1-working]"), null);
    assert.ok(await page.$("[data-id=item-2-working]"));
    assert.ok(await page.$("[data-id=item-1-done]"));
    // Expanding the winning card renders defensive multi-entry same-number rows without key warnings.
    await page.click("[data-id=item-1-done] button");
    assert.match(await page.innerText("[data-id=item-1-done]"), /Merged/);
    assert.match(await page.innerText("[data-id=item-1-done]"), /Verified/);
    // Expanding the activity strip reveals earlier transitions in chronological order.
    await page.click("[data-id=s-run] button[aria-expanded=false]");
    await settle(page);
    assert.ok(await page.$("[data-id=item-1-planned]"));
    assert.ok(await page.$("[data-id=item-1-working]"));
  });
  on("an old batch is dropped, a gap asks for everything again", async (page) => {
    await page.reset([user("a")]);
    await page.raw({ session: "s", rev: 0, ops: [{ op: "remove", id: "a" }] });
    assert.deepEqual(await ids(page), ["a"]);
    assert.equal((await page.taken("resync")).length, 0);
    await page.raw({ session: "s", rev: 5, ops: [{ op: "remove", id: "a" }] });
    await page.raw({ session: "other", rev: 1, ops: [{ op: "remove", id: "a" }] });
    assert.deepEqual(
      (await page.taken("resync")).map((a) => a.session),
      ["s", "other"],
    );
    assert.deepEqual(await ids(page), ["a"]);
    await page.raw({ session: "s", rev: 40, ops: [{ op: "reset", rows: [user("b")] }] });
    await page.raw({ session: "s", rev: 41, ops: [{ op: "upsert", row: user("c") }] });
    assert.deepEqual(await ids(page), ["b", "c"]);
  });
  on("text goes on only at the right length, counted in UTF-16", async (page) => {
    await page.reset([text("x", "好👍", { streaming: true })]);
    await page.apply({ op: "append", id: "x", base: 3, text: "，对" });
    assert.match(await page.innerText("[data-id=x]"), /好👍，对/);
    await page.apply({ op: "append", id: "x", base: 4, text: "no" });
    assert.equal((await page.taken("resync")).length, 1);
    assert.match(await page.innerText("[data-id=x]"), /对$/);
  });
  on("rows go where Swift says and keep their element", async (page) => {
    await page.reset([user("a"), user("c")]);
    await page.$eval("[data-id=c]", (e) => {
      e.mark = 1;
    });
    await page.apply({ op: "upsert", row: user("b"), after: "a" }, { op: "upsert", row: user("c", "new") });
    assert.deepEqual(await ids(page), ["a", "b", "c"]);
    assert.equal(await page.$eval("[data-id=c]", (e) => e.mark), 1);
    await page.apply({ op: "remove", id: "b" });
    assert.deepEqual(await ids(page), ["a", "c"]);
  });
  on("the last ten turns come first, older ones when nothing else happens, and nothing moves", async (page) => {
    await page.evaluate(
      async (m) => {
        window.forcas.apply(m);
        await new Promise(requestAnimationFrame);
        window.first = document.querySelectorAll("[data-id]").length;
      },
      { session: "s", rev: 0, ops: [{ op: "reset", rows: turns(35) }] },
    );
    page.sync("s", 1);
    assert.equal(await page.evaluate(() => window.first), 20);
    const top = () => page.$eval("[data-id=a30]", (e) => e.getBoundingClientRect().top);
    const was = await top();
    await page.waitForFunction(() => document.querySelectorAll("[data-id]").length === 70);
    assert.equal(await top(), was);
  });
  on("Open Worker can page a folded transcript with no scroll range, even after parking", async (page) => {
    await page.reset(rows.filter((r) => r.id === "d1"));
    await page.getByRole("button", { name: "Open Worker" }).click();
    assert.deepEqual(await page.taken("openWorker"), [{ action: "openWorker", address: "dispatch:d1" }]);

    page.sync("worker", 0);
    const request = [{ action: "loadOlder", session: "worker" }];
    const wheelUp = () => page.evaluate(() => window.forcas.wheel(0, -2, 200, 200));
    await page.reset([stack("tools"), text("end", "Done")], { older: true });
    assert.equal(await gap(page), 0);
    assert.equal(await page.$eval("#scroll", (e) => e.scrollHeight - e.clientHeight), 0);
    await wheelUp();
    await wheelUp();
    assert.deepEqual(await page.taken("loadOlder"), request);
    // The worker can be parked before Swift receives or completes the read.
    await page.apply({ op: "background", hidden: true });
    await wheelUp();
    assert.deepEqual(await page.taken("loadOlder"), []);
    await page.apply({ op: "background", hidden: false });
    await wheelUp();
    assert.deepEqual(await page.taken("loadOlder"), request);
    // A page of steps can merge into the same collapsed strip.
    await page.apply({ op: "prepend", rows: [], older: true });
    await page.mouse.move(200, 200);
    await page.mouse.wheel(0, -100);
    await page.waitForFunction(() => window.sent.some((a) => a.action === "loadOlder"), null, { timeout: 2000 });
    assert.deepEqual(await page.taken("loadOlder"), request);
    await page.apply({ op: "prepend", rows: [user("start")], older: false });
    await wheelUp();
    assert.deepEqual(await ids(page), ["start", "tools", "s5", "end"]);
    assert.deepEqual(await page.taken("loadOlder"), []);
  });
  on("a cold upward scroll and a short prepend can both reach the next page", async (page) => {
    await page.reset(turns(9, 2), { older: true });
    const top = async () => {
      await page.$eval("#scroll", (box) => {
        box.scrollTop = 0;
        box.dispatchEvent(new Event("scroll"));
      });
      assert.deepEqual(await page.taken("loadOlder"), [{ action: "loadOlder", session: "s" }]);
    };
    await top();
    await page.apply({ op: "prepend", rows: turns(1, 1), older: true });
    await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    const distance = await page.$eval("#scroll", (e) => e.scrollTop);
    assert.ok(distance > 0 && distance < 320);
    await top();
    await page.apply({ op: "prepend", rows: turns(1), older: false });
    await page.$eval("#scroll", (box) => {
      box.scrollTop = 0;
    });
    assert.deepEqual(
      await ids(page),
      turns(11).map((r) => r.id),
    );
    assert.ok(await page.isVisible("[data-id=u0]"));
  });
  on("streaming updates cannot starve progressive history rendering", async (page) => {
    const count = await page.evaluate(async (rows) => {
      window.forcas.apply({ session: "s", rev: 0, ops: [{ op: "reset", rows }] });
      for (let rev = 1; rev <= 20; rev++) {
        await new Promise((resolve) => setTimeout(resolve, 20));
        const row = { ...rows.at(-1), markdown: String(rev) };
        window.forcas.apply({ session: "s", rev, ops: [{ op: "upsert", row }] });
      }
      return document.querySelectorAll("[data-row]").length;
    }, turns(30));
    assert.equal(count, 60);
    assert.equal(await page.innerText("[data-id=a29]"), "20");
  });
  on("a prepend that regroups the first activity keeps the next visible message anchored", async (page) => {
    await page.reset([stack("newer"), ...turns(8, 1)], { older: true });
    await page.$eval("#scroll", (e) => {
      e.scrollTop = 0;
    });
    const top = () => page.$eval("[data-id=u1]", (e) => e.getBoundingClientRect().top);
    const before = await top();
    await page.apply(
      { op: "remove", id: "newer" },
      { op: "prepend", rows: [...turns(1), stack("merged")], older: false },
    );
    assert.ok(Math.abs((await top()) - before) < 1);
  });
  on("earlier messages auto-load near the top, preserve position, and guard retries", async (page) => {
    await page.reset(turns(18, 20), { older: true });
    await page.waitForFunction(() => document.querySelectorAll("[data-id]").length === 36);
    // Initial layout alone does not request older history.
    await page.waitForTimeout(520);
    assert.deepEqual(await page.taken("loadOlder"), []);
    // Scrolling within the 320px top trigger zone requests the next older page automatically.
    await page.evaluate(() => {
      document.querySelector("#scroll").scrollTop = 200;
    });
    await page.waitForFunction(() => window.sent.some((a) => a.action === "loadOlder"));
    assert.deepEqual(await page.taken("loadOlder"), [{ action: "loadOlder", session: "s" }]);
    // Staying inside the top zone does not re-fire while loading.
    await page.evaluate(() => {
      document.querySelector("#scroll").scrollTop = 80;
    });
    await page.waitForTimeout(100);
    assert.deepEqual(await page.taken("loadOlder"), []);
    // A failed page load enters cooldown so bouncing across the threshold never retry-loops.
    await page.apply({ op: "prepend", rows: [], older: true, failed: true });
    await page.evaluate(() => {
      document.querySelector("#scroll").scrollTop = 900;
    });
    await page.waitForTimeout(50);
    await page.evaluate(() => {
      document.querySelector("#scroll").scrollTop = 100;
    });
    await page.waitForTimeout(100);
    assert.deepEqual(await page.taken("loadOlder"), []);
    // Prepending older rows anchors the reader's current row both immediately and after progressive fill.
    const top = () => page.$eval("[data-id=u20]", (e) => e.getBoundingClientRect().top);
    const was = await top();
    await page.apply({ op: "prepend", rows: turns(20), older: true });
    assert.ok(Math.abs((await top()) - was) < 1);
    await page.waitForFunction(() => document.querySelectorAll("[data-id]").length === 76);
    assert.ok(Math.abs((await top()) - was) < 1);
    // Returning into the 320px zone triggers the next page.
    await page.evaluate(() => {
      document.querySelector("#scroll").scrollTop = 1000;
    });
    await page.waitForTimeout(50);
    await page.evaluate(() => {
      document.querySelector("#scroll").scrollTop = 150;
    });
    await page.waitForFunction(() => window.sent.some((a) => a.action === "loadOlder"));
    assert.deepEqual(await page.taken("loadOlder"), [{ action: "loadOlder", session: "s" }]);
    // Once Swift reports older: false, returning to the top no longer asks for more history.
    await page.apply({ op: "prepend", rows: turns(4, 100), older: false });
    await page.evaluate(() => {
      document.querySelector("#scroll").scrollTop = 1000;
    });
    await page.waitForTimeout(50);
    await page.evaluate(() => {
      document.querySelector("#scroll").scrollTop = 0;
    });
    await page.waitForTimeout(100);
    assert.deepEqual(await page.taken("loadOlder"), []);
  });
  on("a picture is asked for once, takes its place, and can fail", async (page) => {
    const images = [
      { key: "i1", alt: "Before" },
      { key: "i2", alt: "After" },
    ];
    await page.reset([
      { ...user("a"), images },
      { kind: "images", id: "b", images: [images[0]] },
    ]);
    await page.waitForFunction(() => window.sent.filter((a) => a.action === "asset").length === 2);
    const asked = await page.taken("asset");
    assert.deepEqual(asked.map((a) => [a.kind, a.key]).sort(), [
      ["image", "i1"],
      ["image", "i2"],
    ]);
    const src = "data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==";
    await page.apply({ op: "asset", key: "i1", src, width: 1, height: 1 }, { op: "asset", key: "i2", src: null });
    assert.equal(await page.locator("img").count(), 2);
    assert.equal(await page.locator("text=Unavailable").count(), 1);
    await page.locator("[data-id=a] button[title=Before]").click();
    assert.deepEqual(await page.taken("openImage"), [{ action: "openImage", key: "i1" }]);
  });
  on("a diagram is drawn by Swift, and stays text when it can't be", async (page) => {
    await page.reset([text("x", "```mermaid\ngraph TD; A-->B\n```\n\n```mermaid\nnonsense\n```")]);
    await page.waitForFunction(() => window.sent.filter((a) => a.action === "asset").length === 2);
    const [bad, good] = (await page.taken("asset")).sort((a, b) => b.text.localeCompare(a.text));
    assert.equal(good.text, "graph TD; A-->B");
    assert.ok(good.key.startsWith("mermaid:light:") && good.width > 0);
    const src = "data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==";
    await page.apply(
      { op: "asset", key: good.key, src, width: 200, height: 90 },
      { op: "asset", key: bad.key, src: null },
    );
    assert.equal(await page.$eval("img", (e) => e.width), 200);
    assert.match(await page.innerText("[data-id=x]"), /nonsense/);
    const open = page.locator("[data-id=x] button[title='Open in Window']");
    assert.equal(await open.count(), 1, "text that can't be drawn has nothing to open");
    assert.equal(await open.evaluate((e) => e.getBoundingClientRect().width), 200);
    await open.click();
    assert.deepEqual(await page.taken("openDiagram"), [{ action: "openDiagram", text: "graph TD; A-->B" }]);
  });
  on("Mermaid fences accept case variants and redraw with the theme", async (page) => {
    await page.reset([text("x", "~~~Mermaid\ngraph LR; A-->B\n~~~\n\n```mermaid-js\nplain code\n```")]);
    for (const theme of ["light", "dark"]) {
      await page.apply(environment(theme));
      await page.waitForFunction(() => window.sent.some((a) => a.kind === "mermaid"));
      const requests = await page.taken("asset");
      assert.equal(requests.length, 1);
      assert.ok(requests[0].key.startsWith(`mermaid:${theme}:`));
      assert.equal(requests[0].text, "graph LR; A-->B");
      assert.match(await page.innerText("[data-id=x]"), /plain code/);
    }
  });
  on("a wish to see one message leaves the end", async (page) => {
    await page.reset(turns(40));
    await page.apply({ op: "reveal", id: "u3" });
    const box = await page.$eval("[data-id=u3]", (e) => e.getBoundingClientRect().toJSON());
    assert.ok(box.top > 0 && box.bottom < 700);
    await page.waitForFunction(() => window.sent.some((a) => a.action === "latest" && a.show));
    await page.apply({ op: "latest" });
    await page.waitForFunction(() => {
      const e = document.querySelector("#scroll");
      return e.scrollHeight - e.clientHeight - e.scrollTop < 1;
    });
  });
});

describe("links", { concurrency: 6 }, () => {
  /** Presses the real mouse in the middle of the link, and says what was under it. */
  const press = async (page, link) => {
    await link.scrollIntoViewIfNeeded();
    const place = await link.evaluate((e) => {
      const r = e.getClientRects()[0],
        x = r.x + r.width / 2,
        y = r.y + r.height / 2;
      return { x, y, hit: e.contains(document.elementFromPoint(x, y)), cursor: getComputedStyle(e).cursor };
    });
    assert.ok(place.hit, "something lies over the link");
    assert.equal(place.cursor, "pointer");
    await page.mouse.click(place.x, place.y);
    return (await page.taken("openLink")).map((a) => a.url);
  };
  on("every address and path of an answer is under the pointer and reaches Swift", async (page) => {
    const links = [
      ["web", "https://example.com/a"],
      ["mail", "mailto:a@example.com"],
      ["near", "Sources/A.swift"],
      ["line", "Sources/A.swift:12"],
      ["dot", "./docs/a.md"],
      ["whole", "/srv/work/a.md"],
      ["file", "file:///srv/work/a.md"],
      ["drive", "C:/work/a.md"],
    ];
    const markdown = [
      ...links.map(([name, url]) => `[${name}](${url})`),
      "- [list](https://example.com/list)",
      "| a |\n| --- |\n| [cell](https://example.com/cell) |",
      "> [!NOTE]\n> [note](https://example.com/note)",
    ].join("\n\n");
    for (const streaming of [true, false]) {
      await page.reset([text("x", markdown, { streaming })]);
      await settle(page);
      for (const [name, url] of [...links, ...["list", "cell", "note"].map((n) => [n, `https://example.com/${n}`])]) {
        assert.deepEqual(await press(page, page.locator("a", { hasText: new RegExp(`^${name}$`) })), [url], name);
      }
    }
  });
  on("only a user click sends a loopback link to Swift", async (page) => {
    const url = "http://localhost:3000/docs?tab=api#auth";
    await page.reset([text("x", `[Docs](${url})`), user("u", url)]);
    await settle(page);
    const link = page.locator("[data-id=x] a");
    await link.hover();
    await link.evaluate((element) => element.click());
    assert.deepEqual(await page.taken("openLink"), []);
    assert.deepEqual(await press(page, link), [url]);
    assert.deepEqual(await press(page, page.locator("[data-id=u] a")), [url]);
  });
  on("IPv6 in Markdown and links in command output keep the original URL", async (page) => {
    const v6 = "https://[::1]:3000/a%2Fb?q=one#two",
      host = "http://localhost:80/",
      ip = "http://127.0.0.1:1234/";
    const output = { ...steps.at(-1), body: { type: "output", text: `Run ${host}\nReady ${ip}` } };
    await page.reset([text("x", `See ${v6} or [Docs](${v6}).`), stack("k", { steps: [output] })], { open: ["k"] });
    await settle(page);
    assert.deepEqual(await page.taken("openLink"), []);
    const links = page.locator("a");
    assert.equal(await links.count(), 4);
    for (const [index, url] of [v6, v6, host, ip].entries())
      assert.deepEqual(await press(page, links.nth(index)), [url]);
  });
  on("an address in plain text and in code is a link too", async (page) => {
    const words = "Look at https://example.com/a(b), then (https://example.com/c). 看https://example.com/d，好";
    await page.reset([
      user("u", words),
      { ...rows.find((r) => r.kind === "report"), id: "w", text: "See https://example.com/w." },
      text("x", "Run `https://example.com/x` 看 https://example.com/y，然后"),
    ]);
    const found = await page.$$eval("a", (all) => all.map((e) => e.getAttribute("href")));
    assert.deepEqual(
      found,
      ["a(b)", "c", "d", "w", "x", "y"].map((n) => `https://example.com/${n}`),
    );
    assert.equal(
      await page
        .locator("[data-id=u] a")
        .first()
        .evaluate((e) => e.closest("div").textContent),
      words,
    );
    assert.match(await page.innerText("[data-id=x]"), /y，然后/);
    for (const [i, url] of found.entries()) assert.deepEqual(await press(page, page.locator("a").nth(i)), [url]);
  });
  on("what leads nowhere does not look like a link", async (page) => {
    await page.reset([text("x", "[a](javascript:alert(1)) [b](#part) [c](forcas://pair) [d](data:text/html,a) [e]()")]);
    assert.equal(await page.locator("a").count(), 0);
    assert.match(await page.innerText("[data-id=x]"), /a b c d e/);
  });
  on("a link to a file works with the keyboard and names no place inside the app", async (page) => {
    await page.reset([text("x", "[a](docs/a.md)")]);
    const link = page.locator("a");
    assert.equal(await link.getAttribute("href"), null);
    await link.focus();
    await page.keyboard.press("Enter");
    assert.deepEqual(
      (await page.taken("openLink")).map((a) => a.url),
      ["docs/a.md"],
    );
  });
  on("a picture that a text names comes from Swift, one from the web is never asked for", async (page) => {
    await page.reset([text("x", "![Plot](shots/plot.png)\n\n![Gone](gone.png)\n\n![Web](https://example.com/p.png)")]);
    await page.waitForFunction(() => window.sent.filter((a) => a.action === "asset").length === 2);
    const asked = await page.taken("asset");
    assert.deepEqual(asked.map((a) => [a.kind, a.key, a.text]).sort(), [
      ["image", "named:gone.png", "gone.png"],
      ["image", "named:shots/plot.png", "shots/plot.png"],
    ]);
    const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="90" height="60"/>';
    const src = `data:image/svg+xml,${encodeURIComponent(svg)}`;
    await page.apply(
      { op: "asset", key: "named:shots/plot.png", src },
      { op: "asset", key: "named:gone.png", src: null },
    );
    const image = page.locator("[data-id=x] img");
    assert.deepEqual(await image.evaluate((e) => [e.naturalWidth > 0, e.width, e.height]), [true, 90, 60]);
    assert.deepEqual(await page.$$eval("a", (all) => all.map((e) => e.textContent)), ["Gone", "Web"]);
    await image.click();
    assert.deepEqual(await page.taken("openImage"), [{ action: "openImage", key: "named:shots/plot.png" }]);
  });
});

describe("width", { concurrency: 6 }, () => {
  const url = `https://example.com/${"a-path-without-a-space/".repeat(12)}`,
    word = "W".repeat(300);
  const sum = Array.from({ length: 60 }, (_, i) => `x_{${i}}`).join("+");
  const cells = (n, text) => `| ${Array.from({ length: n }, () => text).join(" | ")} |`;
  const table = `${cells(14, "Column")}\n|${" --- |".repeat(14)}\n${cells(14, "avalueofmanyletters")}`;
  const nested = `1. a\n   - b\n\n     \`\`\`\n     ${word}\n     \`\`\`\n\n     ${table.replaceAll("\n", "\n     ")}`;
  const free =
    /^(text|title|target|detail|prompt|label|name|code|strong|reply|ask|summary|totals|subject|note|path|file)$/;
  /** Everything an Agent or a person can write gets very long. Badges and times are words of ours. */
  const stretch = (v, key = "") => {
    if (typeof v === "string") return free.test(key) ? url : v;
    if (Array.isArray(v)) return v.map((x) => stretch(x, key));
    if (!v || typeof v !== "object") return v;
    return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, k === "badge" ? x : stretch(x, k)]));
  };
  const wide = [
    ...rows,
    ...rows.map((r) => ({ ...stretch(r), id: `long-${r.id}` })),
    stack("running", {
      live: true,
      steps: [...steps, { id: "now", kind: "run", verb: "Running", target: url, state: "running" }],
    }),
    ...[
      url,
      word,
      `# ${word}`,
      `- [ ] ${url}`,
      `> ${url}`,
      `[${url}](${url})`,
      `> [!NOTE]\n> ${url}`,
      `\`${word}\``,
      nested,
    ].map((markdown, i) => text(`md${i}`, markdown)),
    text("table", table),
    text("code", `\`\`\`swift\n${word}\n\`\`\``),
    text("block", `$$\n${sum}\n$$`),
    text("inline", `in $${sum}$ line`),
    text("short", "in $x$ line"),
    text("diagram", "```mermaid\ngraph LR; A-->B\n```"),
  ];
  const open = ["k1", "step:s1", "step:s2", "step:s3", "step:s4", "step:s6", "c1", "o1", "d1", "w1", "running"].flatMap(
    (id) => [id, `long-${id}`],
  );
  const widest = (page) =>
    page.evaluate(() => {
      const view = document.querySelector("#scroll"),
        edge = view.getBoundingClientRect().left + view.clientWidth;
      // User and worker rows extend into `#stream`'s reserved right avatar gutter, so check against the viewport edge.
      const over = [...view.querySelectorAll("[data-id]")].filter(
        (row) => row.getBoundingClientRect().left + row.scrollWidth > edge + 0.5,
      );
      return {
        over: over.map((row) => row.dataset.id),
        fits: view.scrollWidth <= view.clientWidth,
        page: document.documentElement.scrollWidth <= innerWidth,
        edge,
      };
    });
  for (const width of [360, 480, 624, 900, 1200]) {
    on(
      `nothing is wider than a page of ${width}, and no bar is drawn`,
      async (page) => {
        await page.reset(wide, { open, older: true });
        await page.waitForFunction(() => window.sent.some((a) => a.kind === "mermaid"));
        await page.waitForFunction(() => document.querySelector("[data-id=inline] math"));
        const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="1600" height="300"/>';
        const src = `data:image/svg+xml;base64,${Buffer.from(svg).toString("base64")}`;
        const drawn = (await page.taken("asset")).filter((a) => a.kind === "mermaid");
        await page.apply(...drawn.map((a) => ({ op: "asset", key: a.key, src, width: 1600, height: 300 })));
        await settle(page);
        assert.deepEqual(await widest(page), { over: [], fits: true, page: true, edge: width });

        const parts = [
          "#scroll",
          "[data-id=code] pre",
          "[data-id=table] table",
          "[data-id=block] [data-display]",
          "[data-id=inline] [data-wide]",
        ];
        const inside = await page.evaluate(
          (all) =>
            all.map((name) => {
              const e = document.querySelector(name),
                box = e.tagName === "TABLE" ? e.parentElement : e,
                look = getComputedStyle(box);
              return [name, box.scrollWidth > box.clientWidth, look.overflowX, look.scrollbarWidth];
            }),
          parts,
        );
        assert.deepEqual(
          inside,
          parts.map((name, i) => [name, i > 0, i > 0 ? "auto" : "hidden", "none"]),
        );
        assert.equal(
          await page.locator("[data-id=short] [data-wide]").count(),
          0,
          "a short formula keeps its baseline",
        );
        assert.ok((await page.$eval("[data-id=diagram] img", (e) => e.width)) <= width - 32);
      },
      { width },
    );
  }
  on(
    "the wheel goes up and down, never sideways, also after the window got narrower",
    async (page) => {
      await page.reset(wide, { open });
      await page.setViewportSize({ width: 360, height: 500 });
      await settle(page);
      assert.deepEqual(await widest(page), { over: [], fits: true, page: true, edge: 360 });
      const shortBox = await page.locator("[data-id=short]").boundingBox();
      await page.mouse.move(shortBox.x + 10, shortBox.y + shortBox.height / 2);
      const at = () => page.$eval("#scroll", (e) => [e.scrollLeft, e.scrollTop]);
      const [, before] = await at();
      await page.mouse.wheel(300, -400);
      await settle(page);
      const [left, after] = await at();
      assert.equal(left, 0);
      assert.ok(after < before);
    },
    { width: 1200 },
  );
});

describe("text", { concurrency: 6 }, () => {
  on("HTML is only text, prices stay prices, and nothing is loaded from the net", async (page) => {
    await page.reset([
      text(
        "x",
        `${answer}\n\n<script>window.bad = 1</script> <b>bold</b> costs $5 or $6 and $HOME\n\n![p](https://example.com/p.png)`,
      ),
    ]);
    const seen = await page.innerText("[data-id=x]");
    for (const part of ["Array<String>", "<script>", "<b>bold</b>", "$5 or $6 and $HOME"])
      assert.ok(seen.includes(part), part);
    assert.equal(await page.evaluate(() => window.bad), undefined);
    await page.waitForSelector("math");
    await page.waitForSelector("[data-syntax=keyword]");
    await page.click("text=the notes");
    assert.deepEqual(await page.taken("openLink"), [{ action: "openLink", url: "https://example.com" }]);
    assert.ok(page.url().startsWith("file:"));
  });
  on("streaming never rebuilds a finished paragraph and is read aloud once, at the end", async (page) => {
    let all = "First paragraph.\n\n";
    await page.reset([text("x", all, { streaming: true })]);
    await page.$eval("[data-id=x] p", (e) => {
      e.mark = 1;
    });
    for (const part of ["Second **bo", "ld** one", " and `co", "de`."]) {
      await page.apply({ op: "append", id: "x", base: all.length, text: part });
      all += part;
      assert.ok(!(await page.innerText("[data-id=x]")).includes("*"));
    }
    assert.equal(await page.innerText("#said"), "");
    await page.apply({ op: "upsert", row: text("x", all, { streaming: false }) });
    assert.equal(await page.$eval("[data-id=x] p", (e) => e.mark), 1);
    assert.match(await page.textContent("#said"), /Second/);
    await page.waitForTimeout(500);
    assert.equal(await page.locator("[data-id=x] span").count(), 0);
    // Switching sessions via reset must clear stale aria-live announcements from the previous chat.
    page.sync("s2", 0);
    await page.reset([text("y", "Other chat")]);
    assert.equal(await page.textContent("#said"), "");
  });
  on("one selection can run across messages, and buttons are not part of it", async (page) => {
    await page.reset([user("a", "Question"), stack("k"), text("b", "Answer one"), text("c", "Answer two")]);
    const copied = await page.evaluate(() => {
      const range = document.createRange();
      range.setStart(document.querySelector("[data-id=b] p").firstChild, 0);
      range.setEnd(document.querySelector("[data-id=c] p").firstChild, 10);
      getSelection().addRange(range);
      return getSelection().toString();
    });
    assert.equal(copied.replace(/\s+/g, " "), "Answer one Answer two");
  });
  on("the view follows new text until the reader scrolls up", async (page) => {
    let all = "Start.\n\n";
    await page.reset([...turns(12), text("x", all, { streaming: true })]);
    const write = async (n) => {
      for (let i = 0; i < n; i++) {
        const part = `Line ${i}.\n\n`;
        await page.apply({ op: "append", id: "x", base: all.length, text: part });
        all += part;
        await page.waitForTimeout(30);
      }
    };
    await settle(page);
    await write(12);
    await page.waitForTimeout(700);
    assert.ok((await gap(page)) < 1);
    const beforeWheel = await page.$eval("#scroll", (e) => e.scrollTop);
    await page.mouse.move(300, 300);
    await page.mouse.wheel(0, -300);
    // WebKit animates mouse.wheel smoothly (~200-350ms); wait for scrolling to come to rest before sampling `at`.
    await page.evaluate(
      (start) =>
        new Promise((resolve) => {
          const box = document.querySelector("#scroll");
          let last = box.scrollTop;
          let quietSince = 0;
          const deadline = performance.now() + 2000;
          const step = (now) => {
            const cur = box.scrollTop;
            if (cur !== last) {
              last = cur;
              quietSince = 0;
            } else if (cur < start) {
              if (!quietSince) quietSince = now;
              if (now - quietSince >= 150) return resolve();
            }
            if (now >= deadline) return resolve();
            requestAnimationFrame(step);
          };
          requestAnimationFrame(step);
        }),
      beforeWheel,
    );
    const at = await page.$eval("#scroll", (e) => e.scrollTop);
    assert.ok(at < beforeWheel);
    await write(5);
    assert.equal(await page.$eval("#scroll", (e) => e.scrollTop), at);
    assert.equal((await page.taken("latest")).at(-1).show, true);
  });
});

describe("activity", { concurrency: 6 }, () => {
  const note = (id, text) => ({ id, kind: "text", verb: "Note", body: { type: "text", text } });
  on("consecutive text steps stay visible when only the tools and thoughts fold", async (page) => {
    const paragraphs = Array.from({ length: 14 }, (_, i) => `Paragraph ${i + 1}`);
    const notes = [note("one", paragraphs.join("\n\n")), note("two", "Next **step**")];
    const edit = { ...steps[2], verb: "Editing", state: "running" };
    const strip = stack("k", { steps: [...steps.slice(0, 2), ...notes, edit] });
    await page.reset([strip, text("end", "Done")]);
    const toggle = page.locator("[data-id=k] > button");
    const check = async () => {
      assert.equal(await toggle.getAttribute("aria-expanded"), "false");
      assert.deepEqual(await page.locator("#stream p").allInnerTexts(), [...paragraphs, "Next step", "Done"]);
      assert.doesNotMatch(await page.innerText("#stream"), /Thought|Read|Editing|ChatTranscript/);
    };
    await check();
    const bold = await page.locator("[data-id=k] strong").elementHandle();
    await toggle.click();
    assert.match(await page.innerText("[data-id=k]"), /Editing\s*ChatTranscript\.swift.*0:0\d/s);
    assert.equal(await page.getByText("Next step", { exact: true }).count(), 1);
    await toggle.click();
    await check();
    assert.ok(await bold.evaluate((e) => e.isConnected));
    assert.deepEqual(await page.taken("detail"), []);
  });
  on("streamed text stays visible once when it joins a mixed activity run and replays", async (page) => {
    const writing = { id: "x", kind: "text", verb: "Writing", state: "running" };
    const first = stack("k", { steps: [steps[1], writing] });
    const notice = { id: "status", kind: "notice", text: "Internal status" };
    await page.reset([first, text("x", "In", { streaming: true })]);
    await page.apply({ op: "append", id: "x", base: 2, text: " progress" });
    const check = async () => {
      assert.equal(await page.innerText("#stream"), "In progress");
      assert.equal(await page.locator("#stream p").count(), 1);
    };
    await check();
    const next = stack("k", { steps: [steps[1], note("x", "In progress"), steps[0]] });
    await page.apply({ op: "remove", id: "x" }, { op: "upsert", row: next }, { op: "upsert", row: notice });
    await check();
    await page.apply({ op: "prepend", rows: [stack("prior", { steps: [steps[2]] })], older: false });
    await check();
    page.sync("other", 0);
    await page.reset([text("other", "Other conversation")]);
    page.sync("s", 0);
    await page.apply({ op: "reset", rows: [next, notice] }, environment("dark"));
    await check();
  });
  on("a strip opens, its steps open, and Swift hears about both", async (page) => {
    await page.reset([stack("k")]);
    await page.click("[data-id=k] button[aria-expanded=false]");
    await settle(page);
    assert.match(await page.innerText("[data-id=k]"), /error: expected 0, got 4/); // failed, so it shows at once
    assert.match(await page.innerText("[data-id=k]"), /Now I run the tests/);
    await page.click("text=ChatTranscript.swift >> nth=0");
    const sent = await page.taken();
    assert.ok(sent.some((a) => a.action === "disclosure" && a.key === "k" && a.open));
    assert.ok(sent.some((a) => a.action === "disclosure" && a.key === "step:s2" && a.open));
    assert.deepEqual(
      sent.filter((a) => a.action === "detail"),
      [{ action: "detail", itemId: "s2" }],
    );
    const full = steps.map((s) =>
      s.id === "s2" ? { ...s, more: false, body: { type: "output", text: "whole file" } } : s,
    );
    await page.apply({ op: "upsert", row: stack("k", { steps: full }) });
    assert.match(await page.innerText("[data-id=k]"), /whole file/);
    await page.click("text=Edited");
    assert.match(await page.innerText("[data-id=k]"), /12 of 24 lines/);
    await page.click("text=Show All");
    assert.match(await page.innerText("[data-id=k]"), /line 19/);
    await page.click("text=Open File");
    assert.deepEqual(await page.taken("openFile"), [{ action: "openFile", path: "Sources/ChatTranscript.swift" }]);
  });
  on("what was open is open again after another chat", async (page) => {
    await page.reset([stack("k"), rows.find((r) => r.id === "c1")], { open: ["k", "step:s1", "c1"] });
    const seen = await page.innerText("#stream");
    for (const part of ["has to follow", "A.swift", "Now I run the tests"]) assert.ok(seen.includes(part), part);
  });
  on("only the newest step moves, and it comes to rest", async (page) => {
    const running = [
      ...steps.slice(0, 2),
      { id: "s7", kind: "run", verb: "Running", target: "swift test", state: "running" },
    ];
    await page.reset([stack("k", { steps: running, summary: "Running swift test", ms: 8000 })]);
    const moving = () =>
      page.evaluate(
        () =>
          new Set(
            document
              .getAnimations()
              .filter((a) => a.effect.getTiming().iterations === Infinity)
              .map((a) => a.effect.target.closest("[data-step]")?.dataset.step),
          ).size,
      );
    assert.equal(await moving(), 1);
    assert.match(await page.getAttribute("[data-id=k] button[aria-expanded]", "aria-label"), /Running\s+swift test/);
    await page.click("[data-id=k] button[aria-expanded=false]");
    await settle(page);
    assert.match(await page.innerText("[data-id=k]"), /Running\s*swift test\s*0:0[89]/);
    await page.apply(environment("light", { paused: true }));
    assert.equal(
      await page.evaluate(
        () =>
          document
            .getAnimations()
            .filter((a) => a.effect.getTiming().iterations === Infinity && a.playState === "running").length,
      ),
      0,
    );
    await page.apply(environment(), { op: "upsert", row: stack("k") });
    await page.waitForTimeout(400);
    assert.equal(await moving(), 0);
  });
  on("“Writing” leaves the strip when the text was the answer", async (page) => {
    const writing = [...steps.slice(0, 2), { id: "x", kind: "text", verb: "Writing", state: "running" }];
    await page.reset([stack("k", { steps: writing, summary: "Writing" }), text("x", "So", { streaming: true })]);
    assert.match(await page.getAttribute("[data-id=k] button[aria-expanded]", "aria-label"), /Writing/);
    const top = () => page.$eval("[data-id=x]", (e) => e.getBoundingClientRect().top);
    const was = await top();
    await page.apply(
      { op: "upsert", row: stack("k", { steps: steps.slice(0, 2), summary: "2 steps · 9s" }) },
      { op: "upsert", row: text("x", "So it is.") },
    );
    const label = await page.getAttribute("[data-id=k] button[aria-expanded]", "aria-label");
    assert.match(label, /2 steps · 9s/);
    assert.doesNotMatch(label, /Writing/);
    assert.equal(await top(), was);
  });
  on("⌘W can close an open card: Swift knows of it and closes it", async (page) => {
    await page.reset([user("a"), stack("k"), rows.find((r) => r.kind === "visual")]);
    await page.hover("[data-id=k] button");
    await page.waitForSelector("[data-radix-popper-content-wrapper]");
    assert.match(await page.innerText("[data-radix-popper-content-wrapper]"), /Thought|Ran/);
    assert.deepEqual(await page.taken("menu"), [{ action: "menu", open: true }]);
    await page.apply({ op: "closeMenu" });
    await page.waitForFunction(() => !document.querySelector("[data-radix-popper-content-wrapper]"));
    await page.mouse.move(600, 690);
    await page.waitForTimeout(200);
    await page.taken();
    await page.hover("[data-id=v1] button");
    await page.waitForSelector("text=Click to open");
    await page.click("[data-id=v1] button");
    const sent = await page.taken();
    assert.deepEqual(
      sent.filter((a) => a.action === "menu").map((a) => a.open),
      [true, false],
    );
    assert.deepEqual(
      sent.find((a) => a.action === "openPreview"),
      { action: "openPreview", file: "timings.html", title: "Open times" },
    );
  });
});

describe("decisions", { concurrency: 6 }, () => {
  on("Needs You reflows the heading and choices when a live pane narrows", async (page) => {
    const options = [
      {
        label: "我去 GitHub 处理完审批或规则并合并后再通知你",
        detail: "合并进主线后由你归档实验记录并删除工作树",
        recommended: true,
      },
      { label: "Keep the branch and worktree for another review", detail: "Do not merge or archive yet." },
      { label: "Archive only", detail: "PreserveTheCurrentWorktreeUntilFurtherNotice".repeat(2) },
    ];
    const titles = [
      "动态长局三项定向改进与同分叉对照（道具出处/检定 + 简报/NPC 边界 + Persona 引导/改写策略）",
      `Review the changes before merging ${"LongBranchNameWithoutBreaks".repeat(3)}`,
    ];
    for (const compact of [false, true]) {
      await page.setViewportSize({ width: 960, height: 900 });
      await page.apply(
        {
          op: "reset",
          rows: titles.map((title, i) => ({
            ...item,
            id: `long${i}`,
            uid: `item${i}`,
            number: 295,
            title,
            asks: [{ ...ask, prompt: "看完上述改动摘要后，这个分支你准备怎么处理？", options }],
          })),
        },
        environment("light", { compact }),
      );
      await page.waitForSelector("form header b");
      // Force layout at the original width. Remounting after resize misses WebKit's stale row heights.
      await page.locator("form").first().boundingBox();
      for (const width of [520, 480, 300, 260, 520]) {
        await page.setViewportSize({ width, height: 900 });
        const cards = await page.$$eval("form", (forms) =>
          forms.map((form) => {
            const rect = (selector, root = form) => root.querySelector(selector).getBoundingClientRect().toJSON();
            return {
              card: form.getBoundingClientRect().toJSON(),
              title: rect("header b"),
              number: rect("header small"),
              status: rect("header span"),
              prompt: rect("header ~ p"),
              badge: rect("label em"),
              choices: Array.from(form.querySelectorAll("label:has(kbd)"), (row) => ({
                row: row.getBoundingClientRect().toJSON(),
                words: rect("span", row),
              })),
              reply: rect("label:has(textarea)"),
            };
          }),
        );
        assert.equal(cards.length, titles.length);
        for (const { card, title, number, status, prompt, badge, choices, reply } of cards) {
          const at = `width=${width} compact=${compact}`;
          assert.ok(title.height > 20 && title.bottom + 4 <= prompt.top, at);
          assert.ok(title.right <= number.left || title.bottom <= number.top, at);
          assert.ok(number.left >= card.left && number.right <= status.left && status.right <= card.right, at);
          assert.equal(number.top, status.top, at);
          assert.ok(status.bottom <= prompt.top, at);
          assert.equal(choices.length, options.length);
          assert.ok(prompt.bottom <= choices[0].row.top, at);
          const { row, words } = choices[0];
          assert.ok(words.right <= badge.left || words.bottom <= badge.top, at);
          if (width <= 300) {
            assert.ok(title.bottom <= number.top && words.bottom <= badge.top, at);
            assert.ok(words.width >= badge.width, at);
          } else {
            assert.equal(title.top, status.top, at);
          }
          assert.ok(badge.right <= row.right && badge.bottom <= row.bottom, at);
          for (const [i, { row, words }] of choices.entries()) {
            assert.ok(words.bottom <= row.bottom && row.bottom <= (choices[i + 1]?.row ?? reply).top, at);
          }
        }
      }
    }
  });
  on("expanded item notes keep the title above the entry after resize", async (page) => {
    const title = "Long item title ".repeat(8);
    await page.reset(
      [
        {
          kind: "card",
          id: "note",
          name: "bot-item-note",
          title,
          number: 42,
          lines: [],
          entries: [{ number: 42, title, status: "Needs You", comment: "Ready for review" }],
        },
      ],
      { open: ["note"] },
    );
    await page.locator("[data-id=note] section").boundingBox();
    await page.setViewportSize({ width: 300, height: 800 });
    const [header, entry, comment] = await page.$$eval("[data-id=note] :is(button b, section b, section p)", (nodes) =>
      nodes.map((node) => node.getBoundingClientRect().toJSON()),
    );
    assert.ok(header.bottom <= entry.top && entry.bottom <= comment.top);
  });
  const two = {
    ...item,
    asks: [ask, { id: "b", prompt: "And who tells the team?", text: true, options: [], skippable: true }],
  };
  on("one question: a digit chooses, Return sends, own words win", async (page) => {
    await page.reset([item]);
    await page.apply({ op: "focus", id: "t1" });
    assert.equal(await page.locator("button:text('Submit')").isDisabled(), true); // nothing is chosen ahead
    await page.keyboard.press("2");
    await page.keyboard.press("Enter");
    const sent = await page.taken("answerItem");
    assert.deepEqual(sent, [{ action: "answerItem", uid: "u1", questionId: "e41", answers: [{ picks: [1] }] }]);
    await page.fill("textarea", "Tomorrow, 2 at once");
    assert.equal(await page.locator("input:checked").count(), 0);
    await page.keyboard.press("Enter");
    assert.deepEqual((await page.taken("answerItem"))[0].answers, [{ picks: [], reply: "Tomorrow, 2 at once" }]);
  });
  on("several questions: Next, Back, Skip, and one answer for all", async (page) => {
    await page.reset([two]);
    await page.click("text=Scroll fix only");
    await page.click("button:text('Next')");
    assert.match(await page.innerText("[data-id=t1]"), /2 of 2/);
    await page.click("button:text('Back')");
    assert.equal(await page.locator("input:checked").count(), 1);
    await page.click("button:text('Next')");
    await page.click("button:text('Skip')");
    assert.deepEqual((await page.taken("answerItem"))[0].answers, [{ picks: [0] }, { picks: [] }]);
  });
  on("sending locks the card, a new question starts over, the answer takes its place", async (page) => {
    await page.reset([item, text("x", "Below")]);
    await page.click("text=Scroll fix only");
    await page.apply({ op: "upsert", row: { ...item, phase: "submitting" } });
    assert.match(await page.innerText("[data-id=t1]"), /Submitting…/);
    assert.equal(await page.locator("fieldset[disabled]").count(), 1);
    await page.apply({
      op: "upsert",
      row: { ...item, questionId: "e50", note: "The question changed. Choose again." },
    });
    assert.equal(await page.locator("input:checked").count(), 0);
    assert.match(await page.innerText("[data-id=t1]"), /The question changed/);
    await page.apply({
      op: "upsert",
      row: { kind: "receipt", id: "t1", icon: "check", lead: item.title, strong: "Scroll fix only" },
    });
    await settle(page);
    assert.equal(await page.locator("form").count(), 0);
    await page.click("[data-id='activity:t1'] button[aria-expanded=false]");
    await settle(page);
    assert.match(await page.innerText("[data-id=t1]"), /Ship the scroll fix\s*Scroll fix only/);
  });
  on("a choice survives another chat", async (page) => {
    await page.reset([item]);
    await page.click("text=Wait until Monday");
    await page.raw({ session: "other", rev: 0, ops: [{ op: "reset", rows: [user("z")] }] });
    await page.raw({ session: "s", rev: 0, ops: [{ op: "reset", rows: [item] }] });
    assert.equal(await page.locator("input:checked").count(), 1);
  });
  on("own words grow the field, and a Return that ends a Chinese word sends nothing", async (page) => {
    await page.reset([item]);
    await page.focus("textarea");
    const high = () => page.$eval("textarea", (e) => e.clientHeight);
    assert.equal(await high(), 16);
    await page.fill("textarea", "一\n二\n三");
    assert.equal(await high(), 48);
    await page.evaluate(() =>
      document.activeElement.dispatchEvent(
        new KeyboardEvent("keydown", { key: "Enter", keyCode: 229, bubbles: true, cancelable: true }),
      ),
    );
    assert.equal((await page.taken("answerItem")).length, 0);
  });
  on("64 session questions page through a single submission and keep the draft across fallback", async (page) => {
    const asks = Array.from({ length: 64 }, (_, i) => ({ ...ask, id: String(i), prompt: `Pick ${i}` }));
    const row = { kind: "question", id: "many", phase: "open", asks };
    await page.reset([row]);
    await page.apply({ op: "focus", id: row.id });
    await page.keyboard.press("1");
    await page.apply({ op: "upsert", row: { ...row, phase: "host" } });
    await page.apply({ op: "upsert", row });
    assert.equal(await page.locator("input:checked").count(), 1);
    await page.apply({ op: "focus", id: row.id });
    for (let i = 0; i < 64; i++) {
      if (i) await page.keyboard.press("1");
      await page.keyboard.press("Enter");
    }
    assert.deepEqual(await page.taken("answerQuestion"), [
      { action: "answerQuestion", itemId: row.id, answers: asks.map(() => ({ picks: [0] })) },
    ]);
  });
  on("Permission and questions send only the ids Swift gave", async (page) => {
    await page.reset(rows.filter((r) => ["approval", "question"].includes(r.kind)));
    await page.click("text=Always Allow");
    assert.deepEqual(await page.taken("decide"), [{ action: "decide", itemId: "p1", optionId: "b" }]);
    await page.click("[data-id=q1] >> text=Keyboard");
    await page.click("[data-id=q1] >> text=Scroll");
    await page.click("button:text('Next')");
    await page.click("text=On the Mac");
    await page.click("button:text('Submit')");
    assert.deepEqual(await page.taken("answerQuestion"), [
      { action: "answerQuestion", itemId: "q1", answers: [{ picks: [0, 1] }, { picks: [1] }] },
    ]);
  });
  on("Workers, mail, recovery and old hosts lead back to Swift", async (page) => {
    await page.reset(rows, { open: ["activity:g1", "activity:o1"] });
    await page.click("[data-id=d1] button[aria-label='Open Worker']");
    await page.click("text=timings.md");
    await page.click("text=Focus review");
    await page.click("button:text('Steer')");
    assert.equal(await page.locator("[data-id=w2] fieldset[disabled]").count(), 1);
    await page.click("[data-id=e1] >> text=Retry");
    await page.click("[data-id=t2] >> text=Open in Orca");
    await page.hover("[data-id=m1] [data-row], [data-id=m1] >> nth=0");
    await page.click("[data-id=m1] button[aria-label=Rewind]");
    const sent = (await page.taken()).filter((a) => !["latest", "painted", "asset"].includes(a.action));
    assert.deepEqual(sent, [
      { action: "openWorker", address: "dispatch:d1" },
      { action: "openReport", dispatchId: "d1" },
      { action: "openAgent", agentId: "g1" },
      { action: "choose", itemId: "w2", choice: "send" },
      { action: "choose", itemId: "e1", choice: "retry" },
      { action: "openOrca", itemId: "t2" },
      { action: "rewind", itemId: "m1" },
    ]);
    assert.equal(await page.locator("[data-id=e1] button").count(), 1); // Retry alone, no way out to Orca
  });
  on("a short message hugs its words, a long one wraps and folds", async (page) => {
    await page.reset([user("a", "Hi"), user("b", "word ".repeat(400))]);
    const wide = (id) => page.$eval(`[data-id=${id}] > div > div`, (e) => e.getBoundingClientRect().width);
    assert.ok((await wide("a")) < 50);
    assert.equal(await wide("b"), 456);
    const high = () => page.$eval("[data-id=b]", (e) => e.getBoundingClientRect().height);
    const was = await high();
    await page.click("text=Show More");
    await settle(page);
    assert.ok((await high()) > was + 100);
    assert.deepEqual(await page.taken("disclosure"), [{ action: "disclosure", key: "user-message:b", open: true }]);
  });
});
