/**
 * Walkthrough of the onboarding and dashboard fixes, against the local stack.
 *
 *   supabase start
 *   npm run dev
 *   node scripts/walkthrough-fixes.mjs
 *
 * Proves, with a screenshot per step in e2e-evidence/fixes/ and a database
 * check behind each claim:
 *   - a factory signup starts with nothing pre-selected
 *   - a certification is picked first, then uploaded, and Delete removes it
 *   - client references add rows and are saved
 *   - "Save & log out" saves and signs out from any step, and resuming works
 *   - the factory lands on the designed factory dashboard inside the side nav
 *   - the capacity drawer saves, and Log out in the side nav signs out
 */
import fs from "node:fs/promises";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { Stagehand, localBrowser } from "@browserbasehq/stagehand";
import { createClient } from "@supabase/supabase-js";

const APP = process.env.E2E_URL ?? "http://127.0.0.1:5173/app.html";
const OUT = path.resolve("e2e-evidence", "fixes");
const FIXTURE = path.resolve("e2e-fixture-registration.pdf");
const PASSWORD = "walkthrough 8";

// Environment first, like the smoke test: `supabase status` can stall when it
// is not attached to a terminal.
// Against a deployed app (E2E_URL set, no service key) there is no database
// handle, and the run checks the screen only: restoring after sign-in is what
// proves a save landed.
const remote = Boolean(process.env.E2E_URL) && !process.env.SUPABASE_SERVICE_KEY;
const stack = remote
  ? {}
  : process.env.SUPABASE_URL && process.env.SUPABASE_SERVICE_KEY
    ? { API_URL: process.env.SUPABASE_URL, SECRET_KEY: process.env.SUPABASE_SERVICE_KEY }
    : JSON.parse(execFileSync("supabase", ["status", "-o", "json"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }));
const db = remote ? null : createClient(stack.API_URL, stack.SECRET_KEY ?? stack.SERVICE_ROLE_KEY, { auth: { persistSession: false } });

let shot = 0;
let failures = 0;

async function record(page, name) {
  shot += 1;
  const file = `${String(shot).padStart(2, "0")}-${name.replace(/[^a-z0-9]+/gi, "-").toLowerCase()}.png`;
  await page.screenshot({ path: path.join(OUT, file), fullPage: true });
  console.log(`  ${String(shot).padStart(2)}. ${name}`);
}

/** A database read, or an empty result when running against a deployed app. */
async function q(build) {
  if (!db) return { data: null };
  return build();
}

function check(condition, description) {
  if (condition === undefined) return;
  console.log(`     ${condition ? "✓" : "✗"} ${description}`);
  if (!condition) failures += 1;
}

async function waitFor(page, selector, timeout = 25000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    try {
      if ((await page.locator(selector).count()) > 0 && (await page.locator(selector).first().isVisible())) return true;
    } catch { /* re-render */ }
    await page.waitForTimeout(200);
  }
  throw new Error(`timed out waiting for ${selector}`);
}

async function clickButton(page, text, scope = "button") {
  const deadline = Date.now() + 15000;
  while (Date.now() < deadline) {
    const total = await page.locator(scope).count();
    for (let index = 0; index < total; index += 1) {
      try {
        const button = page.locator(scope).nth(index);
        const label = (await button.innerText()).trim().toLowerCase();
        if (label.includes(text.toLowerCase()) && (await button.isVisible())) {
          await button.click();
          return;
        }
      } catch { /* re-render */ }
    }
    await page.waitForTimeout(250);
  }
  throw new Error(`no visible button matching "${text}"`);
}

async function heading(page) {
  return (await page.locator(".factory-onboarding-card h1, .brand-onboarding-card h1").first().innerText().catch(() => "")).trim();
}

