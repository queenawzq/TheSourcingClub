import { matchingEnabled, assessFactories, compareMatches } from "../../lib/domain/matching.js";
/**
 * Loading profile records: a vendor's, for its own page and for the brand's
 * view of it; a brand's, for its own page and for the vendor's view of it.
 *
 * Owners read their own records. Signed-in brands can read published vendor
 * profiles, public media, and uploaded registration/certificate documents.
 * Other private documents and other brands' order history stay private.
 *
 * A vendor reads a brand only through brand_profile_for_factory(), which
 * returns what the brand told vendors and nothing private (no revenue, email,
 * website, documents or orders).
 */
import { getBrandProfile, getFactoryProfile, getSelectedTerms } from "../../lib/domain/profile.js";
import { BRAND_KINDS } from "../../lib/domain/brand-profile-fields.js";
import { can, listMembers } from "../../lib/domain/org.js";
import { brandProfileForFactory, listRfqs, listSavedBrands } from "../../lib/domain/rfq.js";
import { listThreads } from "../../lib/domain/message.js";
import { listTermsByKind, termLabel } from "../../lib/domain/taxonomy.js";
import { getCapacity } from "../../lib/domain/capacity-store.js";
import { listDocuments, urlFor, withoutBrokenDocuments } from "../../lib/domain/documents.js";
import { loadCertifications } from "../../lib/domain/certifications.js";
import { listOrders } from "../../lib/domain/order.js";
import { supabase, unwrap } from "../../lib/supabase.js";
import { readByIds, readEveryPage } from "../../lib/read-pages.js";
import { certificateChecks, getRegistration, registryFact } from "../../lib/domain/registration.js";
import { CHIP_KINDS, titleFromFileName } from "./factory-profile-view.js";
import { TRADING_CHIP_KINDS } from "./trading-profile-view.js";
import { rankVendors } from "../browse/vendor-directory-view.js";

// `country` lets a saved location carry its country code, as onboarding does.
const KINDS = [
  ...new Set([...Object.values(CHIP_KINDS), ...Object.values(TRADING_CHIP_KINDS)]),
  "capacity_category",
  "certification",
  "country",
];

/** The public files a profile shows: logo, sample images, walkthrough. */
async function publicMedia(orgId) {
  const [logos, samples, walkthroughs] = await Promise.all([
    listDocuments(orgId, "logo"),
    listDocuments(orgId, "product_image"),
    listDocuments(orgId, "walkthrough"),
  ]);
  const [logoUrl, sampleImages, walkthrough] = await Promise.all([
    logos[0] ? urlFor(logos[0], 3600) : null,
    // listDocuments is newest first; the design reads its samples in the
    // order they were added.
    Promise.all([...samples].reverse().map(async (doc) => ({
      title: doc.title || titleFromFileName(doc.file_name),
      caption: doc.caption ?? "",
      src: await urlFor(doc, 3600),
      doc,
    }))),
    // "#t=0.5" makes the browser draw a frame from the video as its preview,
    // rather than a black box until it plays.
    walkthroughs[0] ? urlFor(walkthroughs[0], 3600).then((url) => ({ ...walkthroughs[0], url: `${url}#t=0.5` })) : null,
  ]);
  return { logos, logoUrl, samples: sampleImages, walkthrough, walkthroughs };
}

const references = (orgId, what) =>
  supabase.from("profile_references").select("id, title, counterparty, sort").eq("org_id", orgId).order("sort")
    .then((result) => unwrap(result, what));

/** Everything the vendor's own page draws, loaded side by side. */
export async function loadOwnProfile(org) {
  const [profile, terms, selected, capacity, refs, registrations, media, orders] = await Promise.all([
    getFactoryProfile(org.id),
    listTermsByKind(KINDS),
    getSelectedTerms("factory_profile", org.id),
    getCapacity(org.id),
    references(org.id, "load your client references"),
    // A registration stored empty is not uploaded: the card offers a new one.
    listDocuments(org.id, "business_registration").then(withoutBrokenDocuments),
    publicMedia(org.id),
    listOrders(org.id),
  ]);
  const certificationRows = await loadCertifications(org.id, terms.certification ?? []);
  // The number the company gave, and whether staff found it on a registry.
  const [registrationNumber, registryCheck] = await Promise.all([
    getRegistration(org.id).catch(() => null),
    registryFact(org.id),
  ]);

  return {
    orgName: org.name,
    registrationNumber,
    registryCheckedAt: registryCheck?.checkedAt ?? null,
    registryCheckKind: registryCheck?.kind ?? null,
    registryTradingScope: Boolean(registryCheck?.tradingScope),
    profile,
    terms,
    selected,
    capacity,
    references: refs,
    certifications: certificationRows.map((row) => ({ ...row, hasFile: Boolean(row.document) })),
    registrationDoc: registrations[0] ?? null,
    ...media,
    // Only the orders this vendor makes: a person in both a brand and a
    // factory org gets the active org's side.
    orders: orders.filter((order) => order.factory_org_id === org.id),
  };
}

