import React, { useRef, useState } from "react";
import "./auth-screen.css";
import { authErrorLines, authLanguages } from "./auth-messages.mjs";
import { TurnstileSlot, useSignUpCheckStatus } from "./TurnstileSlot.jsx";
import { takeSignUpCheck, turnstileSiteKey } from "../lib/turnstile.mjs";

function GoogleMark() {
  return (
    <svg viewBox="0 0 24 24" aria-hidden="true">
      <path fill="#4285F4" d="M21.6 12.23c0-.71-.06-1.4-.18-2.07H12v3.91h5.38a4.6 4.6 0 0 1-2 3.02v2.54h3.24c1.9-1.75 2.98-4.33 2.98-7.4Z" />
      <path fill="#34A853" d="M12 22c2.7 0 4.98-.9 6.63-2.37l-3.24-2.54c-.9.6-2.05.96-3.39.96-2.6 0-4.81-1.76-5.6-4.12H3.05v2.62A10 10 0 0 0 12 22Z" />
      <path fill="#FBBC05" d="M6.4 13.93A6.01 6.01 0 0 1 6.08 12c0-.67.11-1.33.32-1.93V7.45H3.05A10 10 0 0 0 2 12c0 1.63.39 3.17 1.05 4.55l3.35-2.62Z" />
      <path fill="#EA4335" d="M12 5.95c1.47 0 2.79.5 3.82 1.5l2.88-2.87A9.64 9.64 0 0 0 12 2a10 10 0 0 0-8.95 5.45l3.35 2.62c.79-2.36 3-4.12 5.6-4.12Z" />
    </svg>
  );
}

/**
 * The login and signup screen for both portals.
 *
 * Mounted twice, like every other designed screen: the prototypes pass nothing
 * and it behaves as it always did — fill anything in, press the button, land
 * on the next screen. app.html passes `onAuthenticate` an async function and
 * the form becomes real, with the submitted values, a busy state and whatever
 * the server said.
 *
 * The fields are uncontrolled and read from the form on submit rather than
 * held in state per keystroke. That keeps the prototype's behaviour identical
 * and the diff small.
 */
