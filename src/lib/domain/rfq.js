/**
 * Requests for quotes.
 *
 * Follows the per-step save pattern the onboarding flows established, with one
 * difference that shapes the whole module: an org has exactly one profile but
 * many RFQs, so a draft row has to exist before the first field is typed.
 * Losing a free-text brief to a closed tab is precisely what per-step saving
 * exists to prevent.
 */
import { supabase, unwrap } from "../supabase.js";
import { readEveryPage } from "../read-pages.js";

const RFQ_COLUMNS = `
  id, brand_org_id, title, brief, status, visibility,
  quantity_total, material_notes, sourcing_responsibility_term_id,
  sourcing_details,
  target_delivery_month, requires_sample, sample_notes,
  target_unit_price_min_cents, target_unit_price_max_cents, currency,
  quote_deadline, additional_details,
  published_at, awarded_at, awarded_quote_id, reorder_of_order_id, created_at, updated_at
`;

export async function createDraftRfq(orgId) {
  return unwrap(
    await supabase
      .from("rfqs")
      // Visibility is set here rather than left to the column default: the
      // composer shows a choice, and the shown choice must be the stored one.
      // Open to all is the better default — more quotes, and verification
      // already gates who may actually bid.
      .insert({ brand_org_id: orgId, status: "draft", visibility: "open_to_all" })
      .select(RFQ_COLUMNS)
      .single(),
    "start a new request",
  );
}

/**
 * "Reorder style": the order's request, copied into a new draft the brand
 * reads back in the composer and sends to the same factory. Last run's
 * delivery month and deadline are left behind (migration 069).
 */
export async function duplicateRfqFromOrder(orderId) {
  return unwrap(
    await supabase.rpc("duplicate_rfq_from_order", { target_order: orderId }),
    "start the reorder",
  );
}

export async function getRfq(rfqId) {
  return unwrap(
    // The brand's name comes along: a factory reading a request sees whose it
    // is, and without it the designed screen falls back to its example brand.
    // The FK is named because saved_rfqs made a second path between rfqs and
    // orgs, and PostgREST refuses an ambiguous embed rather than guessing.
    await supabase
      .from("rfqs")
      .select(`${RFQ_COLUMNS}, orgs!rfqs_brand_org_id_fkey (id, name)`)
      .eq("id", rfqId)
      .maybeSingle(),
    "load the request",
  );
}

export async function saveRfq(rfqId, patch) {
  return unwrap(
    await supabase.from("rfqs").update(patch).eq("id", rfqId).select(RFQ_COLUMNS).single(),
    "save the request",
  );
}

/** A brand's own requests. RLS keeps this to the caller's org. */
export async function listRfqs(orgId) {
  // A page at a time: one read stops at 1,000 requests without saying so.
  return readEveryPage(
    () => supabase
      .from("rfqs")
      // The embed must name the constraint: there are two foreign keys between
      // rfqs and quotes (quotes.rfq_id, and rfqs.awarded_quote_id pointing
      // back), so an unqualified `quotes(count)` is ambiguous and PostgREST
      // refuses it rather than guessing.
      .select(`${RFQ_COLUMNS}, quotes!quotes_rfq_id_fkey(count), rfq_invitations(count)`)
      .eq("brand_org_id", orgId)
      // One vendor revising twice is one quote, not three: superseded and
      // withdrawn rows are history. Same set listQuotesForRfq() shows, so the
      // card's count and the compare screen agree.
      .in("quotes.status", ["submitted", "accepted", "declined"])
      .order("created_at", { ascending: false })
      .order("id", { ascending: false }),
    "load your requests",
  );
}

/**
 * Open requests a factory may quote on.
 *
 * Returns everything the factory is allowed to see — the RLS policy already
 * decides that, so this deliberately does not re-implement the visibility rule
 * in JS where it could drift from the policy.
 */
export async function listOpenRfqs() {
  return readEveryPage(
    () => supabase
      .from("rfqs")
      .select(`${RFQ_COLUMNS}, orgs!rfqs_brand_org_id_fkey (name)`)
      .eq("status", "open")
      .order("created_at", { ascending: false })
      .order("id", { ascending: false }),
    "load open requests",
  );
}

/**
 * A factory's own side of the marketplace: every quote it has written, and
 * every invitation it has been sent.
 *
 * Two queries rather than one, because an invitation with no quote against it
 * is a row in a different table — and that is exactly the design's "Invited"
 * tab. RLS decides which requests come back; this adds no filter of its own
 * beyond the factory's identity.
 */
