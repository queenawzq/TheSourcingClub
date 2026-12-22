/**
 * Authentication — email and password, as the designed screen asks for.
 *
 * src/shared/AuthScreen.jsx is the specification: a work email, a password of
 * at least eight characters, "keep me logged in", "forgot password", and
 * Google alongside. This module makes the backend answer that screen rather
 * than the other way round.
 *
 * Signing up is one step, not two. The design collects the person's name and
 * their company's name on the same form, and which portal they are standing
 * in says whether that company is a brand or a vendor — so an account, a
 * profile name and an organisation are all created together. There is no
 * separate "which side are you on?" question afterwards, because the screen
 * already knows.
 *
 * The address is proved with a six-digit code emailed at sign-up, while
 * Supabase's "Confirm email" is on; the company is created once it is entered.
 * With the setting off, sign-up signs in at once and no code is asked for.
 * Codes also join a team, and sign in from "Email me a sign-in code".
 */
import React, { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState } from "react";
import { supabase, isConfigured, sentTwice, setKeepSignedIn, keepNewAccount, isThisTabsSession, leaveSharedSignIn, landedFromSignInLink, linkRefusedInAddress, linkCannotFinish, dropSignInHere } from "./supabase.js";
import { createOrg, listMyInvitations, listMyOrgs } from "./domain/org.js";
import { closeCallWindowsForSignOut } from "../app/message/call-window.js";
import { logoutStripeConnect } from "./stripe-connect-embed.js";
import { EMAIL_CODE_RESEND_SECONDS, emailCodeRetryAfter } from "../shared/email-code.mjs";
import { authFailure, isNoAnswer } from "../shared/auth-messages.mjs";
import { startSettingUp } from "./setting-up.mjs";
import { forgetSignUp, rememberSignUp, signUpStartedHere, takeRecoveryToken, takeSignUpLink } from "./recovery-link.mjs";
import { createActiveOrgStorage, pickActiveOrg } from "./active-org-storage.mjs";
import { forgetReturn, rememberReturn } from "./return-after-link.mjs";

// The company each tab works in belongs to that tab. See active-org-storage.mjs.
const activeOrgStore = createActiveOrgStorage(window);

/** This page load is the sign-up email's button. Nothing is used up until it is pressed. */
const openedSignUpLink = takeSignUpLink(window);

/** Where the sign-up email's button lands: exact, because the redirect list is. */
const signUpLinkPage = () => `${window.location.origin}/app.html`;

/** Mirrors `minimum_password_length` in supabase/config.toml and the design's copy. */
export const MIN_PASSWORD_LENGTH = 8;

/**
 * How long a sign-up or log-in waits before saying something. A blocked route
 * drops traffic rather than refusing it, and the button then sat on "Creating
 * your account…" with no words and no way out. Long enough for a slow route
 * from China. It stops the wait, not the request: an answer that comes later
 * still signs them in.
 */
const AUTH_WAIT_MS = 30000;
const TIMED_OUT = "timed out";

function answerInTime(request) {
  let timer;
  const expired = new Promise((resolve) => {
    timer = window.setTimeout(() => resolve({ data: null, error: new Error(TIMED_OUT) }), AUTH_WAIT_MS);
  });
  return Promise.race([request, expired]).finally(() => window.clearTimeout(timer));
}

/**
 * Tell our own host that the database's did not answer. Those failures reach
 * nothing else we own, so without this nobody could count them. Goes without
 * waiting, carries no address, and never affects the screen.
 */
function reportNoAnswer(stage, authError, portal) {
  const kind = authError?.message === TIMED_OUT ? "timeout" : isNoAnswer(authError) ? "network" : null;
  if (!kind) return;
  try {
    navigator.sendBeacon?.("/api/auth-failure", new Blob([JSON.stringify({
      stage,
      kind,
      portal: portal ?? (new URLSearchParams(window.location.search).get("portal") ? "factory" : "brand"),
      language: navigator.language,
    })], { type: "application/json" }));
  } catch {
    // Never surfaces.
  }
}

const LAST_ORG_KIND = "tscLastOrgKind";
/** The kind of company this person was last working in on this browser, or null. */
/** sessionStorage: a sign-in link just failed in this tab (see the restore below). */
const LINK_FAILED_KEY = "tscSignInLinkFailed";

export const lastCompanyKind = (userId) => (userId ? window.localStorage.getItem(`${LAST_ORG_KIND}:${userId}`) : null);

const alreadyRegistered = (authError) =>
  authError?.code === "user_already_exists" || /already registered/i.test(authError?.message ?? "");

/**
 * With "Confirm email" on, Supabase answers a taken address with a made-up
 * user that has no identities, instead of an error, and emails nothing.
 */
const takenQuietly = (data) =>
  Boolean(data?.user) && !data.session && data.user.identities?.length === 0;

/** Did this very sign-in confirm the address? Both times are the server's. */
const justConfirmed = (user) =>
  Math.abs(Date.parse(user?.last_sign_in_at ?? "") - Date.parse(user?.email_confirmed_at ?? "")) < 10000;

