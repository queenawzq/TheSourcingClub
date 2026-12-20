/**
 * Cloudflare Turnstile, for creating an account and nothing else.
 *
 * The check starts when the sign-up form opens (`mountSignUpCheck`, from
 * TurnstileSlot), so its token is normally ready before Create account is
 * pressed and nobody waits at submit. `takeSignUpCheck()` then answers with
 * the fields the sign-up sends in its user metadata, where the database's
 * `hook_before_user_created` reads them
 * (supabase/migrations/20261220310000_signup_security_check.sql):
 *
 *   { turnstile_token }        Cloudflare gave a token; the hook verifies it.
 *   { turnstile_unavailable }  the check could not run here: the script did not
 *                              load, Cloudflare did not answer in time, or the
 *                              widget failed. The hook lets the sign-up
 *                              through and staff see a flag on the company.
 *   {}                         no site key in this build: no check at all.
 *
 * A token lasts five minutes and is good once: each one is used for one
 * submit, then the widget is reset for the next. Cloudflare renews a token
 * that expires while the form is open (`refresh-expired: auto`).
 *
 * The widget is invisible unless Cloudflare wants the person to tick a box;
 * the box then shows in the slot, just above the submit button. While it
 * waits for the tick, status is "interactive" and the form sends nothing: the
 * sign-up goes on by itself once the box is ticked.
 */

const SCRIPT_URL = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";
const LOAD_TIMEOUT_MS = 10000;
// At submit, how long to wait for a token still on its way before going on
// without one. A box waiting for a tick is waited for as long as it shows.
const SUBMIT_WAIT_MS = 8000;

const env = typeof import.meta !== "undefined" ? import.meta.env ?? {} : {};
export const turnstileSiteKey = String(env.VITE_TURNSTILE_SITE_KEY ?? "").trim();

// ---------------------------------------------------------------------------
// The script: one load at a time per window. A load that failed or timed out
// is forgotten, so the next attempt tries again: the network may be back.
// ---------------------------------------------------------------------------
const loads = new WeakMap();
function loadTurnstile(win, timeoutMs) {
  if (win.turnstile) return Promise.resolve(win.turnstile);
  let load = loads.get(win);
  if (!load) {
    const script = win.document.createElement("script");
    load = {
      script,
      promise: new Promise((resolve, reject) => {
        script.src = SCRIPT_URL;
        script.async = true;
        script.onload = () => (win.turnstile ? resolve(win.turnstile) : reject(new Error("turnstile missing")));
        script.onerror = () => reject(new Error("turnstile did not load"));
      }),
    };
    loads.set(win, load);
    win.document.head.append(script);
  }
  const forget = () => {
    if (loads.get(win) === load) {
      loads.delete(win);
      load.script.remove?.();
    }
  };
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => { forget(); reject(new Error("turnstile load timed out")); }, timeoutMs);
    load.promise.then(
      (loaded) => { clearTimeout(timer); resolve(loaded); },
      (error) => { clearTimeout(timer); forget(); reject(error); },
    );
  });
}

