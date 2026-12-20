/**
 * The verification queue's one waiting reason per row (queue-order.mjs), for
 * the prototype and the live console alike.
 *
 * They disagreed once: the prototype's mock facts said a brand needs no
 * registration, the live adapter never did, so every live brand read "No
 * business registration" (optional for brands) and it hid "Terms not signed".
 * The rule now lives in queue-order.mjs, by the row's type, and this pins it
 * and stops either side deciding it again.
 */
import { readFileSync } from "node:fs";
import { dayWords, waitingPill, waitingReasons } from "../src/admin-prototype/queue-order.mjs";

const failures = [];
const expect = (label, actual, wanted) => {
  if (actual !== wanted) failures.push(`${label}: got ${JSON.stringify(actual)}, wanted ${JSON.stringify(wanted)}`);
};
const pill = (entityType, waiting, status = "Ready for review") => waitingPill({ entityType, status, waiting })?.label ?? null;

// A brand never reads "No business registration".
expect("brand, no registration, terms signed", pill("Brand", { hasRegistration: false, termsSigned: true }), null);
expect("brand, no registration, terms not signed", pill("Brand", { hasRegistration: false, termsSigned: false }), "Terms not signed");
// A factory and a trading company do, whatever the evidence count, above the terms.
expect("factory, no registration", pill("Factory", { hasRegistration: false, termsSigned: true }), "No business registration");
expect("factory, no registration, terms not signed", pill("Factory", { hasRegistration: false, termsSigned: false }), "No business registration");
expect("trading company, no registration", pill("Trading company", { hasRegistration: false, termsSigned: true }), "No business registration");
expect("factory with registration, terms not signed", pill("Factory", { hasRegistration: true, termsSigned: false }), "Terms not signed");
// A request for information outranks both.
const asked = "2026-12-12T10:00:00Z";
expect("no reply", pill("Factory", { hasRegistration: false, termsSigned: false, infoRequestedAt: asked }, "Needs information")?.startsWith("No reply since"), true);
expect("replied", pill("Brand", { hasRegistration: false, termsSigned: true, infoRequestedAt: asked, repliedAt: "2026-12-13T10:00:00Z" }, "Needs information")?.startsWith("Replied"), true);
// Decided companies have no reason.
expect("approved", waitingReasons({ entityType: "Factory", status: "Approved", waiting: { hasRegistration: false } }).length, 0);

// Every tone is one the admin palette defines.
const css = readFileSync("src/admin-prototype/styles.css", "utf8");
const defined = new Set([...css.matchAll(/\.admin-app \.shared-card-status\.([a-z]+)\s*\{/g)].map((m) => m[1]));
const facts = [
  { entityType: "Factory", status: "Signup not finished", waiting: { hasRegistration: false, termsSigned: false } },
  { entityType: "Factory", status: "Needs information", waiting: { infoRequestedAt: asked } },
  { entityType: "Factory", status: "Needs information", waiting: { infoRequestedAt: asked, repliedAt: "2026-12-13T10:00:00Z" } },
];
for (const profile of facts) {
  for (const reason of waitingReasons(profile)) {
    if (!defined.has(reason.tone)) failures.push(`"${reason.label}" uses tone "${reason.tone}", which the admin palette does not define`);
  }
}

// The year, only when it is not this year.
const now = new Date("2026-12-20T12:00:00Z");
expect("date this year", dayWords("2026-12-12T12:00:00Z", now), "Dec 12");
expect("date last year", dayWords("2025-12-12T12:00:00Z", now), "Dec 12, 2025");

// Neither mount decides the registration rule on its own.
for (const file of ["src/admin-prototype/main.jsx", "src/app/admin/live-admin-adapter.js"]) {
  if (/registrationExpected/.test(readFileSync(file, "utf8"))) {
    failures.push(`${file} sets registrationExpected: the rule is queue-order.mjs's, by entityType`);
  }
}
if (!/\? "Brand"/.test(readFileSync("src/app/admin/live-admin-adapter.js", "utf8"))) {
  failures.push("live-admin-adapter.js no longer names a brand's entityType \"Brand\", which the rule reads");
}

if (failures.length) {
  console.error(`check:queue-reasons failed:\n- ${failures.join("\n- ")}`);
  process.exit(1);
}
console.log("queue reasons: one rule for the prototype and the live console");
