import React, { useEffect, useState } from "react";
import { useAuth } from "../lib/auth.jsx";
import { AuthScreen } from "../shared/AuthScreen.jsx";
import { authErrorLines } from "../shared/auth-messages.mjs";
import { EmailSignInCodeInput, useCodeResendCountdown } from "../shared/EmailSignInCode.jsx";

const WORDS = {
  en: {
    title: "Check your email",
    sent: "We sent a 6-digit code to ",
    next: ". Enter it below to continue setting up your profile.",
    nextInvited: ". Enter it below to continue.",
    label: "Verification code",
    placeholder: "Enter 6-digit code",
    submit: "Verify and continue",
    checking: "Checking…",
    spam: "Can’t find the email? Check your spam folder.",
    resend: "Resend code",
    resendIn: (seconds) => `Resend code in ${seconds}s`,
    change: "Change email",
    back: "Back",
  },
  zh: {
    title: "查看你的邮箱",
    sent: "我们已将 6 位验证码发送至 ",
    next: "。请在下方输入验证码，继续完善资料。",
    nextInvited: "。请在下方输入验证码以继续。",
    label: "验证码",
    placeholder: "输入 6 位验证码",
    submit: "验证并继续",
    checking: "正在验证…",
    spam: "找不到邮件？请查看垃圾邮件文件夹。",
    resend: "重新发送验证码",
    resendIn: (seconds) => `${seconds} 秒后可重新发送`,
    change: "更换邮箱",
    back: "返回",
  },
};

/**
 * The code emailed at sign-up: Queena's "Check your email" card (Dec 22), drawn
 * on the sign-up page in place of its form. Drawn while `signUpCode`
 * (src/lib/auth.jsx) says one is awaited; once it is right the session changes
 * and the page moves on by itself. Someone invited can't change the address.
 */
export function SignUpCodeCard({ zh = false, pill, invited = false }) {
  const { signUpCode, confirmSignUp, resendSignUpCode, cancelSignUp, user, error } = useAuth();
  const words = zh ? WORDS.zh : WORDS.en;
  const [sending, setBusy] = useState(false);
  // Signed in already: the card only waits for the next page.
  const busy = sending || Boolean(user);
  const { seconds, startCountdown } = useCodeResendCountdown();

  useEffect(() => { startCountdown(signUpCode.retryAfter); }, []); // eslint-disable-line react-hooks/exhaustive-deps

  async function submit(event) {
    event.preventDefault();
    const code = String(new FormData(event.currentTarget).get("code") ?? "").trim();
    if (busy || !code) return;
    setBusy(true);
    await confirmSignUp(code);
    setBusy(false);
  }

  async function resend() {
    setBusy(true);
    const { retryAfter } = await resendSignUpCode();
    setBusy(false);
    if (retryAfter) startCountdown(retryAfter);
  }

  return (
    <div className="auth-card" lang={zh ? "zh" : undefined}>
      <header className="auth-card-header">
        <span className="auth-account-pill">{pill}</span>
        <h2>{words.title}</h2>
        <p>{words.sent}<strong className="auth-code-email">{signUpCode.email}</strong>{invited ? words.nextInvited : words.next}</p>
      </header>
      <form className="auth-form" onSubmit={submit} data-testid="sign-up-code-form">
        <label className="auth-field">
          <span>{words.label}</span>
          <EmailSignInCodeInput placeholder={words.placeholder} />
        </label>
        {error ? <p className="auth-error" role="alert">{authErrorLines(error, [zh ? "zh" : "en"])?.[0] ?? error.message}</p> : null}
        <button type="submit" className="auth-submit" disabled={busy}>{busy ? words.checking : words.submit}</button>
      </form>
      <p className="auth-code-hint">{words.spam}</p>
      <div className="auth-code-actions">
        <button type="button" disabled={busy || seconds > 0} onClick={resend}>
          {seconds ? words.resendIn(seconds) : words.resend}
        </button>
        <button type="button" disabled={busy} onClick={cancelSignUp}>{invited ? words.back : words.change}</button>
      </div>
    </div>
  );
}

/** The same card on its own page, for staff: their sign-up is not on the shared one. */
export default function SignUpCodeForm() {
  return <AuthScreen accountType="brand" staff homeHref="/" card={<SignUpCodeCard pill="For platform staff" invited />} />;
}

const LINK_WORDS = {
  en: {
    title: "Confirm your email",
    here: "One last step to finish signing up.",
    elsewhere: "If you signed up in another browser or on another device, enter the code from the email there. To continue here instead, you'll choose a new password.",
    confirm: "Confirm my email",
    goOn: "Continue here",
    checking: "Checking…",
  },
  zh: {
    title: "确认你的邮箱",
    here: "只差最后一步即可完成注册。",
    elsewhere: "如果你是在其他浏览器或设备上注册的，请在那里输入邮件中的验证码。如需在此继续，你需要设置新密码。",
    confirm: "确认我的邮箱",
    goOn: "在此继续",
    checking: "正在验证…",
  },
};

/**
 * What the sign-up email's button opens. It asks for a press because mail
 * scanners open links by themselves, and the link and the code are one token.
 */
export function ConfirmEmailLink() {
  const { signUpLink, confirmSignUpLink, error } = useAuth();
  const { zh, startedHere } = signUpLink;
  const words = zh ? LINK_WORDS.zh : LINK_WORDS.en;
  const [busy, setBusy] = useState(false);

  async function confirm() {
    if (busy) return;
    setBusy(true);
    await confirmSignUpLink();
    setBusy(false);
  }

  return (
    <div className="gate" lang={zh ? "zh" : undefined}>
      <div className="gate-card" data-testid="confirm-email-link">
        <p className="gate-eyebrow">The Sourcing Club</p>
        <h1>{words.title}</h1>
        <p className="gate-note">{startedHere ? words.here : words.elsewhere}</p>
        <button type="button" className="primary-btn" disabled={busy} onClick={confirm}>
          {busy ? words.checking : startedHere ? words.confirm : words.goOn}
        </button>
        {error ? <p className="gate-error" role="alert">{authErrorLines(error, [zh ? "zh" : "en"])?.[0] ?? error.message}</p> : null}
      </div>
    </div>
  );
}
