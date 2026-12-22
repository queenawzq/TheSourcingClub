/**
 * A stranger signs up with somebody's address and never confirms it. When the
 * owner first proves the address, whichever way they do it, the stranger's
 * password must stop working. Runs the real page in a browser against the local
 * stack (`supabase start`, `npm run dev`, "Confirm email" on).
 *
 *   npm run check:unproven-signup
 */
import { execFileSync } from "node:child_process";
import { createClient } from "@supabase/supabase-js";
import { Stagehand, localBrowser } from "@browserbasehq/stagehand";

const APP = process.env.E2E_URL ?? "http://127.0.0.1:5173/app.html";
const stack = JSON.parse(execFileSync("supabase", ["status", "-o", "json"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }));
const MAIL = stack.MAILPIT_URL ?? "http://127.0.0.1:54324";
const visitor = () => createClient(stack.API_URL, stack.PUBLISHABLE_KEY ?? stack.ANON_KEY, { auth: { persistSession: false } });
const admin = createClient(stack.API_URL, stack.SECRET_KEY ?? stack.SERVICE_ROLE_KEY, { auth: { persistSession: false } });
const STRANGER = "stranger pass 1";
const OWNER = "owner's own pass 2";
const stamp = Date.now();
let failures = 0;
const check = (ok, label) => { console.log(`  ${ok ? "✓" : "✗"} ${label}`); if (!ok) failures += 1; };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function newestMail(email, count) {
  for (let tries = 0; tries < 40; tries += 1) {
    const found = await (await fetch(`${MAIL}/api/v1/search?query=${encodeURIComponent(`to:${email}`)}`)).json();
    if ((found.messages ?? []).length >= count) return (await fetch(`${MAIL}/api/v1/message/${found.messages[0].ID}`)).json();
    await sleep(250);
  }
  throw new Error(`mail ${count} never reached ${email}`);
}
const logsIn = async (email, password) => !(await visitor().auth.signInWithPassword({ email, password })).error;

const browser = await localBrowser.launch({ headless: true });
const stagehand = await Stagehand.create({ browser });
const page = await stagehand.browser.context.newPage(APP);
const until = async (label, test, ms = 20000) => {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(200)) if (await page.evaluate(test).catch(() => false)) return;
  throw new Error(`timed out: ${label}. On screen: ${(await page.evaluate(() => document.body.innerText).catch(() => "")).slice(0, 200)}`);
};
const press = (words) => page.evaluate((text) => [...document.querySelectorAll("button")].find((b) => b.innerText.trim().toLowerCase() === text)?.click(), words);
const fresh = async (address) => {
  await page.goto(APP);
  await page.evaluate(() => { localStorage.clear(); sessionStorage.clear(); });
  await page.goto(address);
};

