#!/usr/bin/env node
/**
 * The sign-up check (Cap), without a browser or a database.
 *
 *   Browser side (src/lib/cap-check.mjs), against a fake Cap:
 *     - the check starts when the form opens and is ready before the press;
 *     - a press before it is ready waits for it;
 *     - a check that fails gives no token, so nothing is sent;
 *     - a token is used once, and the next check starts at once for a retry;
 *     - closing the form stops the check;
 *     - Cap's two routes reach api/cap-challenge and api/cap-redeem.
 *
 *   Server side (api/_cap.js), with capjs-core itself and a fake store:
 *     - a right answer gives a token whose SHA-256 is what the hook looks up;
 *     - the same answer again is refused (already_redeemed);
 *     - a wrong answer, another scope, and an answer without the real-browser
 *       check are refused;
 *     - without WebAssembly the challenge is SHA-256 work, otherwise HashWX;
 *     - no CAP_SECRET (or a short one) means the check is off.
 *
 * Runs in the build.
 */
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { generateChallenge } from "capjs-core";

// cap-check.mjs imports three asset URLs through Vite; give node stand-ins.
const { register } = await import("node:module");
register(
  "data:text/javascript," +
    encodeURIComponent(`
      export async function resolve(spec, ctx, next) {
        if (spec.endsWith("?url")) return { url: "data:text/javascript,export default '/assets/" + spec.split("/").pop().replace("?url", "") + "'", shortCircuit: true };
        return next(spec, ctx);
      }`),
);
const { createSignUpCheck, capRoute } = await import("../src/lib/cap-check.mjs");
const cap = await import("../api/_cap.js");

let failures = 0;
const check = async (name, fn) => {
  try {
    await fn();
    console.log(`  ✓ ${name}`);
  } catch (error) {
    failures += 1;
    console.log(`  ✗ ${name}\n      ${error.message}`);
  }
};
const tick = () => new Promise((resolve) => setTimeout(resolve, 0));

/** A fake Cap: each new one solves when the test says so. */
function fakeCap() {
  const made = [];
  class Cap {
    constructor(config) {
      this.config = config;
      this.removed = false;
      this.widget = { remove: () => { this.removed = true; } };
      this.answer = new Promise((resolve) => { this.settle = resolve; });
      made.push(this);
    }
    solve() { return this.answer; }
  }
  return { made, loader: async () => Cap };
}

console.log("sign-up check, browser side");

await check("the check starts when the form opens, and the token is ready before the press", async () => {
  const { made, loader } = fakeCap();
  const signUp = createSignUpCheck({ loader });
  const close = signUp.mount();
  await tick(); await tick();
  assert.equal(made.length, 1, "one check started on open");
  assert.equal(made[0].config.action, "signup");
  made[0].settle({ success: true, token: "T1" });
  await tick(); await tick();
  assert.equal(signUp.status(), "ready");
  assert.equal(await signUp.take(), "T1");
  close();
});

await check("a press before it is ready waits for it", async () => {
  const { made, loader } = fakeCap();
  const signUp = createSignUpCheck({ loader });
  const close = signUp.mount();
  const taken = signUp.take({ waitMs: 5000 });
  await tick(); await tick();
  made[0].settle({ success: true, token: "LATE" });
  assert.equal(await taken, "LATE");
  close();
});

await check("a check that fails gives no token", async () => {
  const { made, loader } = fakeCap();
  const signUp = createSignUpCheck({ loader });
  const close = signUp.mount();
  await tick(); await tick();
  made[0].settle(Promise.reject(Object.assign(new Error("network"), { code: "network_error" })));
  assert.equal(await signUp.take(), null);
  close();
});

