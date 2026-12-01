/**
 * A factory's production orders, on its own designed list.
 *
 * `FactoryProjectsPage` comes from src/factory-prototype/main.jsx. It brings
 * its own `<main>`, and reads the counterparty as `brand` with an avatar, so
 * the shared order card (`toProjectCard`) is given those two names here.
 * Cancelling (live only, no design) runs through `useOrderCancel`.
 */
import React, { useEffect, useState } from "react";
import { FactoryProjectsPage } from "../../factory-prototype/main.jsx";
import { DataProvider, useOrders } from "../../lib/data/DataProvider.jsx";
import { createLiveAdapter } from "../live-adapter.js";
import { openDisputesByOrder } from "../../lib/domain/disputes.js";
import { useRouter } from "../../lib/router.jsx";
import { initials } from "./order-view.js";
import useOrderCancel from "./useOrderCancel.jsx";
import { orderListDisputes } from "./order-disputes.jsx";
import useOrderTabs from "./useOrderTabs.js";
import { getUiLanguage } from "../../lib/ui-language.js";
import { useChineseContent } from "../content-translation.js";

function Orders({ org, user, onViewOrder }) {
  const { data, loading, error, reload } = useOrders();
  // The requests' words in Chinese for a person reading Chinese.
  // Held until the Chinese is in (at most 3 s): no English for a moment first.
  const waitingForChinese = useChineseContent({ rfqIds: (data ?? []).map((card) => card.rfqId) });
  const tabStore = useOrderTabs(org, user);
  const cancelStore = useOrderCancel({ onViewOrder });
  // The newest dispute on each listed order.
  const { navigate } = useRouter();
  const [cases, setCases] = useState({});
  const orderIds = (data ?? []).map((card) => card.id).join(",");
  useEffect(() => {
    if (!orderIds) return;
    openDisputesByOrder(orderIds.split(",")).then(setCases, () => {});
  }, [orderIds]);
  const disputeSlots = orderListDisputes({ cases, isFactory: true, navigate });
  const projects = (data ?? []).map((card) => ({
    ...card,
    brand: card.factory,
    initials: initials(card.factory),
    images: [],
  }));
  return (
    <>
      <FactoryProjectsPage
        language={getUiLanguage()}
        live={{ projects, loading: loading || waitingForChinese, error, reload, tabStore, cancelStore }}
        onViewProject={onViewOrder}
        {...disputeSlots}
      />
      {cancelStore.dialog}
    </>
  );
}

export default function LiveFactoryOrders({ org, user, onViewOrder }) {
  return (
    <DataProvider adapter={createLiveAdapter({ org, isFactory: true, user })}>
      <Orders org={org} user={user} onViewOrder={onViewOrder} />
    </DataProvider>
  );
}
