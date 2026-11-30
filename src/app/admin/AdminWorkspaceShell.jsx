import React, { useState } from "react";
import { PrototypeSideNav } from "../../shared/ProfileShell.jsx";
import "../../prototype/styles.css";
import "../../factory-prototype/styles.css";
import "../../shared/profile-shell.css";
import "../../admin-prototype/styles.css";

export const adminWorkspaceNav = [
  { label: "Overview", icon: "home" },
  { label: "RFQs", icon: "rfq" },
  { label: "Quotes", icon: "projects" },
  { label: "Payments", icon: "billing" },
  { label: "Users", icon: "connections" },
  { label: "Verification", icon: "verification" },
  { label: "Settings", icon: "settings" },
];

/**
 * The nav with staff's own pages in it: a page that names `before` goes in
 * front of that item (Disputes sits before Settings, as Queena's preview has
 * it), the rest follow. Pages the nav already has are not added twice.
 */
export function withStaffPages(base, pages = []) {
  const items = [...base];
  const rest = [];
  for (const page of pages) {
    if (items.some((own) => own.label === page.label)) continue;
    const at = page.before ? items.findIndex((own) => own.label === page.before) : -1;
    if (at >= 0) items.splice(at, 0, page); else rest.push(page);
  }
  return [...items, ...rest];
}

const DISPUTES_PAGE = { label: "Disputes", icon: "disputes", href: "/app.html/admin/disputes", before: "Settings" };

export default function AdminWorkspaceShell({ children, onSignOut, preview = false, extraNav = [], active = "Payments" }) {
  const [collapsed, setCollapsed] = useState(() => typeof window !== "undefined" && Boolean(window.matchMedia?.("(max-width: 760px)").matches));
  const navigate = (label) => {
    if (label === active) return;
    if (label === "Payments") { window.location.href = "/app.html/admin/payments"; return; }
    const elsewhere = [DISPUTES_PAGE, ...extraNav].find((item) => item.label === label);
    if (elsewhere) { window.location.href = elsewhere.href; return; }
    const page = preview ? "/admin-prototype.html" : "/admin.html";
    window.location.assign(`${page}?screen=${encodeURIComponent(label.toLowerCase())}`);
  };
  return <div className={collapsed ? "app-shell nav-collapsed admin-app payments-workspace" : "app-shell admin-app payments-workspace"}>
    <PrototypeSideNav account={{ initials: "TS", name: "TSC Operations", type: "Admin workspace" }} active={active} ariaLabel="Admin workspace" collapsed={collapsed} navItems={withStaffPages(adminWorkspaceNav, [DISPUTES_PAGE, ...extraNav])} onNav={navigate} onProfile={() => navigate("Settings")} onToggle={() => setCollapsed(value => !value)} onSignOut={onSignOut} />
    {!collapsed && <button className="mobile-nav-backdrop" type="button" aria-label="Close navigation" onClick={() => setCollapsed(true)} />}
    {children}
  </div>;
}
