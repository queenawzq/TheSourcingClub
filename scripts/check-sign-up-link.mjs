/**
 * The button in the sign-up email. Runs the real page in two separate browsers
 * against the local stack (`supabase start`, `npm run dev`, "Confirm email" on).
 *
 *   npm run check:sign-up-link
 */
import { execFileSync } from "node:child_process";
import { createClient } from "@supabase/supabase-js";
import { Stagehand, localBrowser } from "@browserbasehq/stagehand";

const APP = process.env.E2E_URL ?? "http://127.0.0.1:5173/app.html";
const stack = JSON.parse(execFileSync("supabase", ["status", "-o", "json"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }));
const MAIL = stack.MAILPIT_URL ?? "http://127.0.0.1:54324";
const visitor = () => createClient(stack.API_URL, stack.PUBLISHABLE_KEY ?? stack.ANON_KEY, { auth: { persistSession: false } });
const admin = createClient(stack.API_URL, stack.SECRET_KEY ?? stack.SERVICE_ROLE_KEY, { auth: { persistSession: false } });
const PASSWORD = "my own pass 1";
const OTHER = "another pass 2";
const stamp = Date.now();
let failures = 0;
const check = (ok, label) => { console.log(`  ${ok ? "✓" : "✗"} ${label}`); if (!ok) failures += 1; };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function newestMail(email, count = 1) {
  for (let tries = 0; tries < 60; tries += 1) {
    const found = await (await fetch(`${MAIL}/api/v1/search?query=${encodeURIComponent(`to:${email}`)}`)).json();
    if ((found.messages ?? []).length >= count) return (await fetch(`${MAIL}/api/v1/message/${found.messages[0].ID}`)).json();
    await sleep(250);
  }
  throw new Error(`mail ${count} never reached ${email}`);
}
const linkIn = (mail) => mail.HTML.match(/href="([^"]+token_hash[^"]+)"/)[1].replaceAll("&amp;", "&");
const codeIn = (mail) => mail.Text.match(/\b\d{6}\b/)[0];
const logsIn = async (email, password) => !(await visitor().auth.signInWithPassword({ email, password })).error;
const person = async (email) => (await admin.from("user_profiles").select("id").eq("email", email).maybeSingle()).data
  ?? (await admin.auth.admin.listUsers({ perPage: 1000 })).data.users.find((user) => user.email === email);
const companies = async (email) => (await admin.from("org_members").select("org_id, orgs(name)").eq("user_id", (await person(email)).id)).data;

async function openBrowser() {
  const stagehand = await Stagehand.create({ browser: await localBrowser.launch({ headless: true }) });
  return { close: () => stagehand.close().catch(() => {}), tab: (address) => stagehand.browser.context.newPage(address) };
}
const until = async (page, label, test, ms = 20000) => {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(200)) if (await page.evaluate(test).catch(() => false)) return;
  throw new Error(`timed out: ${label}. On screen: ${(await page.evaluate(() => document.body.innerText).catch(() => "")).slice(0, 300)}`);
};
const press = (page, words) => page.evaluate((text) => [...document.querySelectorAll("button")].find((b) => b.innerText.trim().toLowerCase() === text)?.click(), words);
const linkCard = () => Boolean(document.querySelector('[data-testid="confirm-email-link"] button'));
const cardText = (page) => page.evaluate(() => document.querySelector('[data-testid="confirm-email-link"]').innerText);
const pressCard = (page) => page.evaluate(() => document.querySelector('[data-testid="confirm-email-link"] button').click());
const codeScreen = () => Boolean(document.querySelector('[data-testid="sign-up-code-form"]'));
const newPassword = () => !document.querySelector('[data-testid="confirm-email-link"]') && Boolean(document.querySelector('input[type="password"]')) && /choose a new password/i.test(document.body.innerText);
const fresh = async (page, address) => {
  await page.goto(APP);
  await page.evaluate(() => { localStorage.clear(); sessionStorage.clear(); });
  await page.goto(address);
};
async function signUp(page, email, company, address = `${APP}?mode=signup`) {
  await fresh(page, address);
  await until(page, "the sign-up form", () => Boolean(document.querySelector('[name="password"]') && document.querySelector('[name="fullName"]')));
  await page.locator('[name="fullName"]').fill("Link Person");
  if (company) await page.locator('[name="companyName"]').fill(company);
  if (await page.evaluate(() => !document.querySelector('[name="email"]').readOnly)) await page.locator('[name="email"]').fill(email);
  await page.locator('[name="password"]').fill(PASSWORD);
  await page.evaluate(() => document.querySelector('[name="password"]').closest("form").querySelector('button[type="submit"], .primary-btn').click());
  await until(page, "the code screen", codeScreen);
}

