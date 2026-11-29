#!/usr/bin/env node
/**
 * Dispute evidence may be a video; a message may not (Youssef, Nov 29).
 *
 * The org-private bucket admits MP4 and MOV for dispute evidence
 * (20261129300000). A message's picker and refusal are built from
 * PRIVATE_BUCKET_TYPES (src/lib/domain/documents.js), which must stay exactly
 * as it was, and the database refuses a video on a message
 * (documents_message_type_guard; pinned in order_disputes_test.sql).
 * No database needed.
 */
import { readFileSync } from "node:fs";
import {
  DISPUTE_EVIDENCE_TYPES, ORG_PRIVATE_BUCKET_TYPES, PRIVATE_BUCKET_TYPES,
} from "../src/shared/private-bucket-types.mjs";

const failures = [];
const videos = ["video/mp4", "video/quicktime"];

// What a message may carry, as it was before disputes.
const MESSAGE_TYPES = [
  "image/png", "image/jpeg", "image/webp", "image/heic", "image/heif",
  "application/pdf",
  "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  "application/vnd.ms-excel",
  "application/zip",
];
if (JSON.stringify([...PRIVATE_BUCKET_TYPES].sort()) !== JSON.stringify([...MESSAGE_TYPES].sort())) {
  failures.push(`a message's file types changed: ${PRIVATE_BUCKET_TYPES.join(", ")}`);
}
for (const type of videos) {
  if (PRIVATE_BUCKET_TYPES.includes(type)) failures.push(`a message would accept ${type}`);
  if (!DISPUTE_EVIDENCE_TYPES.includes(type)) failures.push(`dispute evidence would refuse ${type}`);
  if (!ORG_PRIVATE_BUCKET_TYPES.includes(type)) failures.push(`the bucket list lacks ${type}`);
}
for (const type of DISPUTE_EVIDENCE_TYPES) {
  if (!ORG_PRIVATE_BUCKET_TYPES.includes(type)) failures.push(`the bucket list lacks dispute type ${type}`);
}

// The message picker and its refusal read PRIVATE_BUCKET_TYPES, never the bucket's whole list.
const documents = readFileSync(new URL("../src/lib/domain/documents.js", import.meta.url), "utf8");
if (/ORG_PRIVATE_BUCKET_TYPES|DISPUTE_EVIDENCE_TYPES/.test(documents.slice(documents.indexOf("ATTACHMENT_ACCEPT"), documents.indexOf("Storage's own refusals")))) {
  failures.push("the message picker reads the dispute or bucket list");
}
if (!/filter\(\(\[, type\]\) => PRIVATE_BUCKET_TYPES\.includes\(type\)\)/.test(documents)
    || !/if \(!PRIVATE_BUCKET_TYPES\.includes\(resolveContentType\(file\)\)\)/.test(documents)) {
  failures.push("the message picker or refusal no longer reads PRIVATE_BUCKET_TYPES");
}

// The database: the guard and the bucket update are in the migration.
const migration = readFileSync(new URL("../supabase/migrations/20261129300000_order_disputes.sql", import.meta.url), "utf8");
if (!/create trigger documents_message_type_guard/.test(migration)) failures.push("the database no longer refuses a video on a message");

if (failures.length) {
  for (const failure of failures) console.error(`  ${failure}`);
  process.exit(1);
}
console.log("dispute files: videos are evidence only; a message refuses MP4 and MOV");
