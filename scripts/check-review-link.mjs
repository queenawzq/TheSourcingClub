// A review link names one company. It opens that company or none, never the first row of the queue
// (a company in no tab once opened another company). Pinned in the source, since the page needs a browser.
import { readFileSync } from "node:fs";
const source = readFileSync(new URL("../src/admin-prototype/main.jsx", import.meta.url), "utf8");
let failures = 0;
const check = (name, ok) => { console.log(`  ${ok ? "ok  " : "FAIL"}  ${name}`); if (!ok) failures += 1; };
const line = source.split("\n").find((text) => text.includes("const requestedProfile ="));
check("a link that names a company never falls back to the first queue row", Boolean(line) && /query\.get\("profile"\)\s*\?/.test(line) && /\?\? null/.test(line));
check("the review page is drawn only for a selected company", /screen === "Review" && selectedProfile && <VerificationDetail/.test(source));
check("a review link to a company in no tab goes to the queue", /screen === "Review" && !selectedProfile && !queueLoading && queue\) setScreen\("Verification"\)/.test(source));
if (failures) { console.error(`\ncheck:review-link: ${failures} failed`); process.exit(1); }
console.log("check:review-link: ok");
