/**
 * The authenticated app shell.
 *
 * One entry point for both sides: after sign-in, the org's type decides
 * whether the brand or the factory experience renders.
 *
 * Requests, quotes, awards, production orders, milestones, payments and
 * conversations all run against the database now. What has NOT been rebuilt —
 * saved factories, collections, analytics, the settings screens — still lives
 * only in the prototypes at their own URLs, and is reached from there rather
 * than being half-linked from here.
 */
import React, { Suspense, lazy, useCallback, useEffect, useRef, useState } from "react";
import { EmailSignInCodeInput, useCodeResendCountdown } from "../shared/EmailSignInCode.jsx";
import { ConfirmEmailLink, SignUpCodeCard } from "./SignUpCodeForm.jsx";
import { createRoot } from "react-dom/client";
import { AuthProvider, lastCompanyKind, useAuth } from "../lib/auth.jsx";
import { saveMyTimeZone } from "../lib/domain/calls.js";
import { syncUiLanguage, useUiLanguage } from "../lib/ui-language.js";
import FactoryLanguageLayer from "./FactoryLanguageLayer.jsx";
import BrandEnglishLayer from "./BrandEnglishLayer.jsx";
import { acceptInvitation, can, createOrg, invitationPreview, listMyInvitations, myLastDeparture, needsPermission } from "../lib/domain/org.js";
import { getBrandProfile, getFactoryProfile, getMyReview } from "../lib/domain/profile.js";
import BrandOnboarding from "./onboarding/LiveBrandOnboarding.jsx";
import FactoryOnboarding from "./onboarding/LiveFactoryOnboarding.jsx";
import { isConfigured, keepChoice, supabase } from "../lib/supabase.js";
import { RouterProvider, useRoute, useRouter } from "../lib/router.jsx";
import { isPlatformAdmin } from "../lib/domain/admin.js";
import RfqDetail from "./rfq/RfqDetail.jsx";
import LiveBrowse from "./rfq/LiveBrowse.jsx";
import LiveFactoryRfqs from "./rfq/LiveFactoryRfqs.jsx";
import LiveRequestView from "./rfq/LiveRequestView.jsx";
import LiveQuoteForm from "./quote/LiveQuoteForm.jsx";
import LiveQuoteSent from "./quote/LiveQuoteSent.jsx";
import LiveQuoteReview from "./quote/LiveQuoteReview.jsx";
import LiveSaved from "./rfq/LiveSaved.jsx";
import LiveQuotes from "./quote/LiveQuotes.jsx";
import LiveRfqs from "./rfq/LiveRfqs.jsx";
import LiveQuoteDetail from "./quote/LiveQuoteDetail.jsx";
import LiveContract from "./quote/LiveContract.jsx";
// The designed screens, mounted against live data through the seam. Importing
// them pulls in the prototype stylesheet, which is the point — the design is
// the CSS.
import { brandNavItems } from "../prototype/main.jsx";
import { nav as factoryNavItems } from "../factory-prototype/main.jsx";
import { PrototypeSideNav } from "../shared/ProfileShell.jsx";
import LiveFactoryHome from "./home/LiveFactoryHome.jsx";
import { AuthScreen } from "../shared/AuthScreen.jsx";
import { authErrorLines, authFailure, authLanguages, isNoAnswer } from "../shared/auth-messages.mjs";
import { DataProvider } from "../lib/data/DataProvider.jsx";
import { createLiveAdapter } from "./live-adapter.js";
import LiveBrandOrders from "./order/LiveBrandOrders.jsx";
import LiveFactoryOrders from "./order/LiveFactoryOrders.jsx";
import LiveFund from "./order/LiveFund.jsx";
import "./live-quiet.css";
import PayoutDetails from "./order/PayoutDetails.jsx";
import AdminPayments from "./admin/AdminPayments.jsx";
import { AdminPermissionsScope } from "./admin/admin-permissions.jsx";
const AdminDisputes = lazy(() => import("./admin/AdminDisputes.jsx"));
import LiveMessages from "./message/LiveMessages.jsx";
import LiveHome from "./home/LiveHome.jsx";
import LiveComposer from "./rfq/LiveComposer.jsx";
import LiveOrderDetail from "./order/LiveOrderDetail.jsx";
import ScheduleEditor from "./order/ScheduleEditor.jsx";
import LiveSettings from "./settings/LiveSettings.jsx";
import LiveFactoryProfile from "./profile/LiveFactoryProfile.jsx";
import LiveBrandFactoryProfile from "./profile/LiveBrandFactoryProfile.jsx";
import LiveBrandBrowse from "./browse/LiveBrandBrowse.jsx";
import LiveSavedVendors from "./browse/LiveSavedVendors.jsx";
import LiveBrandPayments from "./payments/LiveBrandPayments.jsx";
import LiveBrandPaymentDetail from "./payments/LiveBrandPaymentDetail.jsx";
import LiveBrandProfile from "./profile/LiveBrandProfile.jsx";
import LiveFactoryBrandProfile from "./profile/LiveFactoryBrandProfile.jsx";
import ErrorBoundary from "../lib/ErrorBoundary.jsx";
import { useUnreadMessages } from "./message/use-unread.js";
import { doneSettingUp, isSettingUp } from "../lib/setting-up.mjs";
import "./shell.css";
import "./layout-fixes.css";

// Lazy: only someone following a Terms or Privacy link needs it.
const LegalPage = lazy(() => import("./LegalPage.jsx"));
// One-click demo sign-in, on test builds only: a production build has
// __DEMO_SIGN_IN__ = false and leaves this import out (see vite.config.js).
const DemoSignIn = (import.meta.env.DEV || __DEMO_SIGN_IN__)
  ? lazy(() => import("../shared/DemoSignIn.jsx"))
  : null;

function Loading({ label }) {
  // One wait can be several of these in a row: the turn carries on from one
  // to the next instead of starting again.
  const [turn] = useState(() => ({ animationDelay: `-${Date.now() % 700}ms` }));
  return (
    <div className="gate">
      <div className="gate-card">
        <div className="spinner" style={turn} aria-hidden="true" />
        <p className="gate-note">{isSettingUp() ? "Setting up your account…" : label}</p>
      </div>
    </div>
  );
}

function SetupNeeded() {
  return (
    <div className="gate">
      <div className="gate-card">
        <h1>Backend not connected</h1>
        <p className="gate-note">
          This build has no Supabase credentials, so there is nothing to sign in to.
          Set <code>VITE_SUPABASE_URL</code> and <code>VITE_SUPABASE_ANON_KEY</code>, then
          redeploy.
        </p>
        <p className="gate-note">
          Running locally? <code>supabase start</code> prints both values.
        </p>
      </div>
    </div>
  );
}

/**
 * Sign in and sign up, on the designed screen.
 *
 * src/shared/AuthScreen.jsx is the same component the two prototypes mount;
 * here it is given real handlers. Which portal you are standing in decides
 * what kind of company a signup creates — `?portal=factory` for vendors,
 * anything else for brands — and that is the whole of the question the app
 * used to ask separately as "which side are you on?".
 *
 * Three states share the screen: log in, sign up, and the password reset the
 * "forgot password" link starts. Reset is a mode rather than a page because
 * the link lands back on app.html and there is nothing else for it to land on.
 */
/**
 * Sign out into the right portal. The sign-in screen picks its portal from
 * `?portal=` alone, so signing out from a vendor's page
 * (`/app.html/quote?from=browse`) showed the brand's sign-in. The path stays,
 * so signing in again returns to the same page.
 */
function signOutInto(kind, signOut) {
  const url = new URL(window.location.href);
  if (kind === "factory") url.searchParams.set("portal", "factory");
  else url.searchParams.delete("portal");
  window.history.replaceState(window.history.state, "", url);
  return signOut();
}

/** The company a review email is about (`review=`). Anything else is ignored. */
function reviewOrgFromUrl() {
  const id = new URLSearchParams(window.location.search).get("review");
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id ?? "") ? id : null;
}

function clearReviewOrgFromUrl() {
  const url = new URL(window.location.href);
  url.searchParams.delete("review");
  window.history.replaceState(window.history.state, "", url);
}

function portalFromUrl() {
  const portal = new URLSearchParams(window.location.search).get("portal");
  return portal === "factory" || portal === "vendor" ? "factory" : "brand";
}