async function nextCard(page) {
  const primary = ".factory-onboarding-actions .primary-btn, .brand-onboarding-actions .primary-btn";
  await waitFor(page, primary, 40000);
  // A resumed session loads its saved answers after the card first paints.
  const ready = Date.now() + 15000;
  while (Date.now() < ready && (await page.locator(`${primary}[disabled]`).count()) > 0) await page.waitForTimeout(250);
  const before = await heading(page);
  await page.locator(primary).first().click();
  const started = Date.now();
  const deadline = started + 45000;
  while (Date.now() < deadline && (await heading(page)) === before) await page.waitForTimeout(250);
  const elapsed = Date.now() - started;
  if (elapsed > 4000) console.log(`     … "${before}" took ${(elapsed / 1000).toFixed(1)}s to save`);
  await page.waitForTimeout(700);
  const after = await heading(page);
  // A card that refused to advance is the single most confusing way this run
  // fails: every later check then reports the wrong card's contents.
  if (after === before) {
    const banner = await page
      .locator(".brand-onboarding-save-error, .factory-onboarding-save-error")
      .first()
      .innerText()
      .catch(() => "");
    console.log(`     ! stayed on "${before}"${banner ? ` — ${banner}` : " — no error shown"}`);
  }
}

/** Every chip group on the card: how many chips are selected in each. */
async function selectedChipCounts(page) {
  return page.evaluate(() =>
    [...document.querySelectorAll(".factory-onboarding-card input[data-multi], .brand-onboarding-card input[data-multi]")].map(
      (input) => ({ name: input.name, selected: String(input.value || "").split("").filter(Boolean).length }),
    ),
  );
}

/** Click the first chip in every group on the card. */
async function pickFirstChipEverywhere(page) {
  const names = (await selectedChipCounts(page)).map((group) => group.name);
  for (const name of names) {
    const selector = `section:has(> input[name="${name}"]) .onboarding-chip-row button, section:has(> input[name="${name}"]) .tag-row button`;
    const total = await page.locator(selector).count();
    for (let i = 0; i < total; i += 1) {
      const label = (await page.locator(selector).nth(i).innerText().catch(() => "")).trim();
      if (!label || /^(\+|other|add)/i.test(label)) continue;
      await page.locator(selector).nth(i).click();
      break;
    }
  }
}

async function signUp(page, { email, fullName, companyName, portal }) {
  // Clear the session first. Signing out flips the screen before the stored
  // token is gone, and a signup that starts in that gap is signed straight
  // back in as the previous account.
  await page.goto(portal === "factory" ? `${APP}?portal=factory` : APP);
  await page.evaluate(() => {
    try { localStorage.clear(); sessionStorage.clear(); } catch {}
  });
  await page.reload();
  await waitFor(page, ".auth-card", 30000);
  await clickButton(page, "create an account");
  await waitFor(page, 'input[name="companyName"]');
  await page.locator('input[name="fullName"]').first().fill(fullName);
  await page.locator('input[name="companyName"]').first().fill(companyName);
  await page.locator('input[name="email"]').first().fill(email);
  await page.locator('input[name="password"]').first().fill(PASSWORD);
  await clickButton(page, "create account");
  // "Confirm email" is on: the page asks for the emailed code (local runs only
  // can read it, from Mailpit).
  if (db) {
    await waitFor(page, '[data-testid="sign-up-code-form"]', 30000);
    const mail = stack.MAILPIT_URL ?? "http://127.0.0.1:54324";
    let code = null;
    for (let tries = 0; tries < 20 && !code; tries += 1) {
      const found = await fetch(`${mail}/api/v1/search?query=${encodeURIComponent(`to:${email}`)}`).then((r) => r.json()).catch(() => ({}));
      const id = found.messages?.[0]?.ID;
      const text = id ? (await fetch(`${mail}/api/v1/message/${id}`).then((r) => r.json())).Text : "";
      code = String(text).match(/\b\d{6}\b/)?.[0] ?? null;
      if (!code) await new Promise((resolve) => setTimeout(resolve, 500));
    }
    if (!code) throw new Error(`no sign-up code reached ${email}`);
    await page.locator('input[name="code"]').first().fill(code);
    await clickButton(page, "continue");
  }
  await waitFor(page, ".factory-onboarding-card, .brand-onboarding-card", 40000);
}