await check("after a failed check, the next press solves a new one (the server came back)", async () => {
  const { made, loader } = fakeCap();
  const signUp = createSignUpCheck({ loader });
  const close = signUp.mount();
  await tick(); await tick();
  made[0].settle({ success: false });
  assert.equal(await signUp.take(), null, "first press: refused");
  await tick(); await tick();
  assert.equal(made.length, 2, "a new check started at once");
  made[1].settle({ success: false });
  await tick(); await tick();
  assert.equal(signUp.status(), "failed", "it failed too: the server was still down");
  const second = signUp.take({ waitMs: 5000 });
  await tick(); await tick();
  assert.equal(made.length, 3, "the failed one is not reused: a third check is solved");
  made[2].settle({ success: true, token: "BACK" });
  assert.equal(await second, "BACK", "second press works once the server is back");
  close();
});

await check("the prototypes and the shared AuthScreen never load the check", async () => {
  const { readFileSync, readdirSync, statSync } = await import("node:fs");
  const { join } = await import("node:path");
  const root = new URL("../src/", import.meta.url).pathname;
  const files = (dir) => readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    return statSync(path).isDirectory() ? files(path) : /\.(jsx?|mjs)$/.test(name) ? [path] : [];
  });
  const offenders = ["prototype", "factory-prototype", "admin-prototype", "shared"]
    .flatMap((dir) => files(join(root, dir)))
    .filter((path) => /cap-check|cap-widget|capjs/.test(readFileSync(path, "utf8")));
  assert.deepEqual(offenders.map((path) => path.slice(root.length)), []);
});

await check("a check that never answers gives no token after the wait", async () => {
  const { loader } = fakeCap();
  const signUp = createSignUpCheck({ loader });
  const close = signUp.mount();
  assert.equal(await signUp.take({ waitMs: 20 }), null);
  close();
});

await check("a widget that can't load gives no token", async () => {
  const signUp = createSignUpCheck({ loader: async () => { throw new Error("blocked"); } });
  const close = signUp.mount();
  assert.equal(await signUp.take(), null);
  close();
});

await check("a token is used once; the next check starts at once for a retry", async () => {
  const { made, loader } = fakeCap();
  const signUp = createSignUpCheck({ loader });
  const close = signUp.mount();
  await tick(); await tick();
  made[0].settle({ success: true, token: "ONE" });
  assert.equal(await signUp.take(), "ONE");
  assert.equal(made[0].removed, true, "the used check is removed");
  await tick(); await tick();
  assert.equal(made.length, 2, "a new check started");
  made[1].settle({ success: true, token: "TWO" });
  assert.equal(await signUp.take(), "TWO");
  close();
});

await check("closing the form stops the check", async () => {
  const { made, loader } = fakeCap();
  const signUp = createSignUpCheck({ loader });
  const close = signUp.mount();
  await tick(); await tick();
  close();
  assert.equal(made[0].removed, true);
  assert.equal(signUp.status(), "off");
});

await check("a form opened twice at once (React's double mount) keeps one check running", async () => {
  const { made, loader } = fakeCap();
  const signUp = createSignUpCheck({ loader });
  signUp.mount()();
  const close = signUp.mount();
  await tick(); await tick();
  const live = made.filter((c) => !c.removed);
  assert.equal(live.length, 1);
  live[0].settle({ success: true, token: "KEPT" });
  assert.equal(await signUp.take(), "KEPT");
  close();
});

await check("an old token is not used: a new check is solved instead", async () => {
  let clock = 0;
  const { made, loader } = fakeCap();
  const signUp = createSignUpCheck({ loader, now: () => clock });
  const close = signUp.mount();
  await tick(); await tick();
  made[0].settle({ success: true, token: "STALE" });
  await tick(); await tick();
  clock = 16 * 60 * 1000;
  const taken = signUp.take({ waitMs: 5000 });
  await tick(); await tick();
  made[1].settle({ success: true, token: "FRESH" });
  assert.equal(await taken, "FRESH");
  close();
});

await check("Cap's two requests reach our two routes", async () => {
  assert.equal(capRoute("/api/cap/challenge?action=signup"), "/api/cap-challenge?action=signup");
  assert.equal(capRoute("https://x.test/api/cap/redeem"), "https://x.test/api/cap-redeem");
});

