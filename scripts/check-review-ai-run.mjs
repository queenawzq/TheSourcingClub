// The automatic AI review's server flow, with no model and no database: the claim, the model and the
// store are fakes. The database's own rules (once per submission, one at a time, two failed tries, an
// older result never shown) are pinned in supabase/tests/review_ai_runs_test.sql.
import { runAutoReview, keepGroundedFindings, oneLine, OBSERVATION_MAX, CHECK_SCHEMA, CHECK_INSTRUCTIONS } from "../api/admin-review-assist.js";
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

// Each suggestion is one line a reviewer reads at a glance (requested change, Dec 1).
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

if (failures) { console.error(`\ncheck:review-ai-run: ${failures} failed`); process.exit(1); }
console.log("check:review-ai-run: ok");