export function AuthScreen({
  accountType,
  initialMode = "login",
  onModeChange,
  onAuthenticate,
  onForgotPassword,
  onEmailCode,
  busy = false,
  error = null,
  notice = null,
  googleEnabled = true,
  minPasswordLength = 8,
  // Both links point at the prototypes by default, which is where they lead
  // today. app.html passes its own so the live portals switch to each other
  // rather than dropping a signed-up user into a mock.
  homeHref,
  switchPortalHref,
  // The published Terms and Privacy pages live in app.html, which reads them
  // from the database; override only to point somewhere else.
  termsHref,
  privacyHref,
  // Staff accounts are provisioned by an administrator, so this variant is
  // login-only and does not offer the public account or portal switches.
  staff = false,
  // Shown under the card. app.html puts the test sites' demo sign-in here;
  // the prototypes pass nothing.
  footer = null,
  // "Keep me logged in", controlled. app.html passes both so the demo
  // sign-in under the card and the emailed-code sign-in honour the same box
  // as the form; the prototypes pass neither and the box is its own.
  keepSignedIn,
  onKeepSignedInChange,
  // Live, from an invitation's email link: { company, email, name }. The
  // invitation answers who and where, so no company is asked for and the address
  // is fixed. The prototypes pass none.
  invitation = null,
}) {
  const [mode, setMode] = useState(initialMode);
  const [showPassword, setShowPassword] = useState(false);
  const isSignup = !staff && mode === "signup";
  const isFactory = accountType === "factory";
  const home = homeHref ?? (isFactory ? "/factory-prototype.html?screen=login" : "/prototype.html?screen=login");
  const otherPortal = switchPortalHref ?? (isFactory ? "/prototype.html?screen=login" : "/factory-prototype.html?screen=login");
  const audience = staff ? "staff" : isFactory ? "factory" : "brand";
  const audienceLabel = staff ? "staff" : isFactory ? "vendor" : "brand";
  const isZh = !staff && isFactory && (
    new URLSearchParams(window.location.search).get("lang") === "zh"
    || window.localStorage.getItem("factoryLang") === "zh"
  );
  const copy = isZh ? {
    close: "关闭并返回首页",
    storyLabel: "供应商工作台",
    storyTitle: "对接优质品牌，建立合适的长期合作。",
    storyBody: "在一个可信赖的工作台中管理询盘、报价、产能和生产合作。",
    proofTitle: "为生产合作伙伴打造",
    proofBody: "展示你的生产能力，对接更匹配的合作机会。",
    mobilePortal: "供应商入口",
    accountPill: "供应商",
    signupTitle: "创建供应商账户",
    loginTitle: "欢迎回来",
    signupIntro: "设置供应商工作台并继续完善资料。",
    loginIntro: "登录以继续进入供应商工作台。",
    google: "使用 Google 继续",
    divider: "或使用邮箱继续",
    name: "姓名",
    namePlaceholder: "你的姓名",
    company: "公司名称",
    companyPlaceholder: "你的公司",
    email: "工作邮箱",
    password: "密码",
    newPasswordPlaceholder: `至少 ${minPasswordLength} 个字符`,
    passwordPlaceholder: "输入密码",
    show: "显示",
    hide: "隐藏",
    keepSignedIn: "保持登录状态",
    forgot: "忘记密码？",
    emailCode: "邮件发送登录验证码",
    creating: "正在创建账户…",
    loggingIn: "正在登录…",
    createAccount: "创建账户",
    login: "登录",
    legalPrefix: "创建账户即表示你同意我们的",
    terms: "条款",
    and: "和",
    privacy: "隐私政策",
    existing: "已有账户？",
    newUser: "第一次使用 The Sourcing Club？",
    brandPortalPrompt: "寻找品牌入口？",
    switchPortal: "切换入口",
  } : null;

  const changeMode = (nextMode) => {
    setMode(nextMode);
    setShowPassword(false);
    onModeChange?.(nextMode);
    window.scrollTo({ top: 0, behavior: "smooth" });
  };

  // Live sign-up only: Cloudflare's check (src/lib/turnstile.mjs) runs while
  // the form is open; a press waits for its answer before anything is sent.
  const checksSignUp = isSignup && Boolean(onAuthenticate) && Boolean(turnstileSiteKey);
  const checkStatus = useSignUpCheckStatus();
  const [awaitingCheck, setAwaitingCheck] = useState(false);
  const pressed = useRef(false);
  // While Cloudflare's box waits for a tick the button keeps its own words:
  // the person has to tick the box, and nothing is being created yet.
  const working = busy || (awaitingCheck && checkStatus !== "interactive");

  const submit = async (event) => {
    event.preventDefault();
    if (busy || pressed.current) return;
    // Read the values off the form itself. The prototype ignores them, which
    // is why they were never collected before.
    const form = new FormData(event.currentTarget);
    let securityCheck;
    if (checksSignUp) {
      pressed.current = true;
      setAwaitingCheck(true);
      try {
        securityCheck = await takeSignUpCheck();
      } finally {
        pressed.current = false;
        setAwaitingCheck(false);
      }
    }
    onAuthenticate?.({
      mode,
      accountType,
      email: String(form.get("email") ?? ""),
      password: String(form.get("password") ?? ""),
      fullName: String(form.get("fullName") ?? ""),
      companyName: String(form.get("companyName") ?? ""),
      keepSignedIn: form.get("keepSignedIn") === "on",
      ...(securityCheck ? { securityCheck } : {}),
    });
  };

  return (
    <main className={`auth-page auth-page-${audience}`}>
      <section className="auth-story" aria-label={`${audienceLabel} account benefits`}>
        <a className="auth-logo" href={home}>
          <img src="/assets/logo.svg" alt="The Sourcing Club" />
        </a>
        <div className="auth-story-copy">
          <span>{staff ? "The operations workspace" : copy?.storyLabel ?? (isFactory ? "The vendor workspace" : "The brand workspace")}</span>
          <h1>{staff ? "Platform staff sign-in." : copy?.storyTitle ?? (isFactory ? "Meet serious brands. Grow the right partnerships." : "Find the right factory. Build with confidence.")}</h1>
          <p>{staff ? "Review companies, work the verification queue, and confirm payments." : copy?.storyBody ?? (isFactory ? "Manage enquiries, quotes, capacity, and production relationships in one trusted workspace." : "Create clear briefs, compare trusted factories, and keep every production step in one place.")}</p>
        </div>
        <div className="auth-story-proof">
          <strong>{staff ? "Internal use only" : copy?.proofTitle ?? (isFactory ? "Built for production partners" : "Built for growing brands")}</strong>
          <span>{staff ? "This workspace is restricted to The Sourcing Club staff accounts." : copy?.proofBody ?? (isFactory ? "Show your capabilities and connect with better-fit opportunities." : "Move from idea to production with clearer decisions and fewer surprises.")}</span>
        </div>
      </section>

      <section className="auth-workspace">
        <a className="auth-close" href={home} aria-label={copy?.close ?? "Close and return to homepage"}>
          <img src="/assets/prototype-icons/close.svg" alt="" />
        </a>

        <div className="auth-mobile-logo">
          <img src="/assets/logo.svg" alt="The Sourcing Club" />
          <span>{staff ? "Admin portal" : copy?.mobilePortal ?? (isFactory ? "Vendor portal" : "Brand portal")}</span>
        </div>

        <div className="auth-card">
          <header className="auth-card-header">
            <span className="auth-account-pill">{staff ? "For platform staff" : copy?.accountPill ?? (isFactory ? "For vendors" : "For brands")}</span>
            <h2>{invitation ? (isSignup ? (isZh ? `加入 ${invitation.company}` : `Join ${invitation.company}`) : (isZh ? `登录以加入 ${invitation.company}` : `Log in to join ${invitation.company}`)) : staff ? "Admin sign-in" : copy ? (isSignup ? copy.signupTitle : copy.loginTitle) : (isSignup ? `Create your ${audienceLabel} account` : "Welcome back")}</h2>
            <p>{invitation ? (isSignup ? (isZh ? "设置密码即可加入，之后用此邮箱登录。" : "Create a password to join. You'll log in with this address.") : (isZh ? "登录您的账户即可加入。" : "Log in to your account to join.")) : staff ? "Sign in with your staff account to open the operations workspace." : copy ? (isSignup ? copy.signupIntro : copy.loginIntro) : (isSignup ? `Set up your ${audienceLabel} workspace and continue to your profile.` : `Log in to continue to your ${audienceLabel} workspace.`)}</p>
          </header>

          {googleEnabled && (
            <>
              <button className="auth-google-button" type="button" disabled={busy} onClick={() => onAuthenticate?.({ mode, accountType, provider: "google" })}>
                <GoogleMark />
                {copy?.google ?? "Continue with Google"}
              </button>

              <div className="auth-divider"><span>{copy?.divider ?? "or continue with email"}</span></div>
            </>
          )}

          <form className="auth-form" onSubmit={submit}>
            {isSignup && (
              <div className={invitation ? undefined : "auth-field-row"}>
                <label className="auth-field">
                  <span>{copy?.name ?? "Your name"}</span>
                  <input type="text" name="fullName" defaultValue={invitation?.name ?? undefined} placeholder={copy?.namePlaceholder ?? "Your full name"} autoComplete="name" required />
                </label>
                {!invitation && <label className="auth-field">
                  <span>{copy?.company ?? (isFactory ? "Company name" : "Brand name")}</span>
                  <input type="text" name="companyName" placeholder={copy?.companyPlaceholder ?? (isFactory ? "Your company" : "Your brand")} autoComplete="organization" required />
                </label>}
              </div>
            )}

            <label className="auth-field">
              <span>{copy?.email ?? "Work email"}</span>
              <input type="email" name="email" {...(invitation ? { defaultValue: invitation.email, readOnly: true } : {})} placeholder="you@company.com" autoComplete="email" required />
            </label>

            <label className="auth-field">
              <span>{copy?.password ?? "Password"}</span>
              <span className="auth-password-control">
                <input type={showPassword ? "text" : "password"} name="password" placeholder={isSignup ? (copy?.newPasswordPlaceholder ?? `At least ${minPasswordLength} characters`) : (copy?.passwordPlaceholder ?? "Enter your password")} minLength={isSignup ? minPasswordLength : undefined} autoComplete={isSignup ? "new-password" : "current-password"} required />
                <button type="button" onClick={() => setShowPassword((value) => !value)}>{showPassword ? (copy?.hide ?? "Hide") : (copy?.show ?? "Show")}</button>
              </span>
            </label>

            {!isSignup && (
              <div className="auth-form-options">
                <label><input type="checkbox" name="keepSignedIn" {...(onKeepSignedInChange ? { checked: Boolean(keepSignedIn), onChange: (event) => onKeepSignedInChange(event.target.checked) } : { defaultChecked: true })} /> <span>{copy?.keepSignedIn ?? "Keep me logged in"}</span></label>
                <button type="button" onClick={() => onForgotPassword?.()}>{copy?.forgot ?? "Forgot password?"}</button>
              </div>
            )}

            {notice && <p className="auth-notice" role="status">{notice}</p>}
            {error && <p className="auth-error" role="alert">{(authErrorLines(error, authLanguages({ factory: isFactory && !staff, zhPage: isZh, browserLanguages: navigator.languages ?? [] })) ?? [error.message ?? String(error)]).map((line) => <span key={line} className="auth-error-line">{line}</span>)}</p>}

            {checksSignUp && <TurnstileSlot />}

            <button className="auth-submit" type="submit" disabled={working}>
              {working ? (isSignup ? (copy?.creating ?? "Creating your account…") : (copy?.loggingIn ?? "Logging in…")) : isSignup ? (copy?.createAccount ?? "Create account") : (copy?.login ?? "Log in")}
            </button>

            {!isSignup && onEmailCode && (
              <p className="auth-alt-signin">
                <span>{isZh ? "或" : "or"}</span>
                <button
                  type="button"
                  disabled={busy}
                  onClick={(event) => {
                    const form = event.currentTarget.closest("form");
                    onEmailCode(String(new FormData(form).get("email") ?? "").trim());
                  }}
                >
                  {copy?.emailCode ?? "Email me a sign-in code"}
                </button>
              </p>
            )}
          </form>

          {isSignup && <p className="auth-legal">{copy?.legalPrefix ?? "By creating an account, you agree to our"} <a href={termsHref ?? `/app.html?legal=terms&type=${isFactory ? "factory" : "brand"}${isZh ? "&lang=zh" : ""}`} target="_blank" rel="noopener">{copy?.terms ?? "Terms"}</a> {copy?.and ?? "and"} <a href={privacyHref ?? `/app.html?legal=privacy${isZh ? "&lang=zh" : ""}`} target="_blank" rel="noopener">{copy?.privacy ?? "Privacy Policy"}</a>.</p>}

          {!staff && (
            <p className="auth-switch">
              {isSignup ? (copy?.existing ?? "Already have an account?") : (copy?.newUser ?? "New to The Sourcing Club?")}
              <button type="button" onClick={() => changeMode(isSignup ? "login" : "signup")}>{isSignup ? (copy?.login ?? "Log in") : (copy?.createAccount ?? "Create an account")}</button>
            </p>
          )}
        </div>

        {footer}

        {staff ? (
          <a className="auth-portal-switch" href="/app.html">
            Not staff? <strong>Go to the main app</strong>
          </a>
        ) : invitation ? null : (
          <a className="auth-portal-switch" href={otherPortal}>
            {copy?.brandPortalPrompt ?? (isFactory ? "Looking for the brand portal?" : "Are you a factory or trading company?")} <strong>{copy?.switchPortal ?? "Switch portal"}</strong>
          </a>
        )}
      </section>
    </main>
  );
}
