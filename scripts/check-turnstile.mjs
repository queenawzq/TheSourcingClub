/**
 * The sign-up's Cloudflare check (src/lib/turnstile.mjs):
 *   - starts when the form opens, so a token is normally ready at submit;
 *   - while Cloudflare's box waits for a tick, nothing is sent, however long;
 *   - never stops a sign-up by itself: whatever Cloudflare's script does, the
 *     answer is a token or the reason the check could not run. A vendor whose
 *     network cannot reach Cloudflare must still be able to create an account.
 *
 * Runs the module against a fake window and a fake Cloudflare: no network.
 */
import { mountSignUpCheck, signUpCheckStatus, takeSignUpCheck } from "../src/lib/turnstile.mjs";

let failures = 0;
function check(label, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (!ok) failures += 1;
  console.log(`${ok ? "ok  " : "FAIL"} ${label}${ok ? "" : `: got ${JSON.stringify(actual)}, expected ${JSON.stringify(expected)}`}`);
}
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

class FakeElement {
  constructor(tag) { this.tag = tag; this.children = []; this.style = {}; this.parent = null; }
  append(...nodes) {
    for (const node of nodes) { node.parent = this; this.children.push(node); this.onAppend?.(node); }
  }
  remove() { if (this.parent) this.parent.children = this.parent.children.filter((child) => child !== this); this.parent = null; }
}

/** A window whose Cloudflare script behaves as `cloudflare` says. */
function fakeWindow(cloudflare) {
  const win = { document: { head: new FakeElement("head"), body: new FakeElement("body"), createElement: (tag) => new FakeElement(tag) } };
  win.document.head.onAppend = (script) => {
    if (cloudflare === "blocked") setTimeout(() => script.onerror?.(), 5);
    else if (cloudflare === "never") { /* the script never answers */ }
    else setTimeout(() => { win.turnstile = cloudflare; script.onload?.(); }, 5);
  };
  return win;
}

/** A fake Cloudflare: `behaviour(options, box, round)` runs on render and on every reset. */
function api(behaviour) {
  const fake = {
    renders: [],
    resets: 0,
    removed: 0,
    render(box, options) {
      fake.renders.push({ box, options });
      setTimeout(() => behaviour(options, box, 0), 5);
      return "w1";
    },
    reset() {
      fake.resets += 1;
      const { box, options } = fake.renders.at(-1);
      setTimeout(() => behaviour(options, box, fake.resets), 5);
    },
    remove() { fake.removed += 1; },
  };
  return fake;
}

const key = { siteKey: "test-key" };
const opts = (win) => ({ ...key, win, loadTimeoutMs: 100 });

check("no site key: no check, nothing sent", await takeSignUpCheck({ siteKey: "" }), {});
check("no form open: goes on, says why", await takeSignUpCheck(key), { turnstile_unavailable: "not_started" });

// Cloudflare answers while the person is typing.
{
  const cf = api((options, box, round) => options.callback(`TOKEN-${round}`));
  const slot = new FakeElement("div");
  const unmount = mountSignUpCheck(slot, opts(fakeWindow(cf)));
  check("the check starts when the form opens", signUpCheckStatus(), "loading");
  await wait(30);
  check("... and a token is ready before the press", signUpCheckStatus(), "ready");
  check("... from the invisible, light, full-width, self-renewing widget",
    (({ appearance, theme, size }) => ({ appearance, theme, size, renew: cf.renders[0].options["refresh-expired"] }))(cf.renders[0].options),
    { appearance: "interaction-only", theme: "light", size: "flexible", renew: "auto" });
  const started = Date.now();
  check("a press uses it at once", await takeSignUpCheck(key), { turnstile_token: "TOKEN-0" });
  check("... with no wait", Date.now() - started < 20, true);
  check("... and the widget is reset: a token is good once", cf.resets, 1);
  check("a second press gets the next token", await takeSignUpCheck(key), { turnstile_token: "TOKEN-1" });
  check("the box never showed", cf.renders[0].box.style.display, "none");
  unmount();
  check("closing the form stops the check", [signUpCheckStatus(), cf.removed, slot.children.length], ["off", 1, 0]);
}

// Pressed before Cloudflare answered: wait briefly for it.
{
  const cf = api((options) => setTimeout(() => options.callback("LATE"), 40));
  const unmount = mountSignUpCheck(new FakeElement("div"), opts(fakeWindow(cf)));
  check("pressed early: waits for the token on its way", await takeSignUpCheck({ ...key, waitMs: 500 }), { turnstile_token: "LATE" });
  unmount();
}

// Cloudflare wants a tick.
{
  let tick;
  const cf = api((options, box, round) => {
    if (round > 0) return options.callback("NEXT");
    options["before-interactive-callback"]();
    tick = () => options.callback("TICKED");
  });
  const slot = new FakeElement("div");
  const unmount = mountSignUpCheck(slot, opts(fakeWindow(cf)));
  await wait(30);
  check("a box to tick: shown in the form's slot", [signUpCheckStatus(), cf.renders[0].box.style.display, cf.renders[0].box.parent === slot], ["interactive", "", true]);
  let answer = null;
  takeSignUpCheck({ ...key, waitMs: 20 }).then((value) => { answer = value; });
  await wait(120);
  check("... a press sends nothing until it is ticked, past the usual wait", answer, null);
  tick();
  await wait(10);
  check("... and goes on by itself once ticked", answer, { turnstile_token: "TICKED" });
  check("... and the box is hidden again", cf.renders[0].box.style.display, "none");
  unmount();
}

// The check cannot run: the sign-up still goes on, and says why.
async function cannotRun(label, win, reason, waitMs = 50) {
  const unmount = mountSignUpCheck(new FakeElement("div"), opts(win));
  await wait(30);
  check(label, await takeSignUpCheck({ ...key, waitMs }), { turnstile_unavailable: reason });
  unmount();
}
await cannotRun("script blocked: goes on, says why", fakeWindow("blocked"), "load_failed");
await cannotRun("script never loads: goes on after the wait", fakeWindow("never"), "load_failed", 200);
await cannotRun("widget fails: goes on, says why", fakeWindow(api((options) => options["error-callback"]("300030"))), "error");
await cannotRun("Cloudflare never answers: goes on after the wait", fakeWindow(api(() => {})), "timeout");
await cannotRun("browser not supported: goes on, says why", fakeWindow(api((options) => options["unsupported-callback"]())), "unsupported");

// The first load hangs (a slow network); opening the form again loads it.
{
  const flaky = fakeWindow("never");
  let unmount = mountSignUpCheck(new FakeElement("div"), opts(flaky));
  await wait(150);
  unmount();
  flaky.document.head.onAppend = (script) => setTimeout(() => { flaky.turnstile = api((options) => options.callback("AGAIN")); script.onload?.(); }, 5);
  unmount = mountSignUpCheck(new FakeElement("div"), opts(flaky));
  check("a load that timed out is tried again", await takeSignUpCheck({ ...key, waitMs: 200 }), { turnstile_token: "AGAIN" });
  unmount();
}

if (failures) {
  console.error(`\n${failures} turnstile check(s) failed`);
  process.exit(1);
}
console.log("\nturnstile: ready before the press, waits for a tick, and otherwise always lets the sign-up go on");
