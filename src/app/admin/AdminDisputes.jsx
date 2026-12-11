/**
 * Staff's Disputes: the queue and the case page, on Queena's markup
 * (origin/codex/dispute-solution-flow, dispute-design-preview.jsx), read
 * through the admin functions in src/lib/domain/disputes.js. Every one of them
 * checks is_platform_admin() first, so this page is a courtesy, not a control.
 *
 * Mounted in app.html at /admin/disputes and /admin/disputes/:id (the same
 * way as Payments), inside the admin workspace's own nav. Its case page
 * reads the order's figures and the money actions recorded since the case
 * opened ("Payment handling"); nothing here moves money.
 */
import React, { useCallback, useEffect, useState } from "react";
import { useAuth } from "../../lib/auth.jsx";
import { useRouter } from "../../lib/router.jsx";
import {
  adminCompleteDispute,
  adminDisputeCase,
  adminDisputeQueue,
  adminRecordResolution,
  adminRequestResponse,
} from "../../lib/domain/disputes.js";
import { AdminQueueTabs, DataTable } from "../../admin-prototype/main.jsx";
import AdminWorkspaceShell from "./AdminWorkspaceShell.jsx";
import { useAdminLock } from "../../shared/AdminPermissions.jsx";
import {
  CompleteDialog,
  Icon,
  RecordResolutionDialog,
  RequestResponseDialog,
  ResponseDue,
  SolutionPanel,
  Timeline,
  fileSize,
} from "../../shared/disputes/DisputeParts.jsx";
import { PAYMENT_ACTION_WORDS, momentText, moneyText, statusTone } from "../../shared/disputes/words.mjs";
import "../../shared/disputes/disputes.css";

const shortDay = (at) => new Date(at).toLocaleDateString("en-US", { month: "short", day: "numeric" });

/** One payment-handling line: "Refund recorded · $300.00 · Bulk production · Dec 1". */
function paymentActionLine(action) {
  const word = PAYMENT_ACTION_WORDS[action.kind] ?? action.kind;
  if (action.kind === "order_cancelled") return `${word} · ${shortDay(action.at)}`;
  return [word, moneyText(action.amountCents, action.currency), action.stepTitle, shortDay(action.at)].join(" · ");
}

function Page({ children, signOut }) {
  return (
    <AdminWorkspaceShell onSignOut={signOut} active="Disputes">
      <main className="admin-page dp-admin-main">
        <div className="admin-shell">{children}</div>
      </main>
    </AdminWorkspaceShell>
  );
}

function Queue({ rows, navigate }) {
  const [tab, setTab] = useState("open");
  const open = rows.filter((row) => row.status !== "resolved");
  const resolved = rows.filter((row) => row.status === "resolved");
  const shown = tab === "resolved" ? resolved : open;
  return (
    <>
      <header className="dp-page-heading">
        <div>
          <span className="dp-eyebrow">ADMIN</span>
          <h1>Disputes</h1>
          <p>Review issues, gather evidence, and help both sides reach a clear outcome.</p>
        </div>
      </header>
      <AdminQueueTabs label="Dispute queues" tabs={[{ key: "open", label: "Open cases", count: open.length }, { key: "resolved", label: "Resolved", count: resolved.length }]} active={tab} onChange={setTab} />
      {shown.length ? (
        <DataTable
          className="dp-disputes-table"
          columns={["Case", "Order / parties", "Reason", "Last update", "Status", "Actions"]}
          rows={shown.map((row) => [
            row.caseNumber,
            <><strong>{row.orderNumber}</strong><p>{row.orderTitle}</p><small>{row.brandName} / {row.factoryName}</small></>,
            <>{row.reason}<p>{row.stepTitle || "Whole order"}</p></>,
            momentText(row.updatedAt),
            row.statusWord,
            statusTone(row.status),
          ])}
          onView={(row) => navigate(`/admin/disputes/${shown.find((item) => item.caseNumber === row[0]).id}`)}
          actionLabel="Review case"
        />
      ) : <p className="projects-empty">No {tab === "resolved" ? "resolved" : "open"} cases.</p>}
    </>
  );
}

