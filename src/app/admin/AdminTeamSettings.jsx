/**
 * Admin Settings → Email notifications and Admins (live only).
 *
 * Built from the brand and factory Settings' own pieces: the switch rows of
 * Notifications, and Roles & access's member table, Invited tab, "…" menu,
 * Invite member drawer and confirm dialog, inside the admin page's settings
 * card. The prototype passes none of this, so admin-prototype.html is
 * unchanged.
 *
 * The database is the guard (is_platform_admin, then the `admins`
 * permission); the screen only disables what the design draws disabled, and
 * shows a refusal as the database's sentence.
 */
import React, { useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import {
  adminTeam,
  inviteAdmin,
  myAdminEmails,
  removeAdmin,
  resendAdminInvitation,
  revokeAdminInvitation,
  setAdminEmail,
  setAdminPermissions,
} from "../../lib/domain/admin-team.js";

export const ADMIN_PERMISSION_COLUMNS = [
  { key: "reviews", label: "Reviews", detail: "Verification decisions, documents and credits" },
  { key: "payments", label: "Payments", detail: "Payouts, withdrawals, refunds and disputes" },
  { key: "messages", label: "Messages", detail: "Release or reject held messages" },
  { key: "admins", label: "Admins", detail: "Invite, change and remove admins" },
];

const EMAIL_GROUPS = [
  { key: "signups", label: "Sign-ups", note: "A brand or vendor creates an account." },
  { key: "reviews", label: "Profiles sent for review", note: "A company sends its profile for review, first time or again.", needs: "reviews" },
  { key: "rfqs", label: "New RFQs", note: "A brand publishes a request." },
  { key: "money", label: "Money that needs staff", note: "A withdrawal to approve, a payout not completed or a refund that failed.", needs: "payments" },
];

const labelOf = (key) => ADMIN_PERMISSION_COLUMNS.find((column) => column.key === key)?.label ?? key;
const day = (value) => (value ? new Date(value).toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric" }) : "");

// Why an invitation was saved but not emailed (api/admin-invite).
const NOT_EMAILED = {
  reserved_address: "it is a test address that can't receive email",
  email_not_set_up: "email isn't set up on this site",
  email_failed: "the email service didn't take it",
};

/** Settings → Email notifications: this admin's own switches. */
export function AdminEmailSwitches() {
  const [state, setState] = useState(null);
  const [error, setError] = useState(null);
  const [saving, setSaving] = useState(null);

  useEffect(() => {
    myAdminEmails().then(setState, (failure) => setError(failure.message));
  }, []);

  const change = async (key, on) => {
    setSaving(key);
    setError(null);
    try {
      setState(await setAdminEmail(key, on));
    } catch (failure) {
      setError(failure.message);
    } finally {
      setSaving(null);
    }
  };

  const held = state?.permissions ?? [];
  return (
    <section className="factory-dashboard-panel admin-panel admin-settings-card admin-email-switches" id="admin-settings-emails">
      <header><div><h2>Email notifications</h2><p>Choose which staff emails reach you.</p></div></header>
      <div className="factory-dashboard-panel-list">
        {error ? <p className="settings-invite-error" role="alert">{error}</p> : null}
        {state ? EMAIL_GROUPS.map((group) => {
          const missing = group.needs && !held.includes(group.needs) ? `Needs the ${labelOf(group.needs)} permission.` : "";
          return (
            <div className="settings-inline-row" key={group.key}>
              <div>
                <strong>{group.label}</strong>
                <span>{missing || group.note}</span>
              </div>
              <label className="settings-switch" title={missing || undefined}>
                <input
                  type="checkbox"
                  aria-label={group.label}
                  data-admin-email={group.key}
                  checked={!missing && state[group.key] !== false}
                  disabled={Boolean(saving) || Boolean(missing)}
                  onChange={(event) => change(group.key, event.target.checked)}
                />
                <span />
              </label>
            </div>
          );
        }) : !error ? <p className="admin-assist-meta">Loading…</p> : null}
      </div>
    </section>
  );
}

/** Settings → Admins: the team, its permissions, and invitations. */
export function AdminTeam() {
  const [team, setTeam] = useState(null);
  const [loadError, setLoadError] = useState(null);
  const [notice, setNotice] = useState(null);
  const [busy, setBusy] = useState(false);
  const [tab, setTab] = useState("admins");
  const [menu, setMenu] = useState(null);
  const [inviting, setInviting] = useState(false);
  const [inviteEmail, setInviteEmail] = useState("");
  const [inviteError, setInviteError] = useState(null);
  const [confirming, setConfirming] = useState(null);
  const drawerRef = useRef(null);

  const load = () => adminTeam().then((value) => { setTeam(value); setLoadError(null); }, (failure) => setLoadError(failure.message));
  useEffect(() => { load(); }, []);
  useEffect(() => {
    if (!inviting) return undefined;
    const previous = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    return () => { document.body.style.overflow = previous; };
  }, [inviting]);

  const mine = team?.me?.permissions ?? [];
  const canManage = mine.includes("admins");
  const lockedReason = canManage ? "" : "Only an admin with the Admins permission can change this.";

  const run = async (work, success) => {
    setBusy(true);
    setNotice(null);
    try {
      await work();
      setNotice(success ? { error: false, text: success } : null);
      return true;
    } catch (failure) {
      setNotice({ error: true, text: failure.message });
      return false;
    } finally {
      setBusy(false);
      await load();
    }
  };

  const togglePermission = (admin, key, on) => {
    const next = on ? [...new Set([...admin.permissions, key])] : admin.permissions.filter((value) => value !== key);
    run(() => setAdminPermissions(admin.user_id, next), `${admin.name ?? admin.email}: ${labelOf(key)} ${on ? "added" : "removed"}.`);
  };

  const sendInvite = async () => {
    const permissions = Array.from(drawerRef.current?.querySelectorAll("input[data-permission]:checked") ?? [])
      .map((input) => input.dataset.permission);
    setBusy(true);
    setInviteError(null);
    try {
      const result = await inviteAdmin(inviteEmail.trim(), permissions);
      setInviting(false);
      setInviteEmail("");
      setTab("invited");
      setNotice({
        error: !result.emailed,
        text: result.emailed
          ? `Invitation sent to ${result.email}.`
          : `Invitation saved for ${result.email}, but not emailed: ${NOT_EMAILED[result.reason] ?? "the email didn't go out"}. Resend it from Invited.`,
      });
    } catch (failure) {
      setInviteError(failure.message);
    } finally {
      setBusy(false);
      await load();
    }
  };

  const resend = (invitation) => run(async () => {
    const result = await resendAdminInvitation(invitation.id);
    if (!result.emailed) throw new Error(`The invitation was renewed but not emailed: ${NOT_EMAILED[result.reason] ?? "the email didn't go out"}.`);
  }, `Invitation sent again to ${invitation.email}.`);

  const confirm = async () => {
    const { kind, admin, invitation } = confirming;
    const done = kind === "remove"
      ? await run(() => removeAdmin(admin.user_id), `${admin.name ?? admin.email} is no longer an admin.`)
      : await run(() => revokeAdminInvitation(invitation.id), `Invitation to ${invitation.email} withdrawn.`);
    if (done) setConfirming(null);
  };

  const admins = team?.admins ?? [];
  const invitations = team?.invitations ?? [];

  return (
    <section className="factory-dashboard-panel admin-panel admin-settings-card factory-settings-page admin-team-card" id="admin-settings-team">
      <header>
        <div><h2>Admins</h2><p>Control who can review companies, manage payments and messages, and invite admins.</p></div>
        {canManage ? <button className="primary-btn compact-btn" type="button" onClick={() => { setInviteError(null); setInviting(true); }}>Invite admin</button> : null}
      </header>
      <div className="factory-dashboard-panel-list admin-team-body">
        {loadError ? <p className="settings-invite-error" role="alert">{loadError}</p> : null}
        {notice ? <p className={notice.error ? "settings-invite-error" : "admin-test-email-status"} role={notice.error ? "alert" : "status"}>{notice.text}</p> : null}

        <div className="settings-access-tabs" role="tablist" aria-label="Admin list">
          <button className={tab === "admins" ? "active" : ""} type="button" role="tab" aria-selected={tab === "admins"} onClick={() => setTab("admins")}>Admins</button>
          <button className={tab === "invited" ? "active" : ""} type="button" role="tab" aria-selected={tab === "invited"} onClick={() => setTab("invited")}>Invited</button>
        </div>

        {tab === "admins" ? (
          <div className="settings-permission-table" role="table" aria-label="Admin permissions">
            <div className="settings-permission-row header" role="row">
              <span>Admin</span>
              {ADMIN_PERMISSION_COLUMNS.map((column) => (
                <span key={column.key}>{column.label}<small>{column.detail}</small></span>
              ))}
              <span aria-hidden="true" />
            </div>
            {team ? admins.map((admin) => {
              const name = admin.name ?? admin.email;
              const own = admin.is_me;
              const checkLocked = !canManage ? lockedReason : own ? "You can't change your own permissions." : "";
              const menuKey = `admin:${admin.user_id}`;
              const removeLocked = !canManage ? lockedReason : own ? "You can't remove yourself." : "";
              return (
                <div className="settings-permission-row" role="row" key={admin.user_id}>
                  <div>
                    <strong>{name}{own ? " (you)" : ""}</strong>
                    <small>{`Added ${day(admin.added_at)} · `}<span style={{ whiteSpace: "nowrap" }}>{admin.email}</span></small>
                  </div>
                  {ADMIN_PERMISSION_COLUMNS.map((column) => (
                    <label className="settings-check" key={column.key} title={checkLocked || undefined}>
                      <input
                        type="checkbox"
                        aria-label={`${column.label} for ${name}`}
                        checked={admin.permissions.includes(column.key)}
                        disabled={busy || Boolean(checkLocked)}
                        onChange={(event) => togglePermission(admin, column.key, event.target.checked)}
                      />
                      <span>{column.label}</span>
                    </label>
                  ))}
                  <div className="settings-payment-menu settings-member-menu">
                    <button
                      className="settings-menu-btn"
                      type="button"
                      aria-label={`More options for ${name}`}
                      aria-expanded={menu === menuKey}
                      disabled={busy || Boolean(removeLocked) || undefined}
                      title={removeLocked || undefined}
                      onClick={() => setMenu((open) => (open === menuKey ? null : menuKey))}
                    />
                    {menu === menuKey ? (
                      <div className="settings-payment-popover" role="menu">
                        <button className="danger" type="button" role="menuitem" aria-label={`Remove ${name}`} disabled={busy}
                          onClick={() => { setMenu(null); setNotice(null); setConfirming({ kind: "remove", admin }); }}>
                          Remove
                        </button>
                      </div>
                    ) : null}
                  </div>
                </div>
              );
            }) : !loadError ? <div className="settings-permission-row" role="row"><small>Loading…</small></div> : null}
          </div>
        ) : (
          <div className="settings-invited-table" role="table" aria-label="Pending admin invitations">
            <div className="settings-invited-row header" role="row">
              <span>Email</span>
              <span>Permissions</span>
              <span>Status</span>
              <span>Action</span>
            </div>
            {invitations.length === 0 ? (
              <div className="settings-invited-row" role="row"><small>No pending invites</small></div>
            ) : null}
            {invitations.map((invitation) => (
              <div className="settings-invited-row" role="row" key={invitation.id}>
                <strong>{invitation.email}</strong>
                <span>{invitation.permissions.length ? invitation.permissions.map(labelOf).join(", ") : "View only"}</span>
                <small>{invitation.expired ? `Expired ${day(invitation.expires_at)}` : `Sent ${day(invitation.sent_at)}`}</small>
                <span className="tsc-team-invite-actions">
                  <button className="secondary-btn compact-btn" type="button" disabled={busy || !canManage} title={lockedReason || undefined} onClick={() => resend(invitation)}>Resend</button>
                  {canManage ? (
                    <button className="tsc-team-revoke-btn" type="button" disabled={busy} aria-label={`Withdraw the invitation to ${invitation.email}`}
                      onClick={() => { setNotice(null); setConfirming({ kind: "revoke", invitation }); }}>Withdraw</button>
                  ) : null}
                </span>
              </div>
            ))}
          </div>
        )}
      </div>

      {inviting && createPortal((
        <div className="settings-drawer-layer" role="presentation">
          <button className="settings-drawer-scrim" type="button" aria-label="Close invite panel" onClick={() => setInviting(false)} />
          <aside className="settings-drawer" aria-label="Invite admin" ref={drawerRef}>
            <header>
              <div>
                <h3>Invite admin</h3>
                <p>Add their email and choose what they can manage.</p>
              </div>
              <button className="settings-drawer-close" type="button" aria-label="Close invite panel" onClick={() => setInviting(false)}>
                <img src="/assets/prototype-icons/close.svg" alt="" />
              </button>
            </header>
            <div className="settings-drawer-form">
              <label>
                <span>Email</span>
                <input value={inviteEmail} onChange={(event) => { setInviteEmail(event.target.value); setInviteError(null); }} placeholder="name@company.com" type="email" name="adminInviteEmail" />
              </label>
              <fieldset className="settings-drawer-authority">
                <legend>Permissions</legend>
                {ADMIN_PERMISSION_COLUMNS.map((column) => (
                  <label key={column.key}>
                    <input type="checkbox" defaultChecked={column.key === "reviews"} data-permission={column.key} aria-label={column.label} onChange={() => setInviteError(null)} />
                    <span>
                      <strong>{column.label}</strong>
                      <small>{column.detail}</small>
                    </span>
                  </label>
                ))}
              </fieldset>
            </div>
            <footer>
              {inviteError && <p className="settings-invite-error" role="alert">{inviteError}</p>}
              <button className="secondary-btn" type="button" onClick={() => setInviting(false)}>Cancel</button>
              <button className="primary-btn" type="button" data-testid="send-admin-invite" disabled={busy || !inviteEmail.includes("@")} onClick={sendInvite}>
                {busy ? "Sending…" : "Send invite"}
              </button>
            </footer>
          </aside>
        </div>
      ), document.body)}

      {confirming && createPortal((
        <div className="approve-fund-modal-layer" role="presentation">
          <button className="approve-fund-modal-scrim" type="button" aria-label="Close" disabled={busy} onClick={() => setConfirming(null)} />
          <section className="approve-fund-modal tsc-team-confirm" role="dialog" aria-modal="true" aria-labelledby="admin-team-confirm-title">
            <header><div><h2 id="admin-team-confirm-title">
              {confirming.kind === "remove" ? `Remove ${confirming.admin.name ?? confirming.admin.email}?` : "Withdraw this invitation?"}
            </h2></div></header>
            <p>
              {confirming.kind === "remove"
                ? "They lose access to the admin workspace at once. Their account stays, and everything they did stays on record."
                : `${confirming.invitation.email} will no longer be able to join with it. You can invite them again later.`}
            </p>
            {notice?.error ? <p className="tsc-team-notice-error" role="alert">{notice.text}</p> : null}
            <footer>
              <button type="button" className="secondary-btn" disabled={busy} onClick={() => setConfirming(null)}>Cancel</button>
              <button type="button" className="primary-btn" disabled={busy} onClick={confirm} data-testid="confirm-admin-team-change">
                {busy ? "Working…" : confirming.kind === "remove" ? "Remove" : "Withdraw"}
              </button>
            </footer>
          </section>
        </div>
      ), document.body)}
    </section>
  );
}

export default function AdminTeamSettings() {
  return (
    <>
      <AdminEmailSwitches />
      <AdminTeam />
    </>
  );
}