/**
 * A published vendor's profile as a brand may read it, or null when there is
 * no such profile (never published, or not a vendor). `brandOrgId` is the
 * reading brand: only a brand TSC has approved opens the registration
 * (20261220100000), so the page knows not to offer it.
 */
export async function loadVendorProfileForBrand(vendorOrgId, brandOrgId = null) {
  const profile = unwrap(
    await supabase
      .from("factory_profiles")
      .select("org_id, legal_name, website_url, location, nearest_port, founded_year, employee_count, intro, moq, typical_lead_days, sample_lead_days, verification_status, trust_tier, published_at, equipment_notes, vendor_kind, languages_supported, typical_order_value_band, partner_factory_count, supported_incoterms, typical_payment_terms, orgs (name)")
      .eq("org_id", vendorOrgId)
      .not("published_at", "is", null)
      .maybeSingle(),
    "load this vendor's profile",
  );
  if (!profile) return null;

  const [terms, selected, capacity, refs, claims, media, verificationDocs, publicMetrics, registryCheck, certificateChecked, brandApproved] = await Promise.all([
    listTermsByKind(KINDS),
    getSelectedTerms("factory_profile", vendorOrgId),
    getCapacity(vendorOrgId),
    references(vendorOrgId, "load this vendor's references"),
    // Link each claim to its previewable certificate.
    supabase.from("factory_certifications").select("id, term_id, status, document_id").eq("org_id", vendorOrgId).order("created_at")
      .then((result) => unwrap(result, "load this vendor's certifications")),
    publicMedia(vendorOrgId),
    // What the vendor's own page shows: its current registration and its
    // certificates, never a file staff rejected (the database reads the same,
    // can_preview_vendor_document, 20261220100000).
    supabase.from("documents").select("id, kind, bucket, storage_path, file_name, mime_type, status, created_at")
      .eq("org_id", vendorOrgId).in("kind", ["business_registration", "certificate"]).neq("status", "rejected")
      .order("created_at").then((result) => unwrap(result, "load this vendor's documents")),
    supabase.rpc("public_factory_metrics", { target_org: vendorOrgId }).then((result) => unwrap(result, "load factory performance")),
    // When TSC last found the company on an official registry (month only).
    registryFact(vendorOrgId),
    // Which certificates staff found on the issuer's own lookup (month only).
    certificateChecks(vendorOrgId),
    // Whether TSC has approved the reading brand (org_is_approved()).
    brandOrgId
      ? supabase.from("brand_profiles").select("verification_status").eq("org_id", brandOrgId).maybeSingle()
        .then((result) => unwrap(result, "load your company's status")?.verification_status === "verified")
      : Promise.resolve(false),
  ]);
  const certificationTerms = terms.certification ?? [];

  return {
    orgName: profile.orgs?.name ?? "",
    profile,
    terms,
    selected,
    capacity,
    references: refs,
    certifications: claims
      .map((claim) => {
        const term = certificationTerms.find((item) => item.id === claim.term_id);
        return term ? { name: termLabel(term), status: claim.status, checkedAt: certificateChecked.get(claim.id) ?? null, hasFile: verificationDocs.some((doc) => doc.id === claim.document_id), document: verificationDocs.find((doc) => doc.id === claim.document_id) ?? null } : null;
      })
      .filter(Boolean),
    registrationDoc: verificationDocs.filter((doc) => doc.kind === "business_registration").at(-1) ?? null,
    // Certificates only: a registration other than the current one is one
    // the vendor replaced.
    verificationDocs: verificationDocs.filter((doc) => doc.kind === "certificate"),
    publicMetrics,
    brandApproved,
    registryCheckedAt: registryCheck?.checkedAt ?? null,
    registryCheckKind: registryCheck?.kind ?? null,
    registryTradingScope: Boolean(registryCheck?.tradingScope),
    ...media,
    orders: [],
  };
}

