// A page main.js can actually run against, under Node, with no browser.
//
// WHY THIS EXISTS. main.js was the one module with no behavioural coverage, on the
// grounds that "what is left here is event handlers and assignment, which is the
// part only a real browser can exercise". Two shipped defects lived in exactly that
// gap: a failure path that overwrote the container holding the element every later
// read paints into, so one transient read failure reported every later SUCCESS as a
// failure forever; and a route that sent somebody holding an invitation link
// straight past the only screen that can redeem it.
//
// THE ONE PROPERTY THAT MAKES THIS STUB WORTH ANYTHING IS CONTAINMENT. A Map of
// id -> element would not have caught either defect: the bug is that writing
// innerHTML on a container DETACHES the elements inside it, and a flat map has no
// inside. So the nesting is parsed out of the shipped index.html and honoured --
// setting innerHTML on an element removes every id declared within it from the
// document, exactly as a browser would. The parse is self-checked by the tests that
// use it, so a stub that quietly stopped modelling nesting fails loudly rather than
// making its callers pass for the wrong reason.
//
// This file is NOT named *.test.mjs, so the glob the suite runs with does not try
// to execute it.

import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

export const INDEX_HTML = readFileSync(
  fileURLToPath(new URL("../../web/console/index.html", import.meta.url)),
  "utf8",
);

// Elements that never have children, so they never open a scope.
const VOID_TAGS = new Set([
  "area", "base", "br", "col", "embed", "hr", "img", "input",
  "link", "meta", "param", "source", "track", "wbr",
]);

// id -> Set of ids declared anywhere inside that element.
export function parseContainment(rawHtml) {
  // Comments are blanked rather than removed so nothing inside one is read as a tag.
  const html = rawHtml.replace(/<!--[\s\S]*?-->/g, "");
  // Attribute values are matched as whole quoted strings, so a ">" inside one
  // cannot end the tag early.
  const tag = /<(\/?)([a-zA-Z][a-zA-Z0-9-]*)((?:"[^"]*"|'[^']*'|[^>"'])*?)(\/?)>/g;
  const open = [];
  const contains = new Map();
  let m;
  while ((m = tag.exec(html)) !== null) {
    const [, closing, name, attrs, selfClose] = m;
    const lower = name.toLowerCase();
    if (closing) {
      for (let i = open.length - 1; i >= 0; i--) {
        if (open[i].name === lower) {
          open.length = i;
          break;
        }
      }
      continue;
    }
    const idMatch = /\bid="([^"]*)"/.exec(attrs);
    const id = idMatch ? idMatch[1] : null;
    if (id) {
      for (const ancestor of open) {
        if (!ancestor.id) continue;
        if (!contains.has(ancestor.id)) contains.set(ancestor.id, new Set());
        contains.get(ancestor.id).add(id);
      }
    }
    if (VOID_TAGS.has(lower) || selfClose === "/") continue;
    open.push({ name: lower, id });
  }
  return contains;
}

export function allIds(rawHtml) {
  return [...rawHtml.replace(/<!--[\s\S]*?-->/g, "").matchAll(/\bid="([^"]+)"/g)].map((m) => m[1]);
}

class StubElement {
  constructor(id, page) {
    this.id = id;
    this._page = page;
    this._innerHTML = "";
    this.textContent = "";
    this.value = "";
    this.hidden = false;
    this.disabled = false;
    this.returnValue = "";
    this.dataset = {};
    this.listeners = new Map();
  }

  get innerHTML() {
    return this._innerHTML;
  }

  // THE WHOLE POINT OF THE STUB. Replacing a container's markup destroys whatever
  // was inside it, ids included.
  set innerHTML(value) {
    this._innerHTML = String(value);
    this._page.detachChildrenOf(this.id);
  }

  addEventListener(type, fn) {
    if (!this.listeners.has(type)) this.listeners.set(type, []);
    this.listeners.get(type).push(fn);
  }

  removeEventListener(type, fn) {
    const list = this.listeners.get(type) ?? [];
    const at = list.indexOf(fn);
    if (at >= 0) list.splice(at, 1);
  }

  // Nothing in these tests renders a real Organisation picker, so this is honestly
  // empty rather than pretending to parse the markup back out.
  querySelectorAll() {
    return [];
  }

