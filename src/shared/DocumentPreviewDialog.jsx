import React, { useCallback, useEffect, useState } from "react";
import { createPortal } from "react-dom";
import { urlFor } from "../lib/domain/documents.js";
import "./document-preview.css";

/**
 * A vendor's registration or certificate, view only, over the page: the
 * dialog frame of StepUpdatesModal, the document's name as its title, the
 * company under it, the file on a neutral panel. Private files get a
 * short-lived link (urlFor). Used on the brand's view of a vendor and on the
 * vendor's own profile.
 *
 * On a phone the file opens straight in a new tab instead: a phone's
 * browser draws no PDF inside a page (Android) or only its first page (iOS).
 * The tab is opened in the tap, since a browser blocks one opened later, and
 * sent to the file once its link is made; if the browser refuses the tab,
 * the dialog opens as on a computer.
 *
 * `useDocumentPreview()` gives `[open(document, title, company), dialog]`;
 * render `dialog`.
 */
export function useDocumentPreview() {
  const [preview, setPreview] = useState(null);
  const open = useCallback(async (document, title, company = "") => {
    if (!document) return;
    const tab = onPhone() ? window.open("", "_blank") : null;
    if (tab) {
      tab.opener = null;
      try {
        tab.location.href = await urlFor(document);
        return;
      } catch (error) {
        tab.close();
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
  const close = useCallback(() => setPreview(null), []);
  const dialog = preview ? <DocumentPreviewDialog preview={preview} onClose={close} /> : null;
  return [open, dialog];
}

const isPdf = (document) => document.mime_type === "application/pdf" || /\.pdf$/i.test(document.file_name ?? "");
const isImage = (document) => Boolean(document.mime_type?.startsWith("image/"));
const onPhone = () => Boolean(window.matchMedia?.("(max-width: 760px) and (pointer: coarse)").matches);

export default function DocumentPreviewDialog({ preview, onClose }) {
  const { document, url, company } = preview;
  const title = preview.title || "Document";
  const pdf = isPdf(document);
  // A phone whose browser refused the new tab still gets the button.
  const embedPdf = pdf && !onPhone();
  useEffect(() => {
    const onKey = (event) => event.key === "Escape" && onClose();
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);

  return createPortal((
    <div className="approve-fund-modal-layer" role="presentation">
      <button className="approve-fund-modal-scrim" type="button" aria-label="Close document" onClick={onClose} />
      <section className="approve-fund-modal document-preview-modal" role="dialog" aria-modal="true" aria-labelledby="document-preview-title">
        <button className="settings-drawer-close" type="button" aria-label="Close document" onClick={onClose}>
          <img src="/assets/prototype-icons/close.svg" alt="" />
        </button>
        <header>
          <h2 id="document-preview-title">{title}</h2>
          {company && <span>{company}</span>}
        </header>
        <div className={`document-preview-panel${url && embedPdf ? " is-pdf" : ""}${url && !embedPdf && !isImage(document) ? " is-link" : ""}`}>
          {preview.loading ? <p role="status">Loading document…</p>
            : preview.error ? <p role="alert">Couldn't open this document. Try again.</p>
            // The PDF viewer's own toolbar and page list stay hidden (Chrome, Edge, Firefox).
            : embedPdf ? <iframe src={`${url}#toolbar=0&navpanes=0&view=FitH`} title={title} />
            : isImage(document) ? <img src={url} alt={title} />
            : <a className="primary-btn" href={url} target="_blank" rel="noopener noreferrer">Open document</a>}
        </div>
        <footer>
          {url && (embedPdf || isImage(document)) && <a className="secondary-btn" href={url} target="_blank" rel="noopener noreferrer">Open in new tab</a>}
          <button className="secondary-btn" type="button" onClick={onClose}>Close</button>
        </footer>
      </section>
    </div>
  ), window.document.body);
}
