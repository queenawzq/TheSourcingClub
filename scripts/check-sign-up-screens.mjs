/**
 * What a new person sees between the emailed code (or the button) and their
 * onboarding, frame by frame on a slowed connection: never the sign-up form
 * again, nor the
 * "Which side are you on?" card, which the form has already answered, and one
 * loading card, not several. Needs `supabase start`, `npm run dev` and "Confirm email" on.
 *
 *   npm run check:sign-up-screens
 */
import { execFileSync } from "node:child_process";
import { createClient } from "@supabase/supabase-js";
import { Stagehand, localBrowser } from "@browserbasehq/stagehand";

const APP = process.env.E2E_URL ?? "http://127.0.0.1:5173/app.html";
const stack = JSON.parse(execFileSync("supabase", ["status", "-o", "json"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }));
const MAIL = stack.MAILPIT_URL ?? "http://127.0.0.1:54324";
const admin = createClient(stack.API_URL, stack.SECRET_KEY ?? stack.SERVICE_ROLE_KEY, { auth: { persistSession: false } });
const PASSWORD = "my own pass 1";
const stamp = Date.now();
let failures = 0;
const check = (ok, label) => { console.log(`  ${ok ? "✓" : "✗"} ${label}`); if (!ok) failures += 1; };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function newestMail(email) {
  for (let tries = 0; tries < 60; tries += 1) {
    const found = await (await fetch(`${MAIL}/api/v1/search?query=${encodeURIComponent(`to:${email}`)}`)).json();
    if (found.messages?.length) return (await fetch(`${MAIL}/api/v1/message/${found.messages[0].ID}`)).json();
    await sleep(250);
  }
  throw new Error(`no mail reached ${email}`);
}
const until = async (page, label, test, ms = 25000) => {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(150)) if (await page.evaluate(test).catch(() => false)) return;
  throw new Error(`timed out: ${label}. On screen: ${(await page.evaluate(() => document.body.innerText).catch(() => "")).slice(0, 300)}`);
};

/**
 * Writes down each different screen painted, and answers the database late.
 * The company's creation is answered at once and the company list last: the
 * live "you joined a company" event then starts a second read during the first.
 */
