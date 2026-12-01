/**
 * Order disputes on the order screens (migration 20261129300000).
 *
 * `useOrderDisputes` is the order page's side: it reads the order's cases,
 * listens for changes, and gives back the menu items, the case notice and the
 * pop-ups (open, submitted, case, respond, propose / counter / accept /
 * decline), all Queena's, from src/shared/disputes. `orderListDisputes` is
 * the lists' side: the same menu items and notice on each order card, which
 * open the order page with the pop-up (`?dispute=open` / `?dispute=view`)
 * rather than mounting the pop-ups twice.
 *
 * Who may do what is the database's (it refuses with a sentence the dialog
 * shows). The one thing greyed out here is Accept for a member without the
 * permission it takes (Approve samples, and Release funds when money moves;
 * a factory needs RFQ flow).
 */
import React, { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { can, permissionHint } from "../../lib/domain/org.js";
import {
  answerSolution,
  listOrderDisputes,
  openDispute,
  proposeSolution,
  respondToDispute,
  stepOnHold,
  subscribeToDisputes,
} from "../../lib/domain/disputes.js";
import {
  CaseDialog,
  CaseNotice,
  OpenDisputeDialog,
  ResolvedCaseLine,
  RespondDialog,
  SolutionDialog,
  SubmittedDialog,
  movesMoney,
} from "../../shared/disputes/DisputeParts.jsx";
import { oldStepDispute } from "../../shared/disputes/legacy.mjs";
import { contentTranslations } from "../content-translation.js";
import { chineseText } from "../live-zh.js";

/** The two card/menu items, as her menu draws them. */
function DisputeMenuItems({ close, contactLabel, onContact, canOpen, hasCase, onOpen, onView }) {
  return (
    <>
      <button type="button" role="menuitem" onClick={() => { close(); onContact(); }}>{contactLabel}</button>
      {hasCase && <button type="button" role="menuitem" className="dp-dispute-action" onClick={() => { close(); onView(); }}>View dispute</button>}
      {canOpen && <button type="button" role="menuitem" className="dp-dispute-action" onClick={() => { close(); onOpen(); }}>Open dispute</button>}
    </>
  );
}

/** What the order page needs from its cases. */
export function useOrderDisputes({ orderId, order, org, isFactory, counterName, milestones, navigate, refreshOrder }) {
  const [disputes, setDisputes] = useState([]);
  const [loaded, setLoaded] = useState(false);
  // null | "open" | "submitted" | "case" | "respond" | "solution:<action>"
  const [dialog, setDialog] = useState(null);
  const [submitted, setSubmitted] = useState(null);
  const [caseId, setCaseId] = useState(null);
  const requested = useRef(new URLSearchParams(window.location.search).get("dispute"));

  const brandName = order?.brand?.name ?? "";
  const names = useMemo(() => (order ? {
    [order.brand_org_id]: brandName,
    [order.factory_org_id]: isFactory ? order.factory?.name ?? "" : counterName,
  } : null), [order?.brand_org_id, order?.factory_org_id, brandName, isFactory, order?.factory?.name, counterName]);

  const reload = useCallback(async () => {
    if (!orderId || !names) return;
    try {
      setDisputes(await listOrderDisputes(orderId, names));
    } catch {
      // The order page stands without its cases.
    } finally {
      setLoaded(true);
    }
  }, [orderId, names]);

  useEffect(() => { reload(); }, [reload]);
  useEffect(() => {
    if (!orderId) return undefined;
    let timer;
    const again = () => { clearTimeout(timer); timer = setTimeout(reload, 200); };
    const stop = subscribeToDisputes(orderId, again);
    return () => { clearTimeout(timer); stop(); };
  }, [orderId, reload]);

  const newest = disputes[0] ?? null;
  const openCase = disputes.find((d) => d.open) ?? null;
  const shown = disputes.find((d) => d.id === caseId) ?? openCase ?? newest;
  const running = order?.status === "active";

  const openCaseDialog = (id) => { setCaseId(id ?? (openCase ?? newest)?.id ?? null); setDialog("case"); };

  // A card's menu on the list sends the person here with the pop-up named.
  useEffect(() => {
    if (!loaded || !requested.current) return;
    const asked = requested.current;
    requested.current = null;
    const url = new URL(window.location.href);
    url.searchParams.delete("dispute");
    window.history.replaceState({}, "", `${url.pathname}${url.search}`);
    if (asked === "open" && running && !openCase) setDialog("open");
    else if (newest) openCaseDialog(openCase?.id ?? newest.id);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [loaded]);

  const totalCents = order?.total_cents ?? 0;
  const orderNumber = order?.order_number ?? "";
  // A factory reading 中文 sees each step's name as the rest of the page
  // shows it (FactoryLanguageLayer leaves a <select>'s options alone); the
  // option's value stays the step's id.
  const readsChinese = typeof document !== "undefined" && /^zh/i.test(document.documentElement.lang ?? "");
  const stepLabel = (title) => {
    if (!readsChinese) return title;
    const content = contentTranslations();
    return chineseText(title, { content: (text) => (content.showOriginal ? null : content.translations.get(text) ?? null) }) ?? title;
  };
  const steps = (milestones ?? []).filter((m) => m.state !== "cancelled").map((m) => ({ id: m.id, title: m.title, label: stepLabel(m.title) }));
  const defaultStep = steps.some((s) => s.id === order?.current_milestone_id) ? order.current_milestone_id : "";

  /** Accept needs the permission the answer asks for. */
  function acceptBlock(dispute) {
    const pending = dispute?.proposals?.find((p) => p.status === "pending");
    if (!pending) return "";
    if (isFactory) return can(org, "rfqFlow") ? "" : permissionHint(org, "rfqFlow");
    if (!can(org, "approve")) return permissionHint(org, "approve");
    if (movesMoney(pending.outcome) && !can(org, "releaseFunds")) return permissionHint(org, "releaseFunds");
    return "";
  }

  async function afterAction() {
    await reload();
    refreshOrder?.();
  }

  const hasCase = Boolean(newest);
  const renderOrderMenu = (_, close) => (
    <DisputeMenuItems
      close={close}
      contactLabel={isFactory ? "Contact brand" : "Contact factory"}
      onContact={() => navigate(`/orders/${orderId}/messages`)}
      canOpen={running && !openCase}
      hasCase={hasCase}
      onOpen={() => setDialog("open")}
      onView={() => openCaseDialog()}
    />
  );

  // The notice above the money strip is for an open case only; a resolved one
  // is a line in Order activity, with "View case" where the time would be.
  const notice = openCase ? <CaseNotice dispute={openCase} onView={() => openCaseDialog(openCase.id)} /> : null;
  const activityEntries = disputes
    .filter((d) => !d.open && d.resolvedAt)
    .map((d) => ({ at: d.resolvedAt, node: <ResolvedCaseLine onView={() => openCaseDialog(d.id)} key={d.id} /> }));
  const close = () => setDialog(null);

  let dialogs = null;
  if (dialog === "open" && order) {
    dialogs = (
      <OpenDisputeDialog
        order={{ number: orderNumber, title: order.rfqs?.title || orderNumber, counterName, totalCents, currency: order.currency }}
        steps={steps}
        defaultStepId={defaultStep}
        onClose={close}
        onSubmit={async (values) => {
          const made = await openDispute({ orderId, orgId: org.id, ...values });
          setSubmitted(made?.case_number ?? "");
          setCaseId(made?.id ?? null);
          await afterAction();
          setDialog("submitted");
        }}
      />
    );
  } else if (dialog === "submitted") {
    dialogs = <SubmittedDialog caseNumber={submitted} orderNumber={orderNumber} onClose={close} onView={() => openCaseDialog(caseId)} />;
  } else if (dialog === "case" && shown) {
    dialogs = (
      <CaseDialog
        dispute={shown}
        orderNumber={orderNumber}
        viewerOrgId={org.id}
        acceptBlocked={acceptBlock(shown)}
        onClose={close}
        onRespond={() => setDialog("respond")}
        onSolution={(action) => setDialog(`solution:${action}`)}
      />
    );
  } else if (dialog === "respond" && shown) {
    dialogs = (
      <RespondDialog
        orderNumber={orderNumber}
        onClose={() => setDialog("case")}
        onSubmit={async ({ body, files }) => {
          await respondToDispute({ disputeId: shown.id, orderId, orgId: org.id, body, files });
          await afterAction();
          setDialog("case");
        }}
      />
    );
  } else if (dialog?.startsWith("solution:") && shown) {
    const action = dialog.split(":")[1];
    dialogs = (
      <SolutionDialog
        key={dialog}
        action={action}
        dispute={shown}
        otherName={counterName}
        maxCents={totalCents}
        orderNumber={orderNumber}
        onClose={() => setDialog("case")}
        onSave={async (values) => {
          if (action === "propose" || action === "counter") {
            await proposeSolution({ disputeId: shown.id, orgId: org.id, ...values });
          } else {
            await answerSolution({ proposalId: values.proposalId, orgId: org.id, answer: values.answer, reason: values.reason });
          }
          await afterAction();
          setDialog("case");
        }}
      />
    );
  }

  return {
    /** An open case anywhere on the order. */
    hasOpenCase: Boolean(openCase),
    /** Is this step on hold (an open case on it, or on the whole order)? */
    held: (milestoneId) => stepOnHold(openCase, milestoneId),
    /** A step disputed before cases existed, which no case names (legacy.mjs). */
    oldStepDispute: (milestoneId, stepUpdates) => oldStepDispute({ cases: loaded ? disputes : null, milestoneId, stepUpdates }),
    renderOrderMenu,
    notice,
    /** Resolved cases, for activityLines' `entries`. */
    activityEntries,
    dialogs,
  };
}

/**
 * The lists' menu items and card notice. `cases` is `openDisputesByOrder()`'s
 * answer ({ [orderId]: case }); a card's items open the order page.
 */
export function orderListDisputes({ cases, isFactory, navigate }) {
  const renderOrderMenu = (project, close) => {
    const found = cases[project.id];
    return (
      <DisputeMenuItems
        close={close}
        contactLabel={isFactory ? "Contact brand" : "Contact factory"}
        onContact={() => navigate(`/orders/${project.id}/messages`)}
        canOpen={project.state === "active" && !found?.open}
        hasCase={Boolean(found)}
        onOpen={() => navigate(`/orders/${project.id}?dispute=open`)}
        onView={() => navigate(`/orders/${project.id}?dispute=view`)}
      />
    );
  };
  // An open case only, as on the order page; a resolved one stays under "View dispute".
  const renderOrderNotice = (project) => (cases[project.id]?.open
    ? <CaseNotice dispute={cases[project.id]} onView={() => navigate(`/orders/${project.id}?dispute=view`)} />
    : null);
  return { renderOrderMenu, renderOrderNotice };
}