function CaseView({ id, navigate }) {
  const [data, setData] = useState(null);
  const [error, setError] = useState(null);
  const [tab, setTab] = useState("Case details");
  const [dialog, setDialog] = useState(null);
  const [toast, setToast] = useState("");
  // Each review action is a guarded payments write (admin_*_dispute*).
  const lock = useAdminLock("payments");

  const load = useCallback(async () => {
    try {
      setData(await adminDisputeCase(id));
      setError(null);
    } catch (failure) {
      setError(failure);
    }
  }, [id]);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    if (!toast) return undefined;
    const t = setTimeout(() => setToast(""), 4500);
    return () => clearTimeout(t);
  }, [toast]);

  if (!data) return error ? <p className="admin-error" role="alert">{error.message}</p> : <p className="admin-sub">Loading…</p>;
  const { dispute: c, order, paymentActions } = data;
  const resolved = !c.open;
  const done = (message) => async (work) => {
    await work();
    await load();
    setDialog(null);
    setToast(message);
  };

  return (
    <>
      <button className="admin-back-link" type="button" onClick={() => navigate("/admin/disputes")}>‹ Back to disputes</button>
      <header className="dp-page-heading">
        <div>
          <span className="dp-eyebrow">ADMIN</span>
          <h1>{c.caseNumber}</h1>
          <p>{order.orderNumber} · {order.brandName} → {order.factoryName}</p>
        </div>
      </header>
      <div className="dp-case-banner">
        <span className={`dp-badge ${resolved ? "green" : "amber"}`}>{c.statusWord}</span>
        <span>Opened by <strong>{c.openedByName}</strong> · {c.stepTitle}</span>
        <span className="dp-assignee">Assigned to <strong>TSC Operations</strong></span>
      </div>
      <ResponseDue dispute={c} />
      <div className="dp-case-layout">
        <section>
          <AdminQueueTabs label="Dispute case sections" tabs={[{ key: "Case details", label: "Case details" }, { key: "Evidence", label: "Evidence", count: c.files.length }, { key: "Timeline", label: "Timeline" }]} active={tab} onChange={setTab} />
          <article className="dp-card dp-case-content">
            {tab === "Case details" ? (
              <>
                <span className="dp-eyebrow">{c.reason}</span>
                <h2>{order.title}</h2>
                <p className="dp-body">{c.details}</p>
                <div className="dp-fact-grid">
                  <div><small>Affected stage</small><strong>{c.stepTitle}</strong></div>
                  <div><small>Preferred outcome</small><strong>{c.desired}</strong></div>
                  <div><small>Amount in question</small><strong>{Number(c.amountCents) > 0 ? moneyText(c.amountCents, c.currency) : "Not specified"}</strong></div>
                  <div><small>Order total</small><strong>{moneyText(order.totalCents, order.currency)}</strong></div>
                </div>
                <SolutionPanel dispute={c} viewerOrgId={null} readOnly />
                {c.resolution && !c.agreementProposalId && (
                  <div className="dp-resolution">
                    <strong>Recorded outcome: {c.resolution}</strong>
                    <p>{c.decision}</p>
                    {Number(c.decisionAmountCents) > 0 && <p>Agreed amount: {moneyText(c.decisionAmountCents, c.currency)}</p>}
                  </div>
                )}
              </>
            ) : tab === "Evidence" ? (
              <>
                <h2>Supporting evidence</h2>
                <p>Shared with both parties and The Sourcing Club’s review team.</p>
                {c.files.length ? c.files.map((f, i) => (
                  <div className="dp-file" key={f.id}>
                    <Icon />
                    <div>
                      <button className="text-link" type="button" onClick={f.onOpen}><strong>{f.name}</strong></button>
                      <small>{fileSize(f.size)} · Submitted by {f.byName || c.openedByName}</small>
                    </div>
                    <span className="dp-badge">Evidence {i + 1}</span>
                  </div>
                )) : <div className="dp-note">No evidence attached yet. Ask the parties for photos, agreed specifications, or delivery records.</div>}
              </>
            ) : (
              <>
                <h2>Case timeline</h2>
                <Timeline events={c.events} />
              </>
            )}
          </article>
        </section>
        <aside className="dp-review-side">
          <article className="dp-card">
            <h2>Review actions</h2>
            <p>Gather both sides of the story before deciding.</p>
            <button className="secondary-btn" type="button" disabled={resolved || Boolean(c.resolution) || Boolean(lock)} title={lock || undefined} onClick={() => setDialog("request")}>Request a response</button>
            {c.resolution
              ? <button className="primary-btn" type="button" disabled={resolved || Boolean(lock)} title={lock || undefined} onClick={() => setDialog("complete")}>Confirm completion</button>
              : <button className="primary-btn" type="button" disabled={resolved || Boolean(lock)} title={lock || undefined} onClick={() => setDialog("resolve")}>Record resolution</button>}
          </article>
          <article className="dp-card">
            <h3>Payment handling</h3>
            <p>A case decision and a money movement are separate actions. Confirm the affected amount and payment status before any refund or release.</p>
            {paymentActions.length
              ? <ul>{paymentActions.map((action, i) => <li key={i}>{paymentActionLine(action)}</li>)}</ul>
              : <span className="dp-badge">No payment action recorded</span>}
          </article>
          <article className="dp-card">
            <h3>Review checklist</h3>
            <ul>
              <li>Read the accepted order terms.</li>
              <li>Compare evidence to the approved sample.</li>
              <li>Give both parties a chance to respond.</li>
              <li>Record the outcome and next steps.</li>
            </ul>
          </article>
        </aside>
      </div>
      {toast && <div className="dp-toast" role="status">{toast}</div>}
      {dialog === "request" && (
        <RequestResponseDialog orderNumber={order.orderNumber} parties={{ brand: order.brandName, factory: order.factoryName }} onClose={() => setDialog(null)}
          onSubmit={(values) => done("Response request added to the shared case timeline.")(() => adminRequestResponse({ disputeId: c.id, ...values }))} />
      )}
      {dialog === "resolve" && (
        <RecordResolutionDialog orderNumber={order.orderNumber} maxCents={order.totalCents} currency={order.currency} onClose={() => setDialog(null)}
          onSubmit={(values) => done("Resolution recorded. The case stays open until the agreed actions are complete.")(() => adminRecordResolution({ disputeId: c.id, ...values }))} />
      )}
      {dialog === "complete" && (
        <CompleteDialog orderNumber={order.orderNumber} dispute={c} onClose={() => setDialog(null)}
          onSubmit={(values) => done("Completion confirmed. The case is now resolved.")(() => adminCompleteDispute({ disputeId: c.id, ...values }))} />
      )}
    </>
  );
}

export default function AdminDisputes({ id = null }) {
  const { signOut } = useAuth();
  const { navigate } = useRouter();
  const [rows, setRows] = useState(null);
  const [error, setError] = useState(null);
  useEffect(() => {
    if (id) return undefined;
    let cancelled = false;
    adminDisputeQueue().then((list) => { if (!cancelled) setRows(list); }, (failure) => { if (!cancelled) setError(failure); });
    return () => { cancelled = true; };
  }, [id]);
  return (
    <Page signOut={signOut}>
      {id
        ? <CaseView id={id} navigate={navigate} />
        : rows ? <Queue rows={rows} navigate={navigate} /> : error ? <p className="admin-error" role="alert">{error.message}</p> : <p className="admin-sub">Loading…</p>}
    </Page>
  );
}