function record() {
  if (window.__recording) return;
  window.__recording = true;
  const real = window.fetch;
  window.fetch = async (...args) => {
    const answer = await real(...args);
    const address = String(args[0]?.url ?? args[0]);
    if (/\/(auth|rest)\/v1\//.test(address)) await new Promise((resolve) => setTimeout(resolve, /rpc\/create_org/.test(address) ? 0 : /\/org_members/.test(address) ? 700 : 300));
    return answer;
  };
  const shown = (selector) => [...document.querySelectorAll(selector)].find((node) => node.getClientRects().length);
  const now = () => {
    const code = shown('[data-testid="sign-up-code-form"]');
    if (code) return `code card (${code.querySelector("button").innerText})`;
    if (shown(".auth-form")) return "SIGN-UP FORM";
    if (shown('[data-testid="confirm-email-link"]')) return "button page";
    if (shown(".brand-onboarding-card, .factory-onboarding-card")) return "onboarding";
    if (shown(".kind-grid")) return "WHICH SIDE CARD";
    if (shown(".spinner")) return `loading: ${shown(".gate-note")?.innerText ?? ""}`;
    return (document.body?.innerText ?? "").trim().slice(0, 40) || "(blank)";
  };
  const key = `screens:${window.name || "tab"}`;
  const look = () => {
    const list = JSON.parse(sessionStorage.getItem(key) ?? "[]");
    const seen = now();
    if (list.at(-1) !== seen) sessionStorage.setItem(key, JSON.stringify([...list, seen]));
  };
  look();
  // Not animation frames: they stop in a tab that is behind another.
  new MutationObserver(look).observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
}
const screens = (page) => page.evaluate(() => JSON.parse(sessionStorage.getItem(`screens:${window.name || "tab"}`) ?? "[]"));
const onboarding = () => Boolean(document.querySelector(".brand-onboarding-card, .factory-onboarding-card"));

const stagehand = await Stagehand.create({ browser: await localBrowser.launch({ headless: true }) });
const tab = async (address) => {
  const page = await stagehand.browser.context.newPage("about:blank");
  await page.addInitScript(record);
  await page.goto(address);
  return page;
};
async function signUp(address, email, submit) {
  const page = await tab(address);
  await page.evaluate(() => { localStorage.clear(); sessionStorage.clear(); });
  await page.goto(address);
  await until(page, "the form", () => Boolean(document.querySelector('[name="fullName"]')));
  await page.locator('[name="fullName"]').fill("Maya Chen");
  if (await page.locator('[name="companyName"]').count()) await page.locator('[name="companyName"]').fill(`Screens Co ${stamp}`);
  if (!address.includes("invite=")) await page.locator('[name="email"]').first().fill(email);
  await page.locator('[name="password"]').first().fill(PASSWORD);
  await page.evaluate((words) => [...document.querySelectorAll("button")].find((b) => b.innerText.trim() === words).click(), submit);
  await until(page, "the code card", () => Boolean(document.querySelector('[data-testid="sign-up-code-form"]')));
  await page.evaluate(() => sessionStorage.setItem(`screens:${window.name || "tab"}`, "[]"));
  return { page, mail: await newestMail(email) };
}
async function verdict(page, label) {
  await until(page, "onboarding", onboarding);
  const list = await screens(page);
  const waits = list.filter((screen) => screen.startsWith("loading"));
  check(waits.length === 1 && waits[0] === "loading: Setting up your account…" && list.at(-1) === "onboarding" && !list.includes("SIGN-UP FORM") && !list.includes("WHICH SIDE CARD"), `${label}: ${list.join(" → ")}`);
}
async function byCode(address, email, submit, label) {
  const { page, mail } = await signUp(address, email, submit);
  await page.locator('[name="code"]').fill(mail.Text.match(/\b\d{6}\b/)[0]);
  await page.evaluate(() => document.querySelector('[data-testid="sign-up-code-form"]').requestSubmit());
  await verdict(page, label);
  await page.close();
}

try {
  await byCode(`${APP}?mode=signup`, `screens-brand-${stamp}@example.com`, "Create account", "a brand's code");
  await byCode(`${APP}?portal=factory&mode=signup&lang=zh`, `screens-zh-${stamp}@example.com`, "创建账户", "a Chinese vendor's code");

  const { page: waiting, mail } = await signUp(`${APP}?mode=signup`, `screens-button-${stamp}@example.com`, "Create account");
  const opened = await tab(mail.HTML.match(/href="([^"]+token_hash[^"]+)"/)[1].replaceAll("&amp;", "&"));
  await until(opened, "the button page", () => Boolean(document.querySelector('[data-testid="confirm-email-link"] button')));
  await opened.evaluate(() => document.querySelector('[data-testid="confirm-email-link"] button').click());
  await verdict(opened, "the email's button");
  await verdict(waiting, "and the tab left on the code");
  await opened.close(); await waiting.close();

  const boss = `screens-boss-${stamp}@example.com`;
  await admin.auth.admin.createUser({ email: boss, password: PASSWORD, email_confirm: true });
  const inviter = createClient(stack.API_URL, stack.PUBLISHABLE_KEY ?? stack.ANON_KEY, { auth: { persistSession: false } });
  await inviter.auth.signInWithPassword({ email: boss, password: PASSWORD });
  const { data: org, error: orgError } = await inviter.rpc("create_org", { org_name: `Screens Team ${stamp}`, org_kind: "brand" });
  if (orgError) throw orgError;
  const invited = `screens-invited-${stamp}@example.com`;
  const { data: invite, error: inviteError } = await inviter.from("org_invitations")
    .insert({ org_id: org?.id ?? org, email: invited, title: "Buyer", invited_name: "Maya" }).select("id").single();
  if (inviteError) throw inviteError;
  await byCode(`${APP}?invite=${invite.id}`, invited, "Create account", "an invited teammate's code");
} catch (failure) {
  failures += 1;
  console.error(`  ✗ ${failure.message}`);
} finally {
  await stagehand.close().catch(() => {});
}
console.log(failures ? `check:sign-up-screens failed (${failures})` : "check:sign-up-screens passed");
process.exit(failures ? 1 : 0);