export async function listFactoryRfqs(factoryOrgId) {
  const rfqColumns = `${RFQ_COLUMNS}, orgs!rfqs_brand_org_id_fkey (name)`;

  // Each a page at a time: one read stops at 1,000 rows without saying so.
  const [quotes, invitations] = await Promise.all([
    readEveryPage(() => supabase
      .from("quotes")
      // Named for the same reason as listRfqs(): quotes.rfq_id and
      // rfqs.awarded_quote_id are two paths between these tables, and an
      // unqualified embed is refused outright — the whole RFQs page with it.
      .select(`id, rfq_id, status, unit_price_cents, currency, submitted_at, created_at, rfqs!quotes_rfq_id_fkey (${rfqColumns})`)
      .eq("factory_org_id", factoryOrgId)
      // Superseded versions are history; the live row is what the tab shows.
      .neq("status", "superseded")
      .order("created_at", { ascending: false })
      .order("id", { ascending: false }), "load your quotes"),
    readEveryPage(() => supabase
      .from("rfq_invitations")
      .select(`id, rfq_id, status, created_at, rfqs (${rfqColumns})`)
      .eq("factory_org_id", factoryOrgId)
      .order("created_at", { ascending: false })
      .order("id", { ascending: false }), "load your invitations"),
  ]);

  return {
    quotes: quotes.filter((row) => row.rfqs),
    invitations,
  };
}

/**
 * Publishing is a separate act from saving the last step.
 *
 * Same reason completeOnboarding() is separate from saveBrandProfile(): "I
 * finished typing" and "send this to factories" are different intentions, and
 * conflating them means a half-written request goes out because someone
 * clicked Continue.
 */
export async function publishRfq(rfqId, visibility) {
  // A request that has gone out keeps the date it went out: "Invite more
  // vendors" publishes again, and stamping now moved its "Posted" date.
  const { data: current } = await supabase.from("rfqs").select("published_at").eq("id", rfqId).maybeSingle();
  return saveRfq(rfqId, {
    status: "open",
    visibility,
    published_at: current?.published_at ?? new Date().toISOString(),
  });
}

/**
 * Cancel a draft or open request. An RPC, not an update: it closes the quotes
 * on the request and tells every vendor involved in the same transaction, and
 * only an owner may do it. The reason, if given, is what the vendors read.
 */
export async function cancelRfq(rfqId, reason = null) {
  return unwrap(
    await supabase.rpc("cancel_rfq", { target_rfq: rfqId, reason }),
    "cancel the request",
  );
}

// ---- Colour splits --------------------------------------------------------

export async function getColourSplits(rfqId) {
  return unwrap(
    await supabase
      .from("rfq_colour_splits")
      .select("id, colour, quantity, sort")
      .eq("rfq_id", rfqId)
      .order("sort"),
    "load the colour breakdown",
  );
}

/** Replace the whole breakdown; it is edited as one list, not row by row. */
export async function setColourSplits(rfqId, splits) {
  unwrap(
    await supabase.from("rfq_colour_splits").delete().eq("rfq_id", rfqId),
    "clear the colour breakdown",
  );

  const rows = splits
    .filter((split) => split.colour?.trim() && Number(split.quantity) > 0)
    .map((split, index) => ({
      rfq_id: rfqId,
      colour: split.colour.trim(),
      quantity: Number(split.quantity),
      sort: index,
    }));

  if (!rows.length) return [];

  return unwrap(
    await supabase.from("rfq_colour_splits").insert(rows).select(),
    "save the colour breakdown",
  );
}

/**
 * Scope an uploaded document to this request.
 *
 * documents key on org_id alone, so without this a brand with three open
 * requests would be offered every tech pack it has ever uploaded on all of
 * them.
 */
export async function attachDocumentToRfq(documentId, rfqId) {
  return unwrap(
    await supabase.from("documents").update({ rfq_id: rfqId }).eq("id", documentId).select().single(),
    "attach the file to this request",
  );
}

// ---- Questions ------------------------------------------------------------

export async function getQuestions(rfqId) {
  return unwrap(
    await supabase
      .from("rfq_questions")
      .select("id, prompt, is_sensitive, sort")
      .eq("rfq_id", rfqId)
      .order("sort"),
    "load your questions",
  );
}