function SignIn({ invitation = null }) {
  const {
    signInWithPassword,
    signUpWithPassword,
    requestPasswordReset,
    sendEmailCode,
    verifyEmailCode,
    signInWithGoogle,
    googleEnabled,
    minPasswordLength,
    clearError,
    error,
    lostAccess,
    signUpCode,
  } = useAuth();

  const params = new URLSearchParams(window.location.search);
  // An invitation decides the kind, whichever portal the link was opened on.
  const accountType = invitation?.kind ?? portalFromUrl();
  // The page's language, as AuthScreen reads it: Chinese on the vendor portal only.
  const zh = () => accountType === "factory" && (new URLSearchParams(window.location.search).get("lang") === "zh"
    || window.localStorage.getItem("factoryLang") === "zh");

  const [mode, setMode] = useState(invitation ? (invitation.hasAccount ? "login" : "signup") : params.get("mode") === "signup" && !lostAccess ? "signup" : "login");
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState(() => (lostAccess ? `You no longer have access to ${lostAccess}.` : null));
  const [resetFor, setResetFor] = useState(null);
  // The address a sign-in code was emailed to, and so the code-entry screen.
  const [codeFor, setCodeFor] = useState(null);
  const { seconds, startCountdown } = useCodeResendCountdown();
  // "Keep me logged in", held here rather than inside the form: the demo
  // buttons and the emailed-code sign-in sit outside it and must follow the
  // same box. It starts as this tab's saved choice.
  const [keepSignedIn, setKeepSignedIn] = useState(keepChoice);

  async function authenticate(submitted) {
    if (submitted.provider === "google") {
      await signInWithGoogle();
      return;
    }

    setBusy(true);
    setNotice(null);
    if (submitted.mode === "signup") {
      await signUpWithPassword({
        email: submitted.email,
        password: submitted.password,
        fullName: submitted.fullName,
        companyName: submitted.companyName,
        accountType: submitted.accountType,
        zh: zh(),
      });
    } else {
      await signInWithPassword({
        email: submitted.email,
        password: submitted.password,
        keepSignedIn: submitted.keepSignedIn,
      });
    }
    // No navigation on success: the session changes, AuthProvider re-renders,
    // and App picks the next screen. Setting one here would race that.
    setBusy(false);
  }

  /**
   * A demo account, from the test sites' one-click sign-in. The admin has no
   * company, and app.html would ask it to create one, so it goes on to its
   * own workspace instead.
   */
  async function demoSignIn(login) {
    clearError();
    setNotice(null);
    setBusy(true);
    const signedIn = await signInWithPassword({ email: login.email, password: login.password, keepSignedIn });
    if (signedIn && login.admin) {
      window.location.assign("/admin.html");
      return;
    }
    // Demo buttons switch personas, so the URL left behind can belong to the
    // previous persona (for example, a brand-only RFQ edit page). Always start
    // a non-admin demo account at its own dashboard instead of preserving an
    // incompatible deep link and showing "Not your side of the marketplace".
    if (signedIn) {
      window.location.assign("/app.html");
      return;
    }
    setBusy(false);
  }

  async function sendReset(email) {
    setBusy(true);
    const { exists, sent } = await requestPasswordReset(email);
    setBusy(false);
    setResetFor(null);
    if (!sent) return; // The provider's error says it may not have gone.
    // `exists === null` means the lookup could not answer — unconfigured, rate
    // limited, or down. That is the one case that still gets the old hedged
    // wording, because saying either thing definitely would be a guess.
    setNotice(
      exists === true
        ? `A reset link is on its way to ${email}.`
        : exists === false
          ? `There is no account for ${email}. Check the address, or sign up to create one.`
          : `If an account exists for ${email}, a reset link is on its way.`
    );
  }

  /**
   * "Email me a sign-in code instead."
   *
   * Offered beside the reset link because forgetting a password is exactly
   * when a second way in is worth having. `shouldCreateUser` is false: on a
   * sign-in screen, creating an account for whatever address was typed would
   * mint an org-less user and quietly bypass the one-step signup the design
   * specifies.
   */
  async function sendCode(email) {
    setBusy(true);
    setNotice(null);
    const { sent, retryAfter } = await sendEmailCode(email, { createUser: false, keepSignedIn });
    setBusy(false);
    if (retryAfter) startCountdown(retryAfter);
    if (sent || retryAfter) {
      setResetFor(null);
      setCodeFor(email);
    }
  }

  async function submitCode(code) {
    setBusy(true);
    await verifyEmailCode(codeFor, code, { keepSignedIn });
    // On success the session changes and App re-renders; on failure `error`
    // is set by the provider and this screen stays put showing it.
    setBusy(false);
  }

  if (codeFor !== null) {
    return (
      <div className="gate">
        <form
          className="gate-card"
          onSubmit={(event) => {
            event.preventDefault();
            const code = new FormData(event.currentTarget).get("code");
            if (!busy && String(code).trim()) submitCode(String(code).trim());
          }}
        >
          <p className="gate-eyebrow">The Sourcing Club</p>
          <h1>Enter your sign-in code</h1>
          <p className="gate-note">
            We emailed a code to {codeFor}. The same email also has a link, so whichever
            is easier works.
          </p>

          <label className="field">
            <span>Six-digit code</span>
            <EmailSignInCodeInput />
          </label>

          <button type="submit" className="primary-btn" disabled={busy}>
            {busy ? "Checking…" : "Log in"}
          </button>

          <button type="button" className="quiet-btn" disabled={busy || seconds > 0} onClick={() => sendCode(codeFor)}>
            {seconds ? `Resend code in ${seconds}s` : "Resend code"}
          </button>

          <button
            type="button"
            className="quiet-btn"
            onClick={() => {
              setCodeFor(null);
              clearError();
            }}
          >
            Back to log in
          </button>

          {error ? <p className="gate-error">{error.message}</p> : null}
        </form>
      </div>
    );
  }

  if (resetFor !== null) {
    return (
      <div className="gate">
        <form
          className="gate-card"
          onSubmit={(event) => {
            event.preventDefault();
            if (!busy && resetFor.includes("@")) sendReset(resetFor);
          }}
        >
          <p className="gate-eyebrow">The Sourcing Club</p>
          <h1>Reset your password</h1>
          <p className="gate-note">
            Tell us the address on the account and we will email a link to set a new
            password.
          </p>

          <label className="field">
            <span>Work email</span>
            <input
              type="email"
              autoComplete="email"
              autoFocus
              value={resetFor}
              onChange={(event) => setResetFor(event.target.value)}
              placeholder="you@company.com"
            />
          </label>

          <button type="submit" className="primary-btn" disabled={busy || !resetFor.includes("@")}>
            {busy ? "Sending…" : "Email me a reset link"}
          </button>

          <button
            type="button"
            className="secondary-btn"
            disabled={busy || !resetFor.includes("@")}
            onClick={() => sendCode(resetFor)}
          >
            Email me a sign-in code instead
          </button>

          <button
            type="button"
            className="quiet-btn"
            onClick={() => {
              setResetFor(null);
              clearError();
            }}
          >
            Back to log in
          </button>

          {error ? <p className="gate-error">{error.message}</p> : null}
        </form>
      </div>
    );
  }

  return (
    <AuthScreen
      card={signUpCode && (
        <SignUpCodeCard
          zh={zh()}
          pill={zh() ? "供应商" : accountType === "factory" ? "For vendors" : "For brands"}
          invited={Boolean(invitation)}
        />
      )}
      accountType={accountType}
      invitation={invitation}
      initialMode={mode}
      busy={busy}
      error={signUpCode ? null : error}
      notice={notice}
      googleEnabled={googleEnabled}
      minPasswordLength={minPasswordLength}
      homeHref={accountType === "factory" ? "/factories.html" : "/"}
      switchPortalHref={accountType === "factory" ? "/app.html?mode=login" : "/app.html?portal=factory&mode=login"}
      onModeChange={(next) => {
        setMode(next);
        setNotice(null);
        clearError();
      }}
      onForgotPassword={() => {
        clearError();
        setResetFor("");
      }}
      onEmailCode={(email) => {
        clearError();
        if (!email.includes("@")) {
          setNotice("Enter your work email first, then ask for a code.");
          return;
        }
        sendCode(email);
      }}
      onAuthenticate={authenticate}
      keepSignedIn={keepSignedIn}
      onKeepSignedInChange={setKeepSignedIn}
      footer={DemoSignIn && !invitation && (
        <Suspense fallback={null}>
          <DemoSignIn busy={busy} onPick={demoSignIn} />
        </Suspense>
      )}
    />
  );
}

/**
 * The landing for a password-reset link.
 *
 * The link signs the user in — that is how Supabase recovery works — so this
 * screen is reachable only with a live session, and its whole job is to set a
 * password before letting them go any further.
 */
function SetNewPassword({ onDone }) {
  const { updatePassword, minPasswordLength, error } = useAuth();
  const [password, setPassword] = useState("");
  const [busy, setBusy] = useState(false);

  async function submit(event) {
    event.preventDefault();
    if (busy || password.length < minPasswordLength) return;
    setBusy(true);
    const changed = await updatePassword(password);
    setBusy(false);
    if (changed) onDone();
  }

  return (
    <div className="gate">
      <form className="gate-card" onSubmit={submit}>
        <p className="gate-eyebrow">The Sourcing Club</p>
        <h1>Choose a new password</h1>
        <p className="gate-note">At least {minPasswordLength} characters.</p>

        <label className="field">
          <span>New password</span>
          <input
            type="password"
            autoComplete="new-password"
            autoFocus
            value={password}
            onChange={(event) => setPassword(event.target.value)}
          />
        </label>

        <button
          type="submit"
          className="primary-btn"
          disabled={busy || password.length < minPasswordLength}
        >
          {busy ? "Saving…" : "Save password"}
        </button>

        {error ? <p className="gate-error">{error.message}</p> : null}
      </form>
    </div>
  );
}

/**
 * /app.html?invite=<id>, the button in a team invitation's email. The id says
 * who was invited to what, so the form never asks for a company or a side.
 *
 * Only at the app's root: that is the one address the email has ever linked
 * to. Pages inside the app use `invite` for their own things (the composer's
 * `/rfqs/new?invite=<vendor id>`, the credits tab's `?invite=sent`), and a
 * refresh there must not be read as a team invitation.
 */
