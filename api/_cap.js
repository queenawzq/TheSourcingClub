import { createHash, randomBytes } from "node:crypto";
import { readFile } from "node:fs/promises";
import { createRequire } from "node:module";
import { createClient } from "@supabase/supabase-js";

// capjs-core is an ES module: Vercel runs api/ as CommonJS and refuses to
// require() it (ERR_REQUIRE_ESM), so it is loaded with import() when needed.
let core = null;
const capCore = () => (core ??= import("capjs-core"));
import { supabaseServerEnv } from "./_supabase-env.js";

/**
 * The sign-up check (Cap, self-hosted proof of work), server side.
 *
 * api/cap-challenge.js issues a puzzle; the sign-up page solves it in the
 * background; api/cap-redeem.js checks the answer and gives the page a
 * one-time token. Only the token's SHA-256 is kept (public.signup_checks), and
 * Auth's "Before user created" hook spends it when the account is created.
 *
 * Off (503) until CAP_SECRET is set. The page then sends no token, and sign-up
 * still works while the hook is off.
 *
 * The leading underscore keeps Vercel from serving this file as a route.
 */

export const SIGNUP_SCOPE = "signup";

// A browser that can't run WebAssembly gets SHA-256 work its JavaScript
// solver can do; everyone else gets HashWX. Both sized to about 1-2 s on a
// mid-range phone (Chrome, CPU 4x slower): see the PR for the measurements.
export const HASHWX_DIFFICULTY = 500_000;
export const SHA256_COUNT = 6;
export const SHA256_DIFFICULTY = 4;

// CAP_HASHWX_DIFFICULTY / CAP_SHA256_COUNT override them, to tune without a release.
const positiveInt = (value, fallback) => {
  const n = Number(value);
  return Number.isInteger(n) && n > 0 ? n : fallback;
};

export const TOKEN_TTL_MS = 20 * 60 * 1000;

/** Long enough that a guess is hopeless; one value for every function. */
export function capSecret(env = process.env) {
  const secret = env.CAP_SECRET ?? "";
  return secret.length >= 32 ? secret : null;
}

/** sha256 hex, the same as the hook's encode(digest(token, 'sha256'), 'hex'). */
export const tokenKey = (token) => createHash("sha256").update(token, "utf8").digest("hex");

// HashWX's WebAssembly, compiled from the package's own file. If the file
// isn't there (a bundler that left it out), capjs-core compiles its built-in
// copy instead, so this never stops a challenge.
let hashwxSetUp = null;
export function setUpHashwx() {
  hashwxSetUp ??= (async () => {
    try {
      // Resolved from the working directory: Vercel compiles api/ to CommonJS,
      // where import.meta is a syntax error that stops the whole route.
      const path = createRequire(`${process.cwd()}/`).resolve("capjs-core/hashwx.wasm");
      const { setHashwxModule } = await capCore();
      setHashwxModule(await WebAssembly.compile(await readFile(path)));
      return "file";
    } catch {
      return "built-in";
    }
  })();
  return hashwxSetUp;
}

/**
 * CAP_ALLOW_AUTOMATED=1 lets local e2e's scripted browser through the
 * real-browser check. It is ignored on any Vercel deploy and against any
 * database that is not on this machine, so it can never weaken the check on
 * production, a preview or qa, however the variable is set.
 */
const LOCAL_HOSTS = new Set(["127.0.0.1", "localhost", "[::1]"]);
export function automatedAllowed(env = process.env) {
  if (env.CAP_ALLOW_AUTOMATED !== "1") return false;
  if (env.VERCEL || env.VERCEL_ENV) return false;
  try {
    return LOCAL_HOSTS.has(new URL(supabaseServerEnv(env).supabaseUrl).hostname);
  } catch {
    return false;
  }
}

/** The challenge options for one request. `noWasm` from the widget's ?wasm=0. */
export function challengeOptions({ noWasm, env = process.env }) {
  return {
    // Format 2 always: capjs-core picks its old format 1 by itself when a
    // challenge count is passed.
    format: 2,
    scope: SIGNUP_SCOPE,
    ...(noWasm
      ? {
          protocols: ["sha256-pow"],
          challengeCount: positiveInt(env.CAP_SHA256_COUNT, SHA256_COUNT),
          challengeDifficulty: SHA256_DIFFICULTY,
        }
      : { protocols: ["hashwx"], hashwxDifficulty: positiveInt(env.CAP_HASHWX_DIFFICULTY, HASHWX_DIFFICULTY) }),
    // The real-browser check. Level 3 needs no obfuscator or esbuild at run
    // time. CAP_ALLOW_AUTOMATED=1 lets a scripted browser through, locally only.
    instrumentation: {
      blockAutomatedBrowsers: !automatedAllowed(env),
      obfuscationLevel: 3,
    },
  };
}

export async function issueChallenge({ secret, noWasm, env }) {
  await setUpHashwx();
  const { generateChallenge } = await capCore();
  return generateChallenge(secret, challengeOptions({ noWasm, env }));
}

/**
 * The store the redeem route needs: refuse a challenge redeemed before, and
 * keep a token's hash until it is spent or expires.
 */
export function supabaseCapStore(env = process.env) {
  const { supabaseUrl, serviceKey } = supabaseServerEnv(env);
  if (!supabaseUrl || !serviceKey) return null;
  const db = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false } });
  const insert = async (key, kind, ttlMs) => {
    const { error } = await db
      .from("signup_checks")
      .insert({ key, kind, expires_at: new Date(Date.now() + ttlMs).toISOString() });
    return error;
  };
  return {
    async consumeNonce(sigHex, ttlMs) {
      const error = await insert(`nonce:${sigHex}`, "nonce", Math.max(ttlMs, 60_000));
      if (!error) return true;
      if (error.code === "23505") return false;
      throw new Error(error.message);
    },
    async keepToken(key, ttlMs) {
      const error = await insert(key, "token", ttlMs);
      if (error) throw new Error(error.message);
    },
    async sweep() {
      await db.from("signup_checks").delete().lt("expires_at", new Date().toISOString());
    },
  };
}

/** Check a solved challenge; on success, a one-time sign-up token. */
export async function redeem({ secret, body, store }) {
  await setUpHashwx();
  const { validateChallenge } = await capCore();
  const result = await validateChallenge(secret, body, {
    scope: SIGNUP_SCOPE,
    tokenTtlMs: TOKEN_TTL_MS,
    consumeNonce: (sigHex, ttlMs) => store.consumeNonce(sigHex, ttlMs),
    signToken: async ({ expires }) => {
      const token = randomBytes(32).toString("base64url");
      await store.keepToken(tokenKey(token), expires - Date.now());
      return token;
    },
  });
  // A database that can't record the challenge is our failure, not a wrong
  // answer: the route answers 500 for it, never a refusal.
  if (result.reason === "nonce_store_error") throw new Error(`nonce store: ${result.error ?? "failed"}`);
  if (!result.success) return { success: false, reason: result.reason };
  return { success: true, token: result.token, expires: result.expires };
}

export const queryFlag = (request, name) =>
  new URL(request.url ?? "/", "http://local").searchParams.get(name);
