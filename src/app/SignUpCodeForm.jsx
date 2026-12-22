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
