import { createContext, useContext, useEffect, useRef } from "react";

/**
 * Files a live save could not read (moved, deleted or emptied after they were
 * picked). The error says "Choose the file again", so the onboarding cards let
 * go of them: a gone file left on the card blocked Next until it was deleted
 * by hand. Each entry is a key from `fileKey`. The prototypes provide none,
 * and their cards behave as drawn.
 */
export const UnreadableFiles = createContext(null);

// Name and size only: WebKit re-reads `lastModified` from disk, and a file
// that has gone answers with another time than the one it was picked with.
export const fileKey = (file) => [file?.name, file?.size].join("|");

/**
 * In a card holding `[{ file }]` and publishing through `publish(next)`. Each
 * failure drops once: the same file picked again afterwards stays.
 */
export function useDropUnreadable(files, publish) {
  const unreadable = useContext(UnreadableFiles);
  const applied = useRef(null);
  useEffect(() => {
    if (!unreadable?.length || applied.current === unreadable) return;
    applied.current = unreadable;
    const kept = files.filter((item) => !unreadable.includes(fileKey(item.file)));
    if (kept.length !== files.length) publish(kept);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [unreadable]);
}