try {
  const addresses = Object.fromEntries(["form", "code", "reset", "team"].map((way) => [way, `unproven-${way}-${stamp}@example.com`]));
  for (const email of Object.values(addresses)) {
    const { data } = await visitor().auth.signUp({ email, password: STRANGER, options: { data: { full_name: "A Stranger", company_name: `Stranger Co ${stamp}`, account_type: "brand" } } });
    if (data?.session) throw new Error('"Confirm email" is off on this stack');
  }
  await sleep(10500); // one email per address every 10 s

  console.log("the owner fills in the sign-up form");
  await fresh(`${APP}?mode=signup`);
  await until("the sign-up form", () => Boolean(document.querySelector('[name="companyName"]')));
  await page.locator('[name="fullName"]').fill("The Owner");
  await page.locator('[name="companyName"]').fill(`Owner Co ${stamp}`);
  await page.locator('[name="email"]').fill(addresses.form);
  await page.locator('[name="password"]').fill(OWNER);
  await press("create account");
  await until("the code screen", () => Boolean(document.querySelector('[data-testid="sign-up-code-form"]')));
  await page.locator('[name="code"]').fill((await newestMail(addresses.form, 2)).Text.match(/\b\d{6}\b/)[0]);
  await press("verify and continue");
  await until("onboarding", () => Boolean(document.querySelector(".brand-onboarding-card")));
  check(!(await logsIn(addresses.form, STRANGER)), "the stranger's password no longer works");
  check(await logsIn(addresses.form, OWNER), "the owner's does");

  console.log("the owner asks for a sign-in code");
  await fresh(`${APP}?mode=login`);
  await until("the log-in form", () => Boolean(document.querySelector('[name="email"]')));
  await page.locator('[name="email"]').fill(addresses.code);
  await page.evaluate(() => [...document.querySelectorAll("button")].find((b) => /code/i.test(b.innerText))?.click());
  await until("the code screen", () => Boolean(document.querySelector('[name="code"]')));
  await page.locator('[name="code"]').fill((await newestMail(addresses.code, 2)).Text.match(/\b\d{6}\b/)[0]);
  await press("log in");
  await until("Choose a new password", () => /choose a new password/i.test(document.body.innerText));
  check(!(await logsIn(addresses.code, STRANGER)), "the stranger's password no longer works, before a new one is even chosen");
  await page.locator('input[type="password"]').fill(OWNER);
  await press("save password");
  await until("the company question", () => /which side are you on/i.test(document.body.innerText));
  check(await page.evaluate(() => document.querySelector(".gate-card input")?.value === ""), "and the stranger's company is not created or offered");
  check(await logsIn(addresses.code, OWNER), "the owner's new password works");

  console.log("the owner uses a reset link");
  await visitor().auth.resetPasswordForEmail(addresses.reset, { redirectTo: `${APP}?reset=1` });
  const link = (await newestMail(addresses.reset, 2)).HTML.match(/href="([^"]+token_hash[^"]+)"/)[1].replaceAll("&amp;", "&");
  await fresh(link);
  await until("Choose a new password", () => /choose a new password/i.test(document.body.innerText));
  check(!(await logsIn(addresses.reset, STRANGER)), "the stranger's password no longer works, before a new one is even chosen");

  console.log("the owner opens a team invitation");
  const boss = `unproven-boss-${stamp}@example.com`;
  await admin.auth.admin.createUser({ email: boss, password: OWNER, email_confirm: true });
  const inviter = visitor();
  await inviter.auth.signInWithPassword({ email: boss, password: OWNER });
  const { data: org, error: orgError } = await inviter.rpc("create_org", { org_name: `Inviting Co ${stamp}`, org_kind: "brand" });
  if (orgError) throw orgError;
  const { data: invite, error: inviteError } = await inviter.from("org_invitations")
    .insert({ org_id: org?.id ?? org, email: addresses.team, title: "Buyer", invited_name: "The Owner" }).select("id").single();
  if (inviteError) throw inviteError;
  await fresh(`${APP}?invite=${invite.id}`);
  await until("the log-in form", () => Boolean(document.querySelector('[name="password"]')));
  await page.evaluate(() => [...document.querySelectorAll("button")].find((b) => /code/i.test(b.innerText))?.click());
  await until("the code screen", () => Boolean(document.querySelector('[name="code"]')));
  await page.locator('[name="code"]').fill((await newestMail(addresses.team, 2)).Text.match(/\b\d{6}\b/)[0]);
  await press("log in");
  await until("Choose a new password", () => /choose a new password/i.test(document.body.innerText));
  check(!(await logsIn(addresses.team, STRANGER)), "the stranger's password no longer works");
  await page.locator('input[type="password"]').fill(OWNER);
  await press("save password");
  await until("Join", () => [...document.querySelectorAll("button")].some((b) => /^join/i.test(b.innerText.trim())));
  await page.evaluate(() => [...document.querySelectorAll("button")].find((b) => /^join/i.test(b.innerText.trim())).click());
  await until("the team's onboarding", () => Boolean(document.querySelector(".brand-onboarding-card")));
  const { data: members } = await inviter.from("org_members").select("user_id").eq("org_id", org?.id ?? org);
  check(members?.length === 2, "they join the team, with one code and their own password");

  console.log("someone confirmed long ago is left alone");
  const known = `unproven-known-${stamp}@example.com`;
  await admin.auth.admin.createUser({ email: known, password: OWNER, email_confirm: true });
  await sleep(11000); // confirmed at another moment than this sign-in
  await fresh(`${APP}?mode=login`);
  await until("the log-in form", () => Boolean(document.querySelector('[name="email"]')));
  await page.locator('[name="email"]').fill(known);
  await page.evaluate(() => [...document.querySelectorAll("button")].find((b) => /code/i.test(b.innerText))?.click());
  await until("the code screen", () => Boolean(document.querySelector('[name="code"]')));
  await page.locator('[name="code"]').fill((await newestMail(known, 1)).Text.match(/\b\d{6}\b/)[0]);
  await press("log in");
  await until("the company question", () => /which side are you on/i.test(document.body.innerText));
  check(await logsIn(known, OWNER), "a sign-in code signs them in and keeps their password");
} catch (failure) {
  failures += 1;
  console.error(`  ✗ ${failure.message}`);
} finally {
  await stagehand.close().catch(() => {});
}
if (failures) { console.error(`check:unproven-signup failed: ${failures}`); process.exit(1); }
console.log("check:unproven-signup passed");
process.exit(0);
