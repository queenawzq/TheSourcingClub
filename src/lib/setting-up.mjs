/**
 * From a confirmed email to onboarding, the wait is one card with one
 * sentence, whatever is being read. Kept in the tab, because the email's
 * button reloads the page in between; a minute at most, so a sign-up that
 * stopped halfway never renames a later wait.
 */
const KEY = "tscSettingUp";

export function startSettingUp() {
  try { window.sessionStorage.setItem(KEY, String(Date.now())); } catch { /* storage blocked: each wait keeps its own words */ }
}

export function isSettingUp() {
  try { return Date.now() - Number(window.sessionStorage.getItem(KEY) ?? 0) < 60000; } catch { return false; }
}

export function doneSettingUp() {
  try { window.sessionStorage.removeItem(KEY); } catch { /* nothing kept */ }
}