// ---------------------------------------------------------------------------
// The widget's state, which the form reads.
//   off          no site key, or no form open
//   loading      the script or Cloudflare's answer is on its way
//   ready        a token is waiting to be used
//   interactive  Cloudflare shows its box and waits for a tick
//   unavailable  the check cannot run here (`reason` says why)
// ---------------------------------------------------------------------------
let current = { status: "off", token: null, reason: null };
const listeners = new Set();
function set(next) {
  current = { ...current, ...next };
  for (const listener of [...listeners]) listener(current);
}
export function signUpCheckStatus() {
  return current.status;
}
export function onSignUpCheckChange(listener) {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

let mounted = null;

/**
 * Start the check in `element` (the form's slot). Returns the cleanup. With
 * no site key it does nothing.
 */
export function mountSignUpCheck(element, {
  win = globalThis.window,
  siteKey = turnstileSiteKey,
  loadTimeoutMs = LOAD_TIMEOUT_MS,
} = {}) {
  if (!siteKey || !win || !element) return () => {};
  const mine = { api: null, widget: null, gone: false };
  mounted = mine;
  set({ status: "loading", token: null, reason: null });

  // Hidden until Cloudflare asks for a tick: the check itself runs unseen.
  const box = win.document.createElement("div");
  box.style.display = "none";
  element.append(box);

  const showBox = (shown) => { box.style.display = shown ? "" : "none"; };
  // A widget's late callback after its form closed must not speak for the next form.
  const live = (fn) => (...args) => (mine.gone || mounted !== mine ? undefined : fn(...args));

  loadTurnstile(win, loadTimeoutMs).then((api) => {
    if (mine.gone) return;
    mine.api = api;
    try {
      mine.widget = api.render(box, {
        sitekey: siteKey,
        theme: "light",
        size: "flexible",
        appearance: "interaction-only",
        "refresh-expired": "auto",
        // The token is read here, not from a hidden field in the form.
        "response-field": false,
        callback: live((token) => {
          showBox(false);
          set(token ? { status: "ready", token } : { status: "unavailable", token: null, reason: "error" });
        }),
        "error-callback": (...args) => {
          live(() => {
            showBox(false);
            set({ status: "unavailable", token: null, reason: "error" });
          })(...args);
          return true;
        },
        "expired-callback": live(() => set({ status: "loading", token: null })),
        "timeout-callback": live(() => {
          // The box was left unticked too long: Cloudflare starts again.
          set({ status: "loading", token: null });
          try { api.reset(mine.widget); } catch { /* gone */ }
        }),
        "unsupported-callback": live(() => set({ status: "unavailable", token: null, reason: "unsupported" })),
        "before-interactive-callback": live(() => {
          showBox(true);
          set({ status: "interactive", token: null });
        }),
      });
    } catch {
      set({ status: "unavailable", token: null, reason: "error" });
    }
  }, () => {
    if (!mine.gone) set({ status: "unavailable", token: null, reason: "load_failed" });
  });

  return () => {
    mine.gone = true;
    try { if (mine.widget !== null) mine.api?.remove(mine.widget); } catch { /* already gone */ }
    box.remove();
    if (mounted === mine) {
      mounted = null;
      set({ status: "off", token: null, reason: null });
    }
  };
}

/** Wait until the status is no longer `loading`, or `ms` passes. */
function settled(ms) {
  if (current.status !== "loading") return Promise.resolve(current);
  return new Promise((resolve) => {
    let stop = () => {};
    const timer = setTimeout(() => { stop(); resolve(current); }, ms);
    stop = onSignUpCheckChange((state) => {
      if (state.status === "loading") return;
      clearTimeout(timer);
      stop();
      resolve(state);
    });
  });
}

/** Wait while Cloudflare's box waits for a tick. */
function ticked() {
  if (current.status !== "interactive") return Promise.resolve(current);
  return new Promise((resolve) => {
    const stop = onSignUpCheckChange((state) => {
      if (state.status === "interactive") return;
      stop();
      resolve(state);
    });
  });
}

/**
 * The fields for one sign-up. Never throws and never refuses by itself:
 * whatever happens, the answer is something the sign-up can send.
 */
export async function takeSignUpCheck({ siteKey = turnstileSiteKey, waitMs = SUBMIT_WAIT_MS } = {}) {
  if (!siteKey) return {};
  if (!mounted) return { turnstile_unavailable: "not_started" };

  let state = await settled(waitMs);
  while (state.status === "interactive") {
    state = await ticked();
    if (state.status === "loading") state = await settled(waitMs);
  }
  const used = mounted;

  if (state.status === "ready" && state.token) {
    const token = state.token;
    // Good once: start the next one now, for a second press.
    set({ status: "loading", token: null });
    try { used?.api?.reset(used.widget); } catch { /* gone */ }
    return { turnstile_token: token };
  }
  if (state.status === "unavailable") return { turnstile_unavailable: state.reason ?? "error" };
  if (state.status === "off") return { turnstile_unavailable: "not_started" };
  return { turnstile_unavailable: "timeout" };
}
