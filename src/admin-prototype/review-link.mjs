/**
 * A review link names one company: it opens that company, or none, never the
 * first row of the queue. The queue is read after the page draws, so the link
 * is only judged once the queue has been read, and only against what that
 * read holds.
 */
export function requestedReviewProfile(profileParam, profiles) {
  if (!profileParam) return profiles[0] ?? null;
  return profiles.find((profile) => profile.id === profileParam) ?? null;
}

/**
 * Whether a review screen with no company should give up and show the queue:
 * only when the queue has been read and does not hold the company the link
 * names. A reload draws the screen before the read, and again in the render
 * where the read has arrived but the company is not selected yet: neither is
 * "not found".
 */
export function reviewLinkGoesToQueue({ screen, selected, profileParam, profiles, queueRead }) {
  if (screen !== "Review" || selected || !queueRead) return false;
  return requestedReviewProfile(profileParam, profiles) === null;
}
