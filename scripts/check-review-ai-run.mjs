// The automatic AI review's server flow, with no model and no database: the claim, the model and the
// store are fakes. The database's own rules (once per submission, one at a time, two failed tries, an
// older result never shown) are pinned in supabase/tests/review_ai_runs_test.sql.
import { runAutoReview, keepGroundedFindings, oneLine, OBSERVATION_MAX, CHECK_SCHEMA, CHECK_INSTRUCTIONS, RUN_DEADLINE_MS, AI_SECTIONS } from "../api/admin-review-assist.js";
import { readFileSync } from "node:fs";

let failures = 0;
const check = (name, ok) => { console.log(`  ${ok ? "ok  " : "FAIL"}  ${name}`); if (!ok) failures += 1; };

const harness = (claimState, { askResult = { output: { findings: [], checked: [], dropped: 0 }, model: "fake" }, askThrows = false, storeThrows = false } = {}) => {
  const calls = { claim: 0, ask: 0, store: 0, fail: 0, stored: null, failedKey: null };
  return {
    calls,
    deps: {
      claim: async () => { calls.claim += 1; return { state: claimState, submissionKey: "2026-11-27T09:00:00+00:00", lease: "lease-1" }; },
      ask: async () => { calls.ask += 1; if (askThrows) throw new Error("boom"); return askResult; },
      store: async (claim, result) => { calls.store += 1; calls.stored = { key: claim.submissionKey, lease: claim.lease, result }; if (storeThrows) throw new Error("store"); },
      fail: async (claim) => { calls.fail += 1; calls.failedKey = claim.submissionKey; calls.failedLease = claim.lease; },
    },
  };
};

console.log("automatic AI review");
{
  const h = harness("claimed");
  const out = await runAutoReview(h.deps);
  check("a claimed run asks the model once and stores the result with its submission", out.state === "done" && h.calls.ask === 1 && h.calls.store === 1 && h.calls.stored.key === "2026-11-27T09:00:00+00:00" && h.calls.stored.lease === "lease-1" && h.calls.fail === 0);
}
for (const state of ["done", "busy", "capped"]) {
  const h = harness(state);
  const out = await runAutoReview(h.deps);
  check(`when the database says "${state}" the model is not called and nothing is stored`, out.state === state && h.calls.ask === 0 && h.calls.store === 0 && h.calls.fail === 0);
}
{
  const h = harness("claimed", { askResult: null });
  const out = await runAutoReview(h.deps);
  check("no key, a timeout or an unreadable answer: nothing stored, one failed try counted, outcome failed", out.state === "failed" && h.calls.store === 0 && h.calls.fail === 1 && h.calls.failedKey === "2026-11-27T09:00:00+00:00");
}
{
  const h = harness("claimed", { askThrows: true });
  const out = await runAutoReview(h.deps);
  check("an error in the model call is a failed try too, and does not throw", out.state === "failed" && h.calls.store === 0 && h.calls.fail === 1);
}
{
  const h = harness("claimed", { storeThrows: true });
  const out = await runAutoReview(h.deps);
  check("a result that could not be stored is a failed try, shown as nothing", out.state === "failed" && h.calls.fail === 1);
}
{
  const first = harness("claimed"); const second = harness("busy");
  const [a, b] = await Promise.all([runAutoReview(first.deps), runAutoReview(second.deps)]);
  check("two pages opened together: the database gives one the run, so one model call", first.calls.ask + second.calls.ask === 1 && a.state === "done" && b.state === "busy");
}

// Each suggestion is one line a reviewer reads at a glance (requested change).
{
  const finding = CHECK_SCHEMA.properties.findings;
  check("at most 4 suggestions, each line capped", finding.maxItems === 4 && finding.items.properties.observation.maxLength === OBSERVATION_MAX && OBSERVATION_MAX <= 120);
  check("the prompt asks for one line of at most 12 words, and no 'this is fine' finding", /ONE line of at most 12 words/.test(CHECK_INSTRUCTIONS) && /Never write a finding to say something is fine/.test(CHECK_INSTRUCTIONS));
  const long = "The company says it was founded in 2022, but its business registration file is dated 30 November 2026, which is not a contradiction but the registry check has not been run.";
  const cut = oneLine(long, OBSERVATION_MAX);
  check("a longer line is cut at a word, with an ellipsis", cut.length <= OBSERVATION_MAX && cut.endsWith("…") && !/\s…$/.test(cut) && long.startsWith(cut.slice(0, -1)));
  check("a short line is kept as it is, whitespace folded", oneLine("  Registration file is\n empty (0 bytes). ", OBSERVATION_MAX) === "Registration file is empty (0 bytes).");
  const kept = keepGroundedFindings([{ topic: "Registration file", observation: long, evidence: "0 bytes", ask: "Please upload it again." }], { file: "0 bytes" });
  check("a stored suggestion is never longer than one line", kept.findings.length === 1 && kept.findings[0].observation.length <= OBSERVATION_MAX);
  const screen = readFileSync(new URL("../src/admin-prototype/VerificationScore.jsx", import.meta.url), "utf8");
  check("the section window draws the line only, not the question after it", /<p key=\{`\$\{item\.topic\}-\$\{index\}`\}>\{item\.observation\}<\/p>/.test(screen));
}

