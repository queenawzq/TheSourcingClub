import React from "react";

export function PrototypeSideNav({
  account,
  active,
  ariaLabel,
  collapsed,
  navItems,
  onNav,
  onProfile,
  onToggle,
  // Live mounts pass this; the prototypes pass nothing and draw no button.
  onSignOut,
  signOutLabel = "Log out"
}) {
  return (
    <aside className={collapsed ? "side-nav collapsed" : "side-nav"}>
      <button className="collapse-toggle" type="button" onClick={onToggle} aria-label={collapsed ? "Expand sidebar" : "Collapse sidebar"}>
        <img src={`/assets/prototype-icons/${collapsed ? "expand" : "collapse"}.svg`} alt="" />
      </button>
      {!collapsed && <img src="/assets/logo.svg" alt="The Sourcing Club" className="side-logo" />}
      <button className={collapsed ? "account-card collapsed-account" : "account-card"} type="button" aria-label={ariaLabel} onClick={onProfile}>
        <span>{account.initials}</span>
        <div>
          <strong>{account.name}</strong>
          <small>{account.type}</small>
        </div>
      </button>
      <nav>
        {navItems.map((item, index) => (
          <React.Fragment key={item.label}>
            {(index === 3 || index === 6) && <span className="nav-divider" />}
            <button
              className={item.label === active ? "active" : ""}
              type="button"
              onClick={() => onNav?.(item.label)}
              aria-label={item.badge ? `${item.ariaLabel || item.label}, ${item.badge} unread` : (item.ariaLabel || item.label)}
              title={collapsed ? item.label : undefined}
            >
              <img className="nav-icon" src={`/assets/prototype-icons/${item.icon}.svg`} alt="" />
              <span className="nav-label">{item.label}</span>
              {/* Live only: an unread count (the prototypes pass none). */}
              {item.badge ? <b className="nav-badge" aria-hidden="true">{item.badge > 99 ? "99+" : item.badge}</b> : null}
            </button>
          </React.Fragment>
        ))}
        {onSignOut && (
          <>
            <span className="nav-divider" />
            <button type="button" onClick={onSignOut} aria-label={signOutLabel} title={collapsed ? signOutLabel : undefined}>
              <img className="nav-icon" src="/assets/prototype-icons/logout.svg" alt="" />
              <span className="nav-label">{signOutLabel}</span>
            </button>
          </>
        )}
      </nav>
    </aside>
  );
}

export function ProfileOwnerBar({
  ariaLabel,
  editLabel = "Edit profile",
  isOwnerView,
  onEdit,
  onPublic,
  ownerText,
  previewText = "Public preview",
  profileLabel,
  publicLabel = "View as public"
}) {
  return (
    <section className="factory-profile-owner-bar">
      <div>
        <span>{profileLabel}</span>
        <strong>{isOwnerView ? ownerText : previewText}</strong>
      </div>
      <div className="factory-profile-view-toggle" role="tablist" aria-label={ariaLabel}>
        <button
          className={isOwnerView ? "active" : ""}
          type="button"
          onClick={onEdit}
          role="tab"
          aria-selected={isOwnerView}
        >
          {editLabel}
        </button>
        <button
          className={!isOwnerView ? "active" : ""}
          type="button"
          onClick={onPublic}
          role="tab"
          aria-selected={!isOwnerView}
        >
          {publicLabel}
        </button>
      </div>
    </section>
  );
}

export function ProfilePerformanceCard({ eyebrow, primary, primaryLabel, metrics }) {
  return (
    <section className="factory-profile-card factory-profile-performance">
      <div>
        <span>{eyebrow}</span>
        <strong>{primary}</strong>
        <p>{primaryLabel}</p>
      </div>
      <div className="factory-profile-score-grid">
        {metrics.map((metric) => (
          <ProfileMetric label={metric.label} value={metric.value} key={metric.label} />
        ))}
      </div>
    </section>
  );
}

export function ProfileMetric({ label, value, className = "" }) {
  return (
    <div className={className ? `metric ${className}` : "metric"}>
      <strong>{value}</strong>
      <span>{label}</span>
    </div>
  );
}

export function ProjectCardActions({
  actionLabel,
  actionsClassName = "project-actions",
  children,
  onAction,
  status,
  statusClassName = "",
  statusTone
}) {
  const statusClasses = ["project-status", "production-order-status", "shared-card-status", statusTone, statusClassName].filter(Boolean).join(" ");
  const actionClasses = ["shared-card-actions", actionsClassName].filter(Boolean).join(" ");

  return (
    <div className={actionClasses}>
      <span className={statusClasses}>{status}</span>
      <button className="primary-btn" type="button" onClick={onAction}>{actionLabel}</button>
      {children}
    </div>
  );
}

export function ProfileCardHeader({ title, editable = false, actionLabel = "Edit", onEdit }) {
  return (
    <div className="factory-profile-card-header">
      <h2>{title}</h2>
      {editable && <button className="factory-profile-edit-button" type="button" onClick={onEdit}>{actionLabel}</button>}
    </div>
  );
}

export function ProfileChipSection({ label, items }) {
  return (
    <div className="factory-profile-chip-section">
      <span>{label}</span>
      <div className="tag-row compact-tags">
        {items.map((item) => <span className="tag garment-tag" key={item}>{item}</span>)}
      </div>
    </div>
  );
}

export function ProfileDetailPair({ label, value }) {
  return (
    <div className="factory-detail-pair">
      <span>{label}</span>
      <strong>{value}</strong>
    </div>
  );
}

export function ProfileCompletionSummaryRow({ label, value }) {
  return (
    <div className="profile-completion-summary-row">
      <span>{label}</span>
      <strong>{value}</strong>
    </div>
  );
}

/** The status word's pill tone: checked by TSC, on file, or nothing yet. */
function verificationTone(status) {
  if (["Verified", "已验证"].includes(status)) return "is-verified";
  if (["Not uploaded", "未上传"].includes(status)) return "is-muted";
  if (["Rejected", "已拒绝"].includes(status)) return "warning";
  return "";
}

/**
 * One row of a profile's verification card in the live app: the name, its
 * status as a pill, and, where a file is on record, the whole row opens it
 * (view only, DocumentPreviewDialog). `value` rows (the registration number)
 * show their value as text, not a status.
 */
export function VerificationRow({ name, status, value = false, onOpen = null, openLabel = "View" }) {
  // An openable row's accessible name is its own visible text ("View
  // Business registration, Verified"), never a separate label: the vendor's
  // Chinese screens translate the page's text where it is drawn, which an
  // aria-label would miss.
  const content = (
    <>
      {onOpen ? <span className="verification-row-hidden">{openLabel} </span> : null}
      <strong title={name}>{name}</strong>
      {onOpen ? <span className="verification-row-hidden">, </span> : null}
      <span className="verification-row-end">
        {value ? <span className="verification-row-value">{status}</span> : <span className={`project-status verification-row-status ${verificationTone(status)}`.trim()}>{status}</span>}
        <span className="verification-row-arrow" aria-hidden="true">{onOpen ? "›" : ""}</span>
      </span>
    </>
  );
  return onOpen
    ? <button className="factory-profile-cert verification-row is-openable" type="button" onClick={onOpen}>{content}</button>
    : <div className="factory-profile-cert verification-row">{content}</div>;
}
