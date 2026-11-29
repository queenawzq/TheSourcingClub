/**
 * What the private bucket (org-private) admits, as migrations 20260901000400
 * and 20260905000300 set it. A file a message carries goes there, so this is
 * also what a message may carry: src/lib/domain/documents.js builds the
 * picker's list and its refusal from it. The smoke test reads the bucket and
 * fails if the two ever differ, because then a file is offered and refused.
 *
 * Here rather than in documents.js so node can import it (see
 * demo-logins.mjs).
 */
export const PRIVATE_BUCKET_TYPES = [
  "image/png", "image/jpeg", "image/webp", "image/heic", "image/heif",
  "application/pdf",
  "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  "application/vnd.ms-excel",
  "application/zip",
];

export const PRIVATE_BUCKET_LIMIT_MB = 50;

/**
 * Dispute evidence (20261129300000): Queena's list, PDF, JPG, PNG, WebP, MP4
 * and MOV, 20 MB each, up to 8 files. The bucket admits the two video types
 * for disputes only: a message still refuses them (PRIVATE_BUCKET_TYPES above
 * is what a message may carry, and documents_message_type_guard in the
 * database). `npm run check:dispute-files` pins both.
 */
export const DISPUTE_EVIDENCE_TYPES = ["application/pdf", "image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"];
export const DISPUTE_EVIDENCE_LIMIT_MB = 20;
export const DISPUTE_EVIDENCE_MAX_FILES = 8;

/** Everything the org-private bucket admits: what a message may carry, plus dispute videos. */
export const ORG_PRIVATE_BUCKET_TYPES = [...new Set([...PRIVATE_BUCKET_TYPES, ...DISPUTE_EVIDENCE_TYPES])];
