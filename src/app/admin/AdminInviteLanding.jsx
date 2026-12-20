/**
 * /admin.html?admin_invite=<token>: the button in an admin invitation email.
 *
 * Signed out, the invited person creates a password for the invited address
 * (or logs in, on the staff sign-in page, which brings them back here).
 * Signed in with that address, they accept, and are an admin with exactly
 * the permissions ticked. Signed in with another address, they are told so.
 * The database checks all of it again (accept_admin_invitation): the token,
 * the address, expiry and withdrawal.
 *
 * Built from the app's own gate card and its fields; no design draws it.
 */
import React, { useEffect, useRef, useState } from "react";
import { TurnstileSlot } from "../../shared/TurnstileSlot.jsx";
import { takeSignUpCheck } from "../../lib/turnstile.mjs";
import { useAuth } from "../../lib/auth.jsx";
import { acceptAdminInvitation, adminInvitationPreview } from "../../lib/domain/admin-team.js";
import { ADMIN_PERMISSION_COLUMNS } from "./AdminTeamSettings.jsx";

const SIGNED_IN = ["ready", "no-org"];

const CLOSED = {
  unknown: ["This invitation link isn't valid", "Ask the admin who invited you to send it again."],
  replaced: ["This invitation link was replaced", "A newer invitation was sent to this address. Use the latest email."],
  revoked: ["This invitation was withdrawn", "Ask an admin to invite you again."],
  expired: ["This invitation has expired", "Ask an admin to send it again."],
};

function Card({ title, children }) {
  return (
    <div className="gate">
      <div className="gate-card">
        <p className="gate-eyebrow">The Sourcing Club</p>
        <h1>{title}</h1>
        {children}
      </div>
    </div>
  );
}

const openWorkspace = () => window.location.replace("/admin.html?screen=overview");

export default function AdminInviteLanding({ token }) {
  const { status, user, signOut, signUpWithPassword, minPasswordLength, error: authError, clearError } = useAuth();
  const [preview, setPreview] = useState(undefined);
  const [result, setResult] = useState(null);
  const [failure, setFailure] = useState(null);
  const [busy, setBusy] = useState(false);
  const [name, setName] = useState("");
  const [password, setPassword] = useState("");
  // Creating the account on this page is the consent to join: accept at once.
  const cameThroughForm = useRef(false);

  useEffect(() => {
    adminInvitationPreview(token).then(setPreview, (problem) => setPreview({ state: "failed", message: problem.message }));
  }, [token]);

  const signedIn = SIGNED_IN.includes(status);
  const email = preview?.email ?? "";
  const sameAddress = signedIn && String(user?.email ?? "").toLowerCase() === email;

  const accept = async () => {
    setBusy(true);
    setFailure(null);
    try {
      setResult(await acceptAdminInvitation(token));
    } catch (problem) {
      setFailure(problem.message);
    } finally {
      setBusy(false);
    }
  };

  useEffect(() => {
    if (cameThroughForm.current && sameAddress && preview?.state === "open" && !result && !busy) {
      cameThroughForm.current = false;
      accept();
    }
  }); // eslint-disable-line react-hooks/exhaustive-deps

  const checking = useRef(false);
  const signUp = async (event) => {
    event.preventDefault();
    if (busy || checking.current || password.length < minPasswordLength) return;
    clearError?.();
    // Cloudflare's check runs while the form is open; if its box waits for a
    // tick, nothing is sent until it is ticked.
    checking.current = true;
    const securityCheck = await takeSignUpCheck().finally(() => { checking.current = false; });
    setBusy(true);
    cameThroughForm.current = true;
    const created = await signUpWithPassword({ email, password, fullName: name, companyName: "", accountType: "brand", securityCheck });
    if (!created) cameThroughForm.current = false;
    setBusy(false);
  };

  if (preview === undefined || status === "loading") return <Card title="Checking your invitation…" />;
  if (preview.state === "failed") {
    return (
      <Card title="The invitation could not be read">
        <p className="gate-note">{preview.message}</p>
        <button type="button" className="secondary-btn" onClick={() => window.location.reload()}>Try again</button>
      </Card>
    );
  }

  if (result) {
    const labels = (result.permissions ?? []).map((key) => ADMIN_PERMISSION_COLUMNS.find((column) => column.key === key)?.label).filter(Boolean);
    return (
      <Card title="You're now a TSC admin">
        <p className="gate-note">{labels.length ? `Your permissions: ${labels.join(", ")}.` : "You can view the admin workspace. An admin can add permissions in Settings."}</p>
        <button type="button" className="primary-btn" onClick={openWorkspace}>Open the admin workspace</button>
      </Card>
    );
  }

  if (preview.state === "accepted") {
    return (
      <Card title="This invitation has already been used">
        <p className="gate-note">If it was yours, log in to open the admin workspace.</p>
        <button type="button" className="primary-btn" onClick={openWorkspace}>Open the admin workspace</button>
      </Card>
    );
  }
  if (CLOSED[preview.state]) {
    const [title, note] = CLOSED[preview.state];
    return <Card title={title}><p className="gate-note">{note}</p></Card>;
  }

  if (signedIn && !sameAddress) {
    return (
      <Card title={`This invitation is for ${email}`}>
        <p className="gate-note">You're signed in as {user?.email}. Log out, then open the link again.</p>
        <button type="button" className="secondary-btn" onClick={signOut}>Log out</button>
      </Card>
    );
  }

  if (signedIn) {
    return (
      <Card title="Join the TSC admin team">
        <p className="gate-note">You were invited as {email}.</p>
        <button type="button" className="primary-btn" disabled={busy} onClick={accept}>{busy ? "Accepting…" : "Accept the invitation"}</button>
        {failure ? <p className="gate-error" role="alert">{failure}</p> : null}
      </Card>
    );
  }

  const login = `/admin-login.html?next=${encodeURIComponent(`/admin.html?admin_invite=${token}`)}&email=${encodeURIComponent(email ?? "")}`;
  return (
    <div className="gate">
      <form className="gate-card" onSubmit={signUp}>
        <p className="gate-eyebrow">The Sourcing Club</p>
        <h1>Join the TSC admin team</h1>
        <p className="gate-note">Create a password for {email}. Already have an account? <a href={login}>Log in</a>.</p>
        <label className="field">
          <span>Full name</span>
          <input autoComplete="name" value={name} onChange={(event) => setName(event.target.value)} />
        </label>
        <label className="field">
          <span>Password</span>
          <input type="password" autoComplete="new-password" value={password} onChange={(event) => setPassword(event.target.value)} />
        </label>
        <p className="gate-note">At least {minPasswordLength} characters.</p>
        <TurnstileSlot className="auth-turnstile" />
        <button type="submit" className="primary-btn" disabled={busy || password.length < minPasswordLength}>
          {busy ? "Creating…" : "Create account and join"}
        </button>
        {authError ? <p className="gate-error" role="alert">{authError.message}</p> : null}
        {failure ? <p className="gate-error" role="alert">{failure}</p> : null}
      </form>
    </div>
  );
}