function teamInviteId(location = window.location) {
  const inside = location.pathname.replace(/^\/app\.html/, "");
  if (inside !== "" && inside !== "/") return null;
  return new URLSearchParams(location.search).get("invite");
}

function useInviteLink() {
  const [id, setId] = useState(() => teamInviteId());
  // undefined while asking; null when the id is unknown; "failed" to try again.
  const [preview, setPreview] = useState(undefined);
  const [attempt, setAttempt] = useState(0);
  // Signing in on the form under "Log in to join X" is the consent to join.
  // Opening a link while already signed in is not: anyone can send anyone one.
  const cameThroughForm = useRef(false);

  useEffect(() => {
    if (!id) return undefined;
    let cancelled = false;
    setPreview(undefined);
    invitationPreview(id).then(
      (found) => { if (!cancelled) setPreview(found); },
      () => { if (!cancelled) setPreview("failed"); },
    );
    return () => { cancelled = true; };
  }, [id, attempt]);

  const clear = useCallback(() => {
    const url = new URL(window.location.href);
    url.searchParams.delete("invite");
    window.history.replaceState(window.history.state, "", url);
    setId(null);
  }, []);

  return { id, preview, cameThroughForm, clear, retry: () => setAttempt((count) => count + 1) };
}

/**
 * Joining needs the invited mailbox, not only its address: an account made
 * while "Confirm email" was off proves nothing about it.
 * accept_invitation() refuses a session opened with a password
 * (hint `mailbox_unproven`, 20261124600000); the person is emailed a sign-in
 * code, and the session that code opens may join (someone who just signed up
 * with the emailed code already holds one). Same person, same user id,
 * so nothing on the page reloads in between.
 */
function useInvitationJoin() {
  const { user, sendEmailCode, verifyEmailCode, clearError, error } = useAuth();
  const email = String(user?.email ?? "").toLowerCase();
  // The invitation waiting for its code, or null.
  const [codeFor, setCodeFor] = useState(null);

  const sendCode = () => sendEmailCode(email, { createUser: false, keepSignedIn: keepChoice() });

  /** The company joined, or null while the emailed code is asked for. */
  async function join(invitationId) {
    try {
      return await acceptInvitation(invitationId);
    } catch (failure) {
      if (failure?.cause?.hint !== "mailbox_unproven") throw failure;
      await sendCode();
      setCodeFor(invitationId);
      return null;
    }
  }

  /** The company joined, or null when the code was refused (the reason is `error`). */
  async function confirm(code) {
    if (!(await verifyEmailCode(email, code, { keepSignedIn: keepChoice() }))) return null;
    const org = await acceptInvitation(codeFor);
    setCodeFor(null);
    return org;
  }

  return {
    email, codeFor, error, join, confirm, resend: sendCode,
    cancel: () => { setCodeFor(null); clearError(); },
  };
}

/** The emailed code, asked for before joining. In the sign-in code screen's style. */
function JoinCodeForm({ joining, company, onJoined, onFailed, onBack = joining.cancel, compact = false }) {
  const [working, setWorking] = useState(false);

  async function submit(event) {
    event.preventDefault();
    const code = String(new FormData(event.currentTarget).get("code") ?? "").trim();
    if (!code || working) return;
    setWorking(true);
    try {
      const org = await joining.confirm(code);
      if (org) await onJoined(org);
    } catch (failure) {
      onFailed?.(failure);
    }
    setWorking(false);
  }

  const field = (
    <input name="code" inputMode="numeric" autoComplete="one-time-code" autoFocus placeholder="123456" aria-label="Six-digit code" />
  );
  const note = `We emailed a code to ${joining.email}. Enter it to join ${company ?? "the company"}.`;
  const buttons = (
    <>
      <button type="submit" className="primary-btn" disabled={working} data-testid="join-with-code">{working ? "Joining…" : "Join"}</button>
      <button type="button" className="quiet-btn" disabled={working} onClick={joining.resend}>Send a new code</button>
      <button type="button" className="quiet-btn" disabled={working} onClick={onBack}>Back</button>
    </>
  );

  if (compact) {
    return (
      <form onSubmit={submit} data-testid="join-code-form">
        <p>{note}</p>
        {field}
        {joining.error ? <p className="tsc-team-notice-error">{joining.error.message}</p> : null}
        <div className="tsc-team-notice-actions">{buttons}</div>
      </form>
    );
  }
  return (
    <div className="gate">
      <form className="gate-card" onSubmit={submit} data-testid="join-code-form">
        <p className="gate-eyebrow">Signed in as {joining.email}</p>
        <h1>Enter the code we emailed you</h1>
        <p className="gate-note">{note}</p>
        <label className="field">
          <span>Six-digit code</span>
          {field}
        </label>
        {joining.error ? <p className="gate-error">{joining.error.message}</p> : null}
        <div className="gate-row">{buttons}</div>
      </form>
    </div>
  );
}

function InviteCard({ title, note, children }) {
  return (
    <div className="gate">
      <div className="gate-card">
        <h1>{title}</h1>
        {note ? <p className="gate-note">{note}</p> : null}
        <div className="gate-row">{children}</div>
      </div>
    </div>
  );
}

/** Signed in through the invitation's form: join, and land in the company. */
function JoinFromLink({ link }) {
  const { refreshOrgs, selectOrg } = useAuth();
  const joining = useInvitationJoin();
  const [failed, setFailed] = useState(false);
  const started = useRef(false);

  async function joined(org) {
    await refreshOrgs();
    if (org?.id) selectOrg(org.id);
    link.clear();
  }

  useEffect(() => {
    if (started.current) return;
    started.current = true;
    joining.join(link.id).then((org) => (org ? joined(org) : null), () => setFailed(true));
  }, []);

  if (joining.codeFor && !failed) {
    return <JoinCodeForm joining={joining} company={link.preview?.company} onJoined={joined} onFailed={() => setFailed(true)} onBack={link.clear} />;
  }
  if (!failed) return <Loading label={`Joining ${link.preview?.company ?? "the company"}…`} />;
  return (
    <InviteCard
      title="We could not join you to this company"
      note={`The invitation may have just expired or been withdrawn. Ask ${link.preview?.company ?? "the company"} to send it again.`}
    >
      <button type="button" className="primary-btn" onClick={link.clear}>Continue</button>
    </InviteCard>
  );
}

/**
 * What an invitation's link shows, or null when the normal app should take
 * over. Nothing here creates a company: the form sends no company name, so
 * neither signUpWithPassword nor ChooseOrgType has one to create.
 */
function inviteLinkScreen(link, status, user, endSession) {
  if (!link.id || status === "loading") return null;
  const { preview } = link;
  const signedIn = status !== "signed-out";
  const again = preview?.company ? `Ask ${preview.company} to send it again.` : "";
  const continueButton = (
    <button type="button" className="primary-btn" onClick={link.clear}>{signedIn ? "Continue" : "Go to log in"}</button>
  );

  if (preview === undefined) return <Loading label="Checking your invitation…" />;
  if (preview === "failed") {
    return (
      <InviteCard title="We couldn't check this invitation" note="Check your connection and try again.">
        <button type="button" className="primary-btn" onClick={link.retry}>Try again</button>
      </InviteCard>
    );
  }
  if (!preview) return <InviteCard title="We couldn't find this invitation" note="The link may be incomplete. Open it again from your email, or ask whoever invited you to send it again.">{continueButton}</InviteCard>;
  if (preview.state === "expired") return <InviteCard title="This invitation has expired" note={again}>{continueButton}</InviteCard>;
  if (preview.state === "withdrawn") return <InviteCard title="This invitation was withdrawn" note={again}>{continueButton}</InviteCard>;
  // Already used: the person only needs to get in.
  if (preview.state === "accepted") return null;

  if (!signedIn) {
    link.cameThroughForm.current = true;
    return <SignIn key={preview.id} invitation={preview} />;
  }
  const address = String(user?.email ?? "").toLowerCase();
  if (address !== preview.email) {
    return (
      <InviteCard
        title={`This invitation is for ${preview.email}`}
        note={`You're signed in as ${address}. To join ${preview.company}, sign out and use that address.`}
      >
        <button type="button" className="primary-btn" onClick={() => { link.cameThroughForm.current = true; endSession(); }}>Sign out and continue</button>
        <button type="button" className="quiet-btn" onClick={link.clear}>Stay signed in</button>
      </InviteCard>
    );
  }
  if (link.cameThroughForm.current) return <JoinFromLink link={link} />;
  // Signed in already, right address: Join is on screen (the card or the banner).
  return null;
}

/**
 * An invitation to this address arrived or was withdrawn while the page is
 * open. The slow re-read is for one expiring, which sends no event.
 */
function useInvitationsLive(email, reread) {
  const latest = useRef(reread);
  latest.current = reread;
  useEffect(() => {
    if (!email) return undefined;
    let timer = null;
    const soon = () => {
      window.clearTimeout(timer);
      timer = window.setTimeout(() => latest.current(), 300);
    };
    const address = email.toLowerCase();
    const channel = supabase
      .channel(`my-invitations:${Math.random().toString(36).slice(2)}`)
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "org_invitations", filter: `email=eq.${address}` }, soon)
      .on("postgres_changes", { event: "UPDATE", schema: "public", table: "org_invitations", filter: `email=eq.${address}` }, soon)
      .subscribe();
    const slow = window.setInterval(() => { if (!document.hidden) latest.current(); }, 60000);
    return () => {
      window.clearTimeout(timer);
      window.clearInterval(slow);
      supabase.removeChannel(channel);
    };
  }, [email]);
}