console.log("sign-up check, server side");

const SECRET = "a-test-secret-that-is-long-enough-for-cap-0001";
const store = () => {
  const rows = new Map();
  return {
    rows,
    async consumeNonce(sig) { if (rows.has(`nonce:${sig}`)) return false; rows.set(`nonce:${sig}`, "nonce"); return true; },
    async keepToken(key) { rows.set(key, "token"); },
  };
};
const solveSha = (challenges) =>
  challenges.map(({ payload: { salt, target } }) => {
    for (let nonce = 0; ; nonce++) {
      if (createHash("sha256").update(salt + nonce).digest("hex").startsWith(target)) return { nonce };
    }
  });
const smallChallenge = (scope = cap.SIGNUP_SCOPE) =>
  generateChallenge(SECRET, { format: 2, scope, protocols: ["sha256-pow"], challengeCount: 2, challengeDifficulty: 2 });

await check("a right answer gives a token; its SHA-256 is what the hook looks up", async () => {
  const s = store();
  const c = await smallChallenge();
  const r = await cap.redeem({ secret: SECRET, body: { token: c.token, solutions: solveSha(c.challenges) }, store: s });
  assert.equal(r.success, true, r.reason);
  assert.ok(r.token.length >= 40, "a long random token");
  const key = createHash("sha256").update(r.token, "utf8").digest("hex");
  assert.equal(s.rows.get(key), "token", "the hash is stored, not the token");
  assert.ok(![...s.rows.keys()].includes(r.token));
  assert.ok(r.expires > Date.now() + 19 * 60 * 1000);
});

await check("the same answer again is refused", async () => {
  const s = store();
  const c = await smallChallenge();
  const body = { token: c.token, solutions: solveSha(c.challenges) };
  assert.equal((await cap.redeem({ secret: SECRET, body, store: s })).success, true);
  assert.deepEqual(await cap.redeem({ secret: SECRET, body, store: s }), { success: false, reason: "already_redeemed" });
});

await check("a database that can't record the challenge is an error (500), not a refusal", async () => {
  const c = await smallChallenge();
  const broken = { async consumeNonce() { throw new Error("database down"); }, async keepToken() {} };
  await assert.rejects(
    cap.redeem({ secret: SECRET, body: { token: c.token, solutions: solveSha(c.challenges) }, store: broken }),
    /nonce store/,
  );
});

await check("a wrong answer is refused", async () => {
  const c = await smallChallenge();
  const r = await cap.redeem({ secret: SECRET, body: { token: c.token, solutions: c.challenges.map(() => ({ nonce: -1 })) }, store: store() });
  assert.equal(r.success, false);
});

await check("an answer for another purpose is refused", async () => {
  const c = await smallChallenge("login");
  const r = await cap.redeem({ secret: SECRET, body: { token: c.token, solutions: solveSha(c.challenges) }, store: store() });
  assert.deepEqual(r, { success: false, reason: "scope_mismatch" });
});

await check("our real challenge needs the real-browser check: work alone is refused", async () => {
  const c = await cap.issueChallenge({ secret: SECRET, noWasm: true, env: {} });
  const protocols = c.challenges.map((x) => x.protocol);
  assert.ok(protocols.includes("instrumentation"), protocols.join(","));
  const work = c.challenges.filter((x) => x.protocol === "sha256-pow");
  const solutions = c.challenges.map((x) => (x.protocol === "sha256-pow" ? solveSha([x])[0] : {}));
  assert.equal(work.length, cap.SHA256_COUNT);
  const r = await cap.redeem({ secret: SECRET, body: { token: c.token, solutions }, store: store() });
  assert.equal(r.success, false);
  assert.match(r.reason, /^instr_/);
});

