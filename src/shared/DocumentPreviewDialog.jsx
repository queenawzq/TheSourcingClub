import React, { useCallback, useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { urlFor } from "../lib/domain/documents.js";
import "./document-preview.css";

/**
 * A vendor's registration or certificate, view only, over the page: the
 * dialog frame of StepUpdatesModal, the document's name as its title, the
 * company under it, the file on a neutral panel. Private files get a
 * short-lived link (urlFor), made again whenever the file is opened in a tab,
 * since a dialog may stay open longer than the link lasts. Used on the
 * brand's view of a vendor and on the vendor's own profile.
 *
 * On a touch screen (phone or tablet) the file opens straight in a new tab
 * instead: their browsers draw no PDF inside a page (Android) or only its
 * first page (iOS, iPadOS). The tab is opened in the tap, since a browser
 * blocks one opened later, and sent to the file once its link is made; if
 * the browser refuses the tab, the dialog opens as on a computer.
 *
 * `useDocumentPreview(zh)` gives `[open(document, title, company), dialog]`;
 * render `dialog`. `zh` puts the dialog's own words in Chinese.
 */
export function useDocumentPreview(zh = false) {
  const [preview, setPreview] = useState(null);
  const opener = useRef(null);
  const open = useCallback(async (document, title, company = "") => {
    if (!document) return;
    opener.current = window.document.activeElement;
    if (touchScreen()) {
      try {
        if (await openInTab(document)) return;
      } catch (error) {
        setPreview({ document, title, company, loading: false, error });
        return;
      }
    }
    setPreview({ document, title, company, loading: true });
    try {
      const url = await urlFor(document);
      setPreview((current) => (current?.document.id === document.id ? { ...current, loading: false, url } : current));
    } catch (error) {
      setPreview((current) => (current?.document.id === document.id ? { ...current, loading: false, error } : current));
    }
  }, []);
  const close = useCallback(() => {
    setPreview(null);
    // Back to the row that opened it.
    opener.current?.focus?.();
    opener.current = null;
  }, []);
  const dialog = preview ? <DocumentPreviewDialog preview={preview} onClose={close} zh={zh} /> : null;
  return [open, dialog];
}

const isPdf = (document) => document.mime_type === "application/pdf" || /\.pdf$/i.test(document.file_name ?? "");
const isImage = (document) => Boolean(document.mime_type?.startsWith("image/"));
const touchScreen = () => Boolean(window.matchMedia?.("(pointer: coarse)").matches);

/**
 * Opens the file in a new tab with a link made now. Call it in a click: the
 * tab is opened at once and sent to the file when the link is ready. False
 * when the browser refuses the tab; throws (closing the tab) when no link
 * can be made.
 */
async function openInTab(document) {
  const tab = window.open("", "_blank");
  if (!tab) return false;
  tab.opener = null;
  try {
    tab.location.href = await urlFor(document);
    return true;
  } catch (error) {
    tab.close();
    throw error;
  }
}

const WORDS = {
  en: {
    document: "Document",
    close: "Close",
    closeDocument: "Close document",
    loading: "Loading document…",
    failed: "Couldn't open this document. Try again.",
    openDocument: "Open document",
    openInTab: "Open in new tab",
  },
  zh: {
    document: "文件",
    close: "关闭",
    closeDocument: "关闭文件",
    loading: "正在加载文件…",
    failed: "无法打开此文件，请重试。",
    openDocument: "打开文件",
    openInTab: "在新标签页中打开",
  },
};

export default function DocumentPreviewDialog({ preview, onClose, zh = false }) {
  const words = zh ? WORDS.zh : WORDS.en;
  const { document, url, company } = preview;
  const title = preview.title || words.document;
  const pdf = isPdf(document);
  // A touch screen whose browser refused the new tab still gets the button.
  const embedPdf = pdf && !touchScreen();
  const [tabFailed, setTabFailed] = useState(false);
  useEffect(() => {
    const onKey = (event) => event.key === "Escape" && onClose();
    window.addEventListener("keydown", onKey);
    // The page behind stays where it is.
    const { overflow } = window.document.body.style;
    window.document.body.style.overflow = "hidden";
    return () => {
      window.removeEventListener("keydown", onKey);
      window.document.body.style.overflow = overflow;
    };
  }, [onClose]);
  // A new link for each click: the one the dialog opened with may have expired.
  const openFresh = () => {
    setTabFailed(false);
    openInTab(document).then((opened) => setTabFailed(!opened), () => setTabFailed(true));
  };

  return createPortal((
    <div className="approve-fund-modal-layer" role="presentation">
      <button className="approve-fund-modal-scrim" type="button" aria-label={words.closeDocument} onClick={onClose} />
      <section className="approve-fund-modal document-preview-modal" role="dialog" aria-modal="true" aria-labelledby="document-preview-title">
        <button className="settings-drawer-close" type="button" aria-label={words.closeDocument} onClick={onClose} autoFocus>
          <img src="/assets/prototype-icons/close.svg" alt="" />
        </button>
        <header>
          <h2 id="document-preview-title">{title}</h2>
          {company && <span>{company}</span>}
        </header>
        <div className={`document-preview-panel${url && embedPdf ? " is-pdf" : ""}${url && !embedPdf && !isImage(document) ? " is-link" : ""}`}>
          {preview.loading ? <p role="status">{words.loading}</p>
            : preview.error || tabFailed ? <p role="alert">{words.failed}</p>
            // The PDF viewer's own toolbar and page list stay hidden (Chrome, Edge, Firefox).
            : embedPdf ? <iframe src={`${url}#toolbar=0&navpanes=0&view=FitH`} title={title} />
            : isImage(document) ? <img src={url} alt={title} />
            : <button className="primary-btn" type="button" onClick={openFresh}>{words.openDocument}</button>}
        </div>
        <footer>
          {url && (embedPdf || isImage(document)) && <button className="secondary-btn" type="button" onClick={openFresh}>{words.openInTab}</button>}
          <button className="secondary-btn" type="button" onClick={onClose}>{words.close}</button>
        </footer>
      </section>
    </div>
  ), window.document.body);
}
