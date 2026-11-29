#!/usr/bin/env node
/**
 * No existing wording is edited or removed (Youssef's rule, Nov 29).
 *
 * For every source file this branch changes (src/, api/, scripts/ and the
 * HTML pages: .js .jsx .mjs .html), the string literals and JSX text on the
 * base (origin/main by default) must all still be there, as many times as
 * before. A new string is fine; an edited one shows up as removed. SQL is
 * not read (a migration never edits an old one; notification wording lives
 * in the new migration's own functions).
 *
 *   node scripts/check-wording.mjs [base]       # default base: origin/main
 *
 * Needs git with the base fetched. Not part of the build (Vercel's checkout
 * has no history).
 */
import { execFileSync } from "node:child_process";

const base = process.argv[2] ?? "origin/main";
const git = (...args) => execFileSync("git", args, { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });

const mergeBase = git("merge-base", base, "HEAD").trim();
const changed = new Set([
  ...git("diff", "--name-only", "--diff-filter=MR", mergeBase).split("\n"),
]);
const files = [...changed].filter((f) => f && /^(src|api|scripts)\/.*\.(m?js|jsx)$|^[^/]+\.html$/.test(f));

/** String literals (quotes, template text), and JSX / HTML text, with their counts. */
export function wordsOf(source, jsx) {
  const out = [];
  let i = 0;
  const n = source.length;
  const code = [];
  let prevSignificant = "";
  let word = "";
  while (i < n) {
    const c = source[i];
    const next = source[i + 1];
    if (c === "/" && next === "/") { while (i < n && source[i] !== "\n") i++; code.push(" "); continue; }
    if (c === "/" && next === "*") { i = source.indexOf("*/", i + 2); i = i < 0 ? n : i + 2; code.push(" "); continue; }
    if (c === '"' || c === "'") {
      let j = i + 1; let text = "";
      while (j < n && source[j] !== c && source[j] !== "\n") { if (source[j] === "\\") { text += source[j] + source[j + 1]; j += 2; continue; } text += source[j++]; }
      out.push(text); code.push('""'); i = j + 1; prevSignificant = '"'; continue;
    }
    if (c === "`") {
      let j = i + 1; let text = "";
      while (j < n && source[j] !== "`") {
        if (source[j] === "\\") { text += source[j] + source[j + 1]; j += 2; continue; }
        if (source[j] === "$" && source[j + 1] === "{") {
          if (text) out.push(text); text = "";
          let depth = 1; j += 2;
          while (j < n && depth) { if (source[j] === "{") depth++; else if (source[j] === "}") depth--; j++; }
          continue;
        }
        text += source[j++];
      }
      if (text) out.push(text);
      code.push("``"); i = j + 1; prevSignificant = "`"; continue;
    }
    // A regex literal: after an operator or an opening bracket, never after a value.
    if (c === "/" && /[(,=:[!&|?{};+\-*%<>~^]|^$|return$/.test(prevSignificant)) {
      let j = i + 1; let inClass = false;
      while (j < n && source[j] !== "\n") {
        if (source[j] === "\\") { j += 2; continue; }
        if (source[j] === "[") inClass = true; else if (source[j] === "]") inClass = false;
        else if (source[j] === "/" && !inClass) break;
        j++;
      }
      code.push("/r/"); i = j + 1; prevSignificant = "r"; continue;
    }
    code.push(c);
    if (!/\s/.test(c)) prevSignificant = /[A-Za-z0-9_$)\]]/.test(c) ? "a" : c;
    word = /[A-Za-z]/.test(c) ? word + c : "";
    // "return /re/" reads as an operator position.
    if (word === "return" || word === "typeof") prevSignificant = "return";
    i++;
  }
  if (jsx) {
    for (const match of code.join("").matchAll(/>([^<>{}]*[A-Za-z一-鿿][^<>{}]*)</g)) {
      const text = match[1].replace(/\s+/g, " ").trim();
      if (text && !/^[=&|?:]/.test(text)) out.push(text);
    }
  }
  return out.filter((t) => /[A-Za-z一-鿿]/.test(t));
}

// Decided replacements (each one a decision recorded in the PR), so the check
// still fails on any other edit: { "<file>": [{ "text": "...", "why": "..." }] }.
let allowed = {};
try { allowed = JSON.parse(execFileSync("cat", [new URL("./check-wording.allow.json", import.meta.url).pathname], { encoding: "utf8" })); } catch { /* none */ }
const isAllowed = (file, text) => (allowed[file] ?? []).some((entry) => entry.text === text);

const count = (list) => list.reduce((m, t) => m.set(t, (m.get(t) ?? 0) + 1), new Map());

const problems = [];
for (const file of files) {
  let before;
  try { before = git("show", `${mergeBase}:${file}`); } catch { continue; }
  let after;
  try { after = git("show", `:${file}`); } catch { continue; }
  try { after = execFileSync("cat", [file], { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 }); } catch { /* deleted */ }
  const jsx = /\.(jsx|html)$/.test(file);
  const had = count(wordsOf(before, jsx));
  const has = count(wordsOf(after, jsx));
  for (const [text, times] of had) {
    const now = has.get(text) ?? 0;
    if (now < times && !isAllowed(file, text)) problems.push(`${file}: ${JSON.stringify(text.length > 160 ? `${text.slice(0, 157)}…` : text)} (was ${times}, now ${now})`);
  }
}

if (problems.length) {
  console.error(`wording: ${problems.length} existing string(s) edited or removed versus ${base}:`);
  for (const problem of problems) console.error(`  ${problem}`);
  process.exit(1);
}
console.log(`wording: no existing string edited or removed in ${files.length} changed file(s) versus ${base}`);
