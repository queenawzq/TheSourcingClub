import React, { useEffect, useState } from "react";
import { useAuth } from "../lib/auth.jsx";
import { authErrorLines } from "../shared/auth-messages.mjs";
import { EmailSignInCodeInput, useCodeResendCountdown } from "../shared/EmailSignInCode.jsx";

const WORDS = {
  en: {
    title: "Enter the code we emailed you",
    note: (email) => `We emailed a code to ${email}.`,
    label: "Six-digit code",
    submit: "Continue",
    checking: "Checking…",
    resend: "Resend code",
    resendIn: (seconds) => `Resend code in ${seconds}s`,
    back: "Back",
  },
  zh: {
    title: "输入邮件中的验证码",
    note: (email) => `我们已将验证码发送至 ${email}。`,
    label: "六位验证码",
    submit: "继续",
    checking: "正在验证…",
    resend: "重新发送验证码",
    resendIn: (seconds) => `${seconds} 秒后可重新发送`,
    back: "返回",
  },
};

/**
 * The code emailed at sign-up, in the sign-in code screen's style. Drawn while
 * `signUpCode` (src/lib/auth.jsx) says one is awaited; once it is right the
 * session changes and the page moves on by itself.
 */
export default function SignUpCodeForm({ zh = false }) {
  const { signUpCode, confirmSignUp, resendSignUpCode, cancelSignUp, error } = useAuth();
  const words = zh ? WORDS.zh : WORDS.en;
  const [busy, setBusy] = useState(false);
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
    <div className="gate" lang={zh ? "zh" : undefined}>
      <form className="gate-card" onSubmit={submit} data-testid="sign-up-code-form">
        <p className="gate-eyebrow">The Sourcing Club</p>
        <h1>{words.title}</h1>
        <p className="gate-note">{words.note(signUpCode.email)}</p>
        <label className="field">
          <span>{words.label}</span>
          <EmailSignInCodeInput placeholder={zh ? "输入验证码" : undefined} />
        </label>
        <button type="submit" className="primary-btn" disabled={busy}>{busy ? words.checking : words.submit}</button>
        <button type="button" className="quiet-btn" disabled={busy || seconds > 0} onClick={resend}>
          {seconds ? words.resendIn(seconds) : words.resend}
        </button>
        <button type="button" className="quiet-btn" disabled={busy} onClick={cancelSignUp}>{words.back}</button>
        {error ? <p className="gate-error" role="alert">{authErrorLines(error, [zh ? "zh" : "en"])?.[0] ?? error.message}</p> : null}
      </form>
    </div>
  );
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
