// Fill the background with AWAWAWA. Letters near the mouse switch (A <-> W).

const letters = document.querySelector(".letters");
const CELL = 48;      // width and height of each letter's square, in pixels
const RADIUS = 120;   // letters whose center is within this many pixels of the mouse switch

let cols = 0;
let rows = 0;
let near = new Set();   // letters inside the radius right now (by position in the grid)

function fill() {
  cols = Math.ceil(window.innerWidth / CELL);
  rows = Math.ceil(window.innerHeight / CELL);
  letters.style.gridTemplateColumns = `repeat(${cols}, ${CELL}px)`;
  letters.style.gridAutoRows = `${CELL}px`;

  letters.replaceChildren();          // start over (the window may have been resized)
  for (let row = 0; row < rows; row++) {
    for (let col = 0; col < cols; col++) {
      const span = document.createElement("span");
      span.textContent = (row + col) % 2 === 0 ? "A" : "W";
      letters.append(span);
    }
  }
  near = new Set();
}

function flip(span) {
  span.textContent = span.textContent === "A" ? "W" : "A";
  span.classList.add("glow");
  span.addEventListener("animationend", () => span.classList.remove("glow"), { once: true });
}

window.addEventListener("pointermove", (event) => {
  // Only check the squares around the mouse, not the whole grid
  const reach = Math.ceil(RADIUS / CELL);
  const mouseCol = Math.floor(event.clientX / CELL);
  const mouseRow = Math.floor(event.clientY / CELL);

  const nowNear = new Set();
  for (let row = mouseRow - reach; row <= mouseRow + reach; row++) {
    for (let col = mouseCol - reach; col <= mouseCol + reach; col++) {
      if (row < 0 || row >= rows || col < 0 || col >= cols) continue;
      const dx = (col + 0.5) * CELL - event.clientX;   // from the mouse to the letter's center
      const dy = (row + 0.5) * CELL - event.clientY;
      if (dx * dx + dy * dy <= RADIUS * RADIUS) nowNear.add(row * cols + col);
    }
  }

  // Switch only the letters that just came within reach, so they don't flicker while you move
  for (const i of nowNear) {
    if (!near.has(i)) flip(letters.children[i]);
  }
  near = nowNear;
});

fill();
window.addEventListener("resize", fill);


// Raise the light bulb as you scroll. --rise goes from 0 (top of the page) to 1 (scrolled to the end).

function raiseBulb() {
  const scrollable = document.documentElement.scrollHeight - window.innerHeight;
  const rise = scrollable > 0 ? Math.min(window.scrollY / scrollable, 1) : 1;
  document.documentElement.style.setProperty("--rise", rise);
  // document.documentElement.classList.toggle("lit", rise > 0.9);   // bulb only: dark text once it's up
}

raiseBulb();
window.addEventListener("scroll", raiseBulb, { passive: true });
window.addEventListener("resize", raiseBulb);


// Size each word of Autocomplete / Without / Amnesia so it's exactly as wide as AWA.

const wordmark = document.querySelector(".wordmark");
const words = document.querySelectorAll(".expansion span");

function fitWords() {
  const target = wordmark.getBoundingClientRect().width;
  for (const word of words) {
    word.style.fontSize = "100px";                          // measure the word at a known size...
    const width = word.getBoundingClientRect().width;
    word.style.fontSize = `${(100 * target) / width}px`;    // ...then scale it to AWA's width
  }
}

document.fonts.ready.then(fitWords);   // wait for Inter Tight to load, or the sizes come out wrong
window.addEventListener("resize", fitWords);


// "See it work": two terminals that play out what AWA does.

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

async function typeInto(element, text) {
  for (const char of text) {
    element.textContent += char;
    await sleep(45);
  }
}


// 01 Explain: like pressing Ctrl-X e. The answers are real ones from our fine-tuned
// model (qwen2.5-coder-1.5b) on NL2Bash test commands.

