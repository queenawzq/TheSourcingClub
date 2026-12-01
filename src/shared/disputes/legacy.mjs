/**
 * A step disputed before order dispute cases existed (20261129300000): the
 * step Dispute button posted a milestone update of kind "dispute", and the
 * order page showed the red "Dispute opened" badge and no second Dispute.
 * Those steps have no case, and no case is made for them (that would hold
 * money that was never held), so the page keeps showing them as before.
 *
 * Every case on a step also posts such an update, so a step counts as an old
 * dispute only when no case, open or resolved, names it. `cases` is the
 * order's cases once read (null while reading: nothing is shown yet).
 */
export function oldStepDispute({ cases, milestoneId, stepUpdates }) {
  if (!cases) return false;
  if (!(stepUpdates ?? []).some((update) => update.kind === "dispute")) return false;
  return !cases.some((d) => d.milestoneId === milestoneId);
}