/**
 * The brand dashboard's "Recommended factories": published vendors, verified
 * first, then those sharing the most of the brand's own profile tags (its
 * product focus), then the newest. Each with its sample images, for the
 * card's strip.
 */
export async function loadRecommendedVendors(brandOrgId, limit = 3) {
  const [rows, brandTerms] = await Promise.all([
    readEveryPage(() => supabase
      .from("factory_profiles")
      .select("org_id, location, moq, typical_lead_days, verification_status, trust_tier, intro, vendor_kind, published_at, orgs!inner (name)")
      .not("published_at", "is", null)
      // Recommended means verified: an unverified vendor can be found and
      // read (Browse), but cannot quote, so it is not put forward here.
      .eq("verification_status", "verified")
      .eq("orgs.is_demo", false)
      .order("org_id"), "load recommended vendors", "org_id"),
    getSelectedTerms("brand_profile", brandOrgId),
  ]);
  if (!rows.length) return [];

  // In batches: past ~195 vendors one `in` list was longer than the address
  // allows (read-pages.js).
  const links = await readByIds(
    rows.map((row) => row.org_id),
    (batch) => supabase
      .from("taxonomy_links")
      .select("subject_id, term_id")
      .eq("subject_type", "factory_profile")
      .in("subject_id", batch)
      .order("subject_id")
      .order("term_id"),
    "load recommended vendors",
  );
  const enabled = await matchingEnabled();
  const matches = enabled ? await assessFactories("brand_profile", brandOrgId, rows.map(r=>r.org_id)) : new Map();
  const ranked = enabled ? rows.filter(r=>matches.get(r.org_id) && matches.get(r.org_id).status!=="excluded").sort((a,b)=>compareMatches(matches.get(a.org_id),matches.get(b.org_id))) : rankVendors(rows, links, brandTerms);
  const chosen = ranked.slice(0, limit);

  return Promise.all(chosen.map(async (row) => {
    const samples = await listDocuments(row.org_id, "product_image");
    // Captioned by the title the vendor gave a photo, never its file name:
    // a phone's "133331.jpg" read as "133331" on the brand's dashboard.
    const products = await Promise.all([...samples].reverse().map(async (doc) => ({
      id: doc.id,
      name: doc.title ?? "",
      image: await urlFor(doc, 3600),
    })));
    return { ...row, products, matching: matches.get(row.org_id) };
  }));
}

const VENDOR_COLUMNS = "org_id, legal_name, website_url, location, country_code, nearest_port, founded_year, employee_count, intro, moq, typical_lead_days, sample_lead_days, verification_status, trust_tier, published_at, equipment_notes, vendor_kind, languages_supported, typical_order_value_band, partner_factory_count, supported_incoterms, typical_payment_terms, orgs!inner (name)";

/** Rows grouped by one of their columns. */
const groupBy = (rows, key) => rows.reduce((grouped, row) => {
  (grouped[row[key]] ||= []).push(row);
  return grouped;
}, {});

/**
 * Every published vendor as Browse vendors draws it, ranked by fit with the
 * brand. One query per table for all vendors, rather than the profile page's
 * load per vendor, and only what the access rules give a brand for a
 * published profile (the same reads as loadVendorProfileForBrand()).
 *
 * Each vendor comes back as the `parts` brand-factory-view.js takes, plus the
 * profile's own tag ids for the filters. Also the taxonomy (the filters'
 * options) and the brand's conversations, for each card's Message button.
 */