/** A failure on the recovery card, worded like the sign-up form's. Never the browser's own. */
function companyErrorText(error, kind) {
  const failure = isNoAnswer(error) ? authFailure("company_network") : error;
  const zhPage = new URLSearchParams(window.location.search).get("lang") === "zh"
    || window.localStorage.getItem("factoryLang") === "zh";
  const languages = authLanguages({ factory: kind === "factory", zhPage, browserLanguages: navigator.languages ?? [] });
  return authErrorLines(failure, languages)?.join(" ") ?? failure.message;
}

function ChooseOrgType() {
  const { user, refreshOrgs, lostAccess, noteLostAccess, signOut: endSession } = useAuth();
  // Someone who was in a company goes back to that company's sign-in: an
  // invited member's account may have no type of its own.
  const signOut = () => signOutInto((departure || lostAccess ? lastCompanyKind(user?.id) : null) ?? user?.user_metadata?.account_type ?? portalFromUrl(), endSession);
  // What the signup form already asked. The portal it was filled in decides
  // the side, so someone who signed up here is not asked either question
  // again: their company is created from those answers, and this card shows
  // only if that fails (prefilled), or for an account with no answers
  // (Google, an older signup).
  const signedUpAs = user?.user_metadata ?? {};
  const answeredKind = ["brand", "factory"].includes(signedUpAs.account_type) ? signedUpAs.account_type : null;
  const answeredName = String(signedUpAs.company_name ?? "").trim();
  const [kind, setKind] = useState(answeredKind);
  const [name, setName] = useState(answeredName);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(null);
  const joining = useInvitationJoin();
  // Nothing is drawn until the account has been read: this form must not be
  // on screen, even for a moment, for someone who has left a company.
  const [autoCreating, setAutoCreating] = useState(true);
  const [unreadable, setUnreadable] = useState(false);
  const [attempt, setAttempt] = useState(0);
  // Someone who was invited lands here, and used to be told to create an
  // organisation of their own — the one thing they should not do. The
  // invitation existed in the database and no screen ever showed it.
  const [invitations, setInvitations] = useState([]);
  // The company they were removed from or left. Kept in the database, because
  // state in this tab does not survive a reload, and a reload must not read as
  // a fresh signup. A recorded departure is what separates them from the two
  // people this card is for, who have never been in a company: a signup whose
  // company failed to save, and a first Google sign-in.
  const [departure, setDeparture] = useState(null);
  // "Start my own instead" is an answer to these invitations, not to any later one.
  const [skipped, setSkipped] = useState([]);
  const waiting = invitations.filter((invitation) => !skipped.includes(invitation.id));
  // Not while joining: the accepted invitation's own event would flash the form.
  useInvitationsLive(user?.email, () => {
    if (!busy) listMyInvitations().then(setInvitations).catch(() => {});
  });

  useEffect(() => {
    let cancelled = false;
    Promise.all([
      // A failed read is "don't know": it must not read as "not invited".
      listMyInvitations().catch(() => null),
      // Unknown is not "never left": the card waits for an answer, since a
      // company created by mistake cannot be taken back.
      myLastDeparture(user?.id).catch(() => ({ unknown: true })),
    ])
      .then(async ([pending, gone]) => {
        if (cancelled) return;
        if (!pending || gone?.unknown) {
          setUnreadable(true);
          setAutoCreating(false);
          return;
        }
        setInvitations(pending);
        setUnreadable(false);
        setDeparture(gone);
        // Starting afresh: the name from the signup form may be the company they left.
        if (gone?.byChoice) setName("");
        // An invitation wins: joining is what an invited person should do.
        // Creating from the signup answers is only for someone who just signed up.
        if (pending.length || gone || lostAccess || !answeredKind || !answeredName) {
          setAutoCreating(false);
          return;
        }
        try {
          await createOrg(answeredName, answeredKind);
          await refreshOrgs();
        } catch (createError) {
          if (!cancelled) setError(createError);
        }
        if (!cancelled) setAutoCreating(false);
      });
    return () => { cancelled = true; };
  }, [attempt]);

  // Removed from their company, and not invited anywhere: back to the regular
  // sign-in page (Queena, Nov 6), which says what happened. Someone who left by
  // choice is an account with no company, and may start a new one.
  const goneFrom = departure?.byChoice ? null : departure ? (departure.orgName ?? "your company") : lostAccess;
  const toSignIn = !autoCreating && !unreadable && Boolean(goneFrom) && !waiting.length;
  useEffect(() => {
    if (!toSignIn) return;
    noteLostAccess(goneFrom);
    signOut();
  }, [toSignIn]);

  if (autoCreating || toSignIn) return <Loading label="Setting up your account…" />;

  if (unreadable) {
    return (
      <div className="gate">
        <div className="gate-card">
          <p className="gate-eyebrow">Signed in as {user?.email}</p>
          <h1>Your account didn&rsquo;t load</h1>
          <div className="gate-row">
            <button type="button" className="primary-btn" onClick={() => { setAutoCreating(true); setAttempt((count) => count + 1); }}>Try again</button>
            <button type="button" className="quiet-btn" onClick={signOut}>Sign out</button>
          </div>
        </div>
      </div>
    );
  }

  async function submit(event) {
    event.preventDefault();
    if (!kind || !name.trim() || busy) return;

    setBusy(true);
    setError(null);
    try {
      await createOrg(name, kind);
      await refreshOrgs();
    } catch (createError) {
      setError(createError);
      setBusy(false);
    }
  }

  const goneNotice = goneFrom ? (
    <p className="gate-error" role="status" data-testid="lost-access">
      You no longer have access to {goneFrom}.
    </p>
  ) : null;

  if (waiting.length && joining.codeFor) {
    const company = waiting.find((invitation) => invitation.id === joining.codeFor)?.orgs?.name;
    return (
      <JoinCodeForm
        joining={joining}
        company={company}
        onJoined={() => refreshOrgs()}
        onFailed={(failure) => { joining.cancel(); setError(failure); }}
      />
    );
  }

  if (waiting.length) {
    return (
      <div className="gate">
        <div className="gate-card">
          <p className="gate-eyebrow">Signed in as {user?.email}</p>
          {goneNotice}
          <h1>You have been invited</h1>
          <p className="gate-note">
            Join an organisation that already exists, rather than starting one of your own.
          </p>
          {waiting.map((invitation) => (
            <button
              key={invitation.id}
              type="button"
              className="primary-btn"
              data-testid="accept-invitation"
              disabled={busy}
              onClick={async () => {
                setBusy(true);
                setError(null);
                try {
                  if (await joining.join(invitation.id)) await refreshOrgs();
                  else setBusy(false);
                } catch (failure) {
                  setError(failure);
                  setBusy(false);
                }
              }}
            >
              Join {invitation.orgs?.name ?? "the company"}{invitation.title ? ` as ${invitation.title}` : ""}
            </button>
          ))}
          {error ? <p className="gate-error">{companyErrorText(error, kind)}</p> : null}
          <div className="gate-row">
            {goneFrom ? null : (
              <button type="button" className="quiet-btn" onClick={() => setSkipped(invitations.map((invitation) => invitation.id))}>
                Start my own organisation instead
              </button>
            )}
            <button type="button" className="quiet-btn" onClick={signOut}>Sign out</button>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="gate">
      <form className="gate-card" onSubmit={submit}>
        <p className="gate-eyebrow">Signed in as {user?.email}</p>
        <h1>Which side are you on?</h1>

        <div className="kind-grid">
          <button
            type="button"
            className={`kind-card${kind === "brand" ? " is-selected" : ""}`}
            aria-pressed={kind === "brand"}
            onClick={() => setKind("brand")}
          >
            <strong>I&rsquo;m a brand</strong>
            <span>I want things made. I post requests and choose factories.</span>
          </button>

          <button
            type="button"
            className={`kind-card${kind === "factory" ? " is-selected" : ""}`}
            aria-pressed={kind === "factory"}
            onClick={() => setKind("factory")}
          >
            <strong>I&rsquo;m a factory</strong>
            <span>I make things. I quote on requests and run production.</span>
          </button>
        </div>

        <label className="field">
          <span>{kind === "factory" ? "Factory name" : "Brand name"}</span>
          <input
            type="text"
            value={name}
            onChange={(event) => setName(event.target.value)}
            placeholder={kind === "factory" ? "Your company" : "Your brand"}
            autoComplete="organization"
          />
        </label>

        <button type="submit" className="primary-btn" disabled={!kind || !name.trim() || busy}>
          {busy ? "Creating…" : "Continue"}
        </button>

        {error ? <p className="gate-error">{companyErrorText(error, kind)}</p> : null}

        <button type="button" className="quiet-btn" onClick={signOut}>
          Sign out
        </button>
      </form>
    </div>
  );
}

/**
 * Routed by org type, and gated on onboarding.
 *
 * A profile that has not finished onboarding cannot be browsed or quoted
 * against, so there is nothing useful to show until it is done.
 */
/**
 * Which designed nav item each live path belongs to. Items with no live
 * destination yet are left out of the nav rather than drawn as dead buttons.
 */
const BRAND_NAV_PATHS = {
  Dashboard: "/",
  Quotes: "/rfqs",
  "Production orders": "/orders",
  "Browse vendors": "/browse",
  Conversations: "/messages",
  Saved: "/saved",
  Payments: "/payments",
  Settings: "/team",
};

const FACTORY_NAV_PATHS = {
  Dashboard: "/",
  RFQs: "/rfqs",
  "Production orders": "/orders",
  "Browse RFQs": "/browse",
  Saved: "/saved",
  Conversations: "/messages",
  Payments: "/payout",
  Settings: "/team",
};

function activeNavFor(path, isFactory) {
  if (path === "/" || path === "") return "Dashboard";
  if (path.startsWith("/orders")) return "Production orders";
  if (path.startsWith("/messages")) return "Conversations";
  if (path.startsWith("/team")) return "Settings";
  if (isFactory && path.startsWith("/browse")) return "Browse RFQs";
  if (isFactory && path.startsWith("/saved")) return "Saved";
  // A brand's profile sits under Saved, as in the design, unless it was opened from elsewhere.
  if (isFactory && path.startsWith("/brands")) {
    const from = new URLSearchParams(window.location.search).get("from");
    return from === "order" ? "Production orders" : from === "rfq" ? "RFQs" : "Saved";
  }
  if (isFactory && path.startsWith("/payout")) return "Payments";
  if (isFactory && path.startsWith("/rfqs")) return "RFQs";
  // A vendor's profile sits under Browse vendors, as in the design.
  if (!isFactory && (path.startsWith("/browse") || path.startsWith("/factories"))) return "Browse vendors";
  if (!isFactory && path.startsWith("/saved")) return "Saved";
  if (!isFactory && path.startsWith("/payments")) return "Payments";
  if (!isFactory && path.startsWith("/rfqs")) return "Quotes";
  return "";
}


const initialsOf = (name) =>
  (name ?? "")
    .split(/\s+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((word) => word[0].toUpperCase())
    .join("") || "TS";

/**
 * The designed app frame — side nav, account card, collapse toggle — exactly
 * as the prototypes' App draws it. Every designed page positions itself
 * against this nav, which is why the live pages sat hard against the left
 * edge while it was missing.
 */
function DesignFrame({ activeOrg, orgs, selectOrg, profile, isFactory, onSignOut, children }) {
  const { navigate, path } = useRouter();
  const [collapsed, setCollapsed] = useState(() => window.matchMedia("(max-width: 760px)").matches);

  useEffect(() => {
    const mobileNav = window.matchMedia("(max-width: 760px)");
    const sync = () => setCollapsed(mobileNav.matches);
    mobileNav.addEventListener("change", sync);
    return () => mobileNav.removeEventListener("change", sync);
  }, []);

  const paths = isFactory ? FACTORY_NAV_PATHS : BRAND_NAV_PATHS;
  const language = useUiLanguage();
  const unread = useUnreadMessages(activeOrg.id);
  const items = (isFactory ? factoryNavItems : brandNavItems)
    .filter((item) => paths[item.label])
    .map((item) => (item.label === "Conversations" && unread ? { ...item, badge: unread } : item));
  const accountType = isFactory
    ? (profile?.vendor_kind === "trading_company" ? "Vendor account" : "Factory account")
    : "Brand account";

  return (
    <div className={`app-shell${collapsed ? " nav-collapsed" : ""}${isFactory ? " factory-flow" : ""}`}>
      {isFactory ? <FactoryLanguageLayer language={language} /> : <BrandEnglishLayer />}
      <PrototypeSideNav
        account={{ initials: initialsOf(activeOrg.name), name: activeOrg.name, type: accountType }}
        active={activeNavFor(path, isFactory)}
        ariaLabel={accountType}
        collapsed={collapsed}
        navItems={items}
        onNav={(label) => {
          navigate(paths[label] ?? "/");
          if (window.matchMedia("(max-width: 760px)").matches) setCollapsed(true);
        }}
        // Each side's designed profile page.
        onProfile={() => navigate("/profile")}
        onToggle={() => setCollapsed((value) => !value)}
        onSignOut={onSignOut}
      />
      {!collapsed && (
        <button className="mobile-nav-backdrop" type="button" aria-label="Close navigation" onClick={() => setCollapsed(true)} />
      )}
      {children}
      {orgs.length > 1 && !collapsed ? (
        <select
          className="org-switch shell-org-switch"
          value={activeOrg.id}
          onChange={(event) => selectOrg(event.target.value)}
          aria-label="Active organisation"
        >
          {orgs.map((org) => (
            <option key={org.id} value={org.id}>{org.name}</option>
          ))}
        </select>
      ) : null}
    </div>
  );
}

function Shell() {
  const { activeOrg, orgs, selectOrg, signOut: endSession, user } = useAuth();
  const isFactory = activeOrg.type === "factory";
  const signOut = () => signOutInto(activeOrg.type, endSession);

  const [profile, setProfile] = useState(undefined);
  const [profileError, setProfileError] = useState(null);
  // Staff's answer, for a company still waiting on verification. Without it
  // the finish card said "awaiting verification" to a company staff had asked
  // for more information, or declined.
  const [review, setReview] = useState(null);

  // The other side of a call is shown its time in this person's zone, so the
  // browser's zone is saved once per sign-in (a no-op when unchanged).
  useEffect(() => { saveMyTimeZone(); }, [user?.id]);
  // Emails are written in the language this person chose (中文 or English).
  // A factory's person keeps one language for the screens and the emails
  // (src/lib/ui-language.js), settled below once the company is read. A
  // brand has no language choice: the browser's `factoryLang` belongs to
  // whoever last used the factory side here, so it is not saved for a brand.
  const [languageSettled, setLanguageSettled] = useState(false);
  const onboarding = profile === undefined ? null : !profile?.onboarding_completed_at;
  useEffect(() => {
    if (!isFactory || onboarding === null) return undefined;
    let cancelled = false;
    syncUiLanguage(user?.id, { fromSignUp: onboarding }).finally(() => { if (!cancelled) setLanguageSettled(true); });
    return () => { cancelled = true; };
  }, [isFactory, onboarding, user?.id]);

  const loadProfile = useCallback(() => {
    const load = isFactory ? getFactoryProfile : getBrandProfile;
    load(activeOrg.id)
      .then(async (loaded) => {
        const waiting = loaded && loaded.verification_status !== "verified";
        // A failed read leaves the designed card, never a blank page.
        setReview(waiting ? await getMyReview(activeOrg.id).catch(() => null) : null);
        setProfile(loaded);
      })
      .catch(setProfileError);
  }, [activeOrg.id, isFactory]);

  // Staff's decisions arrive as notifications. Re-read on each one, so the
  // request, the decline or the dashboard appears without a reload — also for
  // a verified company, which a request for more information returns to
  // pending.
  useEffect(() => {
    const channel = supabase
      .channel(`review:${activeOrg.id}:${Math.random().toString(36).slice(2)}`)
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "notifications", filter: `org_id=eq.${activeOrg.id}` }, (change) => {
        if (change.timed || String(change.new?.kind ?? "").startsWith("verification_")) loadProfile();
      })
      .subscribe();
    return () => { supabase.removeChannel(channel); };
  }, [activeOrg.id, loadProfile]);

  useEffect(() => {
    setProfile(undefined);
    setProfileError(null);
    loadProfile();
  }, [loadProfile]);

  const waiting = !profileError && (profile === undefined || (isFactory && !languageSettled));
  useEffect(() => { if (!waiting) doneSettingUp(); }, [waiting]);

  if (profileError) {
    return (
      <div className="gate">
        <div className="gate-card">
          <h1>Could not load {activeOrg.name}</h1>
          <p className="gate-error">{profileError.message}</p>
        </div>
      </div>
    );
  }

  if (waiting) return <Loading label={`Loading ${activeOrg.name}…`} />;

  if (!profile?.onboarding_completed_at) {
    const Onboarding = isFactory ? FactoryOnboarding : BrandOnboarding;
    return <Onboarding org={activeOrg} user={user} onComplete={loadProfile} onSignOut={signOut} review={review} signupUnfinished />;
  }

  if (profile.verification_status !== "verified") {
    const Onboarding = isFactory ? FactoryOnboarding : BrandOnboarding;
    return (
      <Onboarding
        org={activeOrg}
        user={user}
        onComplete={loadProfile}
        onSignOut={signOut}
        review={review}
        // The finish card: a trading company's copy has one card fewer than a factory's.
        initialStep={isFactory ? (profile.vendor_kind === "trading_company" ? 9 : 10) : 9}
        initialCompanyType={profile.vendor_kind === "trading_company" ? "trading" : "factory"}
      />
    );
  }

  return (
    <DesignFrame
      activeOrg={activeOrg}
      orgs={orgs}
      selectOrg={selectOrg}
      profile={profile}
      isFactory={isFactory}
      onSignOut={signOut}
    >
      <TeamNotices />
      <ShellRoutes activeOrg={activeOrg} profile={profile} user={user} isFactory={isFactory} />
    </DesignFrame>
  );
}