/**
 * Save the request's questions as the brand wrote them, keeping every question
 * whose words did not change: its row, its "sensitive" setting, and every
 * factory's answer to it (answers are deleted with their question).
 *
 * The composer saves the whole list each time its review card is saved,
 * including on a published request ("Edit quote", "Invite more vendors"), and
 * it carries neither ids nor sensitivity. Deleting and inserting the lot
 * erased every factory's answers on every save and unmarked sensitive
 * questions. A question taken out or reworded is removed, with its answers.
 */
export async function setQuestions(rfqId, questions) {
  const wanted = questions
    .filter((question) => question.prompt?.trim())
    .map((question, index) => ({ prompt: question.prompt.trim(), is_sensitive: question.is_sensitive, sort: index }));

  const unmatched = [...(await getQuestions(rfqId))];
  const kept = [];
  const added = [];
  for (const question of wanted) {
    const at = unmatched.findIndex((row) => row.prompt.trim() === question.prompt);
    if (at === -1) added.push(question);
    else kept.push({ row: unmatched.splice(at, 1)[0], question });
  }

  if (unmatched.length) {
    unwrap(
      await supabase.from("rfq_questions").delete().in("id", unmatched.map((row) => row.id)),
      "remove a question",
    );
  }

  for (const { row, question } of kept) {
    const patch = {};
    if (row.sort !== question.sort) patch.sort = question.sort;
    if (question.is_sensitive !== undefined && Boolean(question.is_sensitive) !== row.is_sensitive) {
      patch.is_sensitive = Boolean(question.is_sensitive);
    }
    if (Object.keys(patch).length) {
      unwrap(await supabase.from("rfq_questions").update(patch).eq("id", row.id), "save your questions");
    }
  }

  if (added.length) {
    unwrap(
      await supabase.from("rfq_questions").insert(added.map((question) => ({
        rfq_id: rfqId,
        prompt: question.prompt,
        is_sensitive: Boolean(question.is_sensitive),
        sort: question.sort,
      }))),
      "save your questions",
    );
  }

  return getQuestions(rfqId);
}

// ---- Invitations ----------------------------------------------------------

export async function getInvitations(rfqId) {
  return unwrap(
    await supabase
      .from("rfq_invitations")
      .select("id, factory_org_id, status, created_at, orgs (name, slug)")
      .eq("rfq_id", rfqId),
    "load the invited factories",
  );
}

/**
 * Invite these factories, adding to whoever is invited already. It never
 * withdraws an invitation: a request can be invited to only once it is
 * published (RLS refuses an invitation to a draft), and the composer's invite
 * step lists only the factories ticked this time, so withdrawing the rest took
 * the request, and its files, away from factories invited earlier, some of
 * which had quoted.
 */
export async function setInvitations(rfqId, factoryOrgIds, matchingAcknowledged = false) {
  const existing = await getInvitations(rfqId);
  const current = existing.map((row) => row.factory_org_id);

  const toAdd = factoryOrgIds.filter((id) => !current.includes(id));

  if (toAdd.length) {
    unwrap(
      await supabase
        .from("rfq_invitations")
        .insert(toAdd.map((id) => ({ rfq_id: rfqId, factory_org_id: id, ...(matchingAcknowledged ? { matching_acknowledged: true } : {}) }))),
      "invite factories",
    );
  }
}

/**
 * What is still missing, computed rather than stored so it can never disagree
 * with the request itself. Mirrors brandProfileGaps().
 */
export function rfqGaps(rfq, selected, questions) {
  const has = (kind) => (selected?.[kind]?.length ?? 0) > 0;

  return [
    { key: "brief", label: "What you need made", done: Boolean(rfq?.brief?.trim()) },
    { key: "specifics", label: "Quantity and materials", done: Boolean(rfq?.quantity_total) },
    { key: "categories", label: "Product category", done: has("product_category") },
    { key: "timeline", label: "Timeline and price", done: Boolean(rfq?.target_delivery_month) },
    { key: "questions", label: "Questions for factories", done: (questions?.length ?? 0) > 0 },
  ];
}

/**
 * How well each vendor fits one request, as a percentage.
 *
 * match_score_rfq() is per pair, so a list of vendors means a call each. They
 * go out together and a failure scores nothing rather than failing the screen:
 * the design shows a fit badge, and a blank badge is honest where a made-up
 * number is not.
 */
export async function matchScoresForRfq(rfqId, factoryOrgIds) {
  const scores = await Promise.all(
    factoryOrgIds.map(async (factoryOrgId) => {
      const { data, error } = await supabase.rpc("match_score_rfq", { rfq_id: rfqId, factory_org: factoryOrgId });
      if (error || data === null || data === undefined) return [factoryOrgId, null];
      return [factoryOrgId, Math.round(Number(data) * 100)];
    }),
  );
  return new Map(scores);
}

