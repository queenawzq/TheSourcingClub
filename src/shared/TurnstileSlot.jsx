import React, { useEffect, useRef, useState } from "react";
import { mountSignUpCheck, onSignUpCheckChange, signUpCheckStatus, turnstileSiteKey } from "../lib/turnstile.mjs";

/**
 * Where Cloudflare's check runs on a sign-up form (src/lib/turnstile.mjs). It
 * starts when the form opens; its box shows here, above the submit button,
 * only if Cloudflare asks for a tick. Renders nothing in a build without a
 * site key.
 */
export function TurnstileSlot({ className = "auth-turnstile" }) {
  const slot = useRef(null);
  useEffect(() => (turnstileSiteKey ? mountSignUpCheck(slot.current) : undefined), []);
  if (!turnstileSiteKey) return null;
  return <div className={className} ref={slot} />;
}

/** The check's status, live: "interactive" while Cloudflare's box waits for a tick. */
export function useSignUpCheckStatus() {
  const [status, setStatus] = useState(signUpCheckStatus);
  useEffect(() => onSignUpCheckChange((state) => setStatus(state.status)), []);
  return status;
}