  // A NATIVE <dialog> ALWAYS CLOSES, AND THIS ONE DID NOT. showModal used to set a
  // flag and stop, so confirmWrite's promise never settled and every confirmed write
  // hung forever under test -- which is exactly why no boot test could reach a
  // REFUSED confirmation, and why a defect on that path shipped: the notice a
  // cancelled confirmation wiped was invisible to the suite.
  //
  // The close is deferred so the caller has returned first, and the returnValue comes
  // from page.confirmAnswer, which defaults to "" -- an empty returnValue is what
  // Escape leaves behind, and confirmWrite reads it as a refusal. A test that wants
  // the write to go through sets page.confirmAnswer = "confirm".
  showModal() {
    this._shown = true;
    setImmediate(() => {
      this.returnValue = this._page.confirmAnswer;
      for (const fn of [...(this.listeners.get("close") ?? [])]) {
        fn({ currentTarget: this, target: this });
      }
    });
  }
}

export function makePage({ search = "", href = "https://myclick.camera/console", client } = {}) {
  const contains = parseContainment(INDEX_HTML);
  const live = new Map();
  const historyCalls = [];

  const page = {
    contains,
    live,
    historyCalls,
    // What the next confirmation dialog closes with. "" is Escape, which is a
    // refusal; "confirm" is the confirming button. Refusal is the default because it
    // is the path that writes nothing, so a test that forgets to set it cannot
    // accidentally issue an RPC.
    confirmAnswer: "",
    detachChildrenOf(id) {
      for (const child of contains.get(id) ?? []) live.delete(child);
    },
    get(id) {
      return live.get(id) ?? null;
    },
    // Present in the page but detached from the document: what a browser leaves
    // behind after a container is overwritten.
    detached(id) {
      return live.has(id) === false;
    },
    fire(id, type, event = {}) {
      const node = live.get(id);
      if (!node) throw new Error(`cannot fire ${type} on detached element ${id}`);
      const handlers = [...(node.listeners.get(type) ?? [])];
      if (handlers.length === 0) throw new Error(`no ${type} handler on ${id}`);
      return Promise.all(handlers.map((fn) => fn({ currentTarget: node, target: node, ...event })));
    },
  };

  for (const id of allIds(INDEX_HTML)) live.set(id, new StubElement(id, page));

  page.document = { getElementById: (id) => live.get(id) ?? null };
  page.window = {
    supabase: { createClient: () => client },
    location: { search, href, pathname: "/console", hash: "" },
    history: {
      replaceState(state, title, url) {
        historyCalls.push(url);
      },
    },
  };
  return page;
}

// A supabase client that answers exactly what a test tells it to. `rpc` receives
// (name, args) and returns the { data, error } envelope api.js unwraps.
export function makeClient({ session = null, rpc }) {
  const calls = [];
  return {
    calls,
    auth: {
      getSession: async () => ({ data: { session }, error: null }),
      signOut: async () => ({ error: null }),
      verifyOtp: async () => ({ data: { session }, error: null }),
    },
    rpc: async (name, args) => {
      calls.push(name);
      return rpc(name, args);
    },
  };
}

export const OK = (data) => ({ data, error: null });
export const BOOM = (message) => ({ data: null, error: { message, code: null } });

// Drain the work main.js kicks off.
//
// IT DRAINS TIMERS AS WELL AS THE CHECK PHASE, and it has to. This was forty
// setImmediate turns on the grounds that "everything in it is promises with no
// timers", and that stopped being true when the licence panel started SCHEDULING its
// commit (A34: nothing a press sets off runs inside the press). setTimeout(0) is
// clamped to a millisecond and the check phase runs many times inside one, so forty
// setImmediate turns can spin straight past a pending commit -- which does not fail
// the test that pressed, it lands the write during the NEXT test's drain and fails
// that one instead, naming an act it never performed. Both phases, every turn.
// The REAL setTimeout, taken once at load. One case in main-hint-tap.test.mjs
// replaces globalThis.setTimeout to catch the transient's own timer, and a drain
// built on the replaced one would never resolve.
const realSetTimeout = globalThis.setTimeout;

export async function flush(turns = 40) {
  for (let i = 0; i < turns; i += 1) {
    await new Promise((resolve) => setImmediate(resolve));
    // A timer turn every eighth pass rather than every pass: a clamped millisecond
    // each is 40ms of wall clock per drain otherwise, on a suite that runs hundreds.
    if (i % 8 === 0) await new Promise((resolve) => realSetTimeout(resolve, 0));
  }
}

// Install the globals main.js reads at module evaluation, then import it. It can
// only be imported ONCE per process, so each test file that needs a differently
// routed page is its own file.
export async function bootMain(page) {
  globalThis.window = page.window;
  globalThis.document = page.document;
  await import("../../web/console/main.js");
  await flush();
}