/**
 * Saved requests.
 *
 * A vendor's shortlist of things to come back to. Its own org's business —
 * the brand whose request it is never learns it was saved.
 */
export async function listSavedRequests(orgId) {
  return unwrap(
    await supabase
      .from("saved_rfqs")
      .select("rfq_id, created_at, rfqs (id, title, brief, quantity_total, quote_deadline, target_unit_price_min_cents, target_unit_price_max_cents, requires_sample, status, published_at, orgs!rfqs_brand_org_id_fkey (id, name))")
      .eq("org_id", orgId)
      .order("created_at", { ascending: false }),
    "load your saved requests",
  );
}

export async function saveRequest(orgId, rfqId, userId) {
  return unwrap(
    await supabase.from("saved_rfqs").insert({ org_id: orgId, rfq_id: rfqId, saved_by: userId }),
    "save this request",
  );
}

export async function unsaveRequest(orgId, rfqId) {
  return unwrap(
    await supabase.from("saved_rfqs").delete().eq("org_id", orgId).eq("rfq_id", rfqId),
    "remove this saved request",
  );
}

export async function isRequestSaved(orgId, rfqId) {
  const row = unwrap(
    await supabase.from("saved_rfqs").select("rfq_id").eq("org_id", orgId).eq("rfq_id", rfqId).maybeSingle(),
    "check your saved requests",
  );
  return Boolean(row);
}

/**
 * Stamp that the brand looked at its own request, and read back when it last
 * did. The write is ignored for anyone but the owning brand, so a vendor
 * opening a request cannot make itself look like brand attention.
 */
export async function recordRfqView(rfqId) {
  const { error } = await supabase.rpc("record_rfq_view", { target_rfq: rfqId });
  if (error) return null;
  return true;
}

export async function lastBrandView(rfqId) {
  const { data, error } = await supabase.rpc("rfq_last_brand_view", { target_rfq: rfqId });
  return error ? null : data;
}

/** The brand behind a request, as a vendor may see it. */
export async function brandSummary(brandOrgId) {
  const rows = unwrap(
    await supabase.rpc("brand_summary_for_factory", { brand_org: brandOrgId }),
    "load the brand summary",
  );
  return Array.isArray(rows) ? rows[0] ?? null : rows ?? null;
}

/**
 * A brand's profile as a vendor may read it: what the brand told vendors in
 * onboarding, never its revenue, email, website or documents. Refused unless
 * this vendor can see one of the brand's requests.
 */
export async function brandProfileForFactory(brandOrgId) {
  return unwrap(
    await supabase.rpc("brand_profile_for_factory", { brand_org: brandOrgId }),
    "load this brand's profile",
  );
}

/** The vendor's saved brands, newest first, with each brand's name. */
export async function listSavedBrands(orgId) {
  return unwrap(
    await supabase
      .from("saved_brands")
      .select("brand_org_id, created_at, orgs!saved_brands_brand_org_id_fkey (id, name)")
      .eq("org_id", orgId)
      .order("created_at", { ascending: false }),
    "load your saved brands",
  );
}

export async function saveBrand(orgId, brandOrgId, userId) {
  return unwrap(
    await supabase.from("saved_brands").insert({ org_id: orgId, brand_org_id: brandOrgId, saved_by: userId }),
    "save this brand",
  );
}

export async function unsaveBrand(orgId, brandOrgId) {
  return unwrap(
    await supabase.from("saved_brands").delete().eq("org_id", orgId).eq("brand_org_id", brandOrgId),
    "remove this saved brand",
  );
}

/** The brand's saved vendors, newest first, with each vendor's name. */
export async function listSavedFactories(orgId) {
  return unwrap(
    await supabase
      .from("saved_factories")
      .select("factory_org_id, created_at, orgs!saved_factories_factory_org_id_fkey (id, name)")
      .eq("org_id", orgId)
      .order("created_at", { ascending: false }),
    "load your saved vendors",
  );
}

export async function saveFactory(orgId, factoryOrgId, userId) {
  return unwrap(
    await supabase.from("saved_factories").insert({ org_id: orgId, factory_org_id: factoryOrgId, saved_by: userId }),
    "save this vendor",
  );
}

export async function unsaveFactory(orgId, factoryOrgId) {
  return unwrap(
    await supabase.from("saved_factories").delete().eq("org_id", orgId).eq("factory_org_id", factoryOrgId),
    "remove this saved vendor",
  );
}
