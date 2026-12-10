/**
 * What an upload must prove before a `documents` row may say it exists.
 *
 * Oct 3: a registration PDF was stored as 0 bytes while its row said 260,785
 * (Safari, macOS). A picked File is only a pointer to a file on disk, and
 * `file.size` is read when it was picked: if the file can no longer be read
 * when it is sent, the browser may send an empty part, storage stores it and
 * answers OK, and the row records the old size. Nobody can open it.
 *
 * So the file is read into memory once, before anything is sent, and those
 * bytes are what is uploaded: a file that has gone fails here, loudly. Then
 * the stored object's size is read back and must equal what was sent.
 *
 * Plain JavaScript, so `npm run check:upload` can run it without a browser.
 */

/**
 * The picked file's bytes as a Blob (`{ blob, size }`), or `{ problem }` when
 * it cannot be read whole: the read throws (moved, deleted, no longer
 * allowed), comes back empty, or comes back a different size from the one
 * picked. The buffer is not kept: once the Blob holds the bytes only one copy
 * stays alive, which matters on a phone sending a long video.
 */
export async function readPickedFile(file) {
  let buffer;
  try {
    buffer = await file.arrayBuffer();
  } catch (error) {
    return { problem: "unreadable", error };
  }
  const size = buffer.byteLength;
  if (!size) return { problem: "empty" };
  if (size !== file.size) return { problem: "size_changed" };
  const blob = new Blob([buffer], { type: file.type });
  buffer = null;
  return { blob, size };
}

/**
 * Whether storage holds what was sent. `info` is storage's answer about the
 * object (`size` in bytes); anything else than the same size is a problem.
 */
export function storedSizeProblem(sentBytes, info) {
  const stored = Number(info?.size ?? info?.metadata?.size);
  if (!Number.isFinite(stored)) return "unknown";
  if (stored === 0) return "empty";
  if (stored !== sentBytes) return "size_mismatch";
  return null;
}

/**
 * A stored document whose object is empty or not the size its row says.
 * Only storage's answer about the object counts (`info`, null when it gave
 * none). "Not found" is no evidence: storage says the same to a reader who
 * may not see the file, so a missing object is never called broken here.
 */
export function isBrokenDocument(document, info) {
  if (!info) return false;
  const recorded = document.size_bytes == null ? null : Number(document.size_bytes);
  const problem = storedSizeProblem(recorded ?? Number(info.size ?? info.metadata?.size), info);
  return problem === "empty" || problem === "size_mismatch";
}