export async function loadVendorDirectory(brandOrg) {
  const [profiles, terms, brandTerms, threads] = await Promise.all([
    readEveryPage(() => supabase.from("factory_profiles").select(VENDOR_COLUMNS)
      .not("published_at", "is", null)
      .eq("verification_status", "verified")
      .eq("orgs.is_demo", false)
      .order("org_id"), "load vendors", "org_id"),
    listTermsByKind(KINDS),
    getSelectedTerms("brand_profile", brandOrg.id),
    listThreads(brandOrg.id),
  ]);
  if (!profiles.length) return { vendors: [], terms, threads };

  // Every vendor's id in one `in` list was longer than the address allows
  // past ~195 vendors, and the tags passed 1,000 rows well before that: each
  // read goes in id batches, a page at a time (read-pages.js). A vendor's
  // rows are all in its batch, so each keeps its own order.
  const ids = profiles.map((profile) => profile.org_id);
  const [links, capacities, months, claims, refs, files] = await Promise.all([
    readByIds(ids, (batch) => supabase.from("taxonomy_links").select("subject_id, term_id").eq("subject_type", "factory_profile").in("subject_id", batch)
      .order("subject_id").order("term_id"), "load vendors' tags"),
    readByIds(ids, (batch) => supabase.from("factory_capacity").select("org_id, category_term_id, input_mode, line_hours, monthly_units").in("org_id", batch)
      .order("org_id"), "load vendors' capacity"),
    readByIds(ids, (batch) => supabase.from("factory_capacity_months").select("org_id, month, level").in("org_id", batch)
      .order("org_id").order("month"), "load vendors' booking calendars"),
    // The claim and its status only: the certificate file is private.
    readByIds(ids, (batch) => supabase.from("factory_certifications").select("id, org_id, term_id, status").in("org_id", batch).order("created_at").order("id"),
      "load vendors' certifications"),
    readByIds(ids, (batch) => supabase.from("profile_references").select("id, org_id, title, counterparty, sort").in("org_id", batch).order("sort").order("id"),
      "load vendors' references"),
    readByIds(ids, (batch) => supabase.from("documents").select("id, org_id, kind, bucket, storage_path, file_name, title, caption, created_at")
      .in("org_id", batch).in("kind", ["logo", "product_image"]).eq("bucket", "org-public")
      .order("created_at").order("id"), "load vendors' images"),
  ]);

  const termKind = new Map(Object.values(terms).flat().map((term) => [term.id, term.kind]));
  const linksBy = groupBy(links, "subject_id");
  const monthsBy = groupBy(months, "org_id");
  const claimsBy = groupBy(claims, "org_id");
  const refsBy = groupBy(refs, "org_id");
  const filesBy = groupBy(files, "org_id");
  const capacityBy = new Map(capacities.map((row) => [row.org_id, row]));
  const certificationTerms = terms.certification ?? [];

  const parts = profiles.map((profile) => {
    const selected = {};
    for (const link of linksBy[profile.org_id] ?? []) {
      const kind = termKind.get(link.term_id);
      if (kind) (selected[kind] ||= []).push(link.term_id);
    }
    const own = filesBy[profile.org_id] ?? [];
    // Oldest first, the order the vendor added them; the newest logo wins.
    const logo = own.filter((doc) => doc.kind === "logo").at(-1);
    const certifications = (claimsBy[profile.org_id] ?? []).map((claim) => {
      const term = certificationTerms.find((item) => item.id === claim.term_id);
      return term ? { termId: term.id, name: termLabel(term), status: claim.status, hasFile: false } : null;
    }).filter(Boolean);

    return {
      orgId: profile.org_id,
      orgName: profile.orgs?.name ?? "",
      profile,
      terms,
      selected,
      capacity: {
        capacity: capacityBy.get(profile.org_id) ?? null,
        months: Object.fromEntries((monthsBy[profile.org_id] ?? []).map((row) => [row.month, row.level])),
      },
      references: refsBy[profile.org_id] ?? [],
      certifications,
      registrationDoc: null,
      logoUrl: logo ? publicUrl(logo.storage_path) : null,
      samples: own.filter((doc) => doc.kind === "product_image").map((doc) => ({
        id: doc.id,
        // The directory card's caption: only a title the vendor gave.
        label: doc.title ?? "",
        title: doc.title || titleFromFileName(doc.file_name),
        caption: doc.caption ?? "",
        src: publicUrl(doc.storage_path),
      })),
      walkthrough: null,
      orders: [],
    };
  });

  const enabled = await matchingEnabled();
  const matches = enabled ? await assessFactories("brand_profile", brandOrg.id, ids) : new Map();
  for (const part of parts) part.matching = matches.get(part.orgId);
  const order = (enabled ? [...profiles].sort((a,b)=>compareMatches(matches.get(a.org_id),matches.get(b.org_id))) : rankVendors(profiles, links, brandTerms)).map((row) => row.org_id);
  return {
    vendors: order.map((id) => parts.find((part) => part.orgId === id)),
    terms,
    threads,
  };
}

/** Every taxonomy kind a brand profile shows, plus the country list for its HQ. */
const BRAND_PROFILE_KINDS = [...BRAND_KINDS, "country"];

/**
 * Everything the brand's own page draws: what onboarding saved (the profile,
 * its tags and files), its team and pending invitations, and its own requests
 * and orders for the activity figures and "Past work with vendors".
 */
