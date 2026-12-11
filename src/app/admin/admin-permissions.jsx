/**
 * The signed-in admin's permissions, read once per page and person, for the
 * console (admin.html) and the staff boards on app.html (/admin/*). See
 * src/shared/AdminPermissions.jsx for what the list does.
 */
import React, { useEffect, useState } from "react";
import { useAuth } from "../../lib/auth.jsx";
import { myAdminEmails } from "../../lib/domain/admin-team.js";
import { AdminPermissionsProvider } from "../../shared/AdminPermissions.jsx";

/** [] while loading (actions disabled), the list once read, null if it could not be read (enabled; the database decides). */
export function useMyAdminPermissions(enabled, userId) {
  const [permissions, setPermissions] = useState([]);
  useEffect(() => {
    setPermissions([]);
    if (!enabled) return undefined;
    let cancelled = false;
    myAdminEmails().then(
      (mine) => { if (!cancelled) setPermissions(mine?.permissions ?? []); },
      () => { if (!cancelled) setPermissions(null); },
    );
    return () => { cancelled = true; };
  }, [enabled, userId]);
  return permissions;
}

/** Around the app.html staff boards: the same list the console reads. */
export function AdminPermissionsScope({ children }) {
  const { user } = useAuth();
  const permissions = useMyAdminPermissions(Boolean(user?.id), user?.id);
  return <AdminPermissionsProvider value={permissions}>{children}</AdminPermissionsProvider>;
}