/**
 * For an address first confirmed by an emailed sign-in code or a reset link:
 * the password and company typed at sign-up may be a stranger's, and both would
 * now be live on this person's account. The password is replaced by one nobody
 * knows (which ends every other session) and the company is asked for again.
 * If that can't be done, the person is signed out rather than left exposed.
 */
async function dropUnprovenSignUp() {
  const password = `${crypto.randomUUID()}${crypto.randomUUID()}`.slice(0, 60);
  for (let tries = 0; tries < 2; tries += 1) {
    const { error } = await answerInTime(supabase.auth.updateUser({ password, data: { company_name: null } }));
    if (!error) return true;
  }
  await supabase.auth.signOut();
  return false;
}

/**
 * Supabase speaks in codes; a person locked out of their account needs a
 * sentence. Anything unrecognised falls through to the original message
 * rather than being flattened into "something went wrong" — an unhelpful
 * message that is accurate beats a friendly one that is not.
 */
function readable(authError) {
  if (!authError) return null;
  const code = authError.code ?? "";
  const message = authError.message ?? "";

  if (message === TIMED_OUT) return authFailure("timeout");
  if (isNoAnswer(authError)) return authFailure("network");

  if (code === "invalid_credentials" || /invalid login credentials/i.test(message)) {
    return authFailure("invalid_credentials");
  }
  if (alreadyRegistered(authError)) {
    return authFailure("account_exists");
  }
  if (code === "weak_password" || /password should be at least/i.test(message)) {
    return authFailure("short_password", { min: MIN_PASSWORD_LENGTH });
  }
  if (code === "email_not_confirmed") {
    return authFailure("email_not_confirmed");
  }
  if (code === "over_email_send_rate_limit" || /rate limit/i.test(message)) {
    return authFailure("rate_limited");
  }
  return authError instanceof Error ? authError : new Error(message);
}

const AuthContext = createContext(null);
const SESSION_RESTORE_TIMEOUT_MS = 4000;
const ORG_LOAD_TIMEOUT_MS = 8000;

/**
 * Every sign-in says where its session goes. A path that forgets would
 * silently keep the session for the whole browser, which is the bug the demo
 * buttons had; this makes the omission loud instead.
 */
function requireKeepChoice(keepSignedIn) {
  if (typeof keepSignedIn !== "boolean") {
    throw new TypeError("a sign-in must say whether to keep the session (keepSignedIn)");
  }
}

/**
 * A session ended from outside this tab (another tab signed out, or the auth
 * server dropped it): the sign-in screen reads the portal from the address, and
 * only this tab's own Log out wrote it there, so a vendor landed on the brand's
 * login. What it was working in is still known at this moment. Nothing to do
 * after this tab's own Log out, which has already emptied the list.
 */
function keepPortalInAddress(orgs, activeOrgId) {
  const org = orgs.find((row) => row.id === activeOrgId) ?? orgs[0];
  if (!org) return;
  const url = new URL(window.location.href);
  if (org.type === "factory") url.searchParams.set("portal", "factory");
  else url.searchParams.delete("portal");
  window.history.replaceState(window.history.state, "", url);
}