const SCENES = [
  { command: 'nl -s "prefix_" a.txt | cut -c7-',
    answer: 'Add "prefix_" to every non-blank line in "a.txt"', from: "model" },
  { command: "diff -y file1 file2",
    answer: "Display differences between file1 and file2 side-by-side.", from: "model" },
  { command: "chmod -R 777 ../tools",
    answer: 'Recursively set all permissions under "../tools" to 777', from: "model", danger: true },
  { command: 'nl -s "prefix_" a.txt | cut -c7-',        // asked again: answered from memory
    answer: 'Add "prefix_" to every non-blank line in "a.txt"', from: "saved" },
];

const explainDemo = document.querySelector("#explain-demo");
const typed = explainDemo.querySelector(".typed");
const message = explainDemo.querySelector(".message");

// Show an answer the way the plugin prints it: "!! DESTRUCTIVE !! # explanation   [model]"
function showAnswer(scene) {
  message.replaceChildren();
  if (scene.danger) {
    const warning = document.createElement("span");
    warning.className = "danger";
    warning.textContent = "!! DESTRUCTIVE !! ";
    message.append(warning);
  }
  message.append(`# ${scene.answer}   `);
  const from = document.createElement("span");
  from.className = "from";
  from.textContent = `[${scene.from}]`;
  message.append(from);
}

async function playDemo() {
  for (let i = 0; ; i = (i + 1) % SCENES.length) {
    const scene = SCENES[i];
    typed.textContent = "";
    message.textContent = "";
    await sleep(600);
    await typeInto(typed, scene.command);                // type the command...
    await sleep(700);                                    // ...then "press" Ctrl-X e
    message.textContent = "AWA: explaining...";
    await sleep(scene.from === "saved" ? 150 : 900);     // saved answers come back right away
    showAnswer(scene);
    await sleep(3000);
  }
}


// 02 Autocomplete: like typing with async-ghost. The gray part is the suggestion (a flag from
// the man page, or a past command from your history), and the "# ..." lines are the man page's
// description of each flag, cut to the first sentence the way the plugin does.

const SUGGESTIONS = [
  { typed: "ls --al", ghost: "l",                            // from the ls man page
    notes: ["do not ignore entries starting with ."] },
  { typed: "tar -x", ghost: "zvf backup.tar.gz",             // from history, each flag explained
    notes: ["-x: Extract files from an archive",
            "-z: Filter the archive through gzip(1).",
            "-v: Verbosely list files processed",
            "-f: Use archive file or device ARCHIVE"] },
  { typed: "du -s", ghost: "h ~/Downloads",                  // from history
    notes: ["-s: display only a total for each argument",
            "-h: print sizes in human readable format (e.g., 1K 234M 2G)"] },
];

const completeDemo = document.querySelector("#complete-demo");
const completeTyped = completeDemo.querySelector(".typed");
const ghost = completeDemo.querySelector(".ghost");
const notes = completeDemo.querySelector(".message");

function showSuggestion(scene) {
  ghost.textContent = scene.ghost;
  notes.textContent = scene.notes.map((note) => `# ${note}`).join("\n");
}

async function playAutocomplete() {
  for (let i = 0; ; i = (i + 1) % SUGGESTIONS.length) {
    const scene = SUGGESTIONS[i];
    completeTyped.textContent = "";
    ghost.textContent = "";
    notes.textContent = "";
    await sleep(600);
    await typeInto(completeTyped, scene.typed);          // type the start of a command...
    await sleep(250);
    showSuggestion(scene);                               // ...the suggestion appears in gray
    await sleep(2500);
    completeTyped.textContent += scene.ghost;            // "press" the Right arrow: accepted
    ghost.textContent = "";
    notes.textContent = "";
    await sleep(1800);
  }
}


if (reduceMotion) {                                      // no animation: one example of each
  typed.textContent = SCENES[0].command;
  showAnswer(SCENES[0]);
  completeTyped.textContent = SUGGESTIONS[1].typed;
  showSuggestion(SUGGESTIONS[1]);
} else {
  playDemo();
  playAutocomplete();
}