export async function loadOwnBrandProfile(org) {
  const [profile, terms, selected, logos, images, registrations, members, invitations, rfqs, orders] = await Promise.all([
    getBrandProfile(org.id),
    listTermsByKind(BRAND_PROFILE_KINDS),
    getSelectedTerms("brand_profile", org.id),
    listDocuments(org.id, "logo"),
    listDocuments(org.id, "product_image"),
    listDocuments(org.id, "business_registration"),
    listMembers(org.id),
    supabase.from("org_invitations").select("id, email, role, created_at").eq("org_id", org.id).eq("status", "pending").order("created_at")
      .then((result) => unwrap(result, "load your invitations")),
    listRfqs(org.id),
    listOrders(org.id),
  ]);
  const [logoUrl, assets] = await Promise.all([
    logos[0] ? urlFor(logos[0], 3600) : null,
    // listDocuments is newest first; the page reads its assets in the order
    // they were added.
    Promise.all([...images].reverse().map(async (doc) => ({
      title: doc.title || titleFromFileName(doc.file_name),
      caption: doc.caption ?? "",
      src: await urlFor(doc, 3600),
      doc,
    }))),
  ]);

  return {
    orgName: org.name,
    isOwner: org.role === "owner",
    canInvite: can(org, "settingsAccess"),
    profile,
    terms,
    selected,
    logos,
    logoUrl,
    assets,
    registrationDoc: registrations[0] ?? null,
    members,
    invitations,
    rfqs,
    // Only the orders this brand placed: a person in both a brand and a
    // factory org gets the active org's side.
    orders: orders.filter((order) => order.brand_org_id === org.id),
  };
}

/**
 * A brand's profile as a vendor may read it, through
 * brand_profile_for_factory(): nothing private comes back, and it is refused
 * unless the vendor can see one of the brand's requests. Also whether the
 * vendor has saved the brand, its latest conversation with the brand, and the
 * brand's newest open request it can see (the contact card's way in).
 */
export async function loadBrandProfileForFactory(factoryOrg, brandOrgId) {
  const [data, terms, saved, threads, open] = await Promise.all([
    brandProfileForFactory(brandOrgId),
    listTermsByKind(BRAND_PROFILE_KINDS),
    listSavedBrands(factoryOrg.id),
    listThreads(factoryOrg.id),
    // RLS returns only the requests this vendor may see.
    supabase.from("rfqs").select("id, title").eq("brand_org_id", brandOrgId).eq("status", "open")
      .order("published_at", { ascending: false }).limit(1)
      .then((result) => unwrap(result, "load this brand's open requests")),
  ]);
  const files = data?.assets ?? [];
  const url = (file) => publicUrl(file.storage_path);
  const logo = [...files].reverse().find((file) => file.kind === "logo");

  return {
    data,
    terms,
    logoUrl: logo ? url(logo) : null,
    assets: files
      .filter((file) => file.kind === "product_image")
      .map((file) => ({ title: file.title || titleFromFileName(file.file_name), caption: file.caption ?? "", src: url(file), key: file.storage_path })),
    saved: saved.some((row) => row.brand_org_id === brandOrgId),
    // listThreads is newest first.
    thread: threads.find((thread) => thread.brand_org_id === brandOrgId && thread.factory_org_id === factoryOrg.id) ?? null,
    openRequest: open[0] ?? null,
  };
}

/**
 * The vendor's Saved brands tab: each saved brand with what its card shows.
 * A brand the vendor can no longer see (its requests closed to it) keeps its
 * name and nothing else.
 */
export async function loadSavedBrands(factoryOrg) {
  const [rows, terms] = await Promise.all([listSavedBrands(factoryOrg.id), listTermsByKind(BRAND_PROFILE_KINDS)]);
  const brands = await Promise.all(rows.map(async (row) => {
    const data = await brandProfileForFactory(row.brand_org_id).catch(() => null);
    const logo = data ? [...(data.assets ?? [])].reverse().find((file) => file.kind === "logo") : null;
    return {
      orgId: row.brand_org_id,
      name: row.orgs?.name ?? data?.name ?? "Brand",
      data,
      logoUrl: logo ? publicUrl(logo.storage_path) : null,
    };
  }));
  return { brands, terms };
}

/** A public-bucket file's permanent address. */
function publicUrl(path) {
  return supabase.storage.from("org-public").getPublicUrl(path).data.publicUrl;
}