// A run never outlives its claim (review fix F3): the database's lease is 300 s, the route stops before it.
{
  check("the route's deadline is inside the database's 5-minute lease", RUN_DEADLINE_MS < 300 * 1000 - 30 * 1000);
  const calls = { store: 0, fail: 0 };
  const out = await runAutoReview({
    claim: async () => ({ state: "claimed", submissionKey: "k", lease: "l", leaseSeconds: 300 }),
    ask: () => new Promise((resolve) => setTimeout(() => resolve({ output: { findings: [] }, model: "slow" }), 200)),
    store: async () => { calls.store += 1; },
    fail: async () => { calls.fail += 1; },
    deadlineMs: 50,
  });
  check("a run past its deadline stores nothing and counts as a failed try", out.state === "failed" && calls.store === 0 && calls.fail === 1);
}
// Each finding names its section window; words decide only for one stored without it (review fix F1).
{
  check("the model must name one of the three sections", CHECK_SCHEMA.properties.findings.items.required.includes("section") && CHECK_SCHEMA.properties.findings.items.properties.section.enum.join() === AI_SECTIONS.join() && AI_SECTIONS.includes("brand_evidence"));
  check("the prompt never asks for signed terms", /never point out unsigned terms or suggest signing them/.test(CHECK_INSTRUCTIONS));
  const kept = keepGroundedFindings([{ section: "company_information", topic: "Legal name", observation: "Legal name differs from the licence.", evidence: "Acme Ltd", ask: "" }, { section: "nowhere", topic: "Licence", observation: "Licence copy only.", evidence: "Acme Ltd", ask: "" }], { name: "Acme Ltd" });
  check("a valid section is kept, an invalid one dropped", kept.findings[0].section === "company_information" && !("section" in kept.findings[1]));
  const { aiGroupKey } = await import("../src/admin-prototype/verification-scoring.js");
  const brand = new Set(["business_registration", "company_information", "brand_evidence"]);
  const factory = new Set(["business_registration", "company_information", "certification"]);
  check("a named section wins over the words", aiGroupKey({ section: "company_information", topic: "Licence copy" }, factory) === "company_information");
  check("brand evidence goes to Company information on a factory page", aiGroupKey({ section: "brand_evidence", topic: "Photos" }, factory) === "company_information");
  // Stored before sections (the tester's Willow Lane and Calder rows): the words now route them right.
  for (const [finding, keys, want] of [
    [{ topic: "Key company details missing", observation: "Core company details are blank, including legal name and year founded." }, brand, "company_information"],
    [{ topic: "No brand evidence", observation: "No photos or walkthrough show the company's own studio or product." }, brand, "brand_evidence"],
    [{ topic: "Factory status unconfirmed", observation: "The company is listed as a manufacturer, but the licence that would show factory or trader status has not been read." }, factory, "company_information"],
    [{ topic: "No registration documents", observation: "No business registration file is uploaded and no registry record exists for the company." }, factory, "business_registration"],
    [{ topic: "Expired GOTS certificate", observation: "The only claimed certification expired and has no file attached." }, factory, "certification"],
    [{ topic: "No production photos", observation: "No photos or walkthrough of the facility." }, factory, "company_information"],
  ]) check(`stored without a section: "${finding.topic}" goes to ${want}`, aiGroupKey(finding, keys) === want, aiGroupKey(finding, keys));
}

// The AI truth test (Dec 1): absences kept, invented values dropped, no example copied as fact, brands not given a vendor's card.
{
  const input = { current_checks: ["Business registration, Registration document: No licence uploaded", "Business registration, Official registry: Not checked yet"], files: [] };
  const absent = keepGroundedFindings([
    { topic: "No licence", observation: "No registration document uploaded.", evidence: "Files list is empty", ask: "" },
    { topic: "Registry", observation: "Registry check has not been run.", evidence: "Official registry: Not checked yet", ask: "" },
  ], input);
  check("a true finding about something missing is kept", absent.findings.length === 2 && absent.dropped === 0);
  const invented = keepGroundedFindings([
    { topic: "Licence number", observation: "Licence number differs.", evidence: "91440101MA5CXYZ123 listed", ask: "" },
    { topic: "Founded", observation: "Founded year missing.", evidence: "founded 1998", ask: "" },
  ], input);
  check("an invented value is still dropped", invented.findings.length === 0 && invented.dropped === 2);
  check("the prompt's examples are placeholders, never a value to copy", !/0 bytes/.test(CHECK_INSTRUCTIONS) && /Never write a number that is not in the evidence/.test(CHECK_INSTRUCTIONS));
  check("the prompt says a brand's registration is optional", /A brand's business registration is optional/.test(CHECK_INSTRUCTIONS));
  const route = readFileSync(new URL("../api/admin-review-assist.js", import.meta.url), "utf8");
  check("a brand is not given the vendor card", /input\?\.company\?\.type !== "brand" \? await currentChecks/.test(route));
  const { config } = await import("../api/admin-review-assist.js");
  check("the route stops before Vercel stops the function", config?.maxDuration === 60 && RUN_DEADLINE_MS <= (config.maxDuration - 10) * 1000);
}

if (failures) { console.error(`\ncheck:review-ai-run: ${failures} failed`); process.exit(1); }
console.log("check:review-ai-run: ok");