export function AuthProvider({ children }) {
  // `undefined` means Supabase has not finished restoring the browser session
  // yet; `null` means that restoration finished and there is no signed-in
  // user. Keeping those states separate prevents protected pages from briefly
  // redirecting to sign-in before an existing session has been recovered.
  const [session, setSession] = useState(undefined);
  const [orgs, setOrgs] = useState([]);
  const [activeOrgId, setActiveOrgId] = useState(
    () => activeOrgStore.read(),
  );
  const [status, setStatus] = useState(isConfigured ? "loading" : "unconfigured");
  const [error, setError] = useState(null);
  // A signup creates its company after the session exists, so for a moment
  // the new user has none. Without this the shell drew the "Which side are
  // you on?" card in that moment, for a question the signup form had already
  // answered.
  const [creatingOrg, setCreatingOrg] = useState(false);
  // Each membership lookup takes a number; only the latest one may set the
  // status. The lookup the new session starts can finish after the signup's
  // own reload, and its "no company yet" then overwrote the company that had
  // just been created, leaving the card up for good.
  const orgLoadSeq = useRef(0);
  // The address a sign-up got no answer for. The account may exist all the
  // same: the request can arrive and only the reply be lost.
  const unansweredSignUp = useRef(null);
  // A sign-up waiting for its emailed code, or null. What was typed stays in
  // memory only: a page closed here finishes by logging in (signInWithPassword).
  const [signUpCode, setSignUpCode] = useState(null);
  // The last sign-up sent, so pressing Back and submitting the same answers keeps its key.
  const lastSignUp = useRef(null);
  const [signUpLink, setSignUpLink] = useState(openedSignUpLink);

  // Restore an existing session, then follow every change.
  useEffect(() => {
    if (!isConfigured) return undefined;

    let cancelled = false;
    let restored = false;

    const finishRestore = (nextSession) => {
      if (cancelled) return;
      restored = true;
      window.clearTimeout(restoreTimeout);
      setSession(nextSession ?? null);
    };

    // A stale refresh token or a browser lock held by another tab can leave
    // Supabase's initial getSession() pending indefinitely. Authentication may
    // still recover through onAuthStateChange, but the public login/signup
    // screen must not be hidden behind a permanent spinner in the meantime.
    const restoreTimeout = window.setTimeout(() => {
      if (cancelled || restored) return;
      restored = true;
      setSession(null);
    }, SESSION_RESTORE_TIMEOUT_MS);

    // A password-reset link carries its token in the fragment and lands here
    // (src/lib/recovery-link.mjs). Verifying it is a fetch, so it goes direct
    // or through our own host like everything else; the restore waits for it,
    // since a slow route can take longer than the usual restore allows.
    // A sign-in link failed in this tab while the browser kept someone else:
    // the tab reloaded signed out, and the sign-in screen says why.
    try {
      const failedLink = window.sessionStorage.getItem(LINK_FAILED_KEY);
      if (failedLink) {
        window.sessionStorage.removeItem(LINK_FAILED_KEY);
        setError(authFailure(failedLink === "network" ? "network" : "sign_in_link_used"));
      }
    } catch { /* storage blocked: nothing was flagged */ }

    const recoveryToken = takeRecoveryToken(window);
    // A reset link can be the first thing that proves an address: its new
    // password is asked for only once the old one is gone, or the two could cross.
    const recovered = recoveryToken === null
      ? Promise.resolve()
      : (window.clearTimeout(restoreTimeout), setCreatingOrg(true), answerInTime(
        supabase.auth.verifyOtp({ token_hash: recoveryToken, type: "recovery" }),
      ).then(async ({ data: recoveredAs, error: verifyError }) => {
        if (!verifyError && justConfirmed(recoveredAs?.user) && !(await dropUnprovenSignUp()) && !cancelled) {
          setError(authFailure("password_unsaved"));
        }
        if (!verifyError || cancelled) return;
        const unreachable = verifyError.message === TIMED_OUT || isNoAnswer(verifyError);
        if (unreachable) reportNoAnswer("reset", verifyError);
        setError(authFailure(unreachable ? "reset_link_network" : "reset_link_used"));
      }, () => {
        if (!cancelled) setError(authFailure("reset_link_network"));
      }).finally(() => setCreatingOrg(false)));

    recovered.then(() => supabase.auth.getSession()).then(({ data, error: sessionError }) => {
      if (cancelled) return;
      if (sessionError) {
        if (restored) return;
        restored = true;
        window.clearTimeout(restoreTimeout);
        setError(readable(sessionError));
        setStatus("error");
        return;
      }
      if (!landedFromSignInLink) {
        finishRestore(data.session);
        return;
      }
      // An emailed sign-in link that signed nobody in: already used (the code
      // was typed, or a mail scanner opened it), expired, or opened in another
      // browser. Say so on the sign-in screen rather than showing it bare.
      supabase.auth.initialize().then(({ error: linkError } = {}) => {
        if (cancelled) return;
        const failed = linkRefusedInAddress || linkCannotFinish || Boolean(linkError);
        const words = linkError && isNoAnswer(linkError) ? "network" : "sign_in_link_used";
        if (failed && data.session && !new URLSearchParams(window.location.search).has("review")) {
          // The browser keeps someone else: opening their account here
          // without a word looked like being signed in as the wrong person.
          // This tab drops it (the other tabs keep it) and says why. A link
          // about a company goes on to ReviewLinkGate, which explains itself.
          dropSignInHere();
          activeOrgStore.clear();
          try { window.sessionStorage.setItem(LINK_FAILED_KEY, words); } catch { /* the reload just shows the sign-in */ }
          const url = new URL(window.location.href);
          url.searchParams.delete("code");
          window.location.replace(url.toString());
          return;
        }
        if (failed && !data.session) {
          setError(authFailure(words));
          // A code that cannot be used is no use in the address either.
          const url = new URL(window.location.href);
          if (url.searchParams.has("code")) {
            url.searchParams.delete("code");
            window.history.replaceState(window.history.state, "", url.toString());
          }
        }
        finishRestore(data.session);
      }, () => { if (!cancelled) finishRestore(data.session); });
    }).catch((sessionError) => {
      if (cancelled || restored) return;
      restored = true;
      window.clearTimeout(restoreTimeout);
      setError(readable(sessionError));
      setStatus("error");
    });

    const {
      data: { subscription },
    } = supabase.auth.onAuthStateChange((event, nextSession) => {
      // supabase-js tells every tab on the site about every sign-in, sign-out
      // and refresh. A tab signed in without "Keep me logged in" holds its
      // own session, and must not turn into whoever signed in next door.
      if (!isThisTabsSession(nextSession)) return;
      // Signed out, here or next door: this tab now holds nobody, and stays
      // that way until it signs in itself. Left on the shared store, whoever
      // signs up in another tab next became this tab too, with its old screen
      // still drawn and its answers saved on the new company (Nov 8).
      if (event === "SIGNED_OUT") setKeepSignedIn(false);
      if (!nextSession) {
        closeCallWindowsForSignOut();
        keepPortalInAddress(orgsRef.current, activeOrgIdRef.current);
      }
      finishRestore(nextSession);
    });

    return () => {
      cancelled = true;
      window.clearTimeout(restoreTimeout);
      subscription.unsubscribe();
    };
  }, []);

  // Load memberships whenever the signed-in user changes.
  useEffect(() => {
    if (!isConfigured) return;

    if (session === undefined) {
      setStatus("loading");
      return;
    }

    if (!session) {
      setOrgs([]);
      setStatus("signed-out");
      return;
    }

    let cancelled = false;
    let loadFinished = false;
    const seq = ++orgLoadSeq.current;
    setStatus("loading");

    const loadTimeout = window.setTimeout(() => {
      if (cancelled || loadFinished) return;
      // Treat a session whose membership lookup cannot finish as recoverable.
      // The public auth screen is useful; an infinite loading gate is not.
      loadFinished = true;
      setOrgs([]);
      setSession(null);
      setError(null);
      setStatus("signed-out");
    }, ORG_LOAD_TIMEOUT_MS);

    listMyOrgs(session.user.id)
      .then((rows) => {
        if (cancelled || loadFinished) return;
        loadFinished = true;
        window.clearTimeout(loadTimeout);
        if (seq !== orgLoadSeq.current) return;
        setOrgs(rows);
        setStatus(rows.length ? "ready" : "no-org");
        setError(null);
      })
      .catch((loadError) => {
        if (cancelled || loadFinished) return;
        loadFinished = true;
        window.clearTimeout(loadTimeout);
        setError(loadError);
        setStatus("error");
      });

    return () => {
      cancelled = true;
      window.clearTimeout(loadTimeout);
    };
    // `session === undefined` has to be its own dependency. Keying only on the
    // user id meant the restore finishing for a SIGNED-OUT visitor moved
    // session from undefined to null while `session?.user?.id` stayed
    // undefined — an unchanged dependency, so React never re-ran this effect
    // and the status never left "loading". Every signed-out visitor sat on
    // "Checking your session…" forever. A signed-in one was fine, because
    // their id did change, which is why it survived a quick look.
  }, [session === undefined, session?.user?.id]);

  // The company chosen last, including in this same render: React runs a
  // child's effects before this provider's, so a review link selecting its
  // company (ReviewLinkGate) happens before the check below sees the change.
  const latestOrgChoice = useRef(activeOrgId);
  latestOrgChoice.current = activeOrgId;

  // Keep the remembered org valid: drop it if the user lost access.
  useEffect(() => {
    if (!orgs.length) return;
    // A choice made by a child this render (a review link) is not stale.
    if (orgs.some((org) => org.id === latestOrgChoice.current)) return;
    const stillAMember = orgs.some((org) => org.id === activeOrgId);
    if (!stillAMember) {
      setActiveOrgId(orgs[0].id);
      activeOrgStore.fallBack(orgs[0].id);
    }
  }, [orgs, activeOrgId]);

  // Which side this person was last on, for after they have lost the company:
  // by then neither the membership nor the company can be read.
  useEffect(() => {
    const userId = session?.user?.id;
    const current = orgs.find((org) => org.id === activeOrgId) ?? orgs[0];
    if (userId && current) window.localStorage.setItem(`${LAST_ORG_KIND}:${userId}`, current.type);
  }, [orgs, activeOrgId, session?.user?.id]);

  // Overtaken by a newer reload, this one waits for it: answering first told the
  // caller "done" while the page still had no company, and "Which side are you
  // on?" flashed after a sign-up.
  const latestReload = useRef(null);
  const reloadOrgs = useCallback(() => {
    const seq = ++orgLoadSeq.current;
    const show = (rows) => {
      setOrgs(rows);
      setStatus(rows.length ? "ready" : "no-org");
      return rows;
    };
    const load = (async () => {
      const rows = await listMyOrgs(session?.user?.id);
      if (seq === orgLoadSeq.current) return show(rows);
      const newer = latestReload.current;
      return newer === load ? rows : newer.catch(() => show(rows));
    })();
    latestReload.current = load;
    return load;
  }, [session?.user?.id]);

  // The company this person was just removed from, said once on screen.
  const [lostAccess, setLostAccess] = useState(null);
  const orgsRef = useRef(orgs);
  orgsRef.current = orgs;
  const activeOrgIdRef = useRef(activeOrgId);
  activeOrgIdRef.current = activeOrgId;

  // A permission changed, or this person was removed, while the app is open:
  // the database already refuses them, and the screen follows. Realtime
  // carries only this person's own membership rows (and a removal's key).
  useEffect(() => {
    const userId = session?.user?.id;
    if (!isConfigured || !userId) return undefined;
    let timer = null;
    const channel = supabase
      .channel(`org_members:${userId}`)
      .on("postgres_changes", { event: "*", schema: "public", table: "org_members", filter: `user_id=eq.${userId}` }, () => {
        window.clearTimeout(timer);
        timer = window.setTimeout(async () => {
          const before = orgsRef.current;
          const rows = await reloadOrgs().catch(() => null);
          if (!rows) return;
          const gone = before.find((org) => !rows.some((row) => row.id === org.id));
          if (gone) setLostAccess(gone.name);
        }, 300);
      })
      .subscribe();
    return () => {
      window.clearTimeout(timer);
      supabase.removeChannel(channel);
    };
  }, [session?.user?.id, reloadOrgs]);

  /** The company the sign-up form named, once there is a session to own it. */
  const createSignUpCompany = useCallback(async ({ userId, companyName, accountType, cameBack = false }) => {
    // Someone signing up from a teammate's invitation joins that company;
    // creating one of their own as well is the one thing they should not
    // do. The shell's "You have been invited" card asks them instead.
    // A failed read is "don't know", not "not invited": ChooseOrgType asks.
    const invited = await listMyInvitations().catch(() => null);
    // Coming back, they may already have one: an answer can arrive late.
    const alreadyHasOne = cameBack && (await listMyOrgs(userId).catch(() => [])).length > 0;
    if (companyName?.trim() && invited && !invited.length && !alreadyHasOne) {
      setCreatingOrg(true);
      try {
        await createOrg(companyName.trim(), accountType === "factory" ? "factory" : "brand");
        await reloadOrgs();
      } catch (orgError) {
        reportNoAnswer("company", orgError, accountType);
        setError(isNoAnswer(orgError) ? authFailure("company_network") : orgError);
      } finally {
        setCreatingOrg(false);
      }
    } else if (cameBack) {
      setCreatingOrg(false);
    }
  }, [reloadOrgs]);

  // The code was right, or the email's button was pressed in another tab. The
  // card stays until the next screen can be drawn: dropped at once, it showed
  // the sign-up form again while the company was read.
  useEffect(() => {
    if (!session || !signUpCode || creatingOrg) return;
    if (status === "loading" || status === "signed-out") return;
    startSettingUp();
    setSignUpCode(null);
  }, [session, signUpCode, creatingOrg, status]);

  const value = useMemo(() => {
    const activeOrg = pickActiveOrg(orgs, activeOrgId);

    const api = {
      status: creatingOrg && status === "no-org" ? "loading" : status,
      error,
      session,
      user: session?.user ?? null,
      orgs,
      activeOrg,
      lostAccess,
      dismissLostAccess: () => setLostAccess(null),
      // Sent back to the sign-in page, which says this: it outlives the session.
      noteLostAccess: setLostAccess,

      // `remember: false` is for a link that says which company it is about:
      // this page opens on it, and the next visit opens where the person left off.
      selectOrg(orgId, { remember = true } = {}) {
        latestOrgChoice.current = orgId;
        setActiveOrgId(orgId);
        if (remember) activeOrgStore.choose(orgId);
      },

      /**
       * True once a Google OAuth client has been configured for the project.
       *
       * The design shows the button unconditionally. It stays hidden until
       * credentials exist, because a button that opens Google and comes back
       * with an error is worse than one that is not there — the person has no
       * way to tell whether they did something wrong.
       */
      googleEnabled: Boolean(import.meta.env.VITE_GOOGLE_AUTH_ENABLED === "true"),

      minPasswordLength: MIN_PASSWORD_LENGTH,

      /**
       * Create an account, a profile and an organisation in one submit.
       *
       * `accountType` comes from the portal the form was rendered in, which is
       * what the design's two entry points mean. The org is created after the
       * session exists, because create_org() makes the caller its owner and
       * there is deliberately no INSERT policy on orgs for it to use instead.
       *
       * If the account is created but the org is not — a name collision, a
       * dropped connection — the user is signed in with no org and the shell
       * asks for a company name. That is a recoverable state on purpose:
       * failing the whole signup would leave an account they cannot sign into
       * twice, because the address is already taken.
       */
      async signUpWithPassword({ email, password, fullName, companyName, accountType, zh = false }) {
        setLostAccess(null);
        setError(null);

        if (password.length < MIN_PASSWORD_LENGTH) {
          setError(authFailure("short_password", { min: MIN_PASSWORD_LENGTH }));
          return false;
        }

        // The signup screen offers no "keep me logged in": a new account stays
        // signed in, in this browser, unless another tab keeps its own there.
        keepNewAccount();
        const address = email.trim().toLowerCase();
        const answers = {
          full_name: fullName?.trim() || null,
          company_name: companyName?.trim() || null,
          account_type: accountType === "factory" ? "factory" : "brand",
        };
        const sent = JSON.stringify([address, password, answers]);
        if (lastSignUp.current?.sent !== sent) lastSignUp.current = { sent, key: crypto.randomUUID() };
        const signUpKey = lastSignUp.current.key;
        const answered = await answerInTime(supabase.auth.signUp({
          email: address,
          password,
          options: {
            // `email_zh`: the code's email is in Chinese (supabase/templates/confirmation.html).
            data: { ...answers, signup_key: signUpKey, ...(zh ? { email_zh: true } : {}) },
            emailRedirectTo: signUpLinkPage(),
          },
        }));
        let data = answered.data;
        let signUpError = answered.error;
        if (!signUpError && takenQuietly(data)) signUpError = authFailure("account_exists");

        // The code is on its way, or one went to this address a moment ago
        // (Supabase then says how long to wait, and sends nothing).
        const waiting = signUpError ? emailCodeRetryAfter(signUpError) : 0;
        if (waiting || (!signUpError && !data?.session)) {
          unansweredSignUp.current = null;
          rememberSignUp(window, signUpKey);
          setSignUpCode({ email: address, password, answers, retryAfter: waiting || EMAIL_CODE_RESEND_SECONDS });
          return false;
        }

        // The same address again after a sign-up nobody answered: "already
        // exists" most likely means that first try got through, so the person
        // is logged in rather than told off for pressing the button twice.
        // Wrong password: the usual sentence. The card stays away meanwhile,
        // because the company below uses what they typed this time.
        const cameBack = (alreadyRegistered(signUpError) || signUpError?.kind === "account_exists") && (sentTwice("/auth/v1/signup") || unansweredSignUp.current === address);
        if (cameBack) {
          setCreatingOrg(true);
          const loggedIn = await answerInTime(supabase.auth.signInWithPassword({ email: address, password }));
          if (loggedIn.error) {
            setCreatingOrg(false);
          } else {
            data = loggedIn.data;
            signUpError = null;
          }
        }

        if (signUpError) {
          reportNoAnswer("signup", signUpError, accountType);
          const failure = readable(signUpError);
          if (failure.kind === "network" || failure.kind === "timeout") unansweredSignUp.current = address;
          setError(failure);
          return false;
        }
        unansweredSignUp.current = null;

        await createSignUpCompany({ userId: data.session.user.id, companyName, accountType, cameBack });
        return true;
      },

      /** The sign-up waiting for its emailed code: `{ email, retryAfter }`, or null. */
      signUpCode,

      /**
       * The emailed code: proves the address, signs in, and finishes the
       * sign-up form's own work.
       *
       * Someone else may have typed this address first and never confirmed it.
       * Supabase keeps that first password and those answers, so what THIS
       * person typed is saved over them before anything else happens. If the
       * password cannot be saved they are signed out again rather than left on
       * an account a stranger knows the password of.
       */
      async confirmSignUp(token) {
        if (!signUpCode) return false;
        const { email, password, answers } = signUpCode;
        setError(null);
        // The session arrives before the company does: no "which side" card.
        setCreatingOrg(true);
        let { data, error: verifyError } = await answerInTime(supabase.auth.verifyOtp({ email, token: token.trim(), type: "email" }));
        // The code may be spent already: the last try got no reply, or the
        // email's button was pressed. The address is then confirmed and no new
        // code is sent, so the password logs in.
        let cameBack = false;
        if (verifyError && !isNoAnswer(verifyError) && password) {
          const loggedIn = await answerInTime(supabase.auth.signInWithPassword({ email, password }));
          if (loggedIn.data?.session) {
            ({ data, error: verifyError } = loggedIn);
            cameBack = true;
          }
        }
        if (verifyError || !data?.session) {
          setCreatingOrg(false);
          reportNoAnswer("code", verifyError);
          const failure = readable(verifyError);
          setError(failure?.kind ? failure : authFailure("code_refused"));
          return false;
        }

        // Coming from the login form: that password was right, and the
        // company follows from the saved answers (ChooseOrgType).
        if (!password) {
          setCreatingOrg(false);
          return true;
        }

        const savePassword = async () => {
          const { error: passwordError } = await answerInTime(supabase.auth.updateUser({ password }));
          return passwordError?.code === "same_password" ? null : passwordError;
        };
        const unsaved = (await savePassword()) && (await savePassword());
        if (unsaved) {
          reportNoAnswer("code", unsaved);
          await supabase.auth.signOut();
          setSignUpCode(null);
          setCreatingOrg(false);
          setError(authFailure("password_unsaved"));
          return false;
        }
        const saved = data.session.user.user_metadata ?? {};
        if (Object.keys(answers).some((key) => (saved[key] ?? null) !== answers[key])) {
          await answerInTime(supabase.auth.updateUser({ data: answers }));
        }

        forgetSignUp(window);
        try {
          await createSignUpCompany({ userId: data.session.user.id, companyName: answers.company_name, accountType: answers.account_type, cameBack });
        } finally {
          setCreatingOrg(false);
        }
        return true;
      },

      /** The sign-up email's button was opened: `{ zh, startedHere }`, or null. */
      signUpLink: signUpLink && { zh: signUpLink.zh, startedHere: Boolean(signUpStartedHere(window, signUpLink.key)) },

      /**
       * Pressed on the page that button opens. In the browser that signed up,
       * it finishes the sign-up. Anywhere else nobody can tell who typed the
       * password on the account, so it is dropped and a new one is asked for.
       */
      async confirmSignUpLink() {
        if (!signUpLink) return;
        setError(null);
        const back = signUpStartedHere(window, signUpLink.key);
        // Kept to this tab when the password is about to go: another tab must
        // not start from the answers of whoever signed up.
        if (back) keepNewAccount();
        else setKeepSignedIn(false);
        const { data, error: verifyError } = await answerInTime(supabase.auth.verifyOtp({ token_hash: signUpLink.token, type: "email" }));
        if (verifyError || !data?.session) {
          reportNoAnswer("code", verifyError);
          const failure = readable(verifyError);
          if (failure?.kind === "network" || failure?.kind === "timeout") {
            setError(failure);
            return;
          }
          setSignUpLink(null);
          setError(authFailure("sign_up_link_used"));
          return;
        }
        forgetReturn(window);
        if (back && data.user?.user_metadata?.signup_key === signUpLink.key) {
          forgetSignUp(window);
          startSettingUp();
          // Without `mode`, which draws the sign-up form while the page loads.
          const next = new URL(back);
          next.searchParams.delete("mode");
          window.location.replace(next.toString());
          return;
        }
        if (justConfirmed(data.user) && !(await dropUnprovenSignUp())) {
          setSignUpLink(null);
          setError(authFailure("password_unsaved"));
          return;
        }
        window.location.replace(`${signUpLinkPage()}?reset=1`);
      },

      /** Another code for the sign-up that is waiting. */
      async resendSignUpCode() {
        if (!signUpCode) return { sent: false };
        setError(null);
        const { error: resendError } = await answerInTime(supabase.auth.resend({ type: "signup", email: signUpCode.email, options: { emailRedirectTo: signUpLinkPage() } }));
        if (resendError) {
          const retryAfter = emailCodeRetryAfter(resendError);
          if (retryAfter) return { sent: false, retryAfter };
          reportNoAnswer("code", resendError);
          setError(readable(resendError));
          return { sent: false };
        }
        return { sent: true, retryAfter: EMAIL_CODE_RESEND_SECONDS };
      },

      /** Back to the form. The account stays unconfirmed, and signing up again sends a new code. */
      cancelSignUp() {
        setSignUpCode(null);
        setError(null);
      },

      /**
       * The design's login form, and the test sites' demo buttons.
       *
       * `keepSignedIn` is required: it is what the screen's "Keep me logged
       * in" box says. It once defaulted to true, and the demo buttons, which
       * never passed it, kept every session for the whole browser whatever
       * the box said.
       */
      async signInWithPassword({ email, password, keepSignedIn }) {
        setLostAccess(null);
        requireKeepChoice(keepSignedIn);
        setError(null);
        setKeepSignedIn(keepSignedIn);

        const { error: signInError } = await answerInTime(supabase.auth.signInWithPassword({
          email: email.trim().toLowerCase(),
          password,
        }));
        // The right password on an account whose code was never entered (the
        // page was closed): send a new code and ask for it.
        if (signInError?.code === "email_not_confirmed") {
          const address = email.trim().toLowerCase();
          const { error: resendError } = await answerInTime(supabase.auth.resend({ type: "signup", email: address, options: { emailRedirectTo: signUpLinkPage() } }));
          const waiting = resendError ? emailCodeRetryAfter(resendError) : EMAIL_CODE_RESEND_SECONDS;
          if (!waiting) {
            reportNoAnswer("code", resendError);
            setError(readable(resendError));
            return false;
          }
          setSignUpCode({ email: address, password: null, answers: null, retryAfter: waiting });
          return false;
        }
        if (signInError) {
          reportNoAnswer("login", signInError);
          setError(readable(signInError));
          return false;
        }
        forgetReturn(window);
        return true;
      },

      /**
       * "Forgot password?".
       *
       * Reports whether the address actually has an account, so someone who
       * mistyped theirs is told rather than left waiting for an email that is
       * never coming. John's call on 2026-09-20, knowing what it costs: this
       * is what lets anyone ask whether a company is a customer, one address
       * at a time. /api/account-exists rate-limits per client for that reason.
       *
       * The reset itself is always requested, and its result inspected only for
       * "it never got there" — the lookup decides what we SAY, not what we do.
       * So a lookup that is
       * unconfigured, rate-limited or simply down degrades to the old neutral
       * message instead of breaking the reset.
       */
      async requestPasswordReset(email) {
        setError(null);
        const address = email.trim().toLowerCase();

        const { error: resetError } = await answerInTime(supabase.auth.resetPasswordForEmail(address, {
          redirectTo: `${window.location.origin}${window.location.pathname}?reset=1`,
        }));
        // The one result that is looked at: "on its way" would be untrue.
        if (resetError && (resetError.message === TIMED_OUT || isNoAnswer(resetError))) {
          reportNoAnswer("reset", resetError);
          setError(authFailure("reset_network"));
          return { sent: false, exists: null };
        }

        try {
          const response = await fetch("/api/account-exists", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ email: address }),
          });
          if (!response.ok) return { sent: true, exists: null };
          const { exists } = await response.json();
          return { sent: true, exists: typeof exists === "boolean" ? exists : null };
        } catch {
          return { sent: true, exists: null };
        }
      },

      /** Set a new password, on the session the reset link established. */
      async updatePassword(password) {
        setError(null);
        if (password.length < MIN_PASSWORD_LENGTH) {
          setError(authFailure("short_password", { min: MIN_PASSWORD_LENGTH }));
          return false;
        }
        const { error: updateError } = await supabase.auth.updateUser({ password });
        if (updateError) {
          setError(readable(updateError));
          return false;
        }
        return true;
      },

      /**
       * Email a one-time code. The same email also carries a magic link, so
       * whichever is easier works — the code matters most on a preview deploy
       * behind SSO, where following the link lands somewhere useless.
       */
      async sendEmailCode(email, { createUser = false, keepSignedIn = true } = {}) {
        setError(null);
        // The email's link lands on the page alone, in a new tab: remember
        // what it was for and the sign-in box's choice.
        rememberReturn(window, { keepSignedIn });
        const { error: otpError } = await supabase.auth.signInWithOtp({
          email: email.trim().toLowerCase(),
          options: {
            // Defaults to false. Called from a SIGN-IN screen, creating a user
            // for whatever address was typed would mint an org-less account
            // and bypass the one-step signup the design specifies.
            shouldCreateUser: createUser,
            // The vendor portal stays in the link, so a link that fails still
            // opens the vendor sign-in. Production's redirect list has this
            // exact address; anything else is the Site URL, not an error.
            emailRedirectTo: window.location.origin + window.location.pathname
              + (new URLSearchParams(window.location.search).get("portal") === "factory" ? "?portal=factory" : ""),
          },
        });
        if (otpError) {
          const retryAfter = emailCodeRetryAfter(otpError);
          if (retryAfter) return { sent: false, retryAfter };
          reportNoAnswer("code", otpError);
          setError(readable(otpError));
          return { sent: false };
        }
        return { sent: true, retryAfter: EMAIL_CODE_RESEND_SECONDS };
      },

      /** Exchange the emailed code for a session, kept as the login form's box says. */
      async verifyEmailCode(email, token, { keepSignedIn } = {}) {
        setLostAccess(null);
        requireKeepChoice(keepSignedIn);
        setError(null);
        setKeepSignedIn(keepSignedIn);
        // Signing in here, not joining a team while signed in: nothing is drawn
        // from the new session until it is known whose sign-up it was.
        if (!session) setCreatingOrg(true);
        const { data, error: verifyError } = await supabase.auth.verifyOtp({
          email: email.trim().toLowerCase(),
          token: token.trim(),
          type: "email",
        });
        if (!session && !verifyError && justConfirmed(data?.user)) {
          forgetReturn(window);
          if (!(await dropUnprovenSignUp())) {
            setCreatingOrg(false);
            setError(authFailure("password_unsaved"));
            return false;
          }
          // The page a reset link opens: they choose a password, then go on.
          const url = new URL(window.location.href);
          url.searchParams.set("reset", "1");
          window.location.replace(url);
          return true;
        }
        setCreatingOrg(false);
        if (verifyError) {
          reportNoAnswer("code", verifyError);
          setError(readable(verifyError));
          return false;
        }
        // Signed in with the code: the email's link must not reuse the page later.
        forgetReturn(window);
        return true;
      },

      async signInWithGoogle() {
        setError(null);
        setKeepSignedIn(true);
        const { error: signInError } = await supabase.auth.signInWithOAuth({
          provider: "google",
          options: {
            redirectTo: window.location.origin + window.location.pathname,
            queryParams: { prompt: "select_account" },
          },
        });
        if (signInError) setError(signInError);
      },

      clearError() {
        setError(null);
      },

      async signOut() {
        // Set the status here rather than waiting for the auth listener to
        // fire. Clearing orgs while the status is still "ready" leaves the
        // shell rendering with no active org, which crashes it to a blank
        // page — the state this ordering exists to prevent.
        setStatus("signed-out");
        setOrgs([]);
        setActiveOrgId(null);
        activeOrgStore.clear();
        closeCallWindowsForSignOut();
        logoutStripeConnect();
        // supabase-js owns the stored token, and nothing else may clear it.
        //
        // Deleting the keys here first looked like it closed a gap — the login
        // screen renders before this await resolves — but the client still
        // holds the session in memory with a refresh timer running. Pulled out
        // from under it, the refresh either wrote the session straight back
        // (sign-out silently reversed itself) or left getUser() never
        // settling, which parked the whole app on "Checking your session…"
        // with no error and no way forward. signOut() cancels that timer and
        // clears the storage itself; letting it do both is the fix.
        await supabase.auth.signOut();
      },

      /**
       * Another account, in this tab only (the review link's screen). A tab
       * on the browser's remembered sign-in drops it here alone and reloads
       * signed out, with the link still in the address; every other tab keeps
       * that sign-in. A tab signed in on its own just signs out.
       */
      async logInAnotherAccountHere() {
        if (leaveSharedSignIn()) {
          activeOrgStore.clear();
          window.location.reload();
          return;
        }
        await api.signOut();
      },

      refreshOrgs: reloadOrgs,
    };
    return api;
  }, [status, creatingOrg, error, session, orgs, activeOrgId, reloadOrgs, lostAccess, signUpCode, signUpLink, createSignUpCompany]);

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

export function useAuth() {
  const context = useContext(AuthContext);
  if (!context) {
    throw new Error("useAuth must be used inside an AuthProvider");
  }
  return context;
}
