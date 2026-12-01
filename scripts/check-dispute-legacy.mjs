#!/usr/bin/env node
/**
 * A step disputed before order dispute cases keeps the badge it had on main
 * (src/shared/disputes/legacy.mjs); a step a case names is the case's.
 */
import assert from "node:assert/strict";
import { oldStepDispute } from "../src/shared/disputes/legacy.mjs";

const disputeUpdate = [{ kind: "comment" }, { kind: "dispute" }];
assert.equal(oldStepDispute({ cases: [], milestoneId: "s1", stepUpdates: disputeUpdate }), true,
  "an old step dispute with no case keeps its badge");
assert.equal(oldStepDispute({ cases: [{ milestoneId: "s1", open: true }], milestoneId: "s1", stepUpdates: disputeUpdate }), false,
  "an open case on the step is the case's, not the old badge");
assert.equal(oldStepDispute({ cases: [{ milestoneId: "s1", open: false }], milestoneId: "s1", stepUpdates: disputeUpdate }), false,
  "a resolved case on the step leaves it with its normal words");
assert.equal(oldStepDispute({ cases: [{ milestoneId: null, open: false }], milestoneId: "s1", stepUpdates: disputeUpdate }), true,
  "a whole-order case does not name the step: its old dispute still shows");
assert.equal(oldStepDispute({ cases: [], milestoneId: "s1", stepUpdates: [{ kind: "comment" }] }), false,
  "no dispute update: nothing");
assert.equal(oldStepDispute({ cases: null, milestoneId: "s1", stepUpdates: disputeUpdate }), false,
  "while the cases are being read, nothing is shown");
console.log("dispute legacy: a step disputed before cases keeps its badge and no second Dispute");