const mine = await openBrowser();
const other = await openBrowser();
const address = (way) => `link-${way}-${stamp}@example.com`;

const sameBrowser = async () => {
  const email = address("same");
  const waiting = await mine.tab(APP);
  await signUp(waiting, email, `Link Co ${stamp}`);
  const mail = await newestMail(email);
  const link = linkIn(mail);
  check(link.startsWith(`${APP}#token_hash=`), "the button opens our own page");
  // A scanner that even runs the page's script, in a browser of its own.
  const scanner = await other.tab(link);
  await until(scanner, "the confirm page", linkCard);
  check(!(await logsIn(email, PASSWORD)), "opening the link, as a mail scanner does, confirms nothing");
  check(/another browser/i.test(await cardText(scanner)), "elsewhere, the page says to use the code where they signed up");
  const tab = await mine.tab(link);
  await until(tab, "the confirm page", linkCard);
  check(/one last step/i.test(await cardText(tab)), "in the browser that signed up, it is one press");
  check(!(await tab.evaluate(() => location.href)).includes("token_hash"), "the token has left the address");
  await pressCard(tab);
  await until(tab, "onboarding", () => Boolean(document.querySelector(".brand-onboarding-card")));
  check(true, "pressing it finishes the sign-up");
  await until(waiting, "the first tab follows", () => Boolean(document.querySelector(".brand-onboarding-card")));
  check(true, "and the tab that was waiting for the code moves on by itself");
  check(await logsIn(email, PASSWORD), "with the password they chose");
  const made = await companies(email);
  check(made.length === 1 && made[0].orgs.name === `Link Co ${stamp}`, `one company, the one they named (${made.length})`);
  await pressCard(scanner);
  await until(scanner, "the used link", () => /already used/i.test(document.body.innerText));
  check(true, "the same link again says it was used, on the log-in page");

  // On the browser that is free now: an invited colleague.
  const boss = address("boss");
  await admin.auth.admin.createUser({ email: boss, password: PASSWORD, email_confirm: true });
  const inviter = visitor();
  await inviter.auth.signInWithPassword({ email: boss, password: PASSWORD });
  const { data: org, error: orgError } = await inviter.rpc("create_org", { org_name: `Inviting Co ${stamp}`, org_kind: "brand" });
  if (orgError) throw orgError;
  const invited = address("team");
  const { data: invite, error: inviteError } = await inviter.from("org_invitations")
    .insert({ org_id: org.id, email: invited, title: "Buyer", invited_name: "Link Person" }).select("id").single();
  if (inviteError) throw inviteError;
  await signUp(waiting, invited, null, `${APP}?invite=${invite.id}`);
  const invitedTab = await mine.tab(linkIn(await newestMail(invited)));
  await until(invitedTab, "the confirm page", linkCard);
  await pressCard(invitedTab);
  await until(invitedTab, "Join, or in", () => Boolean(document.querySelector(".brand-onboarding-card")) || [...document.querySelectorAll("button")].some((b) => /^join/i.test(b.innerText.trim())));
  await invitedTab.evaluate(() => [...document.querySelectorAll("button")].find((b) => /^join/i.test(b.innerText.trim()))?.click());
  await until(invitedTab, "the team's onboarding", () => Boolean(document.querySelector(".brand-onboarding-card")));
  const joined = await companies(invited);
  check(joined.length === 1 && joined[0].org_id === org.id, "someone invited ends up in the team, with no company of their own");
};