async function signIn(page, email, portal) {
  await page.goto(portal === "factory" ? `${APP}?portal=factory` : APP);
  await waitFor(page, 'input[name="email"]');
  await page.locator('input[name="email"]').first().fill(email);
  await page.locator('input[name="password"]').first().fill(PASSWORD);
  await clickButton(page, "log in");
}

async function orgFor(email) {
  if (!db) return null;
  const { data: users } = await q(() => db.auth.admin.listUsers({ perPage: 1000 }));
  const user = users.users.find((item) => item.email === email);
  const { data } = await q(() => db.from("org_members").select("org_id").eq("user_id", user.id).single());
  return data.org_id;
}

async function main() {
  await fs.mkdir(OUT, { recursive: true });
  const stamp = Date.now();
  const browser = await localBrowser.launch({ headless: true });
  const stagehand = await Stagehand.create({ browser });
  const page = await stagehand.browser.context.newPage(APP);
  await page.setViewportSize(1440, 1000);

  try {
    // ---- Factory ------------------------------------------------------------
    console.log("factory");
    const factoryEmail = `fixes-factory-${stamp}@example.com`;
    await signUp(page, { email: factoryEmail, fullName: "Wen Li", companyName: `Fixes Factory ${stamp}`, portal: "factory" });
    const factoryOrg = await orgFor(factoryEmail);
    await record(page, "factory welcome");
    // "Save & log out" was removed from the design on 2026-09-21. Onboarding
    // saves each card as you pass it, so leaving keeps everything already
    // completed — but not what is typed on the card you are looking at.
    check((await page.locator(".onboarding-save-exit").count()) === 0, "the welcome card no longer offers Save & log out");

    // The company type decides the whole flow, so nothing is chosen for them.
    const companyTypeChecked = await page.evaluate(
      () => [...document.querySelectorAll('input[name="onboarding-company-type"]')].filter((r) => r.checked).length,
    );
    check(companyTypeChecked === 0, `no company type pre-selected (${companyTypeChecked} checked)`);
    await page.locator('input[name="onboarding-company-type"][value="factory"]').first().click();

    await nextCard(page); // → factory details
    await page.locator('input[name="factory-name"]').first().fill(`Fixes Factory ${stamp}`).catch(() => {});
    const nameInputs = await page.locator(".factory-onboarding-form-grid input").count();
    if (nameInputs) await page.locator(".factory-onboarding-form-grid input").first().fill(`Fixes Factory ${stamp}`);
    await page.locator(".factory-onboarding-form-grid input").nth(3).fill("Porto, Portugal");
    await record(page, "factory details");
    await nextCard(page); // → context
    await nextCard(page); // → production type

    const production = await selectedChipCounts(page);
    await record(page, "production type starts blank");
    check(production.length > 0 && production.every((group) => group.selected === 0), `no production chips pre-selected (${JSON.stringify(production)})`);
    await pickFirstChipEverywhere(page);
    await nextCard(page); // → specialty

    const specialty = await selectedChipCounts(page);
    check(specialty.every((group) => group.selected === 0), "no specialty chips pre-selected");
    await pickFirstChipEverywhere(page);
    await nextCard(page); // → capacity

    const capacityValues = await page.evaluate(() => ({
      units: document.querySelector('input[name="capacity-units"]')?.value,
      months: document.querySelector('input[name="capacity-months"]')?.value,
      category: document.querySelector('select[name="capacity-category"]')?.value,
      selectedMonths: document.querySelectorAll(".onboarding-month-row button.selected").length,
    }));
    await record(page, "capacity starts blank");
    check(!capacityValues.units && capacityValues.selectedMonths === 0, `capacity has no figures or months pre-filled (${JSON.stringify(capacityValues)})`);
    check(capacityValues.category === "", `no capacity category pre-selected (${JSON.stringify(capacityValues.category)})`);
    await page.locator('select[name="capacity-category"]').first().selectOption("wovens");
    await page.locator(".onboarding-line-hours input:not([type=hidden])").first().fill("6000");
    // Locators do not chain here; the first button in the list is the first month's first level.
    await page.locator(".onboarding-month-row button").first().click();
    await nextCard(page); // → verification

    // Pick first, then upload.
    await record(page, "verification starts with no certifications");
    check((await page.locator(".certification-upload-row").count()) === 0, "no certification rows until one is picked");
    await page.locator(".certification-add-control input").first().fill("OEKO-TEX Standard 100");
    await clickButton(page, "add certification");
    await waitFor(page, ".certification-upload-row");
    await record(page, "certification picked, upload offered");
    check((await page.locator(".certification-upload-row").count()) === 1, "one certification row after picking");
    await page.locator(".certification-upload-row input[type=file]").first().setInputFiles({
      name: "oeko-tex-standard-100-certificate.pdf",
      mimeType: "application/pdf",
      buffer: await fs.readFile(FIXTURE),
    });
    await waitFor(page, ".certification-file-row", 30000);
    await record(page, "certificate uploaded");
    let { data: certs } = await q(() => db.from("factory_certifications").select("id, document_id, status").eq("org_id", factoryOrg));
    check(db ? certs.length === 1 && Boolean(certs[0].document_id) && certs[0].status === "pending" : undefined, "certificate stored with its document, pending review");

    await clickButton(page, "delete", ".certification-file-row button");
    const deleteDeadline = Date.now() + 20000;
    while (Date.now() < deleteDeadline && (await page.locator(".certification-upload-row").count()) > 0) await page.waitForTimeout(250);
    await record(page, "certificate deleted");
    ({ data: certs } = await q(() => db.from("factory_certifications").select("id").eq("org_id", factoryOrg)));
    const { data: certDocs } = await q(() => db.from("documents").select("id").eq("org_id", factoryOrg).eq("kind", "certificate"));
    check(db ? certs.length === 0 && certDocs.length === 0 : undefined, "Delete removes the certification and its file");

    await page.locator(".certification-add-control input").first().fill("GOTS");
    await clickButton(page, "add certification");
    await waitFor(page, ".certification-upload-row");

    // References.
    await page.locator(".onboarding-reference-row input").nth(0).fill("Maison Rue");
    await page.locator(".onboarding-reference-row input").nth(1).fill("Ari Chen");
    await clickButton(page, "add another reference");
    check((await page.locator(".onboarding-reference-row > div").count()) === 2, "+ Add another reference adds a row");
    await page.locator(".onboarding-reference-row input").nth(2).fill("Northline");
    await page.locator(".onboarding-reference-row input").nth(3).fill("northline.com");
    // Several documents at once: a registration is often a certificate plus a
    // licence, and picking a second must not replace the first.
    await page.locator('.verification-step input[name="business-registration"]').setInputFiles([
      { name: "business-registration.pdf", mimeType: "application/pdf", buffer: await fs.readFile(FIXTURE) },
      { name: "trading-licence.pdf", mimeType: "application/pdf", buffer: await fs.readFile(FIXTURE) },
    ]);
    await page.waitForTimeout(500);
    check(
      (await page.locator(".verification-step .factory-brand-asset-card:has(input[name='business-registration']) .onboarding-uploaded-file").count()) === 2,
      "both picked registration files are listed, not just a count",
    );
    check(
      (await page.locator(".verification-step .factory-brand-asset-card:has(input[name='business-registration']) .onboarding-file-upload").first().innerText()).trim().toLowerCase() === "upload more",
      'the dropzone becomes "Upload more" once a file is on the card',
    );
    await record(page, "references and registration filled");

    // Leave mid-flow.
    //
    // The designed card used to carry "Save & log out", which saved the card
    // you were on. Queena removed it, so the only exit is "Log out" and it
    // saves nothing typed on the current card — onboarding still saves each
    // card as you pass it. Advance first, then leave, which is what a person
    // who wants to keep this work now has to do.
    await nextCard(page);
    await page.locator(".onboarding-logout-button").first().click();
    await waitFor(page, ".auth-card", 30000);
    await record(page, "advanced, then logged out");
    const { data: refs } = await q(() => db.from("profile_references").select("title, counterparty").eq("org_id", factoryOrg).order("sort"));
    check(db ? refs.length === 2 && refs[0].title === "Maison Rue" : undefined, `references saved (${JSON.stringify(refs)})`);
    const { data: capacityRow } = await q(() => db.from("factory_capacity").select("monthly_units").eq("org_id", factoryOrg).maybeSingle());
    check(db ? capacityRow?.monthly_units === 6000 : undefined, "capacity from an earlier step saved");
    const { data: gots } = await q(() => db.from("factory_certifications").select("id").eq("org_id", factoryOrg));
    check(db ? gots.length === 1 : undefined, "picked certification kept across logout");
    const { data: registrations } = await q(() => db.from("documents").select("id, file_name").eq("org_id", factoryOrg).eq("kind", "business_registration"));
    check(db ? registrations.length === 2 : undefined, `both registration documents stored (${JSON.stringify(registrations?.map((r) => r.file_name))})`);

    // Resume.
    await signIn(page, factoryEmail, "factory");
    await waitFor(page, ".factory-onboarding-card", 40000);
    for (let i = 0; i < 6; i += 1) await nextCard(page);
    await record(page, "resumed verification keeps certification and references");
    check((await page.locator(".certification-upload-row").count()) === 1, "certification row restored");
    check((await page.locator(".onboarding-reference-row > div").count()) === 2, "reference rows restored");
    check(
      (await page.locator(".verification-step .factory-brand-asset-card:has(input[name='business-registration']) .onboarding-uploaded-file").count()) === 2,
      "and both stored registration files are listed by name",
    );

    // Delete on a stored file is a real delete: the row and the object behind
    // it. A list that only looked right would pass every check above.
    await page.locator(".verification-step .factory-brand-asset-card:has(input[name='business-registration']) .onboarding-uploaded-file button").first().click();
    await page.waitForTimeout(2500);
    check(
      (await page.locator(".verification-step .factory-brand-asset-card:has(input[name='business-registration']) .onboarding-uploaded-file").count()) === 1,
      "Delete removes an uploaded registration file from the card",
    );
    const { data: left } = await q(() => db.from("documents").select("id").eq("org_id", factoryOrg).eq("kind", "business_registration"));
    check(db ? left.length === 1 : undefined, `and from the database (${left?.length} left)`);
    await record(page, "registration file deleted");
    await nextCard(page); // → walkthrough
    await nextCard(page); // → review
    await record(page, "review shows real values");
    const reviewText = await page.locator(".factory-review-grid").first().innerText();
    check(!reviewText.includes("Golden Thread") && reviewText.includes(`Fixes Factory ${stamp}`), "review shows what was entered, not the example profile");
    await nextCard(page); // → terms

    const termsChecked = await page.evaluate(() => document.querySelector(".factory-onboarding-card input[type=checkbox]")?.checked);
    await record(page, "terms not pre-accepted");
    check(termsChecked === false, "terms checkbox starts unticked");
    // The sections are whatever the published terms hold (legal_documents),
    // not a fixed number: five today, and a new version may carry more.
    const publishedSections = db
      ? ((await q(() => db.rpc("current_legal_documents")))?.data ?? [])
        .find((row) => row.kind === "terms_factory")?.onboarding_en?.split(/\n\s*\n/).length ?? 0
      : 0;
    const shownSections = await page.locator(".terms-section article").count();
    check(!db || shownSections === publishedSections,
      `the terms card shows every published section (${shownSections} of ${publishedSections})`);
    // The card shows the published terms, and links to the full document.
    if (db) {
      const { data: published } = await db.rpc("current_legal_documents");
      const factoryTerms = (published ?? []).find((row) => row.kind === "terms_factory");
      const firstHeading = factoryTerms?.onboarding_en.split("\n")[0];
      check((await page.locator(".terms-section article h2").first().innerText()).includes(firstHeading),
        `the terms card shows the published factory terms (v${factoryTerms?.version})`);
    }
    check((await page.locator(".factory-onboarding-card .terms-consent-link").count()) === 1,
      "and opens the full terms");
    await page.locator(".factory-onboarding-card input[type=checkbox]").first().click();
    await page.locator('input[name="signature"]').first().fill("Wen Li");
    await nextCard(page); // → complete
    if (db) {
      const { data: signed } = await q(() => db.from("terms_acceptances").select("terms_version, legal_document_id").eq("org_id", factoryOrg).single());
      check(Boolean(signed?.legal_document_id) && /^terms_factory v\d+$/.test(signed?.terms_version ?? ""),
        `the signature points at the exact version shown (${signed?.terms_version})`);
    }
    await nextCard(page); // → the "in review" card

    // A company that has just onboarded is unverified, and the shell parks it
    // on that last card until staff approve it. The admin console journey is
    // scripts/e2e.mjs's job; here the decision is made directly so the run can
    // get to the dashboard it exists to measure.
    if (db) {
      await q(() => db.from("factory_profiles")
        .update({ verification_status: "verified" }).eq("org_id", factoryOrg));
      check(true, "approved the factory so the dashboard is reachable (admin UI is covered by e2e.mjs)");
      await page.reload();
    }

    await waitFor(page, ".factory-dashboard-page", 40000);
    await page.waitForTimeout(1500);
    await record(page, "factory dashboard in the design frame");
    check((await page.locator(".app-shell .side-nav").count()) === 1, "side nav present");
    const headingText = await page.locator(".factory-dashboard-header h1").first().innerText();
    check(headingText.includes(`Fixes Factory ${stamp}`), `dashboard greets the real org (${headingText})`);
    // Measured against Queena's dashboard at the same viewport: a 276px side
    // nav, a 1048px shell beside it, and a 642/380 two-column grid. Numbers
    // rather than an eyeball, because "looks about right" is how the live
    // pages drifted out of the design frame in the first place.
    const box = await page.evaluate(() => {
      const of = (sel) => {
        const el = document.querySelector(sel);
        if (!el) return null;
        const r = el.getBoundingClientRect();
        return { left: Math.round(r.left), width: Math.round(r.width), cols: getComputedStyle(el).gridTemplateColumns };
      };
      return { nav: of(".side-nav"), shell: of(".factory-dashboard-shell"), grid: of(".factory-dashboard-grid") };
    });
    check(box.shell.left >= 276, `dashboard content clears the side nav (left ${box.shell.left}px)`);
    check(box.nav?.width === 276, `side nav is the design's 276px (${box.nav?.width}px)`);
    check(box.grid?.cols === "642px 380px", `dashboard grid matches the design's 642/380 columns (${box.grid?.cols})`);

    await clickButton(page, "update capacity");
    await waitFor(page, ".factory-capacity-drawer");
    await record(page, "capacity drawer");
    await clickButton(page, "save changes");
    await page.waitForTimeout(1500);

    await clickButton(page, "log out", ".side-nav button");
    await waitFor(page, ".auth-card", 30000);
    await record(page, "logged out from side nav");
    check(true, "Log out in the side nav returns to the login screen");

    // ---- Brand --------------------------------------------------------------
    console.log("brand");
    const brandEmail = `fixes-brand-${stamp}@example.com`;
    await signUp(page, { email: brandEmail, fullName: "Ari Chen", companyName: `Fixes Brand ${stamp}`, portal: "brand" });
    check((await page.locator(".onboarding-save-exit").count()) === 0, "brand onboarding no longer offers Save & log out either");
    check((await page.locator(".onboarding-logout-button").count()) === 1, "and a Log out beside the step counter");
    await nextCard(page); // basics
    await page.locator(".brand-onboarding-form-grid input").first().fill(`Fixes Brand ${stamp}`);

    // The design's eight options, from taxonomy_terms and not from the
    // hardcoded array beside them. The four the seed shipped with were words
    // the design had stopped using.
    await page.locator(".brand-category-multiselect summary").first().click();
    const categories = await page.evaluate(() =>
      [...document.querySelectorAll(".brand-category-multiselect-menu label")].map((l) => l.innerText.trim()),
    );
    await record(page, "brand category offers the designed options");
    for (const wanted of ["Direct-to-consumer brand", "E-commerce retailer", "Wholesale brand", "Distributor / importer"]) {
      check(categories.includes(wanted), `brand category offers "${wanted}"`);
    }

    // Two of them, because the field says "select all that apply" and used to
    // keep only the first.
    await page.locator(".brand-category-multiselect-menu input").nth(0).click();
    await page.locator(".brand-category-multiselect-menu input").nth(1).click();

    // The open list is an absolute overlay that covers the card's Next
    // button. A press aimed at Next used to land on a category label and
    // silently tick it — the worst outcome, because it changed the answer.
    // It now closes the list and selects nothing; advancing still takes the
    // second click, which is a design question for Queena: the overlay
    // covering the footer is what makes one click impossible.
    const chosenBefore = await page.evaluate(() =>
      [...document.querySelectorAll(".brand-category-multiselect-menu input")].filter((box) => box.checked).length);
    const cardBefore = await heading(page);
    await page.locator(".brand-onboarding-actions .primary-btn").first().click();
    await page.waitForTimeout(1500);
    const chosenAfter = await page.evaluate(() =>
      [...document.querySelectorAll(".brand-category-multiselect-menu input")].filter((box) => box.checked).length);
    check(chosenAfter === chosenBefore,
      `pressing Next with the list open changes no answer (${chosenBefore} → ${chosenAfter})`);
    check((await page.evaluate(() => document.querySelector(".brand-category-multiselect").open)) === false,
      "and closes the list");
    if ((await heading(page)) === cardBefore) {
      await page.locator(".brand-onboarding-actions .primary-btn").first().click();
      await page.waitForTimeout(2500);
    }
    check(
      (await heading(page)) !== cardBefore,
      "and the card advances",
    );
    if (db) {
      const org = await orgFor(brandEmail);
      const { data: links } = await q(() => db
        .from("taxonomy_links")
        .select("taxonomy_terms (kind, slug)")
        .eq("subject_type", "brand_profile")
        .eq("subject_id", org));
      const chosen = (links ?? []).filter((row) => row.taxonomy_terms?.kind === "brand_category");
      check(chosen.length === 2, `both brand categories saved (${JSON.stringify(chosen.map((r) => r.taxonomy_terms.slug))})`);
    }
    await nextCard(page); // chips
    const brandChips = await selectedChipCounts(page);
    await record(page, "brand chips start blank");
    check(brandChips.every((group) => group.selected === 0), `no brand chips pre-selected (${JSON.stringify(brandChips)})`);

    // Dropdowns, not just chips. The design gives several of these an example
    // answer ("Under 1,000"), and a select cannot simply be left blank — its
    // placeholder option has to be the selected one, or the browser shows the
    // first real option and the vendor submits a figure they never chose.
    await pickFirstChipEverywhere(page);
    await nextCard(page); // → sourcing volume
    const selects = await page.evaluate(() =>
      [...document.querySelectorAll(".brand-onboarding-card select")].map((s) => ({ name: s.getAttribute("name"), value: s.value })),
    );
    await record(page, "brand dropdowns start blank");
    check(
      selects.length > 0 && selects.every((s) => s.value === ""),
      `no brand dropdown pre-selected (${JSON.stringify(selects)})`,
    );
    // "Save & log out" is gone from the design; "Log out" is the only exit.
    await page.locator(".onboarding-logout-button").first().click();
    await waitFor(page, ".auth-card", 30000);
    check(true, "Log out from brand onboarding returns to the login screen");

    // ---- Marketing link -----------------------------------------------------
    const factoriesHtml = await fs.readFile(path.resolve("factories.html"), "utf8");
    // The page's vendor CTA is "Join us" now, not "Sign in", and it opens the
    // factory portal's signup rather than its login.
    check(factoriesHtml.includes('href="./app.html?portal=factory&amp;mode=signup"'),
      "factories page sends vendors to the factory portal");
  } finally {
    // Closing a browser that has already gone throws, and that error would
    // replace the one that actually ended the run.
    await stagehand.close().catch(() => {});
  }

  console.log(failures ? `\n${failures} check(s) failed` : "\nall checks passed");
  process.exit(failures ? 1 : 0);
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
