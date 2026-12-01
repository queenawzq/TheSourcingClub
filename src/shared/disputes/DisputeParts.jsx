/**
 * Order disputes: the pop-ups, the solution card and the case notice, ported
 * from Queena's dispute preview (origin/codex/dispute-solution-flow:
 * dispute-design-preview.jsx, dispute-solutions.jsx, dispute-native-orders.jsx),
 * word for word, except that "TSC" reads "The Sourcing Club" in every dispute
 * line (decided change). Every piece is driven by a live case from
 * src/lib/domain/disputes.js; nothing here holds the preview's example data.
 * Shared by the order page, the order lists and the staff pages.
 */
import React, { useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import {
  DISPUTE_DESIRED,
  DISPUTE_REASONS,
  NEED_REQUEST,
  REPLY_WITHIN,
  RESOLUTION_OUTCOMES,
  RESPONSE_REQUIRED,
  DETAILS_REQUIRED,
  SOLUTION_OUTCOMES,
  dayText,
  momentText,
  moneyText,
  proposalStatusLine,
  statusTone,
  statusWord,
} from "./words.mjs";
import { DISPUTE_EVIDENCE_LIMIT_MB, DISPUTE_EVIDENCE_MAX_FILES, DISPUTE_EVIDENCE_TYPES } from "../private-bucket-types.mjs";
import { DISPUTE_ZH } from "./words-zh.mjs";
import "./disputes.css";

/**
 * A factory reading in 中文 (FactoryLanguageLayer sets <html lang="zh-CN">):
 * the language layer never rewrites a <select>, whose text a form reads back,
 * so the dispute pickers say their options themselves; the value stays English.
 */
const readsChinese = () => typeof document !== "undefined" && /^zh/i.test(document.documentElement.lang ?? "");
const optionText = (text) => (readsChinese() ? DISPUTE_ZH[text] ?? text : text);
/** A timeline time in the reader's language ("2026年12月1日 07:59" in 中文). */
const timelineMoment = (at) => (at && readsChinese()
  ? new Date(at).toLocaleString("zh-CN", { year: "numeric", month: "long", day: "numeric", hour: "2-digit", minute: "2-digit" })
  : momentText(at));

export const Icon = ({ name = "rfq" }) => <img className="dp-icon" src={`/assets/prototype-icons/${name}.svg`} alt="" />;
const fileSize = (n) => (n > 1048576 ? `${(n / 1048576).toFixed(1)} MB` : `${Math.ceil(n / 1024)} KB`);
const MONEY_OUTCOMES = new Set(["Partial refund", "Full refund", "Payment release", "Cancel order by agreement"]);
/** Whether answering this solution moves money (the database asks Release funds too). */
export const movesMoney = (outcome) => MONEY_OUTCOMES.has(outcome);
const dollars = (cents) => (Number(cents) / 100);

// Where focus goes back when a dialog closes. A dialog opened from the order's
// ⋯ menu was opened by a menu item that is gone by then, so it is the menu's
// own ⋯ button; a dialog opened from another dialog (Open → Submitted,
// Case → Respond) goes back to what opened the first one.
let dialogOpener = null;
function openerOf(el) {
  if (!el || el === document.body || el.closest?.(".dp-modal-backdrop")) return null;
  return el.closest?.(".project-overflow")?.querySelector(":scope > .rfq-more") ?? el;
}
// The control a person last clicked, recorded before the click's own handler
// runs: a menu item closes its menu, so by the time a dialog mounts, focus has
// already fallen to <body>.
let lastClicked = null;
if (typeof document !== "undefined") {
  document.addEventListener("click", (e) => {
    const el = openerOf(e.target?.closest?.("button, a[href], [role='menuitem']") ?? null);
    if (el) lastClicked = el;
  }, true);
}
function focusBack(prev) {
  const target = [prev, dialogOpener].find((el) => el?.isConnected && !el.closest?.(".dp-modal-backdrop"))
    // The order page re-rendered its header after the action: its ⋯ button.
    ?? (dialogOpener?.matches?.(".rfq-more") ? document.querySelector(".project-detail-header .rfq-more, .factory-detail-header .rfq-more") : null);
  target?.focus?.();
}

/**
 * The dialog frame (her `Modal`): the shared approve/fund dialog layer, dispute classes on top.
 * Portalled to the body, as CancelOrderDialog is: the order page's <main> keeps a transform
 * from its entry animation, which would otherwise hold the fixed layer inside the page.
 */
export function Modal({ title, orderNumber, onClose, children, wide = false, status = null }) {
  const ref = useRef();
  useEffect(() => {
    const prev = openerOf(document.activeElement) ?? (lastClicked?.isConnected ? lastClicked : null);
    if (prev) dialogOpener = prev;
    const old = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    ref.current.focus();
    function key(e) {
      if (e.key === "Escape") onClose();
      if (e.key === "Tab") {
        const els = [...ref.current.querySelectorAll("button,input,select,textarea,a[href]")].filter((x) => !x.disabled);
        const first = els[0];
        const last = els.at(-1);
        if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
        else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
      }
    }
    document.addEventListener("keydown", key);
    // An error line appears at the end of a long dialog: bring it into view,
    // so the button never seems to do nothing.
    const shownText = new WeakMap();
    const watch = new MutationObserver(() => {
      for (const alert of ref.current?.querySelectorAll('[role="alert"]') ?? []) {
        if (shownText.get(alert) === alert.textContent) continue;
        shownText.set(alert, alert.textContent);
        alert.scrollIntoView?.({ block: "nearest" });
      }
    });
    watch.observe(ref.current, { childList: true, subtree: true, characterData: true });
    return () => {
      watch.disconnect();
      document.body.style.overflow = old;
      document.removeEventListener("keydown", key);
      focusBack(prev);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  return createPortal((
    <div className="approve-fund-modal-layer dp-modal-backdrop" onMouseDown={(e) => { if (e.target === e.currentTarget) onClose(); }}>
      <section className={`approve-fund-modal milestone-comment-modal dp-modal ${wide ? "wide" : ""}`} role="dialog" aria-modal="true" aria-label={title} tabIndex={-1} ref={ref}>
        <header>
          <div>
            {orderNumber && <span className="dp-eyebrow">{orderNumber}</span>}
            <div className="dp-modal-title-row">
              <h2>{title}</h2>
              {status && <span className={`dp-badge ${status === "Resolved" ? "green" : "amber"}`}>{status}</span>}
            </div>
          </div>
          <button type="button" className="settings-drawer-close dp-dialog-close" aria-label="Close dialog" onClick={onClose}><img src="/assets/prototype-icons/close.svg" alt="" /></button>
        </header>
        {children}
      </section>
    </div>
  ), document.body);
}

const Field = ({ error, id, children, className = "factory-onboarding-field" }) => (
  <label className={`${className} ${error ? "has-onboarding-error" : ""}`}>
    {children}
    {error && <span id={id} className="factory-onboarding-validation-message" role="alert">{error}</span>}
  </label>
);
const Required = () => <span className="onboarding-required-mark" aria-hidden="true"> *</span>;

/** "Awaiting response from X and Y · Reply by <date>". */
export function ResponseDue({ dispute }) {
  if (!dispute.pendingNames?.length) return null;
  return (
    <p className="dp-response-due">
      Awaiting response from <strong>{dispute.pendingNames.join(" and ")}</strong>
      {dispute.responseDueOn && <> · Reply by {dayText(dispute.responseDueOn)}</>}
    </p>
  );
}

/** Her case line on the order card and the order page. `onView` opens the case. */
export function CaseNotice({ dispute, onView }) {
  if (!dispute) return null;
  return (
    <div className="dp-order-case">
      <img className="dp-icon" src="/assets/prototype-icons/circle-warning.svg" alt="" />
      <div>
        <strong>{dispute.open ? "Dispute opened" : "Dispute resolved"} · {dispute.caseNumber}</strong>
        <p>{dispute.reason} · {dispute.statusWord}</p>
      </div>
      <button className="text-link" type="button" onClick={onView}>View case</button>
    </div>
  );
}

/** A resolved case as an Order activity line: "View case" where the time would be. */
export function ResolvedCaseLine({ onView }) {
  return (
    <span className="dp-activity-case">
      <img className="dp-icon" src="/assets/prototype-icons/circle-resolved.svg" alt="" />
      <span>Dispute resolved</span>
      <button className="text-link" type="button" onClick={onView}>View case</button>
    </span>
  );
}

// ----- Evidence -----

const EXTENSION = /\.(pdf|png|jpe?g|webp|mp4|mov)$/i;

/** The picked files and her two error lines. */
export function useEvidence() {
  const [files, setFiles] = useState([]);
  const [error, setError] = useState("");
  function add(list) {
    const incoming = [...list];
    if (files.length + incoming.length > DISPUTE_EVIDENCE_MAX_FILES) { setError("Add up to 8 supporting files."); return; }
    const bad = incoming.some((f) => f.size === 0 || f.size > DISPUTE_EVIDENCE_LIMIT_MB * 1024 * 1024
      || !(f.type ? DISPUTE_EVIDENCE_TYPES.includes(f.type) : EXTENSION.test(f.name)));
    if (bad) { setError("Use PDF, JPG, PNG, WebP, MP4 or MOV files, up to 20 MB each."); return; }
    setFiles((x) => [...x, ...incoming]);
    setError("");
  }
  return { files, error, setError, add, remove: (i) => setFiles((x) => x.filter((_, j) => j !== i)) };
}

const ACCEPT = ".pdf,.jpg,.jpeg,.png,.webp,.mp4,.mov";

function EvidenceFiles({ evidence, detailed = false }) {
  return evidence.files.map((f, i) => (
    <div className="dp-file" key={`${f.name}-${i}`}>
      <Icon />
      {detailed ? <div><strong>{f.name}</strong><small>{fileSize(f.size)}</small></div> : <strong>{f.name}</strong>}
      <button className="dp-icon-button" type="button" aria-label={`Remove ${f.name}`} onClick={() => evidence.remove(i)}><Icon name="close" /></button>
    </div>
  ));
}

// ----- Open a dispute -----

/**
 * `order`: { number, title, counterName, totalCents, currency };
 * `steps`: [{ id, title }] (every step not cancelled); `onSubmit(values)` resolves
 * when the case is opened, and throws the database's refusal otherwise.
 */
export function OpenDisputeDialog({ order, steps, defaultStepId = "", onSubmit, onClose }) {
  const [reason, setReason] = useState("");
  const [stepId, setStepId] = useState(defaultStepId);
  const [details, setDetails] = useState("");
  const [desired, setDesired] = useState("");
  const [amount, setAmount] = useState("");
  const evidence = useEvidence();
  const [fieldErrors, setFieldErrors] = useState({});
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const max = dollars(order.totalCents);

  async function submit(e) {
    e.preventDefault();
    const form = e.currentTarget;
    const errors = {};
    if (!reason) errors.reason = "Select a reason for the dispute.";
    if (!details.trim()) errors.details = "Describe what happened.";
    else if (details.length > 4000) errors.details = "Keep the description under 4,000 characters.";
    if (!desired) errors.desired = "Select your preferred outcome.";
    if (amount && (!Number.isFinite(Number(amount)) || Number(amount) <= 0 || Number(amount) > max || !/^\d+(\.\d{1,2})?$/.test(amount))) {
      errors.amount = `Enter an amount between $0.01 and ${moneyText(order.totalCents, order.currency)}, with up to 2 decimal places.`;
    }
    setFieldErrors(errors);
    if (Object.keys(errors).length) { form.elements.namedItem(Object.keys(errors)[0])?.focus(); return; }
    setBusy(true);
    setError("");
    try {
      await onSubmit({ reason, milestoneId: stepId || null, details: details.trim(), desired, amount: amount || null, files: evidence.files });
    } catch (failure) {
      setError(failure.message);
      setBusy(false);
    }
  }

  return (
    <Modal title="Open a dispute" orderNumber={order.number} onClose={onClose}>
      <form noValidate onSubmit={submit} onChange={(e) => setFieldErrors((old) => ({ ...old, [e.target.name]: undefined }))}>
        <div className="dp-modal-body">
          <p className="dp-modal-intro">Tell us what went wrong so The Sourcing Club can help. The other party will be able to read your case and respond.</p>
          <div className="dp-order-context"><Icon name="projects" /><div><strong>{order.title}</strong><small>{order.number} · {order.counterName}</small></div></div>
          <div className="dp-form-grid">
            <Field error={fieldErrors.reason} id="dispute-reason-error">
              <span className="dp-label-text">Reason <Required /></span>
              <select name="reason" aria-invalid={Boolean(fieldErrors.reason)} aria-describedby={fieldErrors.reason ? "dispute-reason-error" : undefined} required value={reason} onChange={(e) => setReason(e.target.value)}>
                <option value="">{optionText("Select a reason")}</option>
                {DISPUTE_REASONS.map((r) => <option key={r} value={r}>{optionText(r)}</option>)}
              </select>
            </Field>
            <label className="factory-onboarding-field">
              <span className="dp-label-text">Affected stage <Required /></span>
              <select name="stage" value={stepId} onChange={(e) => setStepId(e.target.value)}>
                <option value="">{optionText("Whole order")}</option>
                {steps.map((s) => <option key={s.id} value={s.id}>{s.label ?? s.title}</option>)}
              </select>
            </label>
          </div>
          <Field error={fieldErrors.details} id="dispute-details-error">
            <span className="dp-label-text">What happened? <Required /></span>
            <textarea name="details" aria-invalid={Boolean(fieldErrors.details)} aria-describedby={fieldErrors.details ? "dispute-details-error" : undefined} required maxLength={4000} rows={4} value={details} onChange={(e) => setDetails(e.target.value)} placeholder="Describe the issue, what was agreed, and what you have already tried." />
            <small className="dp-field-help">Include dates, quantities, and the specific requirement that was not met. {details.length}/4,000</small>
          </Field>
          <div className="dp-form-grid">
            <Field error={fieldErrors.desired} id="dispute-desired-error">
              <span className="dp-label-text">Preferred outcome <Required /></span>
              <select name="desired" aria-invalid={Boolean(fieldErrors.desired)} aria-describedby={fieldErrors.desired ? "dispute-desired-error" : undefined} required value={desired} onChange={(e) => setDesired(e.target.value)}>
                <option value="">{optionText("Select an outcome")}</option>
                {DISPUTE_DESIRED.map((r) => <option key={r} value={r}>{optionText(r)}</option>)}
              </select>
            </Field>
            <Field error={fieldErrors.amount} id="dispute-amount-error">
              Amount in question (USD)
              <input name="amount" aria-invalid={Boolean(fieldErrors.amount)} aria-describedby={fieldErrors.amount ? "dispute-amount-error" : undefined} inputMode="decimal" type="number" min="0.01" max={max} step="0.01" placeholder="Optional" value={amount} onChange={(e) => setAmount(e.target.value)} />
            </Field>
          </div>
          <div>
            <div className="dp-field-title">Supporting evidence <small>Optional</small></div>
            <label className="brand-onboarding-upload-row dp-upload" onDragOver={(e) => e.preventDefault()} onDrop={(e) => { e.preventDefault(); evidence.add(e.dataTransfer.files); }}>
              <Icon name="upload" />
              <strong>Choose files or drag them here</strong>
              <small>Photos, agreed specifications, messages, or delivery records.<br />PDF, JPG, PNG, WebP, MP4, MOV · 20 MB each · up to 8 files</small>
              <input type="file" multiple accept={ACCEPT} onChange={(e) => { evidence.add(e.target.files); e.target.value = ""; }} />
            </label>
            <EvidenceFiles evidence={evidence} detailed />
          </div>
          <div className="dp-note dp-mini"><Icon name="verification" /><p>The Sourcing Club will review the case and invite a response. Submitting a dispute does not guarantee a refund or automatically cancel the order.</p></div>
          {(error || evidence.error) && <p className="dp-error" role="alert">{error || evidence.error}</p>}
        </div>
        <footer>
          <button type="button" className="secondary-btn" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary-btn" disabled={busy}>Submit dispute</button>
        </footer>
      </form>
    </Modal>
  );
}

export function SubmittedDialog({ caseNumber, orderNumber, onClose, onView }) {
  return (
    <Modal title="Dispute submitted" orderNumber={orderNumber} onClose={onClose}>
      <div className="dp-modal-body dp-success">
        <img className="brand-onboarding-success-icon" src="/assets/prototype-icons/success.svg" alt="" />
        <h3>The Sourcing Club will help review the issue</h3>
        <p>Your case <strong>{caseNumber}</strong> is now awaiting the other party’s response.</p>
        <ol className="dp-next-steps">
          <li>The other party can respond and add evidence.</li>
          <li>The Sourcing Club reviews the case and may ask for more information.</li>
          <li>The agreed outcome and any payment actions are recorded.</li>
        </ol>
      </div>
      <footer>
        <button className="secondary-btn" onClick={onClose}>Close</button>
        <button className="primary-btn" onClick={onView}>View case</button>
      </footer>
    </Modal>
  );
}

// ----- Solutions -----

function Terms({ proposal, currency }) {
  const agreed = proposal.status === "accepted";
  return (
    <>
      <h4>{proposal.outcome}</h4>
      <p className="dp-solution-description">{proposal.details}</p>
      {(Number(proposal.amountCents) > 0 || proposal.dueOn) && (
        <dl className="dp-solution-terms">
          {Number(proposal.amountCents) > 0 && <div><dt>{agreed ? "Agreed amount" : "Proposed amount"}</dt><dd>{moneyText(proposal.amountCents, currency)}</dd></div>}
          {proposal.dueOn && <div><dt>Complete by</dt><dd>{dayText(proposal.dueOn)}</dd></div>}
        </dl>
      )}
    </>
  );
}

/**
 * Her proposed-solution card for a live case. `viewerOrgId` decides which
 * side may answer; `acceptBlocked` is the permission sentence that greys
 * Accept out for a member who may not.
 */
export function SolutionPanel({ dispute, viewerOrgId, onAction, readOnly = false, acceptBlocked = "" }) {
  const proposals = dispute.proposals ?? [];
  const active = proposals.at(-1);
  const canPropose = !dispute.resolution && dispute.open;
  if (!active) return null;
  const names = Object.fromEntries(proposals.flatMap((p) => [[p.byOrgId, p.byName], [p.toOrgId, p.toName], [p.respondedByOrgId, p.respondedByName]]));
  // words.mjs reads the database's own column name for who answered.
  const statusLine = proposalStatusLine(active, names);
  return (
    <section className="dp-solutions" aria-label="Proposed solutions">
      <header><h3>{active.status === "accepted" ? "Agreed solution" : "Proposed solution"}</h3></header>
      <article className="dp-solution" key={active.id}>
        <div className="dp-solution-heading"><span>Proposed by <strong>{active.byName}</strong></span></div>
        <Terms proposal={active} currency={dispute.currency} />
        {active.responseNote && <p className="dp-solution-reply"><strong>{active.respondedByName}:</strong> {active.responseNote}</p>}
        {statusLine && <p className="dp-solution-info">{statusLine}</p>}
        {active.status === "accepted" && <p className="dp-solution-info">Accepted by {active.respondedByName}{readsChinese() ? "。" : ". "}{dispute.status === "resolved" ? "The Sourcing Club confirmed completion." : "The case remains open until the agreed actions are complete."}</p>}
        {active.status === "pending" && !dispute.resolution && (readOnly
          ? <p className="dp-solution-info">Waiting for {active.toName} to respond.</p>
          : active.toOrgId === viewerOrgId
            ? (
              <div className="dp-solution-actions">
                <button className="primary-btn" type="button" disabled={Boolean(acceptBlocked)} title={acceptBlocked || undefined} onClick={() => onAction("accept")}>Accept solution</button>
                <button className="secondary-btn" type="button" onClick={() => onAction("counter")}>Counterproposal</button>
                <button className="text-link" type="button" onClick={() => onAction("decline")}>Decline</button>
              </div>
            )
            : <p className="dp-solution-info">Waiting for {active.toName}. They can accept, decline or send a counterproposal.</p>)}
      </article>
      {active.status === "declined" && !readOnly && canPropose && <p className="dp-solution-info">You can propose another solution or continue with The Sourcing Club’s review.</p>}
    </section>
  );
}

/**
 * Propose, counterpropose, accept or decline. `onSave` is async and throws the
 * database's refusal, shown as the dialog's error line. `maxCents` is the order total.
 */
export function SolutionDialog({ action, dispute, otherName, maxCents, orderNumber, onClose, onSave }) {
  const latest = dispute.proposals?.at(-1);
  const proposing = action === "propose" || action === "counter";
  const [outcome, setOutcome] = useState(action === "counter" ? latest?.outcome ?? "" : "");
  const [details, setDetails] = useState("");
  const [amount, setAmount] = useState("");
  const [dueOn, setDueOn] = useState("");
  const [reason, setReason] = useState("");
  const [confirmed, setConfirmed] = useState(false);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const max = dollars(maxCents);
  const title = action === "accept" ? "Accept proposed solution" : action === "decline" ? "Decline proposed solution" : action === "counter" ? "Send a counterproposal" : "Propose a solution";

  async function submit(event) {
    event.preventDefault();
    try {
      if (proposing) {
        if (!outcome || !details.trim()) throw new Error("Select a solution and describe the proposed actions.");
        if (amount && (!/^\d+(\.\d{1,2})?$/.test(String(amount)) || Number(amount) <= 0 || Number(amount) > max)) throw new Error(`Enter an amount between $0.01 and ${moneyText(maxCents, dispute.currency)}.`);
      } else if (action === "accept" && !confirmed) throw new Error("Confirm that you agree to the proposed solution.");
      else if (action === "decline" && !reason.trim()) throw new Error("Explain why this solution does not work for you.");
      setBusy(true);
      setError("");
      await onSave(proposing ? { outcome, details: details.trim(), amount: amount || null, dueOn: dueOn || null }
        : { answer: action === "accept" ? "accepted" : "declined", reason: reason.trim() || null, proposalId: latest.id });
    } catch (failure) {
      setError(failure.message);
      setBusy(false);
    }
  }

  return (
    <Modal title={title} orderNumber={orderNumber} onClose={onClose}>
      <form noValidate onSubmit={submit}>
        <div className="dp-modal-body dp-solution-form">
          {proposing ? (
            <>
              <p>Your proposal is shared with {otherName} and The Sourcing Club. It becomes an agreement only when the other party accepts.</p>
              {action === "counter" && <div className="dp-note"><strong>Responding to {latest.byName}’s proposal</strong><Terms proposal={latest} currency={dispute.currency} /></div>}
              <label>Solution <span className="onboarding-required-mark">*</span>
                <select name="solution" value={outcome} onChange={(e) => setOutcome(e.target.value)}>
                  <option value="">{optionText("Select a solution")}</option>
                  {SOLUTION_OUTCOMES.map((value) => <option key={value} value={value}>{optionText(value)}</option>)}
                </select>
              </label>
              <label>Proposed actions <span className="onboarding-required-mark">*</span>
                <textarea name="actions" rows={4} value={details} onChange={(e) => setDetails(e.target.value)} placeholder="Describe what each party will do, the affected items and how completion will be confirmed." />
              </label>
              <div className="dp-form-grid">
                <label>Amount (USD)<input name="amount" type="number" min="0.01" max={max} step="0.01" value={amount} onChange={(e) => setAmount(e.target.value)} placeholder="Optional" /></label>
                <label>Complete by<input name="due" type="date" value={dueOn} onChange={(e) => setDueOn(e.target.value)} /></label>
              </div>
            </>
          ) : (
            <>
              <p>Proposed by <strong>{latest.byName}</strong></p>
              <div className="dp-note"><Terms proposal={latest} currency={dispute.currency} /></div>
              {action === "accept"
                ? <label className="dp-completion-check"><input type="checkbox" checked={confirmed} onChange={(e) => setConfirmed(e.target.checked)} /><span>I agree to this solution and the actions described above.</span></label>
                : <label>Why does this solution not work? <span className="onboarding-required-mark">*</span><textarea name="reason" rows={3} value={reason} onChange={(e) => setReason(e.target.value)} placeholder="Explain what needs to change. Your response will be shared with the other party and The Sourcing Club." /></label>}
            </>
          )}
          <p className="dp-solution-info">{action === "decline" ? "Declining keeps the dispute open for another proposal or The Sourcing Club review." : "Agreement does not automatically refund, release payment or cancel the order. The Sourcing Club confirms any required payment or order actions separately."}</p>
          {error && <div className="has-onboarding-error"><span className="factory-onboarding-validation-message" role="alert">{error}</span></div>}
        </div>
        <footer>
          <button type="button" className="secondary-btn" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary-btn" disabled={busy}>{action === "accept" ? "Confirm acceptance" : action === "decline" ? "Decline solution" : action === "counter" ? "Send counterproposal" : "Send proposal"}</button>
        </footer>
      </form>
    </Modal>
  );
}

// ----- The case -----

export function Timeline({ events }) {
  return (
    <ol className="dp-timeline">
      {events.map((e) => (
        <li key={e.id}><span className="dp-dot" /><div><strong>{e.title}</strong><small>{timelineMoment(e.at)}</small><p>{e.detail}</p></div></li>
      ))}
    </ol>
  );
}

/** Her "Dispute DSP-n" pop-up: overview and timeline. */
export function CaseDialog({ dispute, orderNumber, viewerOrgId, acceptBlocked = "", onClose, onSolution, onRespond }) {
  const [tab, setTab] = useState("overview");
  const pendingProposal = dispute.proposals?.some((p) => p.status === "pending");
  return (
    <Modal title={`Dispute ${dispute.caseNumber}`} orderNumber={orderNumber} status={dispute.statusWord} onClose={onClose}>
      <div className="dp-modal-body dp-case-body">
        <Tabs label="Dispute sections" tabs={[{ key: "overview", label: "Dispute overview" }, { key: "timeline", label: "Timeline" }]} active={tab} onChange={setTab} />
        {tab === "overview" ? (
          <div role="region" aria-label="Dispute overview" className="dp-case-overview">
            <ResponseDue dispute={dispute} />
            <SolutionPanel dispute={dispute} viewerOrgId={viewerOrgId} acceptBlocked={acceptBlocked} onAction={onSolution} />
            <dl className="dp-case-summary">
              <div><dt>Reason for dispute</dt><dd>{dispute.reason}</dd></div>
              <div className="dp-case-description"><dt>Issue reported by {dispute.openedByName}</dt><dd>{dispute.details}</dd></div>
              <div><dt>Requested resolution</dt><dd>{dispute.desired}</dd></div>
              <div><dt>Affected production stage</dt><dd>{dispute.stepTitle}</dd></div>
              {Number(dispute.amountCents) > 0 && <div><dt>Amount in dispute</dt><dd>{moneyText(dispute.amountCents, dispute.currency)}</dd></div>}
            </dl>
            {dispute.files?.length > 0 && (
              <section className="dp-case-evidence" aria-label="Supporting evidence">
                <h3>Supporting evidence</h3>
                {dispute.files.map((f) => (
                  <div className="dp-file" key={f.id}>
                    <Icon />
                    <div>
                      <button className="text-link" type="button" onClick={f.onOpen}><strong>{f.name}</strong></button>
                      <small>{fileSize(f.size)} · Submitted by {f.byName || dispute.openedByName}</small>
                    </div>
                  </div>
                ))}
              </section>
            )}
            {dispute.resolution && !dispute.agreementProposalId && (
              <div className="dp-resolution">
                <strong>{dispute.resolution}</strong>
                <p>{dispute.decision}</p>
                {Number(dispute.decisionAmountCents) > 0 && <p>Agreed amount: {moneyText(dispute.decisionAmountCents, dispute.currency)}</p>}
              </div>
            )}
          </div>
        ) : (
          <div role="region" aria-label="Dispute timeline" className="dp-case-timeline"><h3>Case timeline</h3><Timeline events={dispute.events} /></div>
        )}
      </div>
      <footer>
        <button className="secondary-btn" onClick={onClose}>Close</button>
        {dispute.open && (
          <>
            <button className={(!dispute.resolution && !pendingProposal) ? "secondary-btn" : "primary-btn"} onClick={onRespond}>Add a response</button>
            {!dispute.resolution && !pendingProposal && <button className="primary-btn" onClick={() => onSolution("propose")}>Propose a solution</button>}
          </>
        )}
      </footer>
    </Modal>
  );
}

/** Her tab strip (the admin queues' own: `AdminQueueTabs`), without importing the admin prototype. */
export function Tabs({ label, tabs, active, onChange }) {
  return (
    <nav className="rfqs-tabs admin-verification-tabs" aria-label={label}>
      {tabs.map((tab) => (
        <button className={active === tab.key ? "active" : ""} type="button" aria-current={active === tab.key ? "page" : undefined} onClick={() => onChange(tab.key)} key={tab.key}>
          {tab.label}{typeof tab.count === "number" && <> <span>{tab.count}</span></>}
        </button>
      ))}
    </nav>
  );
}

/** "Respond to the dispute"; `onSubmit({ body, files })` throws the database's refusal. */
export function RespondDialog({ orderNumber, onSubmit, onClose }) {
  const [body, setBody] = useState("");
  const [fieldError, setFieldError] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const evidence = useEvidence();
  async function submit(e) {
    e.preventDefault();
    if (!body.trim()) { setFieldError(RESPONSE_REQUIRED); return; }
    if (body.trim().length > 4000) { setFieldError("Keep your response under 4,000 characters."); return; }
    setBusy(true);
    setError("");
    try { await onSubmit({ body: body.trim(), files: evidence.files }); } catch (failure) { setError(failure.message); setBusy(false); }
  }
  return (
    <Modal title="Respond to the dispute" orderNumber={orderNumber} onClose={onClose}>
      <form noValidate onSubmit={submit}>
        <div className="dp-modal-body">
          <p>Share your account of what happened and suggest a practical next step. Your response is visible to the other party and The Sourcing Club.</p>
          <Field error={fieldError} className={fieldError ? "factory-onboarding-field" : ""}>
            Your response
            <textarea name="response" required rows={5} value={body} onChange={(e) => { setBody(e.target.value); setFieldError(""); }} placeholder="Explain what happened, refer to the agreed terms, and suggest a solution." />
          </Field>
          <label className="brand-onboarding-upload-row dp-upload">
            <Icon name="upload" />
            <strong>Add supporting evidence</strong>
            <small>PDF, JPG, PNG, WebP, MP4, MOV · 20 MB each</small>
            <input type="file" multiple accept={ACCEPT} onChange={(e) => { evidence.add(e.target.files); e.target.value = ""; }} />
          </label>
          <EvidenceFiles evidence={evidence} />
          {(error || evidence.error) && <p className="dp-error" role="alert">{error || evidence.error}</p>}
        </div>
        <footer>
          <button type="button" className="secondary-btn" onClick={onClose}>Cancel</button>
          <button className="primary-btn" disabled={busy}>Submit response</button>
        </footer>
      </form>
    </Modal>
  );
}

// ----- Staff dialogs -----

/** Her "Request a response" dialog. `parties`: { brand, factory } names. */
export function RequestResponseDialog({ orderNumber, parties, onSubmit, onClose }) {
  const [recipient, setRecipient] = useState("both");
  const [text, setText] = useState("");
  const [within, setWithin] = useState(REPLY_WITHIN[0][1]);
  const [fieldError, setFieldError] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  async function submit(e) {
    e.preventDefault();
    if (!text.trim()) { setFieldError(NEED_REQUEST); return; }
    setBusy(true);
    setError("");
    try { await onSubmit({ recipients: recipient, businessDays: Number(within), body: text.trim() }); } catch (failure) { setError(failure.message); setBusy(false); }
  }
  return (
    <Modal title="Request a response" orderNumber={orderNumber} onClose={onClose}>
      <form noValidate onSubmit={submit}>
        <div className="dp-modal-body">
          <p>Ask for the specific information needed to move this case forward. This message is shared in the case timeline.</p>
          <label>Who should respond?
            <select value={recipient} onChange={(e) => setRecipient(e.target.value)}>
              <option value="both">Both parties</option>
              <option value="factory">{parties.factory}</option>
              <option value="brand">{parties.brand}</option>
            </select>
          </label>
          <Field error={fieldError} className={fieldError ? "factory-onboarding-field" : ""}>
            What do you need?
            <textarea name="need" required rows={4} value={text} onChange={(e) => { setText(e.target.value); setFieldError(""); }} placeholder="For example: Please provide close-up collar photos and confirm how many units are affected." />
          </Field>
          <label>Reply requested within
            <select value={within} onChange={(e) => setWithin(e.target.value)}>
              {REPLY_WITHIN.map(([label, days]) => <option key={days} value={days}>{label}</option>)}
            </select>
          </label>
          {error && <div className="has-onboarding-error"><span className="factory-onboarding-validation-message" role="alert">{error}</span></div>}
        </div>
        <footer>
          <button type="button" className="secondary-btn" onClick={onClose}>Cancel</button>
          <button className="primary-btn" disabled={busy}>Send request</button>
        </footer>
      </form>
    </Modal>
  );
}

/** Her "Record a resolution" dialog. `maxCents` is the order total. */
export function RecordResolutionDialog({ orderNumber, maxCents, currency, onSubmit, onClose }) {
  const [outcome, setOutcome] = useState(RESOLUTION_OUTCOMES[0]);
  const [decision, setDecision] = useState("");
  const [amount, setAmount] = useState("");
  const [fieldError, setFieldError] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const max = dollars(maxCents);
  async function submit(e) {
    e.preventDefault();
    if (!decision.trim()) { setFieldError(DETAILS_REQUIRED); return; }
    if (amount && (!/^\d+(\.\d{1,2})?$/.test(amount) || Number(amount) <= 0 || Number(amount) > max)) { setError(`Enter an amount between $0.01 and ${moneyText(maxCents, currency)}.`); return; }
    setBusy(true);
    setError("");
    try { await onSubmit({ outcome, details: decision.trim(), amount: amount || null }); } catch (failure) { setError(failure.message); setBusy(false); }
  }
  return (
    <Modal title="Record a resolution" orderNumber={orderNumber} onClose={onClose}>
      <form noValidate onSubmit={submit}>
        <div className="dp-modal-body">
          <p>Summarize the outcome, what each party must do, and the agreed deadline. The case will await completion of these actions.</p>
          <label>Outcome
            <select value={outcome} onChange={(e) => setOutcome(e.target.value)}>{RESOLUTION_OUTCOMES.map((x) => <option key={x}>{x}</option>)}</select>
          </label>
          <Field error={fieldError}>
            <span className="dp-label-text">Resolution details <Required /></span>
            <textarea name="details" required rows={5} value={decision} onChange={(e) => { setDecision(e.target.value); setFieldError(""); }} placeholder="Record the affected items, the agreed action, who is responsible, and the deadline." />
          </Field>
          <label>Agreed amount (USD)<input type="number" min="0.01" max={max} step="0.01" placeholder="If applicable" value={amount} onChange={(e) => setAmount(e.target.value)} /></label>
          <div className="dp-note"><strong>Record the decision first</strong><p>Any refund, payment release, or cancellation must be confirmed separately against the actual order and payment records.</p></div>
          {error && <div className="has-onboarding-error"><span className="factory-onboarding-validation-message" role="alert">{error}</span></div>}
        </div>
        <footer>
          <button type="button" className="secondary-btn" onClick={onClose}>Cancel</button>
          <button className="primary-btn" disabled={busy}>Record resolution</button>
        </footer>
      </form>
    </Modal>
  );
}

/** Her "Confirm resolution completed" dialog. */
export function CompleteDialog({ orderNumber, dispute, onSubmit, onClose }) {
  const [note, setNote] = useState("");
  const [confirmed, setConfirmed] = useState(false);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  async function submit(e) {
    e.preventDefault();
    if (!note.trim() || !confirmed) { setError("Add a completion note and confirm that the agreed actions are complete."); return; }
    setBusy(true);
    setError("");
    try { await onSubmit({ note: note.trim() }); } catch (failure) { setError(failure.message); setBusy(false); }
  }
  return (
    <Modal title="Confirm resolution completed" orderNumber={orderNumber} onClose={onClose}>
      <form noValidate onSubmit={submit}>
        <div className="dp-modal-body">
          <p>Confirm that the actions in the recorded resolution have been carried out before closing this case.</p>
          <div className="dp-note"><strong>{dispute.resolution}</strong><p>{dispute.decision}</p></div>
          <label>Completion note<textarea name="note" required rows={3} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Explain what was completed and how it was verified." /></label>
          <label className="dp-completion-check"><input type="checkbox" checked={confirmed} onChange={(e) => setConfirmed(e.target.checked)} /><span>I verified that the agreed actions are complete.</span></label>
          {error && <div className="has-onboarding-error"><span className="factory-onboarding-validation-message" role="alert">{error}</span></div>}
        </div>
        <footer>
          <button type="button" className="secondary-btn" onClick={onClose}>Cancel</button>
          <button className="primary-btn" disabled={busy}>Mark resolved</button>
        </footer>
      </form>
    </Modal>
  );
}

export { statusTone, statusWord, fileSize };
