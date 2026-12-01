// A review link names one company. It opens that company or none, never the first row of the queue, and
// a reload (which draws before the queue is read) never throws the link away.
import { readFileSync } from "node:fs";
import { requestedReviewProfile, reviewLinkGoesToQueue } from "../src/admin-prototype/review-link.mjs";

let failures = 0;
const check = (name, ok) => { console.log(`  ${ok ? "ok  " : "FAIL"}  ${name}`); if (!ok) failures += 1; };

const active = { id: "active-1", name: "Merter Denim" };
const switched = { id: "switched-1", name: "Willow Lane" };
const profiles = [{ id: "first-1", name: "First" }, active, switched];
const goes = (over) => reviewLinkGoesToQueue({ screen: "Review", selected: null, profileParam: "active-1", profiles, queueRead: true, ...over });

check("a link that names a company finds that company", requestedReviewProfile("switched-1", profiles) === switched);
check("a made-up id finds nothing (never the first row)", requestedReviewProfile("nope", profiles) === null);
check("a link with no company opens the first row, as the queue does", requestedReviewProfile(null, profiles) === profiles[0]);

// A reload: the screen draws before the queue is read
check("reload of an Active company: before the queue is read, the link is kept", goes({ queueRead: false, profiles: [] }) === false);
check("reload of an Active company: the render where the read has arrived but nothing is selected yet keeps the link", goes() === false);
check("reload of a switched company: kept in the same two moments", goes({ profileParam: "switched-1", queueRead: false, profiles: [] }) === false && goes({ profileParam: "switched-1" }) === false);
check("a made-up id goes to the queue once the queue has been read", goes({ profileParam: "nope" }) === true);
check("a made-up id is not judged before the queue is read", goes({ profileParam: "nope", queueRead: false, profiles: [] }) === false);
check("a company already selected stays open", goes({ selected: active, profileParam: "nope" }) === false);
check("other screens are never redirected", goes({ screen: "Overview", profileParam: "nope" }) === false);

const source = readFileSync(new URL("../src/admin-prototype/main.jsx", import.meta.url), "utf8");
check("the page uses these two rules", source.includes("requestedReviewProfile(query.get(\"profile\"), profiles)") && source.includes("reviewLinkGoesToQueue({"));
check("the review page is drawn only for a selected company", /screen === "Review" && selectedProfile && <VerificationDetail/.test(source));

// A type switch's refusals reach staff as short sentences, not the database's words.
{
  const { orgTypeRefusal } = await import("../src/shared/org-type-words.mjs");
  check("has business: one sentence", orgTypeRefusal("the company has requests, quotes or orders, so its type can't be changed") === "This company has requests, quotes or orders, so its type can't be changed.");
  check("approved: one sentence", orgTypeRefusal("the type can't be changed after approval") === "An approved company's type can't be changed.");
  check("already that type: names it", orgTypeRefusal("the company is already a brand") === "This company is already a Brand." && orgTypeRefusal("the company is already a factory") === "This company is already a Factory.");
  check("anything else is left to the usual wording", orgTypeRefusal("org not found") === null);
  const admin = readFileSync(new URL("../src/lib/domain/admin.js", import.meta.url), "utf8");
  check("setOrgType uses them", /orgTypeRefusal\(result\.error\.message\)/.test(admin));
}

// After a switch, onboarding starts its new type's flow from the start, not at the old flow's step.
{
  const store = new Map();
  globalThis.window = { localStorage: { getItem: (k) => store.get(k) ?? null, setItem: (k, v) => store.set(k, v), removeItem: (k) => store.delete(k) } };
  const { readSaved } = await import("../src/app/onboarding/onboarding-step.js");
  store.set("tscOnboardingStep:org-1", JSON.stringify({ step: 8, furthest: 8, kind: "factory" }));
  check("a step saved in the factory flow is not resumed in the brand flow", readSaved("org-1", 10, "brand") === null);
  check("and is resumed in the factory flow", readSaved("org-1", 11, "factory")?.step === 8);
  store.set("tscOnboardingStep:org-2", JSON.stringify({ step: 3, furthest: 4 }));
  check("a step saved before the type was recorded still resumes", readSaved("org-2", 10, "brand")?.step === 3);
  delete globalThis.window;
}

if (failures) { console.error(`\ncheck:review-link: ${failures} failed`); process.exit(1); }
console.log("check:review-link: ok");