/**
 * Two things about this person's teams that can happen while they are in
 * another company's workspace: they were removed from one (said once), or a
 * company invited them (Join / Not now). Not in the design, which has no
 * signed-in invitation at all; drawn as a small card in the app's style.
 */
function TeamNotices() {
  const { user, lostAccess, dismissLostAccess, refreshOrgs, selectOrg } = useAuth();
  const [invitations, setInvitations] = useState([]);
  // "Not now" holds for this visit, also when the list is read again.
  const [notNow, setNotNow] = useState([]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(null);
  const joining = useInvitationJoin();

  useEffect(() => {
    let cancelled = false;
    listMyInvitations().then((rows) => { if (!cancelled) setInvitations(rows); }).catch(() => {});
    return () => { cancelled = true; };
  }, []);

  useInvitationsLive(user?.email, () => {
    if (!busy) listMyInvitations().then(setInvitations).catch(() => {});
  });

  const invitation = invitations.find((row) => !notNow.includes(row.id)) ?? null;
  if (!lostAccess && !invitation) return null;

  async function joined(org) {
    await refreshOrgs();
    if (org?.id) selectOrg(org.id);
    setInvitations((rows) => rows.filter((row) => row.id !== invitation.id));
  }

  function failed(failure) {
    setError(/expired|not found|already used/i.test(failure.message)
      ? "This invitation has expired or was withdrawn. Ask them to send it again."
      : "We could not join you to this company. Try again.");
  }

  async function join() {
    setBusy(true);
    setError(null);
    try {
      const org = await joining.join(invitation.id);
      if (org) await joined(org);
    } catch (failure) {
      failed(failure);
    }
    setBusy(false);
  }

  return (
    <div className="tsc-team-notices" role="status">
      {lostAccess ? (
        <div className="tsc-team-notice">
          <p>You no longer have access to {lostAccess}. Everything you worked on there stays with the company.</p>
          <div className="tsc-team-notice-actions">
            <button type="button" className="quiet-btn" onClick={dismissLostAccess}>OK</button>
          </div>
        </div>
      ) : null}
      {invitation ? (
        <div className="tsc-team-notice">
          <p>
            You're invited to join <strong>{invitation.orgs?.name}</strong>
            {invitation.title ? ` as ${invitation.title}` : ""}.
          </p>
          {error ? <p className="tsc-team-notice-error">{error}</p> : null}
          {joining.codeFor === invitation.id ? (
            <JoinCodeForm
              compact
              joining={joining}
              company={invitation.orgs?.name}
              onJoined={joined}
              onFailed={(failure) => { joining.cancel(); failed(failure); }}
            />
          ) : (
            <div className="tsc-team-notice-actions">
              <button type="button" className="quiet-btn" disabled={busy} onClick={() => setNotNow((ids) => [...ids, invitation.id])}>Not now</button>
              <button type="button" className="primary-btn" disabled={busy} data-testid="join-invited-company" onClick={join}>
                {busy ? "Joining…" : "Join"}
              </button>
            </div>
          )}
        </div>
      ) : null}
    </div>
  );
}

/**
 * What the signed-in user is looking at. Each Phase 2 screen lands here as it
 * is built; until then this is the dashboard plus the admin queue.
 */
/**
 * The prototype's screens navigate with a screen KEY and no entity id
 * (`goTo("projectDetail")`). The real app navigates by path. Until the ported
 * screens carry ids, the translation lives here rather than in each screen.
 */
function navigateFromPrototype(screenKey, navigate) {
  const paths = {
    projects: "/orders",
    rfqs: "/rfqs",
    messages: "/messages",
    home: "/",
    quotes: "/rfqs",
    // The prototype's RFQ flow is a linear wizard with no real form behind it.
    // "describe" is its first step, and it maps to the composer that does.
    describe: "/rfqs/new",
    factoryMarketplace: "/browse",
    profile: "/profile",
    profileCompletion: "/profile/completion",
    notifications: "/notifications",
    // Keys the designed cards emit that used to fall through to the
    // dashboard, which read as a dead button. Without an id they can only
    // reach the list; the cards that know their id call a navigate prop
    // instead (see onViewRfq / onViewProject).
    projectDetail: "/orders",
    contract: "/orders",
    review: "/rfqs",
    invite: "/rfqs",
    saved: "/saved",
    billing: "/payments",
  };
  navigate(paths[screenKey] ?? "/");
}

function ShellRoutes({ activeOrg, profile, user, isFactory }) {
  // listMyOrgs folds the membership role and permissions onto the org. Payout
  // setup stays owner-only; everything else turns on a permission
  // (has_org_permission), and a screen the person may not use says which.
  const isOwner = activeOrg.role === "owner";
  const mayQuote = can(activeOrg, "rfqFlow");
  const quoteFlowOnly = (screen) => (mayQuote ? screen : <NeedsPermission org={activeOrg} perm="rfqFlow" />);
  // The ported screens navigate through this. Without it every goTo() from a
  // designed screen throws and silently does nothing — which the orders slice
  // shipped with, undetected, because the walkthrough reached /orders by URL
  // rather than by clicking the way a person does.
  const { navigate, path } = useRouter();
  const [admin, setAdmin] = useState(false);

  useEffect(() => {
    isPlatformAdmin().then(setAdmin);
  }, [user?.id]);

  // Keyed on the path so navigating away from a crashed screen clears the
  // error rather than showing the crash card on the next screen too.
  const routed = useRoute([
    // Brand-only for now; the factory side of the loop lands next.
    {
      // Slice two: the designed requests screen, live data.
      path: "/rfqs",
      render: () =>
        isFactory ? (
          // The factory's own designed RFQs page: its quotes and invitations.
          <LiveFactoryRfqs org={activeOrg} />
        ) : (
          <LiveRfqs
            org={activeOrg}
            user={user}
            isOwner={mayQuote}
            goTo={(next) => navigateFromPrototype(next, navigate)}
          />
        ),
    },
    {
      path: "/rfqs/new",
      render: () =>
        isFactory ? <NotForThisSide isFactory /> : quoteFlowOnly(
          <LiveComposer org={activeOrg} />
        ),
    },
    {
      path: "/rfqs/:id/edit",
      render: (params) =>
        isFactory ? <NotForThisSide isFactory /> : quoteFlowOnly(
          <LiveComposer org={activeOrg} rfqId={params.id} />
        ),
    },
    {
      path: "/rfqs/:id",
      render: (params) =>
        isFactory ? <NotForThisSide isFactory /> : (
          <main className="home-page">
            <RfqDetail org={activeOrg} rfqId={params.id} isFactory={false} profile={profile} />
          </main>
        ),
    },
    {
      path: "/browse",
      render: () =>
        isFactory ? <LiveBrowse org={activeOrg} profile={profile} /> : <LiveBrandBrowse org={activeOrg} user={user} />,
    },
    {
      // Browse vendors as the design's directory list. Before /browse/:id,
      // which is a factory's view of one request.
      path: "/browse/list",
      render: () =>
        isFactory ? <NotForThisSide isFactory /> : <LiveBrandBrowse org={activeOrg} user={user} view="list" />,
    },
    {
      path: "/rfqs/:id/invite",
      // The invite step is part of the composer now, because that is where the
      // design puts it and where its visibility toggle lives. Arriving here
      // from an old link resumes the composer at that step.
      render: (params) =>
        isFactory ? <NotForThisSide isFactory /> : quoteFlowOnly(
          <LiveComposer org={activeOrg} rfqId={params.id} />
        ),
    },
    {
      path: "/rfqs/:id/quotes",
      render: (params) =>
        isFactory ? <NotForThisSide isFactory /> : <LiveQuotes rfqId={params.id} />,
    },
    {
      // One quote in full — the design's "Review quote".
      path: "/rfqs/:id/quotes/:quoteId",
      render: (params) =>
        isFactory ? <NotForThisSide isFactory /> : <LiveQuoteDetail rfqId={params.id} quoteId={params.quoteId} />,
    },
    {
      // The contract step: the terms read back, then award_quote.
      path: "/rfqs/:id/quotes/:quoteId/contract",
      render: (params) =>
        isFactory ? <NotForThisSide isFactory /> : (
          <LiveContract rfqId={params.id} quoteId={params.quoteId} isOwner={mayQuote} orgName={activeOrg.name} />
        ),
    },
    {
      path: "/browse/:id/quote",
      render: (params) =>
        isFactory ? quoteFlowOnly(<LiveQuoteForm org={activeOrg} rfqId={params.id} profile={profile} />) : <NotForThisSide isFactory={false} />,
    },
    {
      path: "/saved",
      render: () =>
        isFactory ? <LiveSaved org={activeOrg} /> : <LiveSavedVendors org={activeOrg} />,
    },
    {
      path: "/payments/:orderId/:paymentId",
      render: (params) => isFactory
        ? <NotForThisSide isFactory />
        : <LiveBrandPaymentDetail orderId={params.orderId} paymentId={params.paymentId} />,
    },
    {
      // The brand's payments and discount codes. A factory's money page is
      // /payout (its bank details), so it goes there.
      path: "/payments",
      render: () =>
        isFactory ? <PayoutRedirect navigate={navigate} /> : <LiveBrandPayments org={activeOrg} />,
    },
    {
      // The design's third step: the total the brand will see, and what
      // sending costs, before either happens.
      path: "/browse/:id/quote/review",
      render: (params) =>
        isFactory
          ? quoteFlowOnly(<LiveQuoteReview org={activeOrg} rfqId={params.id} profile={profile} isOwner={can(activeOrg, "settingsAccess")} />)
          : <NotForThisSide isFactory={false} />,
    },
    {
      path: "/browse/:id/quote/sent",
      render: (params) =>
        isFactory ? <LiveQuoteSent org={activeOrg} rfqId={params.id} profile={profile} /> : <NotForThisSide isFactory={false} />,
    },
    {
      // Production orders are ONE namespace for both sides, unlike /rfqs and
      // /browse. An order is a single row with two parties, and a link a brand
      // pastes to its factory has to open.
      // Slice one of the port: the designed orders screen, live data.
      path: "/orders",
      // The factory's own designed list brings its own <main>.
      render: () => isFactory ? (
        <LiveFactoryOrders org={activeOrg} user={user} onViewOrder={(project) => navigate(`/orders/${project.id}`)} />
      ) : (
        <LiveBrandOrders
          org={activeOrg}
          user={user}
          goTo={(next) => navigateFromPrototype(next, navigate)}
          onViewOrder={(project) => navigate(project?.id ? `/orders/${project.id}` : "/orders")}
        />
      ),
    },
    {
      // The detail and its two tabs are one screen; the path says which tab is
      // open so a link to an order's files or contract lands on them.
      path: "/orders/:id",
      render: (params) => (
        <LiveOrderDetail org={activeOrg} orderId={params.id} isFactory={isFactory} isOwner={isOwner} />
      ),
    },
    {
      // Brands manage an active order's non-commercial milestone details here;
      // types and payment amounts remain locked to the agreed order.
      path: "/orders/:id/schedule",
      render: (params) => (
        <main className="rfqs-page">
          <ScheduleEditor orderId={params.id} isFactory={isFactory} onAgreed={() => navigate(`/orders/${params.id}`)} />
        </main>
      ),
    },
    {
      path: "/orders/:id/messages",
      // The order's conversation opens on the designed messages screen rather
      // than a tab inside the order, which is where a conversation lives.
      render: (params) => (
        <main className={isFactory ? "messages-page factory-messages-page" : "messages-page"}>
          <LiveMessages org={activeOrg} orderId={params.id} isFactory={isFactory} user={user} />
        </main>
      ),
    },
    {
      path: "/orders/:id/files",
      render: (params) => (
        <LiveOrderDetail org={activeOrg} orderId={params.id} isFactory={isFactory} isOwner={isOwner} tab="files" />
      ),
    },
    {
      path: "/orders/:id/contract",
      render: (params) => (
        <LiveOrderDetail org={activeOrg} orderId={params.id} isFactory={isFactory} isOwner={isOwner} tab="contract" />
      ),
    },
    {
      // A step is a pop-up over its order, not a page of its own: this is the
      // address notifications and "View all updates" use.
      path: "/orders/:id/milestones/:mid",
      render: (params) => (
        <LiveOrderDetail org={activeOrg} orderId={params.id} isFactory={isFactory} isOwner={isOwner} step={params.mid} />
      ),
    },
    {
      // A deliberate crash, so the boundary and the reporter can be verified
      // rather than assumed. Dev only — it is a self-test, not a feature.
      path: "/__crash",
      render: () => {
        if (!import.meta.env.DEV) return <NotForThisSide isFactory={isFactory} />;
        throw new Error("Deliberate crash from /__crash — this is a self-test.");
      },
    },
    // The company's own profile: a manufacturer's, a trading company's or a
    // brand's design, each with its completion page and edit dialogs.
    ...(isFactory
      ? [
        { path: "/profile", render: () => <LiveFactoryProfile org={activeOrg} /> },
        { path: "/profile/completion", render: () => <LiveFactoryProfile org={activeOrg} page="completion" /> },
        { path: "/profile/edit/:editor", render: (params) => <LiveFactoryProfile org={activeOrg} editor={params.editor} /> },
      ]
      : [
        { path: "/profile", render: () => <LiveBrandProfile org={activeOrg} /> },
        { path: "/profile/completion", render: () => <LiveBrandProfile org={activeOrg} page="completion" /> },
        { path: "/profile/edit/:editor", render: (params) => <LiveBrandProfile org={activeOrg} editor={params.editor} /> },
      ]),
    {
      // A brand's profile as a vendor sees it. `?from=` says where it was
      // opened, for the design's back link.
      path: "/brands/:id",
      render: (params) =>
        isFactory ? (
          <LiveFactoryBrandProfile
            key={params.id}
            org={activeOrg}
            user={user}
            brandOrgId={params.id}
            from={new URLSearchParams(window.location.search).get("from")}
          />
        ) : <NotForThisSide isFactory={false} />,
    },
    {
      // A vendor's profile as a brand sees it. `?from=` says where it was
      // opened, for the design's back link.
      path: "/factories/:id",
      render: (params) =>
        isFactory ? <NotForThisSide isFactory /> : (
          <LiveBrandFactoryProfile
            key={params.id}
            org={activeOrg}
            user={user}
            vendorOrgId={params.id}
            from={new URLSearchParams(window.location.search).get("from")}
          />
        ),
    },
    { path: "/settings", render: () => <RedirectTo navigate={navigate} to="/team" /> },
    {
      path: "/team",
      render: () => (
        <main className={isFactory ? "settings-page-shell factory-settings-page" : "settings-page-shell"}>
          <LiveSettings org={activeOrg} isFactory={isFactory} />
        </main>
      ),
    },
    {
      path: "/messages",
      render: () => (
        <main className={isFactory ? "messages-page factory-messages-page" : "messages-page"}>
          <LiveMessages org={activeOrg} isFactory={isFactory} user={user} />
        </main>
      ),
    },
    {
      path: "/messages/:id",
      render: (params) => (
        <main className={isFactory ? "messages-page factory-messages-page" : "messages-page"}>
          <LiveMessages org={activeOrg} threadId={params.id} isFactory={isFactory} user={user} />
        </main>
      ),
    },
    {
      // A factory has to be able to say where its money goes, or nobody can
      // pay it. Registered before the :id routes so "payout" is never read as
      // an order id.
      path: "/payout",
      render: () => <main className="home-page"><PayoutDetails org={activeOrg} isFactory={isFactory} isOwner={isOwner} /></main>,
    },
    {
      path: "/orders/:id/payments/:pid",
      render: (params) =>
        // A factory is told about the brand's payments (funded, failed,
        // refunded, paid out) and the link is the payment's; its own view of
        // that payment is the order page.
        isFactory
          ? <OrderRedirect navigate={navigate} orderId={params.id} />
          // Due or failed: the designed Fund screen (Stripe). Anything else
          // has nothing to pay and shows where the payment stands.
          : (
            <LiveFund
              orderId={params.id}
              paymentId={params.pid}
              fallback={<LiveBrandPaymentDetail orderId={params.id} paymentId={params.pid} />}
            />
          ),
    },
    {
      path: "/browse/:id",
      render: (params) =>
        isFactory ? (
          <LiveRequestView org={activeOrg} user={user} rfqId={params.id} profile={profile} />
        ) : <NotForThisSide isFactory={false} />,
    },
    {
      // Notifications are the designed Activity drawer behind each
      // dashboard's bell; there is no page of them. This address (old links,
      // the prototype's "notifications" key) opens the dashboard with the
      // drawer open.
      path: "/notifications",
      render: () => <ActivityRedirect navigate={navigate} />,
    },
    {
      render: () =>
        isFactory ? (
          <LiveFactoryHome org={activeOrg} profile={profile} />
        ) : (
          <main className="home-page">
            <LiveHome
              org={activeOrg}
              isFactory={isFactory}
              goTo={(next) => navigateFromPrototype(next, navigate)}
              // The designed cards carry ids; the screen keys do not, which is
              // why "View quote" used to land back on the list it came from.
              onViewRfq={(rfq) => navigate(rfq?.id ? `/rfqs/${rfq.id}/quotes` : "/rfqs")}
              onViewProject={(project) => navigate(project?.id ? `/orders/${project.id}` : "/orders")}
            />
          </main>
        ),
    },
  ]);

  // A crash in one screen must not take the shell, the navigation and the
  // sign-out button with it. Keyed on the path so navigating away from a
  // broken screen clears the error instead of showing the crash card again.
  return <ErrorBoundary key={path} label="This screen">{routed}</ErrorBoundary>;
}

/** A factory's Payments item is /payout; a brand's address sends it there. */
function PayoutRedirect({ navigate }) {
  useEffect(() => {
    navigate("/payout", { replace: true });
  }, [navigate]);
  return null;
}

function RedirectTo({ navigate, to }) {
  useEffect(() => {
    navigate(to, { replace: true });
  }, [navigate, to]);
  return null;
}

/** /notifications: the dashboard, with its Activity drawer open (useActivity). */
function ActivityRedirect({ navigate }) {
  useEffect(() => {
    navigate("/?activity=open", { replace: true });
  }, [navigate]);
  return null;
}

function OrderRedirect({ navigate, orderId }) {
  useEffect(() => {
    navigate(`/orders/${orderId}`, { replace: true });
  }, [navigate, orderId]);
  return null;
}

/**
 * A screen this person's company has not given them (Quote flow, RFQ flow…):
 * said in words, with the way back, instead of a form the database refuses.
 */
function NeedsPermission({ org, perm }) {
  const { navigate } = useRouter();
  return (
    <main className="home-page">
      <div className="rfq-page">
        <button type="button" className="quiet-btn" onClick={() => window.history.length > 1 ? window.history.back() : navigate("/")}>← Back</button>
        <h1>Not available to you</h1>
        <p className="muted" data-testid="needs-permission">{needsPermission(org, perm)}</p>
      </div>
    </main>
  );
}

/**
 * A review email's button carries the company it is about. For a member, that
 * company is selected, whichever was active. Anyone else signed in here (staff
 * in the console, another company's person) is told, instead of landing on
 * their own pages with no word of why. No design draws this; see CLAUDE.md.
 * It only explains: what the person can read is still up to the database.
 */
function ReviewLinkGate({ children }) {
  const { orgs, selectOrg, logInAnotherAccountHere, user } = useAuth();
  const [target, setTarget] = useState(reviewOrgFromUrl);
  const member = Boolean(target && orgs.some((org) => org.id === target));

  useEffect(() => {
    if (!member) return;
    // The onboarding card has no company switcher, so a saved choice would
    // leave someone in two companies parked on this one.
    selectOrg(target, { remember: false });
    clearReviewOrgFromUrl();
    setTarget(null);
  }, [member, target, selectOrg]);

  if (!target || member) return children;
  return (
    <main className="brand-onboarding-page">
      <header className="brand-onboarding-topbar">
        <img src="/assets/logo.svg" alt="The Sourcing Club" />
      </header>
      <section className="auth-card review-link-gate" aria-label="This link is for another account">
        <div className="review-link-gate-status">
          <img src="/assets/prototype-icons/circle-warning.svg" alt="" />
          <h1>This link is for another account</h1>
          <p>You're signed in as {user?.email}.</p>
        </div>
        {/* This tab only: a new tab reads the browser's remembered sign-in,
            which may not be the account the email was sent to, and every
            other tab keeps it. The link stays in the address. */}
        <button className="auth-submit" type="button" onClick={() => logInAnotherAccountHere()}>Log in with another account</button>
        <p className="auth-alt-signin">
          <button type="button" onClick={() => { clearReviewOrgFromUrl(); setTarget(null); }}>Stay signed in as me</button>
        </p>
      </section>
    </main>
  );
}

function NotForThisSide() {
  const { navigate } = useRouter();
  // A previous account's deep link can survive sign-in or an org switch.
  // Keep the role guard, but replace the stale history entry with this
  // account's dashboard so Back cannot bounce into the same dead end.
  useEffect(() => {
    navigate("/", { replace: true });
  }, [navigate]);
  return null;
}


/**
 * Platform staff have no brand or factory org, so the admin tool cannot live
 * behind the org gate — requiring one locked the only people who can use it
 * out of it. Checked here, above everything except being signed in.
 */
function AdminGate({ children, noOrg = false }) {
  const { path } = useRouter();
  const [admin, setAdmin] = useState(null);

  useEffect(() => {
    isPlatformAdmin().then(setAdmin);
  }, []);

  // Staff with no company work in the console. They were offered "Which side
  // are you on?" here and could create a company, which would then leak into
  // current_org_ids() and every `or is_platform_admin()` branch (create_org
  // refuses them too). Asked before that screen mounts, since it can create
  // a company from the signup details by itself.
  const staffWithoutOrg = noOrg && !path.startsWith("/admin") && admin === true;
  useEffect(() => {
    if (staffWithoutOrg) window.location.replace("/admin.html");
  }, [staffWithoutOrg]);
  if (noOrg && !path.startsWith("/admin")) {
    if (admin === null) return <Loading label="Checking your access…" />;
    if (admin) return <Loading label="Opening the admin console…" />;
  }

  if (!path.startsWith("/admin")) return children;
  if (admin === null) return <Loading label="Checking your access…" />;
  if (!admin) {
    return (
      <div className="gate">
        <div className="gate-card">
          <h1>Not your page</h1>
          <p className="gate-note">
            The admin tools are limited to platform staff. If that should include you, someone
            with database access has to add you.
          </p>
        </div>
      </div>
    );
  }
  return <AdminPermissionsScope><AdminRoutes /></AdminPermissionsScope>;
}

/**
 * Verification review moved to /admin.html — Queena's operations workspace, on
 * the Phase 6 RPCs. The hand-built queue that used to live here is gone rather
 * than kept alongside it: two verification surfaces means a decision recorded
 * in one that the other does not show.
 *
 * Payments did NOT move, because the designs have no payments queue. Confirming
 * that money arrived is a required step in the workflow — platform staff have
 * no org and cannot be notified, so a payment sits at 'sent' until someone
 * opens this — and deleting the only screen that does it to match a design
 * that does not cover it would stop the product working. It stays until there
 * is a designed replacement.
 */
function AdminRoutes() {
  return useRoute([
    { path: "/admin/payments", render: () => <AdminPayments /> },
    { path: "/admin/disputes", render: () => <Suspense fallback={null}><AdminDisputes /></Suspense> },
    { path: "/admin/disputes/:id", render: ({ id }) => <Suspense fallback={null}><AdminDisputes id={id} /></Suspense> },
    { render: () => <AdminConsoleRedirect /> },
  ]);
}

function AdminConsoleRedirect() {
  useEffect(() => {
    window.location.replace("/admin.html");
  }, []);

  return <Loading label="Opening the operations workspace…" />;
}

function App() {
  const { status: signInStatus, error, activeOrg, user, signUpLink, signUpCode, signOut: endSession } = useAuth();
  // The code card stays on screen until the page after it is ready.
  const status = signUpCode ? "signed-out" : signInStatus;
  const inviteLink = useInviteLink();
  const inviteScreen = inviteLinkScreen(inviteLink, status, user, endSession);
  // A link that has done its job leaves the address, so a refresh is ordinary.
  useEffect(() => {
    if (!inviteLink.id || status === "loading" || inviteLink.preview === undefined || inviteScreen) return;
    inviteLink.clear();
  }, [inviteLink.id, inviteLink.preview, status, Boolean(inviteScreen)]);
  const requestedAuthMode = new URLSearchParams(window.location.search).get("mode");
  const isPublicAuthEntry = requestedAuthMode === "login" || requestedAuthMode === "signup";

  /**
   * A password-reset link signs the user in and comes back with ?reset=1.
   * Without this the session would simply drop them at their dashboard and
   * the password they came to change would stay as it was.
   *
   * Held in state, not read from the URL each render, so clearing the query
   * string after saving does not bounce them back here.
   */
  const [resetting, setResetting] = useState(
    () => new URLSearchParams(window.location.search).get("reset") === "1",
  );

  if (status === "unconfigured") return <SetupNeeded />;
  if (signUpLink) return <ConfirmEmailLink />;
  // Terms and Privacy are public: signup links here before an account exists,
  // and a signed-in reader should land on the same page, not the dashboard.
  if (new URLSearchParams(window.location.search).has("legal")) {
    return <Suspense fallback={<Loading label="Opening the document…" />}><LegalPage /></Suspense>;
  }
  // Landing-page CTAs explicitly ask for a public login or signup screen.
  // Render that screen immediately while Supabase restores any old browser
  // session in the background; a stale refresh token must not turn the public
  // account-creation route into an endless loading gate. Once authentication
  // succeeds and the provider becomes ready, the normal workspace still wins.
  if (status === "loading" && isPublicAuthEntry) return <SignIn />;
  if (status === "loading") return <Loading label="Checking your session…" />;
  // A new password comes before joining: the old one may be gone already.
  if (inviteScreen && !(resetting && user)) return inviteScreen;
  if (status === "signed-out") return <SignIn />;
  if (resetting) {
    return (
      <SetNewPassword
        onDone={() => {
          const url = new URL(window.location.href);
          url.searchParams.delete("reset");
          window.history.replaceState(null, "", url.toString());
          setResetting(false);
        }}
      />
    );
  }
  // Reachable before an org exists, and deliberately so.
  if (status === "no-org") return <ReviewLinkGate><AdminGate noOrg><ChooseOrgType /></AdminGate></ReviewLinkGate>;
  if (status === "error") {
    return (
      <div className="gate">
        <div className="gate-card">
          <h1>Something went wrong</h1>
          <p className="gate-error">{error?.message}</p>
        </div>
      </div>
    );
  }
  // Belt and braces: "ready" with no active org should be unreachable, but
  // rendering the shell in that state is a blank page rather than an error, so
  // it is worth one line to make it impossible.
  if (!activeOrg) return <Loading label="Loading your account…" />;

  return (
    <ReviewLinkGate>
      <AdminGate>
        {/* A new company starts from the loading card: one company's layout is
            never rendered under another's name. */}
        <Shell key={activeOrg.id} />
      </AdminGate>
    </ReviewLinkGate>
  );
}

// Two boundaries, not one. The outer catches anything in the router, the auth
// provider or the shell itself; the inner one (around each route, below) keeps
// a single broken screen from taking the whole application down with it.
createRoot(document.getElementById("root")).render(
  <ErrorBoundary label="The Sourcing Club">
    <RouterProvider>
      <AuthProvider>
        <App />
      </AuthProvider>
    </RouterProvider>
  </ErrorBoundary>,
);
