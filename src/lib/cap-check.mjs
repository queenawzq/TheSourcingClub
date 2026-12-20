/**
 * The sign-up check (Cap), browser side.
 *
 * Everything Cap needs is served from our own domain: the widget is bundled
 * from npm, and its two WebAssembly solvers and its fallback decompressor are
 * bundled assets (never jsDelivr, which is blocked in parts of China).
 *
 * The check starts when a sign-up form opens and solves in the background,
 * invisibly; Create account takes its token (waiting for it if needed) and the
 * token goes in the sign-up's metadata. Auth's "Before user created" hook
 * accepts each token once. A form that's still open after a submit starts
 * the next check at once, for a retry.
 *
 * If the check can't produce a token (not set up on this server, or it
 * failed), Create account sends none: the hook then refuses the sign-up while
 * it is on, and while it is off nothing changes.
 */

import capWasmUrl from "@cap.js/wasm/browser/cap_wasm_bg.wasm?url";
import hashwxUrl from "@cap.js/wasm/browser/hashwx.wasm?url";
import pakoUrl from "pako/dist/pako_inflate.min.js?url";

export const CAP_ENDPOINT = "/api/cap/";
const TOKEN_FRESH_MS = 15 * 60 * 1000; // the server keeps a token for 20

/** Cap asks `<endpoint>challenge` and `<endpoint>redeem`; ours are two routes. */
export const capRoute = (url) => String(url).replace(/\/api\/cap\/(challenge|redeem)\b/, "/api/cap-$1");

export function configureCapPage(win) {
  win.CAP_CUSTOM_WASM_URL = new URL(capWasmUrl, win.location.href).href;
  win.CAP_CUSTOM_HASHWX_URL = new URL(hashwxUrl, win.location.href).href;
  win.CAP_PAKO_URL = new URL(pakoUrl, win.location.href).href;
  win.CAP_CUSTOM_FETCH = (url, init) => win.fetch(capRoute(url), init);
  win.CAP_SILENT = true;
}

let widgetLoad = null;
function loadCap(win) {
  configureCapPage(win);
  widgetLoad ??= import("cap-widget").then((module) => module.default ?? win.Cap);
  return widgetLoad;
}

/**
 * One check at a time. `loader` and `now` are for scripts/check-cap.mjs.
 */
export function createSignUpCheck({ win = globalThis.window, loader = loadCap, now = () => Date.now() } = {}) {
  let mounted = 0;
  let run = null;

  const stop = (current) => {
    if (!current) return;
    current.stopped = true;
    try { current.cap?.widget?.remove(); } catch {}
  };

  const start = () => {
    const current = { stopped: false, cap: null, startedAt: now(), token: null };
    current.answer = Promise.resolve()
      .then(() => loader(win))
      .then((Cap) => {
        if (current.stopped) return null;
        current.cap = new Cap({ apiEndpoint: CAP_ENDPOINT, action: "signup" });
        return current.cap.solve();
      })
      .then((result) => (result?.success && result.token ? result.token : null))
      .catch(() => null)
      .then((token) => {
        current.token = token;
        current.solvedAt = now();
        return token;
      });
    run = current;
    return current;
  };

  return {
    /** A sign-up form opened. Returns its cleanup. */
    mount() {
      mounted += 1;
      if (!run) start();
      return () => {
        mounted -= 1;
        if (mounted === 0) {
          stop(run);
          run = null;
        }
      };
    },

    /**
     * The token for this submit, or null. Waits for a check still solving, up
     * to `waitMs`. Single use: the next submit gets a new check.
     */
    async take({ waitMs = 30_000 } = {}) {
      let current = run ?? start();
      // A check that finished without a token (the server was unreachable)
      // is not waited on again: a new one is solved, so the press after the
      // server comes back works.
      const failed = current.solvedAt !== undefined && !current.token;
      const old = current.solvedAt !== undefined && now() - current.startedAt > TOKEN_FRESH_MS;
      if (failed || old) {
        stop(current);
        current = start();
      }
      let timer;
      const token = await Promise.race([
        current.answer,
        new Promise((resolve) => { timer = setTimeout(() => resolve(null), waitMs); }),
      ]);
      clearTimeout(timer);
      stop(current);
      run = null;
      if (mounted > 0) start();
      return token;
    },

    status: () => (run ? (run.solvedAt ? (run.token ? "ready" : "failed") : "solving") : "off"),
  };
}

export const signUpCheck = createSignUpCheck();
