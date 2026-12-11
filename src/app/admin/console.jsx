import EvidenceReview from "../matching/EvidenceReview.jsx";
/**
 * The admin operations workspace, on live data.
 *
 * Mounts the SAME App as admin-prototype.html, against the marketplace
 * instead of the constants in the file. There is no second copy of the admin
 * UI: everything on screen is Queena's, reached through the data seam.
 *
 * Two gates before it renders, and they are not the same gate:
 *
 *   signed out          → sign in, like everywhere else
 *   signed in, not staff → told plainly, and shown nothing
 *
 * The second is a courtesy, not a control. Every function this page calls is
 * gated on is_platform_admin() inside the database, so a non-admin who edits
 * this check out gets four 42501s and an empty screen.
 */
import React, { useEffect, useMemo, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { AuthProvider, useAuth } from "../../lib/auth.jsx";
import { isConfigured } from "../../lib/supabase.js";
import { isPlatformAdmin, rfqIsListed } from "../../lib/domain/admin.js";
import { DataProvider } from "../../lib/data/DataProvider.jsx";
import { createAdminAdapter } from "./live-admin-adapter.js";
import { thresholdProblem } from "./review-thresholds.js";
import ErrorBoundary from "../../lib/ErrorBoundary.jsx";
import App from "../../admin-prototype/main.jsx";
import { reservedEmailNotice } from "../../shared/reserved-email.mjs";
import AdminTeamSettings from "./AdminTeamSettings.jsx";
import { myAdminEmails } from "../../lib/domain/admin-team.js";
import AdminInviteLanding from "./AdminInviteLanding.jsx";
import "../shell.css";
import "./console-live.css";
import "../live-quiet.css";
import "../layout-fixes.css";

// Staff's two boards live outside this page; the sidebar has to reach them.
const STAFF_PAGES = [
  { label: "Payments", icon: "billing", href: "/app.html/admin/payments" },
  { label: "Disputes", icon: "disputes", href: "/app.html/admin/disputes", before: "Settings" },
];

function Gate({ title, children }) {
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

/**
 * A link to one request (`rfq_id`, from a staff email) whose request is not
 * on the RFQ list opens the list, not whichever request happens to be first.
 * Asked before the workspace mounts, since it reads the link once.
 */
async function sendMissingRfqLinkToList() {
  const query = new URLSearchParams(window.location.search);
  const id = query.get("rfq_id");
  if (query.get("screen") !== "rfq-detail" || !id) return;
  if (await rfqIsListed(id)) return;
  window.history.replaceState(null, "", `${window.location.pathname}?screen=rfqs`);
}

function SignInPrompt() {
  useEffect(() => {
    const next = encodeURIComponent(`${window.location.pathname}${window.location.search}`);
    window.location.replace(`/admin-login.html?next=${next}`);
  }, []);

  return (
    <Gate title="Opening staff sign-in…" />
  );
}

/**
 * Signed in, for this page's purposes.
 *
 * There is no "signed-in" status: the auth machine reports "ready" when the
 * user has an org and "no-org" when they do not. Platform staff usually have
 * none — that is the normal shape of an admin account, not an incomplete one
 * — so both count here. Checking for a status that does not exist would have
 * left every admin staring at the sign-in prompt.
 */
const SIGNED_IN = ["ready", "no-org"];

// An admin invitation's link (api/admin-invite): read once, before any gate.
const ADMIN_INVITE = new URLSearchParams(window.location.search).get("admin_invite");

function AdminConsole() {
  const { status, error, user, signOut } = useAuth();
  const [staff, setStaff] = useState(null);
  // What this admin may change (20261211100000); reading stays open to all.
  const [permissions, setPermissions] = useState([]);
  // One adapter per signed-in person. Made on every render, each auth event
  // handed every screen a new set of actions, and the review page re-read the
  // company it already showed.
  const signOutRef = useRef(signOut);
  signOutRef.current = signOut;
  const adapter = useMemo(
    () => createAdminAdapter({ user, signOut: (...args) => signOutRef.current(...args) }),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [user?.id],
  );

  useEffect(() => {
    if (!SIGNED_IN.includes(status)) {
      setStaff(null);
      return undefined;
    }
    let cancelled = false;
    isPlatformAdmin()
      .then(async (result) => {
        if (result) await sendMissingRfqLinkToList();
        return result;
      })
      .then((result) => !cancelled && setStaff(result));
    return () => { cancelled = true; };
  }, [status]);

  useEffect(() => {
    if (!staff) return undefined;
    let cancelled = false;
    myAdminEmails().then((mine) => !cancelled && setPermissions(mine?.permissions ?? []), () => {});
    return () => { cancelled = true; };
  }, [staff, user?.id]);

  if (status === "unconfigured" || !isConfigured) {
    return (
      <Gate title="Backend not connected">
        <p className="gate-note">
          This build has no Supabase credentials. Set <code>VITE_SUPABASE_URL</code> and{" "}
          <code>VITE_SUPABASE_ANON_KEY</code>, then redeploy.
        </p>
      </Gate>
    );
  }
  if (ADMIN_INVITE) return <AdminInviteLanding token={ADMIN_INVITE} />;
  if (status === "loading") return <Gate title="Checking your session…" />;
  if (status === "signed-out") return <SignInPrompt />;
  if (status === "error") {
    return (
      <Gate title="Something went wrong">
        <p className="gate-note">{error?.message ?? "Your session could not be loaded."}</p>
        <button type="button" className="secondary-btn" onClick={signOut}>Sign out</button>
      </Gate>
    );
  }
  if (staff === null) return <Gate title="Checking your access…" />;

  if (!staff) {
    return (
      <Gate title="Not a staff account">
        <p className="gate-note">
          {user?.email} is not on the platform admin list, so this workspace has nothing
          to show. If that is wrong, ask someone who already has access to add the
          address — it takes effect the next time you sign in.
        </p>
        <button type="button" className="secondary-btn" onClick={signOut}>Sign out</button>
      </Gate>
    );
  }

  return (
    <DataProvider adapter={adapter}>
      {/* The design's card says "any email"; live, say which ones it sends. */}
      <App
        matchingPanel={<EvidenceReview staff />}
        testEmailsIntro="Send yourself a sample of the marketplace's emails (onboarding, review decisions and a notification), filled with sample data."
        testEmailsUnavailable={reservedEmailNotice(user?.email)}
        // Staff have no org, so nothing can notify them; the design's bell
        // and its count of 5 had nothing behind them.
        showNotifications={false}
        extraNav={STAFF_PAGES}
        onSignOut={signOut}
        validateThresholds={thresholdProblem}
        settingsSections={<AdminTeamSettings />}
        canEditThresholds={permissions.includes("reviews")}
      />
    </DataProvider>
  );
}

createRoot(document.getElementById("root")).render(
  <ErrorBoundary>
    <AuthProvider>
      <AdminConsole />
    </AuthProvider>
  </ErrorBoundary>,
);
