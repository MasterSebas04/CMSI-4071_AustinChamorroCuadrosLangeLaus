// Tests for the website. No packages needed, only Node 20 or later:
//
//     node --test website/tests/*.test.mjs
//
// script.js runs unchanged against a small stand-in for the page (just the parts of the
// browser it uses) and a clock the tests move by hand, so the animations take no time.

import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const read = (name) => readFileSync(new URL(`../${name}`, import.meta.url), "utf8");
const exists = (name) => existsSync(fileURLToPath(new URL(`../${name}`, import.meta.url)));
const html = read("index.html").replace(/<!--[\s\S]*?-->/g, "");      // without comments
const css = read("style.css").replace(/\/\*[\s\S]*?\*\//g, "");
const script = read("script.js");

// --- the stand-in page --------------------------------------------------------------

class FakeElement {
  children = [];
  listeners = {};
  className = "";
  style = { setProperty: (name, value) => { this.style[name] = value; } };
  found = {};
  classes = new Set();
  classList = { add: (c) => this.classes.add(c), remove: (c) => this.classes.delete(c) };

  get textContent() { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  set textContent(text) { this.children = text === "" ? [] : [text]; }
  append(child) { this.children.push(child); }
  replaceChildren() { this.children = []; }
  addEventListener(type, listener) { this.listeners[type] = listener; }
  querySelector(selector) { return (this.found[selector] ??= new FakeElement()); }
  getBoundingClientRect() { return { width: this.measure?.() ?? 0 }; }
}

async function openPage({ width = 480, height = 240, reduceMotion = false, scrollHeight = 240 } = {}) {
  const page = new FakeElement();
  page.documentElement = Object.assign(new FakeElement(), { scrollHeight });
  page.createElement = () => new FakeElement();
  page.fonts = { ready: Promise.resolve() };
  page.querySelector(".wordmark").measure = () => 300;
  // Three words whose width grows with the font size, like real text
  const words = [5, 2, 4].map((perPixel) => {
    const word = new FakeElement();
    word.measure = () => perPixel * parseFloat(word.style.fontSize);
    return word;
  });
  page.querySelectorAll = () => words;

  const listeners = {};
  const window = {
    innerWidth: width, innerHeight: height, scrollY: 0,
    matchMedia: () => ({ matches: reduceMotion }),
    addEventListener: (type, listener) => (listeners[type] ??= []).push(listener),
  };

  const timers = [];
  let now = 0;
  const setTimeout = (resolve, ms) => timers.push({ at: now + ms, resolve });
  const settle = () => new Promise((resolve) => setImmediate(resolve));

  vm.runInNewContext(script, { window, document: page, setTimeout, console });
  await settle();
  return {
    window, words, page,
    letters: page.querySelector(".letters"),
    rise: () => page.documentElement.style["--rise"],
    fire: (type, event) => listeners[type].forEach((listener) => listener(event)),
    /** Let `ms` milliseconds pass. */
    async wait(ms) {
      const end = now + ms;
      for (;;) {
        const next = timers.filter((t) => t.at <= end).sort((a, b) => a.at - b.at)[0];
        if (!next) break;
        timers.splice(timers.indexOf(next), 1);
        now = next.at;
        next.resolve();
        await settle();
      }
      now = end;
    },
    demo(id) {
      const demo = page.querySelector(id);
      const text = (selector) => demo.querySelector(selector).textContent;
      return { typed: () => text(".typed"), message: () => text(".message"), ghost: () => text(".ghost"),
               parts: () => demo.querySelector(".message").children };
    },
  };
}

// --- the letters in the background -----------------------------------------------------

const row = (p, r, cols) => p.letters.children.slice(r * cols, (r + 1) * cols).map((s) => s.textContent).join("");

test("the background is a checkerboard of A and W that fills the window", async () => {
  const p = await openPage({ width: 470, height: 200 });            // 9.8 x 4.2 squares of 48px
  assert.equal(p.letters.children.length, 10 * 5);
  assert.equal(row(p, 0, 10), "AWAWAWAWAW");
  assert.equal(row(p, 1, 10), "WAWAWAWAWA");
  assert.equal(p.letters.style.gridTemplateColumns, "repeat(10, 48px)");
});

test("resizing the window fills it again", async () => {
  const p = await openPage();
  p.window.innerWidth = 96;
  p.window.innerHeight = 96;
  p.fire("resize");
  assert.equal(p.letters.children.length, 4);
});

test("letters within 120px of the mouse flip, once", async () => {
  const p = await openPage({ width: 960, height: 960 });
  const before = p.letters.children.map((s) => s.textContent);
  const mouse = { clientX: 480, clientY: 480 };
  p.fire("pointermove", mouse);

  p.letters.children.forEach((span, i) => {
    const x = (i % 20 + 0.5) * 48, y = (Math.floor(i / 20) + 0.5) * 48;
    const near = Math.hypot(x - 480, y - 480) <= 120;
    assert.equal(span.textContent !== before[i], near, `letter ${i}`);
    assert.equal(span.classes.has("glow"), near, `glow ${i}`);
  });

  const after = p.letters.children.map((s) => s.textContent);
  p.fire("pointermove", mouse);                                     // still near: no flicker
  assert.deepEqual(p.letters.children.map((s) => s.textContent), after);

  p.fire("pointermove", { clientX: 0, clientY: 0 });                // away and back: flips back
  p.fire("pointermove", mouse);
  assert.equal(p.letters.children[10 * 20 + 10].textContent, before[10 * 20 + 10]);
});

test("the glow ends with its animation", async () => {
  const p = await openPage();
  p.fire("pointermove", { clientX: 24, clientY: 24 });
  const corner = p.letters.children[0];
  assert.ok(corner.classes.has("glow"));
  corner.listeners.animationend();
  assert.ok(!corner.classes.has("glow"));
});

test("the mouse at or past the edges is fine", async () => {
  const p = await openPage();
  for (const [clientX, clientY] of [[0, 0], [480, 240], [-50, -50], [5000, 5000]]) {
    p.fire("pointermove", { clientX, clientY });
  }
  assert.equal(p.letters.children.length, 50);
});

// --- scrolling and the title ---------------------------------------------------------------

test("--rise goes from 0 to 1 as you scroll", async () => {
  const p = await openPage({ height: 200, scrollHeight: 1200 });
  assert.equal(p.rise(), 0);
  p.window.scrollY = 500;
  p.fire("scroll");
  assert.equal(p.rise(), 0.5);
  p.window.scrollY = 1300;                                          // bouncing past the end
  p.fire("scroll");
  assert.equal(p.rise(), 1);
});

test("--rise is 1 when the page doesn't scroll", async () => {
  assert.equal((await openPage()).rise(), 1);
});

test("each word under AWA is made exactly as wide as AWA", async () => {
  const p = await openPage();
  for (const word of p.words) assert.equal(word.getBoundingClientRect().width, 300);
});

// --- the two terminals ------------------------------------------------------------------------

test("Explain types a command, waits, then answers", async () => {
  const p = await openPage();
  const demo = p.demo("#explain-demo");
  await p.wait(600 + 45 * 3);
  assert.equal(demo.typed(), "nl -");                               // one letter at a time
  assert.equal(demo.message(), "");
  await p.wait(45 * 33 + 700);
  assert.equal(demo.typed(), 'nl -s "prefix_" a.txt | cut -c7-');
  assert.equal(demo.message(), "AWA: explaining...");
  await p.wait(900);
  assert.equal(demo.message(), '# Add "prefix_" to every non-blank line in "a.txt"   [model]');
});

test("Explain shows every example, warns about the dangerous one, then starts over", async () => {
  const p = await openPage();
  const demo = p.demo("#explain-demo");
  const seen = [];
  for (let time = 0; time < 40_000; time += 100) {
    await p.wait(100);
    const message = demo.message();
    if (/\[\w+\]$/.test(message) && seen.at(-1)?.message !== message) {
      seen.push({ message, danger: demo.parts().some((part) => part.className === "danger") });
    }
  }
  assert.deepEqual(seen.slice(0, 5).map((s) => s.message.match(/\[(\w+)\]$/)[1]),
                   ["model", "model", "model", "saved", "model"]);
  assert.deepEqual(seen.slice(0, 4).map((s) => s.danger), [false, false, true, false]);
  assert.match(seen[2].message, /^!! DESTRUCTIVE !! # /);
  assert.equal(seen[4].message, seen[0].message);
});

test("Autocomplete suggests in gray, then accepts", async () => {
  const p = await openPage();
  const demo = p.demo("#complete-demo");
  await p.wait(600 + 45 * 7 + 250);
  assert.deepEqual([demo.typed(), demo.ghost()], ["ls --al", "l"]);
  assert.equal(demo.message(), "# do not ignore entries starting with .");
  await p.wait(2500);
  assert.deepEqual([demo.typed(), demo.ghost(), demo.message()], ["ls --all", "", ""]);
});

test("with reduced motion, one finished example of each and nothing moves", async () => {
  const p = await openPage({ reduceMotion: true });
  const explain = p.demo("#explain-demo"), complete = p.demo("#complete-demo");
  const now = () => [explain.typed(), explain.message(), complete.typed(), complete.ghost(), complete.message()];
  const start = now();
  assert.match(start[1], /\[model\]$/);
  assert.equal(start[2] + start[3], "tar -xzvf backup.tar.gz");
  assert.equal(start[4].split("\n").length, 4);                     // one line per flag
  await p.wait(60_000);
  assert.deepEqual(now(), start);
});

// --- index.html -----------------------------------------------------------------------------------

test("index.html has everything script.js looks for", () => {
  for (const [, selector] of script.matchAll(/document\.querySelector(?:All)?\("([^" ]+)[^"]*"\)/g)) {
    const name = selector.slice(1);
    const pattern = selector[0] === "#" ? `id="${name}"` : `class="([^"]* )?${name}[ "]`;
    assert.match(html, new RegExp(pattern), selector);
  }
  for (const [id, parts] of [["explain-demo", ["typed", "message"]], ["complete-demo", ["typed", "ghost", "message"]]]) {
    const card = html.slice(html.indexOf(`id="${id}"`)).split("</article>")[0];
    for (const part of parts) assert.match(card, new RegExp(`class="${part}"`), `${id} ${part}`);
  }
});

test("every file the page uses exists", () => {
  const fromHtml = [...html.matchAll(/(?:href|src)="([^"#]+)"/g)].map((m) => m[1]);
  const fromCss = [...css.matchAll(/url\(["']?([^"')]+)["']?\)/g)].map((m) => m[1]);
  const local = [...fromHtml, ...fromCss].filter((path) => !/^(https?|data):/.test(path));
  assert.ok(local.includes("style.css") && local.includes("script.js"));
  for (const path of local) assert.ok(exists(path), path);
});

test("links to other sites use https, and new tabs can't control this one", () => {
  assert.doesNotMatch(html, /(href|src)="http:/);
  for (const [tag] of html.matchAll(/<a [^>]*target="_blank"[^>]*>/g)) assert.match(tag, /noopener/);
});

test("ids are unique and the terminals are described for screen readers", () => {
  const ids = [...html.matchAll(/ id="([^"]+)"/g)].map((m) => m[1]);
  assert.equal(new Set(ids).size, ids.length);
  for (const [tag] of html.matchAll(/<[^>]*role="img"[^>]*>/g)) assert.match(tag, /aria-label="[^"]+"/);
  assert.match(html, /<html lang="en">/);
});
