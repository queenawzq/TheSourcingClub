/**
 * A brand's production orders, on the designed list, with its saved tabs.
 *
 * `ProjectsScreen` reads the orders through the data seam itself; the tabs
 * come from the company's `order_tabs` and are handed in as `tabStore`, which
 * the prototype never passes.
 *
 * "Reorder style" copies the order's request into a new draft and opens it in
 * the composer, which ticks the same factory to invite (migration 069). The
 * design jumps to its contract screen instead, but a live order is always the
 * award of a quote, so a repeat starts from a request.
 */
import React, { useMemo, useState } from "react";
import { ProjectsScreen } from "../../prototype/main.jsx";
import { DataProvider } from "../../lib/data/DataProvider.jsx";
import { duplicateRfqFromOrder } from "../../lib/domain/rfq.js";
import { openDisputesByOrder } from "../../lib/domain/disputes.js";
import { can, permissionHint } from "../../lib/domain/org.js";
import { useRouter } from "../../lib/router.jsx";
import { createLiveAdapter } from "../live-adapter.js";
import useOrderCancel from "./useOrderCancel.jsx";
import { orderListDisputes } from "./order-disputes.jsx";
import useOrderTabs from "./useOrderTabs.js";

export default function LiveBrandOrders({ org, user, goTo, onViewOrder }) {
  const tabStore = useOrderTabs(org, user);
  // Cancelling has no design: the card menu's item and the reason dialog are
  // live only. The list reloads itself through the item (cancelActionFor).
  const cancelStore = useOrderCancel({ onViewOrder });
  const { navigate } = useRouter();
  const [reordering, setReordering] = useState(false);
  const [reorderError, setReorderError] = useState(null);
  // "Confirm steps" with several orders waiting opens the list narrowed to them.
  const needsSteps = new URLSearchParams(window.location.search).get("needs") === "steps";
  // The newest dispute on each listed order, read with the orders.
  const [cases, setCases] = useState({});
  const adapter = useMemo(() => {
    const live = createLiveAdapter({ org, isFactory: false, user });
    const base = !needsSteps ? live
      : { ...live, orders: async () => (await live.orders()).filter((card) => card.state === "pending_schedule") };
    return {
      ...base,
      orders: async () => {
        const cards = await base.orders();
        openDisputesByOrder(cards.map((card) => card.id)).then(setCases, () => {});
        return cards;
      },
    };
  }, [org, user, needsSteps]);
  const disputeSlots = orderListDisputes({ cases, isFactory: false, navigate });

  async function reorder(project) {
    if (reordering || !project?.id) return;
    setReordering(true);
    setReorderError(null);
    try {
      const draftId = await duplicateRfqFromOrder(project.id);
      navigate(`/rfqs/${draftId}/edit`);
    } catch (failure) {
      setReorderError(failure);
      setReordering(false);
    }
  }

  return (
    <main className="rfqs-page brand-projects-page">
      {(reorderError || cancelStore.error) && (
        <p className="projects-empty projects-error" role="alert">{(reorderError || cancelStore.error).message}</p>
      )}
      {needsSteps && (
        <p className="live-orders-narrowed">
          <strong>Waiting for production steps</strong>
          <button className="secondary-btn compact-btn" type="button" onClick={() => navigate("/orders")}>All orders</button>
        </p>
      )}
      <DataProvider adapter={adapter}>
        <ProjectsScreen goTo={goTo} onViewOrder={onViewOrder} onReorder={reorder} reorderLocked={can(org, "rfqFlow") ? "" : permissionHint(org, "rfqFlow")} live tabStore={tabStore} cancelStore={cancelStore} {...disputeSlots} />
      </DataProvider>
      {cancelStore.dialog}
    </main>
  );
}