await check("without WebAssembly the work is SHA-256; otherwise HashWX", async () => {
  const noWasm = cap.challengeOptions({ noWasm: true, env: {} });
  const wasm = cap.challengeOptions({ noWasm: false, env: {} });
  assert.deepEqual(noWasm.protocols, ["sha256-pow"]);
  assert.deepEqual(wasm.protocols, ["hashwx"]);
  assert.equal(wasm.hashwxDifficulty, cap.HASHWX_DIFFICULTY);
  assert.equal(noWasm.scope, "signup");
  assert.equal(noWasm.format, 2);
  assert.equal(noWasm.instrumentation.blockAutomatedBrowsers, true);
  assert.equal(noWasm.instrumentation.obfuscationLevel, 3, "level 3 needs no obfuscator or esbuild");
  const local = { CAP_ALLOW_AUTOMATED: "1", VITE_SUPABASE_URL: "http://127.0.0.1:54321" };
  assert.equal(cap.challengeOptions({ noWasm: false, env: local }).instrumentation.blockAutomatedBrowsers, false);
  assert.equal(cap.challengeOptions({ noWasm: false, env: { CAP_HASHWX_DIFFICULTY: "800000" } }).hashwxDifficulty, 800000);
  assert.equal(cap.challengeOptions({ noWasm: false, env: { CAP_HASHWX_DIFFICULTY: "-3" } }).hashwxDifficulty, cap.HASHWX_DIFFICULTY);
});

await check("CAP_ALLOW_AUTOMATED loosens the check locally only: never on Vercel, qa or production", async () => {
  const local = { CAP_ALLOW_AUTOMATED: "1", VITE_SUPABASE_URL: "http://127.0.0.1:54321" };
  assert.equal(cap.automatedAllowed(local), true, "local e2e");
  assert.equal(cap.automatedAllowed({ ...local, CAP_ALLOW_AUTOMATED: "true" }), false, "only the exact value 1");
  for (const [name, env] of [
    ["production deploy", { ...local, VERCEL: "1", VERCEL_ENV: "production" }],
    ["preview deploy", { ...local, VERCEL: "1", VERCEL_ENV: "preview" }],
    ["any Vercel build", { ...local, VERCEL: "1" }],
    ["qa database", { ...local, VITE_SUPABASE_URL: "https://lafsvocxthdoryezikdb.supabase.co" }],
    ["production database", { ...local, VITE_SUPABASE_URL: "https://wxzliajdtwekqdvwzqfb.supabase.co" }],
    ["qa through the server's own variable", { ...local, SUPABASE_URL: "https://lafsvocxthdoryezikdb.supabase.co" }],
    ["no database set", { CAP_ALLOW_AUTOMATED: "1" }],
  ]) {
    assert.equal(cap.automatedAllowed(env), false, name);
    assert.equal(cap.challengeOptions({ noWasm: false, env }).instrumentation.blockAutomatedBrowsers, true, name);
  }
  const { readFileSync } = await import("node:fs");
  const hook = readFileSync(new URL("../supabase/migrations/20261220300000_signup_check.sql", import.meta.url), "utf8");
  assert.ok(!/automated/i.test(hook), "the database hook has no way to be loosened");
});

await check("a HashWX challenge is issued with the module set up", async () => {
  const c = await cap.issueChallenge({ secret: SECRET, noWasm: false, env: {} });
  assert.ok(c.challenges.some((x) => x.protocol === "hashwx"));
  assert.ok(["file", "built-in"].includes(await cap.setUpHashwx()));
});

await check("no CAP_SECRET, or a short one, means the check is off", async () => {
  assert.equal(cap.capSecret({}), null);
  assert.equal(cap.capSecret({ CAP_SECRET: "short" }), null);
  assert.equal(cap.capSecret({ CAP_SECRET: SECRET }), SECRET);
});

if (failures) {
  console.error(`\ncheck:cap: ${failures} failed`);
  process.exit(1);
}
console.log("\nsign-up check: starts on open, used once, refused without a real solve, and off without a secret");
