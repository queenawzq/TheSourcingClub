/**
 * What the signed-in admin may change (20261211100000): `reviews`,
 * `payments`, `messages`, `admins`. The database refuses every guarded write
 * on its own; this only draws the controls it would refuse as disabled, with
 * the reason as their tooltip, so an admin sees at a glance what they cannot
 * do. Pages stay readable.
 *
 * No provider (the prototypes, the design previews) means everything is
 * allowed, as before. Live, the provider holds the list: [] while it loads
 * (nothing is drawn live before it is known), null if it could not be read
 * (everything stays enabled; the database still refuses).
 */
import React, { createContext, useContext } from "react";

export const ADMIN_PERMISSION_LABELS = { reviews: "Reviews", payments: "Payments", messages: "Messages", admins: "Admins" };

/** "" when `permissions` is null or holds `key`; otherwise the tooltip. */
export function adminPermissionLock(permissions, key) {
  if (!permissions || permissions.includes(key)) return "";
  return `Only an admin with the ${ADMIN_PERMISSION_LABELS[key] ?? key} permission can change this.`;
}

const AdminPermissionsContext = createContext(null);
export const AdminPermissionsProvider = AdminPermissionsContext.Provider;

/** The tooltip for a control that needs `key`, or "" when it is allowed. */
export function useAdminLock(key) {
  return adminPermissionLock(useContext(AdminPermissionsContext), key);
}

/**
 * A button for a write that needs `need`: disabled with the tooltip when the
 * admin lacks it, otherwise exactly the button it replaces.
 */
export function LockedButton({ need, disabled, title, ...props }) {
  const lock = useAdminLock(need);
  return <button {...props} disabled={disabled || Boolean(lock) || undefined} title={lock || title} />;
}
