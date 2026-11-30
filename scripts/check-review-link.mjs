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

if (failures) { console.error(`\ncheck:review-link: ${failures} failed`); process.exit(1); }
console.log("check:review-link: ok");
