/**
 * An upload never records a document whose stored object is empty or not the
 * size of the picked file (src/lib/domain/upload-bytes.mjs).
 *
 * Oct 3: a registration PDF was stored as 0 bytes while its row said 260,785
 * (Safari, macOS), and nobody could open it. Pinned here:
 * - a picked file that can no longer be read (it throws, comes back empty, or
 *   comes back another size than picked) is refused before anything is sent;
 * - storage's answer about the stored object must match the bytes sent;
 * - a stored document whose object is empty, missing or cut short is broken,
 *   and a failed look at storage is not evidence of anything;
 * - uploadDocument sends the bytes it read and reads the object back, and
 *   onboarding leaves a broken registration off the card and replaces it.
 * With a local stack running (`supabase start`), it also shows why the read
 * back is needed: storage stores an empty part and answers OK.
 */
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { isBrokenDocument, readPickedFile, storedSizeProblem } from "../src/lib/domain/upload-bytes.mjs";

let failures = 0;
async function check(name, fn) {
  try { await fn(); console.log(`ok   ${name}`); } catch (error) { failures += 1; console.error(`FAIL ${name}\n     ${error.message}`); }
}

const SIZE = 260785;
/** A File as Safari hands it over: the size read at pick time, the bytes read now. */
const picked = (read, size = SIZE) => ({ name: "registration.pdf", type: "application/pdf", size, lastModified: 1, arrayBuffer: read });

await check("a whole file is read once and sent as those bytes", async () => {
  const answer = await readPickedFile(new File([new Uint8Array(SIZE)], "registration.pdf", { type: "application/pdf" }));
  assert.equal(answer.problem, undefined);
  assert.equal(answer.file.size, SIZE);
  assert.equal(answer.file.name, "registration.pdf");
  assert.equal(answer.file.type, "application/pdf");
});
await check("a file gone since it was picked is refused (WebKit: NotFoundError)", async () => {
  const gone = picked(async () => { throw Object.assign(new Error("The object can not be found here."), { name: "NotFoundError" }); });
  assert.equal((await readPickedFile(gone)).problem, "unreadable");
});
await check("a file that reads empty while its size says 260,785 is refused", async () => {
  assert.equal((await readPickedFile(picked(async () => new ArrayBuffer(0)))).problem, "empty");
});
await check("a file that reads another size than picked is refused", async () => {
  assert.equal((await readPickedFile(picked(async () => new ArrayBuffer(1000)))).problem, "size_changed");
});
await check("a 0-byte file is refused", async () => {
  assert.equal((await readPickedFile(new File([], "empty.pdf"))).problem, "empty");
});

await check("the stored object must be the size sent", () => {
  assert.equal(storedSizeProblem(SIZE, { size: SIZE }), null);
  assert.equal(storedSizeProblem(SIZE, { size: 0 }), "empty");
  assert.equal(storedSizeProblem(SIZE, { size: 1000 }), "size_mismatch");
  assert.equal(storedSizeProblem(SIZE, null), "unknown");
  assert.equal(storedSizeProblem(SIZE, { metadata: { size: SIZE } }), null);
});

await check("a stored document is broken only on a definite answer", () => {
  const row = { size_bytes: SIZE };
  assert.equal(isBrokenDocument(row, { info: { size: 0 } }), true, "Too Fabric's: row 260,785, object 0");
  assert.equal(isBrokenDocument(row, { info: { size: 1000 } }), true);
  assert.equal(isBrokenDocument(row, { missing: true }), true);
  assert.equal(isBrokenDocument(row, { info: { size: SIZE } }), false);
  assert.equal(isBrokenDocument(row, {}), false, "a failed look is not evidence");
  assert.equal(isBrokenDocument({ size_bytes: null }, { info: { size: 500 } }), false, "no recorded size: only empty counts");
  assert.equal(isBrokenDocument({ size_bytes: null }, { info: { size: 0 } }), true);
});

// The wiring. Without it the module above protects nothing.
const documents = readFileSync(new URL("../src/lib/domain/documents.js", import.meta.url), "utf8");
const upload = documents.slice(documents.indexOf("export async function uploadDocument"), documents.indexOf("export async function brokenDocuments"));
await check("uploadDocument reads the file first and sends those bytes", () => {
  assert.match(upload, /await readPickedFile\(file\)/);
  assert.match(upload, /\.upload\(path, picked\.file,/);
  assert.doesNotMatch(upload, /\.upload\(path, file,/);
  assert.match(upload, /size_bytes: picked\.file\.size/);
});
await check("uploadDocument reads the stored object back and removes a bad one before any row", () => {
  const infoAt = upload.indexOf(".info(path)");
  const removeAt = upload.indexOf(".remove([path])");
  const insertAt = upload.indexOf('.from("documents")');
  assert.ok(infoAt > 0 && removeAt > infoAt && insertAt > removeAt, "info, then remove on a problem, then the row");
});
const onboarding = readFileSync(new URL("../src/app/onboarding/LiveFactoryOnboarding.jsx", import.meta.url), "utf8");
await check("onboarding leaves a broken registration off the card and replaces it", () => {
  assert.match(onboarding, /brokenDocuments\(all\)/);
  assert.doesNotMatch(onboarding, /listDocuments\(org\.id, "business_registration"\)/);
  assert.match(onboarding, /for \(const doc of brokenRegistrations\) await deleteDocument\(doc\)/);
  assert.match(onboarding, /answering && \(step === REVIEW_STEP \|\| step === LAST_STEP - 1\) && brokenRegistrations\.length/);
});

// Live, against a local stack when one is running: what storage does.
let stack = null;
try {
  stack = JSON.parse(execFileSync("supabase", ["status", "-o", "json"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }));
} catch {
  console.log("skip live checks: no local stack (supabase start)");
}
if (stack?.API_URL && /127\.0\.0\.1|localhost/.test(stack.API_URL)) {
  const { createClient } = await import("@supabase/supabase-js");
  const admin = createClient(stack.API_URL, stack.SECRET_KEY ?? stack.SERVICE_ROLE_KEY, { auth: { persistSession: false } });
  const path = `check-upload-${Date.now()}/business_registration/registration.pdf`;
  await check("storage stores an empty part and answers OK, so only the read back catches it", async () => {
    const sent = await admin.storage.from("org-private").upload(path, new Blob([], { type: "application/pdf" }));
    assert.equal(sent.error, null);
    const { data, error } = await admin.storage.from("org-private").info(path);
    assert.equal(error, null);
    assert.equal(storedSizeProblem(SIZE, data), "empty");
  });
  await check("a missing object is answered as not found", async () => {
    const { error } = await admin.storage.from("org-private").info(`${path}.missing`);
    assert.ok(String(error?.statusCode) === "404" || error?.code === "NoSuchKey", `got ${error?.statusCode} ${error?.code}`);
  });
  await admin.storage.from("org-private").remove([path]);
}

if (failures) {
  console.error(`\n${failures} upload check(s) failed`);
  process.exit(1);
}
console.log("\nupload checks passed");