const elsewhere = async () => {
  const theirs = await openBrowser();
  const phone = await openBrowser();
  try {
    // Signed up on a computer, the button pressed on a phone.
    const email = address("phone");
    const computer = await theirs.tab(APP);
    await signUp(computer, email, `Phone Co ${stamp}`);
    const mail = await newestMail(email);
    const page = await phone.tab(linkIn(mail));
    await until(page, "the confirm page", linkCard);
    await pressCard(page);
    await until(page, "Choose a new password", newPassword);
    check(!(await logsIn(email, PASSWORD)), "on another device, the old password stops working at once");
    await page.locator('input[type="password"]').fill(PASSWORD);
    await press(page, "save password");
    await until(page, "the company question", () => /which side are you on/i.test(document.body.innerText));
    check(true, "and they carry on there with the password they choose");
    await computer.locator('[name="code"]').fill(codeIn(mail));
    await press(computer, "verify and continue");
    await until(computer, "the computer goes on", () => Boolean(document.querySelector(".brand-onboarding-card")));
    check((await companies(email)).length === 1, "the code screen left open still gets in, with one company");

    // A stranger typed this address first; the owner then signs up and presses the button.
    const owner = address("owner");
    await visitor().auth.signUp({ email: owner, password: OTHER, options: { data: { full_name: "A Stranger", company_name: `Stranger Co ${stamp}`, account_type: "brand", signup_key: "strangers-key" } } });
    await sleep(10500); // one email per address every 10 s
    await signUp(computer, owner, `Owner Co ${stamp}`);
    const tab = await theirs.tab(linkIn(await newestMail(owner, 2)));
    await until(tab, "the confirm page", linkCard);
    check(/choose a new password/i.test(await cardText(tab)), "when a stranger signed up first, the owner's browser is not taken for theirs");
    await pressCard(tab);
    await until(tab, "Choose a new password", newPassword);
    check(!(await logsIn(owner, OTHER)), "and the stranger's password never works");
    check(!(await companies(owner)).length, "nor is the stranger's company created");
  } finally {
    await theirs.close();
    await phone.close();
  }
};

const chinese = async () => {
  const theirs = await openBrowser();
  try {
    const email = address("zh");
    const page = await theirs.tab(APP);
    await signUp(page, email, `Lianjie ${stamp}`, `${APP}?mode=signup&portal=factory&lang=zh`);
    const mail = await newestMail(email);
    check(/确认邮箱/.test(mail.HTML) && !/Confirm my email/.test(mail.HTML), "a Chinese sign-up's email has a Chinese button, and no English one");
    const tab = await theirs.tab(linkIn(mail));
    await until(tab, "the confirm page", linkCard);
    check(/确认我的邮箱/.test(await cardText(tab)), "the page it opens is in Chinese");
    await pressCard(tab);
    await until(tab, "the vendor's onboarding", () => !document.querySelector('[data-testid="confirm-email-link"]') && !document.querySelector('[name="password"]') && document.body.innerText.length > 80 && !/setting up|checking/i.test(document.body.innerText));
    const { data } = await admin.from("orgs").select("type").eq("name", `Lianjie ${stamp}`);
    check(data?.length === 1 && data[0].type === "factory", "and the vendor company is created");
  } finally {
    await theirs.close();
  }
};

const results = await Promise.allSettled([sameBrowser(), elsewhere(), chinese()]);
for (const result of results) if (result.status === "rejected") { failures += 1; console.error(`  ✗ ${result.reason.message}`); }
await mine.close();
await other.close();
if (failures) { console.error(`check:sign-up-link failed: ${failures}`); process.exit(1); }
console.log("check:sign-up-link passed");
process.exit(0);
