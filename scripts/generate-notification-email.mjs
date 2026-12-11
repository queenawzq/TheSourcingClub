/**
 * The email sent for an ordinary notification (a quote, a payment, a message,
 * a call). Built on the same frame as the designed onboarding and approval
 * emails: logo, white card with the blue bar, eyebrow, title, one button.
 *
 * The title and body are the notification's own words, as the bell shows
 * them, in the recipient's language: the frame around them is hand-written in
 * English and Chinese, and a Chinese reader's title and body come from
 * src/shared/notification-zh.mjs (no imports of its own, so this file stays
 * loadable on its own). Every link into the app carries `lang=zh` for a
 * Chinese reader, so the page it opens, and the sign-in before it, are in
 * Chinese.
 *
 * Self-contained on purpose: Vercel builds api/ on its own and a static
 * import from src/ stops the function starting, so the link rules are a copy
 * of `notificationLink` in src/shared/notification-link.mjs, and the dates a
 * copy of `notificationBody` and `notificationTitle` in
 * src/shared/notification-text.mjs. The smoke
 * test fails if either pair ever disagrees.
 */

import { zhDay, zhMoment, zhNotificationBody, zhNotificationTitle } from "../src/shared/notification-zh.mjs";

const escapeHtml = (value) => String(value ?? "")
  .replaceAll("&", "&amp;")
  .replaceAll("<", "&lt;")
  .replaceAll(">", "&gt;")
  .replaceAll('"', "&quot;")
  .replaceAll("'", "&#039;");

/** Same answers as notificationLink() in src/shared/notification-link.mjs. */
export function notificationPath(notification, { isFactory }) {
  const { subject_type: type, subject_id: id } = notification;
  // A payout change names no subject; the methods are on the factory's Payments page.
  if (notification.kind === "payout_method_changed" && isFactory) return "/payout";
  if (!id) return null;
  if (type === "rfq" && !isFactory && ["quote_received", "quote_withdrawn"].includes(notification.kind)) {
    return `/rfqs/${id}/quotes`;
  }
  if (type === "rfq") return isFactory ? `/browse/${id}` : `/rfqs/${id}`;
  if (type === "order") return `/orders/${id}`;
  if (type === "milestone" && notification.order_id) return `/orders/${notification.order_id}/milestones/${id}`;
  if (type === "payment" && notification.order_id) return `/orders/${notification.order_id}/payments/${id}`;
  if (type === "thread") return `/messages/${id}`;
  // Capacity is updated from the factory's dashboard.
  if (type === "capacity" && isFactory) return "/";
  // Credits are on the factory's Payments page.
  if (type === "credits" && isFactory) return "/payout?tab=credits";
  if (type === "org") return "/profile";
  if (type === "referral") return isFactory ? "/payout?tab=credits" : "/";
  return null;
}

/** Same answers as notificationBody() in src/shared/notification-text.mjs. */
export function notificationBody(notification, { timeZone, withZone = false, locale = "en" } = {}) {
  const body = String(notification?.body ?? "");
  const data = notification?.data ?? {};
  const zh = locale === "zh";
  const moment = (iso) => formatMoment(iso, timeZone, withZone, zh);

  // A message in the reader's language: `body` is the English the bell
  // shows, data.message_text both languages when it was translated.
  if (data.message_text?.[locale]) return String(data.message_text[locale]);

  // A Chinese reader: the database's sentences in Chinese, dates in the
  // reader's zone; English, whole, when a sentence is not one we know.
  if (zh) {
    if (data.starts_at && String(notification?.kind ?? "").startsWith("call_")) {
      const when = moment(data.starts_at);
      if (when) return body ? `${body} · ${when}` : when;
    }
    const deadline = data.quote_deadline ? moment(data.quote_deadline) : null;
    const translated = zhNotificationBody(notification, deadline ? { deadline } : {});
    if (translated != null) return translated;
  }

  if (data.quote_deadline && /Quotes close [^.]*\./.test(body)) {
    const when = moment(data.quote_deadline);
    if (when) return body.replace(/Quotes close [^.]*\./, `Quotes close ${when}.`);
  }
  if (data.starts_at && String(notification?.kind ?? "").startsWith("call_")) {
    const when = moment(data.starts_at);
    if (when) return body ? `${body} · ${when}` : when;
  }
  return body;
}

/** Same answers as notificationTitle() in src/shared/notification-text.mjs. */
export function notificationTitle(notification, { timeZone, now = new Date(), locale = "en" } = {}) {
  const zh = locale === "zh";
  const title = String(notification?.title ?? "");
  const due = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(notification?.data?.due_on ?? ""));
  const stem = / is due (?:today|tomorrow|in \d+ days)$/.exec(title);
  const stored = zh ? zhNotificationTitle(notification) ?? title : title;
  if (notification?.kind !== "milestone_due_soon" || !due || !stem) return stored;
  const today = calendarDay(now, timeZone);
  if (!today) return stored;
  const days = Math.round((Date.UTC(+due[1], +due[2] - 1, +due[3]) - today) / 86400000);
  if (zh) {
    const step = title.slice(0, stem.index).replace(/^"(.*)"$/, "“$1”");
    const when = days < 0 ? `已于 ${zhDay(notification.data.due_on)} 到期`
      : days === 0 ? "今天到期" : days === 1 ? "明天到期" : `${days} 天后到期`;
    return `${step}${when}`;
  }
  const words = days < 0
    ? `was due ${new Intl.DateTimeFormat("en-US", { month: "short", day: "numeric", timeZone: "UTC" }).format(Date.UTC(+due[1], +due[2] - 1, +due[3]))}`
    : `is due ${days === 0 ? "today" : days === 1 ? "tomorrow" : `in ${days} days`}`;
  return `${title.slice(0, stem.index)} ${words}`;
}

/** The day `now` falls on in the zone, as UTC midnight of that date; null for a bad value. */
function calendarDay(now, timeZone) {
  const date = new Date(now);
  if (Number.isNaN(date.getTime())) return null;
  const options = { year: "numeric", month: "numeric", day: "numeric" };
  let parts;
  try {
    parts = new Intl.DateTimeFormat("en-US", { ...options, ...(timeZone ? { timeZone } : {}) }).formatToParts(date);
  } catch {
    // An unknown zone name: count from the UTC day rather than not at all.
    parts = new Intl.DateTimeFormat("en-US", { ...options, timeZone: "UTC" }).formatToParts(date);
  }
  const part = (type) => Number(parts.find((each) => each.type === type)?.value);
  return Date.UTC(part("year"), part("month") - 1, part("day"));
}

function formatMoment(iso, timeZone, withZone, zh = false) {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return null;
  if (zh) return zhMoment(date, timeZone, withZone);
  const options = { weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" };
  if (withZone) options.timeZoneName = "short";
  const language = "en-US";
  try {
    return new Intl.DateTimeFormat(language, { ...options, ...(timeZone ? { timeZone } : {}) }).format(date);
  } catch {
    return new Intl.DateTimeFormat(language, { ...options, timeZone: "UTC" }).format(date);
  }
}

// Each switch's name is the designed Settings label; the Chinese is the
// factory prototype's own hand-written translation where one exists.
const copy = {
  en: {
    eyebrow: {
      rfq: (isFactory) => (isFactory ? "New RFQ matches" : "New quote activity"),
      payments: () => "Payment and approval requests",
      messages: () => "Messages and call invites",
      account: () => "Account security",
      profile: () => "Company profile",
    },
    greeting: (name) => (name ? `Hi ${name},` : "Hi,"),
    lead: (company) => `There is an update for ${company} on The Sourcing Club.`,
    cta: "Open in The Sourcing Club",
    ctaFallback: "Open The Sourcing Club",
    why: (company, setting) =>
      `You’re receiving this because ${company} has “${setting}” emails turned on. Anyone with Settings access can turn them off in Settings → Notifications.`,
    whyAlways: (company) =>
      `Sent to everyone at ${company}.`,
    questions: "Questions? Reply to this email or contact",
  },
  zh: {
    eyebrow: {
      rfq: (isFactory) => (isFactory ? "新的询价匹配" : "新的报价动态"),
      payments: () => "付款和审批请求",
      messages: () => "消息和通话邀请",
      account: () => "账户安全",
      profile: () => "公司资料",
    },
    greeting: (name) => (name ? `${name} 你好，` : "你好，"),
    lead: (company) => `${company} 在 The Sourcing Club 有一条新动态。`,
    cta: "在 The Sourcing Club 中查看",
    ctaFallback: "打开 The Sourcing Club",
    whyAlways: (company) =>
      `已发送给 ${company} 的所有成员。`,
    why: (company, setting) =>
      `你收到这封邮件，是因为 ${company} 开启了“${setting}”邮件通知。拥有设置权限的成员可以在 设置 → 通知 中关闭。`,
    questions: "有问题？直接回复此邮件，或联系",
  },
};

/**
 * The designed frame: logo, white card with the blue bar, eyebrow, greeting,
 * title, body, one button, footer. Shared by every email built here.
 */
/**
 * The inbox's preview line: the body's first paragraph, cut short. Never the
 * whole body hidden again, and no zero-width padding after it: hidden copy of
 * the message and runs of invisible characters are both spam-filter signals
 * (an invite Gmail filed in Spam had both, Nov 6).
 */
function preheaderOf(body, title) {
  const first = String(body || title || "").split(/\n/)[0].trim();
  return first.length > 140 ? `${first.slice(0, 139).trimEnd()}…` : first;
}

function emailHtml({ locale, title, eyebrow, greeting, body, url, cta, why, questions }, env) {
  return `<!doctype html>
<html lang="${locale}">
  <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <meta name="x-apple-disable-message-reformatting">
    <title>${escapeHtml(title)}</title>
    <style>
      @media only screen and (max-width: 620px) {
        .email-shell { width: 100% !important; }
        .email-pad { padding-left: 22px !important; padding-right: 22px !important; }
        .email-title { font-size: 24px !important; line-height: 30px !important; }
        .email-footer { padding-left: 22px !important; padding-right: 22px !important; }
      }
    </style>
  </head>
  <body style="margin:0;padding:0;background:#F1F4F8;color:#0B1020;font-family:'Satoshi',Arial,Helvetica,sans-serif;">
    <div style="display:none;max-height:0;overflow:hidden;opacity:0;color:transparent;">${escapeHtml(preheaderOf(body, title))}</div>
    <table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0" style="background:#F1F4F8;">
      <tr>
        <td align="center" style="padding:36px 14px;">
          <table class="email-shell" role="presentation" width="600" cellspacing="0" cellpadding="0" border="0" style="width:600px;max-width:600px;">
            <tr>
              <td style="padding:0 0 16px 4px;">
                <img src="${escapeHtml(env.logoUrl)}" width="104" height="44" alt="The Sourcing Club" style="display:block;width:104px;height:44px;border:0;outline:none;text-decoration:none;object-fit:contain;">
              </td>
            </tr>
            <tr>
              <td style="background:#FFFFFF;border:1px solid #D7E0EA;border-radius:8px;overflow:hidden;">
                <table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0">
                  <tr><td style="height:4px;line-height:4px;background:#1A4DF2;font-size:0;">&nbsp;</td></tr>
                  <tr>
                    <td class="email-pad" style="padding:34px 40px 36px;">
                      <p style="margin:0 0 10px;font-size:12px;line-height:16px;font-weight:700;color:#5A6B87;text-transform:uppercase;">${escapeHtml(eyebrow)}</p>
                      <p style="margin:0 0 14px;font-size:15px;line-height:23px;color:#5A6B87;">${escapeHtml(greeting)}</p>
                      <h1 class="email-title" style="margin:0 0 12px;font-size:28px;line-height:34px;font-weight:800;color:#0B1020;">${escapeHtml(title)}</h1>
                      ${body ? `<p style="margin:0 0 24px;font-size:15px;line-height:23px;color:#5A6B87;white-space:pre-wrap;">${escapeHtml(body)}</p>` : ""}
                      <table role="presentation" cellspacing="0" cellpadding="0" border="0">
                        <tr>
                          <td align="center" bgcolor="#1A4DF2" style="border-radius:34px;">
                            <a href="${escapeHtml(url)}" style="display:inline-block;padding:11px 20px;color:#FFFFFF;text-decoration:none;font-size:13px;line-height:18px;font-weight:700;">${escapeHtml(cta)}</a>
                          </td>
                        </tr>
                      </table>
                    </td>
                  </tr>
                </table>
              </td>
            </tr>
            <tr>
              <td class="email-footer" style="padding:20px 4px 0;color:#5A6B87;">
                ${questions ? `<p style="margin:0 0 6px;font-size:12px;line-height:18px;">${escapeHtml(questions)} <a href="mailto:${escapeHtml(env.supportEmail)}" style="color:#1A4DF2;text-decoration:none;">${escapeHtml(env.supportEmail)}</a>${locale === "zh" ? "。" : "."}</p>` : ""}
                <p style="margin:0;font-size:11px;line-height:17px;">${escapeHtml(why)}<br>The Sourcing Club · ${escapeHtml(env.companyAddress)}</p>
              </td>
            </tr>
          </table>
        </td>
      </tr>
    </table>
  </body>
</html>`;

}

/**
 * @param row  one claimed outbox row (claim_notification_emails), or sample data
 * @param env  { appUrl, logoUrl, supportEmail, companyAddress }
 * @returns {{ subject: string, html: string, text: string }}
 */
/**
 * A link into the app for this recipient: a vendor's opens the vendor sign-in
 * when it is signed out, and a Chinese reader's opens in Chinese (the sign-in
 * page and the app read `lang`). The route survives signing in.
 */
export function appLink(url, { isFactory = false, locale = "en" } = {}) {
  const query = [isFactory ? "portal=factory" : null, locale === "zh" ? "lang=zh" : null].filter(Boolean).join("&");
  if (!query) return url;
  return `${url}${url.includes("?") ? "&" : "?"}${query}`;
}

export function notificationEmail(row, env) {
  const locale = row.locale === "zh" ? "zh" : "en";
  const t = copy[locale];
  const isFactory = row.org_type === "factory";
  const company = row.org_name || (locale === "zh" ? "你的公司" : "your company");
  const setting = t.eyebrow[row.category]?.(isFactory) ?? "";
  const path = notificationPath(row, { isFactory });
  // A vendor's link opens the vendor sign-in when it is signed out; the
  // route survives signing in, as the path is kept. A Chinese reader's opens
  // in Chinese.
  const url = appLink(`${env.appUrl}/app.html${path ?? ""}`, { isFactory, locale });
  const cta = path ? t.cta : t.ctaFallback;
  // Dates in the recipient's saved zone, named; UTC, named, when unknown.
  const title = notificationTitle(row, { timeZone: row.time_zone || "UTC", locale }).trim() || t.lead(company);
  const body = notificationBody(row, { timeZone: row.time_zone || "UTC", withZone: true, locale }).trim();
  const why = row.category === "account" || row.category === "profile" ? t.whyAlways(company) : t.why(company, setting);

  const text = [
    t.greeting(row.recipient_name),
    "",
    title,
    body,
    "",
    `${cta}: ${url}`,
    "",
    why,
    `${t.questions} ${env.supportEmail}${locale === "zh" ? "。" : "."}`,
  ].filter((line, index, lines) => line !== "" || lines[index - 1] !== "").join("\n");

  const html = emailHtml({
    locale, title, eyebrow: setting, greeting: t.greeting(row.recipient_name), body, url, cta, why, questions: t.questions,
  }, env);

  // A step update names its order in the subject: several orders can have a step of the same name.
  const subject = row.kind === "milestone_update" && row.order_number ? `${title} · ${row.order_number}` : title;
  return { subject, html, text };
}

const inviteCopy = {
  factory: {
    eyebrow: "Invitation",
    title: (inviter) => `${inviter} invited you to The Sourcing Club`,
    body: "The Sourcing Club connects factories with brands looking for production. Create your factory's account, complete your profile, and once TSC verifies it you get 500 credits to send quotes.",
    zh: (inviter) => `${inviter} 邀请你加入 The Sourcing Club。创建工厂账户并完成资料，通过 TSC 验证后即可获得 500 报价额度。`,
    cta: "Create your factory account",
  },
  brand: {
    eyebrow: "Invitation",
    title: (inviter) => `${inviter} invited you to The Sourcing Club`,
    body: "The Sourcing Club helps brands find verified factories, compare quotes and run production orders in one place. Create your brand's account to get started.",
    zh: null,
    cta: "Create your brand account",
  },
};

/**
 * The invite one company sends another (api/send-invite). The sender's own
 * message is quoted as plain text. It promises the invited company only
 * what the product gives it: a factory's 500 credits on verification, and
 * for a brand nothing in money, since the brand discount is not decided.
 *
 * @param invite  { inviterName, kind: "factory" | "brand", message }
 * @param env     { appUrl, logoUrl, supportEmail, companyAddress }
 */
export function inviteEmail(invite, env) {
  const kind = invite.kind === "factory" ? "factory" : "brand";
  const t = inviteCopy[kind];
  const inviter = String(invite.inviterName ?? "").trim() || "A company";
  const title = t.title(inviter);
  const note = String(invite.message ?? "").trim().slice(0, 1000);
  // The button says "Create your … account", so it opens sign-up, not Log in.
  const url = `${env.appUrl}/app.html?${kind === "factory" ? "portal=factory&" : ""}mode=signup`;
  const body = [note ? `“${note}”` : null, t.body, t.zh?.(inviter)].filter(Boolean).join("\n\n");
  const why = `You received this because someone at ${inviter} entered this address. If you weren't expecting it, you can ignore it: nothing was set up for you.`;
  const questions = "Questions? Reply to this email, or contact";

  const text = [title, "", body, "", `${t.cta}: ${url}`, "", why, `${questions} ${env.supportEmail}.`].join("\n");
  const html = emailHtml({ locale: "en", title, eyebrow: t.eyebrow, greeting: "Hello,", body, url, cta: t.cta, why, questions }, env);
  return { subject: title, html, text };
}

// The design's permission names (Settings → Roles & access), as the invitee
// will see them on their own Settings page.
const permissionLabels = {
  rfqFlow: { brand: "Quote flow", factory: "RFQ flow" },
  approve: { brand: "Approve samples" },
  releaseFunds: { brand: "Release funds" },
  addUpdate: { factory: "Add update" },
  settingsAccess: { brand: "Settings access", factory: "Settings access" },
};
const permissionLabelsZh = {
  rfqFlow: "询价与报价", addUpdate: "发布进度", settingsAccess: "设置权限",
};

/**
 * Joining a teammate's company (api/send-team-invite). Not the invite one
 * company sends another (inviteEmail above): this one adds a person to an
 * existing company, with the permissions the inviter chose. It names them,
 * because they are what the person will be able to do.
 *
 * @param invite  { companyName, kind, inviterName, inviteeName, title, permissions[], email, expiresAt }
 * @param env     { appUrl, logoUrl, supportEmail, companyAddress }
 */
export function teamInviteEmail(invite, env) {
  const kind = invite.kind === "factory" ? "factory" : "brand";
  const company = String(invite.companyName ?? "").trim() || "A company";
  const inviter = String(invite.inviterName ?? "").trim();
  // A person named like their company would read "Acme invited you to join Acme".
  const title = inviter && inviter.toLowerCase() !== company.toLowerCase()
    ? `${inviter} invited you to join ${company} on The Sourcing Club`
    : `You're invited to join ${company} on The Sourcing Club`;
  const labels = (invite.permissions ?? []).map((key) => permissionLabels[key]?.[kind]).filter(Boolean);
  const can = labels.length
    ? `You'll be able to use: ${labels.join(", ")}.`
    : "You'll be able to read the company's requests, orders and messages. An owner can give you more in Settings.";
  const role = String(invite.title ?? "").trim();
  // A date the invitation runs to, in UTC like every server-written day.
  const expires = invite.expiresAt
    ? new Date(invite.expiresAt).toLocaleDateString("en-US", { month: "long", day: "numeric", year: "numeric", timeZone: "UTC" })
    : null;
  const zh = kind === "factory"
    ? `${inviter || company} 邀请你加入 ${company} 的 The Sourcing Club 团队。你的权限：${
        (invite.permissions ?? []).map((key) => permissionLabelsZh[key]).filter(Boolean).join("、") || "查看询价、订单和消息"
      }。请点击下方按钮，用此邮箱 (${invite.email}) 设置密码或登录，即可加入。`
    : null;
  const body = [
    `${company} works with ${kind === "factory" ? "brands" : "factories"} on The Sourcing Club${role ? `, and has added you as ${role}` : ""}. ${can}`,
    `Use the button below to create a password or log in with this address (${invite.email}), and you'll join ${company}.${expires ? ` It is open until ${expires}.` : ""}`,
    zh,
  ].filter(Boolean).join("\n\n");
  // The id tells the page who was invited to what. The sample in Test emails has none.
  const url = invite.id
    ? `${env.appUrl}/app.html?invite=${invite.id}`
    : `${env.appUrl}/app.html${kind === "factory" ? "?portal=factory" : ""}`;
  const cta = "Accept the invitation";
  const why = `You received this because someone at ${company} entered this address. If you weren't expecting it, you can ignore it: you will not be added unless you accept.`;
  const questions = "Questions? Reply to this email, or contact";
  const name = String(invite.inviteeName ?? "").trim();
  const greeting = name ? `Hello ${name},` : "Hello,";

  const text = [title, "", greeting, "", body, "", `${cta}: ${url}`, "", why, `${questions} ${env.supportEmail}.`].join("\n");
  const html = emailHtml({ locale: "en", title, eyebrow: "Team invitation", greeting, body, url, cta, why, questions }, env);
  return { subject: title, html, text };
}

// The admin permissions (Admin Settings → Admins), as the invitee will see them.
export const ADMIN_PERMISSION_LABELS = {
  reviews: "Reviews",
  payments: "Payments",
  messages: "Messages",
  admins: "Admins",
};

/**
 * Joining TSC's admin team (api/admin-invite). The link carries the
 * invitation's token; the page it opens signs the person in or up with this
 * address, then adds them. The sample in Test emails has no token.
 *
 * @param invite  { token, inviterName, permissions[], email, expiresAt }
 * @param env     { subjectPrefix?, appUrl, logoUrl, supportEmail, companyAddress }
 */
export function adminInviteEmail(invite, env) {
  const inviter = String(invite.inviterName ?? "").trim();
  const title = inviter
    ? `${inviter} invited you to the TSC admin team`
    : "You're invited to the TSC admin team";
  const labels = (invite.permissions ?? []).map((key) => ADMIN_PERMISSION_LABELS[key]).filter(Boolean);
  const can = labels.length
    ? `Your permissions: ${labels.join(", ")}.`
    : "You'll be able to view the admin workspace. An admin can add permissions in Settings.";
  const expires = invite.expiresAt
    ? new Date(invite.expiresAt).toLocaleDateString("en-US", { month: "long", day: "numeric", year: "numeric", timeZone: "UTC" })
    : null;
  const body = [
    `As an admin, you'll work in The Sourcing Club's admin workspace. ${can}`,
    `Use the button below to create a password or log in with this address (${invite.email}).${expires ? ` The invitation is open until ${expires}.` : ""}`,
  ].join("\n\n");
  const url = invite.token
    ? `${env.appUrl}/admin.html?admin_invite=${encodeURIComponent(invite.token)}`
    : `${env.appUrl}/admin.html`;
  const cta = "Accept the invitation";
  const why = "You received this because a TSC admin entered this address. If you weren't expecting it, you can ignore it: you will not be added unless you accept.";
  const questions = "Questions? Reply to this email, or contact";

  const text = [title, "", "Hello,", "", body, "", `${cta}: ${url}`, "", why, `${questions} ${env.supportEmail}.`].join("\n");
  const html = emailHtml({ locale: "en", title, eyebrow: "Admin invitation", greeting: "Hello,", body, url, cta, why, questions }, env);
  return { subject: `${env.subjectPrefix ?? ""}${title}`, html, text };
}

// ---------------------------------------------------------------------------
// Emails to platform staff (admin_email_outbox)
// ---------------------------------------------------------------------------

const ADMIN_PAYOUT_ROUTE = { wise: "Wise", paypal: "PayPal", bank: "bank transfer", tazapay: "Tazapay" };

/** What a company is, in staff's words. A vendor picks manufacturer or trading company after signing up. */
export function adminCompanyKind(row) {
  if (row.org_type === "brand") return "brand";
  if (row.vendor_kind === "trading_company") return "trading company";
  if (row.vendor_kind === "manufacturer") return "factory";
  return "vendor";
}

function adminMoney(cents, currency = "USD") {
  if (cents == null || cents === "") return null;
  const amount = Number(cents);
  if (!Number.isFinite(amount)) return null;
  try {
    return new Intl.NumberFormat("en-US", { style: "currency", currency: currency || "USD" }).format(amount / 100);
  } catch {
    return `${(amount / 100).toFixed(2)} ${currency}`;
  }
}

/**
 * The words and the link for one staff email. Null for a kind this file does
 * not know (the row is skipped rather than sent empty).
 */
export function adminEmailContent(row, appUrl) {
  const data = row.data ?? {};
  const company = String(row.org_name ?? "").trim() || "A company";
  const kind = adminCompanyKind(row);
  const amount = adminMoney(data.amount_cents, data.currency);
  const review = `${appUrl}/admin.html?screen=review&profile=${encodeURIComponent(row.org_id ?? "")}`;
  const payments = (tab) => `${appUrl}/app.html/admin/payments${tab ? `?tab=${encodeURIComponent(tab)}` : ""}`;

  switch (row.kind) {
    case "company_created": {
      const person = String(row.owner_name ?? "").trim();
      const email = String(row.owner_email ?? "").trim();
      const by = email ? (person ? `Signed up by ${person} (${email}).` : `Signed up with ${email}.`) : "";
      return {
        eyebrow: "New sign-up",
        title: `New ${kind} sign-up: ${company}`,
        body: [`${company} created a ${kind} account.`, by].filter(Boolean).join(" "),
        cta: "View users",
        url: `${appUrl}/admin.html?screen=users`,
      };
    }
    case "profile_submitted":
      return {
        eyebrow: "Verification",
        title: `${company} sent its profile for review`,
        body: `${company} (${kind}) finished signing up and is waiting in the verification queue.`,
        cta: "Open the review",
        url: review,
      };
    case "profile_resubmitted":
      return {
        eyebrow: "Verification",
        title: `${company} sent its profile back for review`,
        body: `${company} (${kind}) updated its profile and sent it back for review.`,
        cta: "Open the review",
        url: review,
      };
    case "rfq_published": {
      const title = String(row.rfq_title ?? "").trim() || "Untitled request";
      const id = String(row.subject_id ?? "");
      return {
        eyebrow: "New RFQ",
        title: `New RFQ from ${company}: ${title}`,
        body: `${company} published “${title}”.`,
        cta: "Open the RFQ",
        // The console names a request by its short reference (ref() in
        // live-admin-adapter.js); rfq_id says which one when two share it.
        url: `${appUrl}/admin.html?screen=rfq-detail&rfq=RFQ-${encodeURIComponent(id.slice(0, 8))}&rfq_id=${encodeURIComponent(id)}`,
      };
    }
    case "withdrawal_requested": {
      const route = ADMIN_PAYOUT_ROUTE[data.provider];
      return {
        eyebrow: "Payments",
        title: `Withdrawal to approve: ${company}`,
        body: `${company} asked to withdraw ${amount ?? "its balance"}${route ? ` by ${route}` : ""}.`,
        cta: "Open withdrawals",
        url: payments("withdrawals"),
      };
    }
    case "payout_failed":
      return {
        eyebrow: "Payments",
        title: `Payout not completed: ${company}`,
        body: data.order_number
          ? `The payout of ${amount ?? "a step"} to ${company} for order ${data.order_number} was not completed.`
          : `A withdrawal of ${amount ?? "its balance"} by ${company} was not completed.`,
        cta: "Open payments",
        url: payments(data.tab),
      };
    case "refund_failed": {
      const order = data.order_number ? `order ${data.order_number}` : "an order";
      return {
        eyebrow: "Payments",
        title: `Refund failed: ${data.order_number ?? company}`,
        body: data.cause === "cancelled"
          ? `${data.order_number ? `Order ${data.order_number}` : "The order"} is cancelled and the refund of ${amount ?? "its payment"} to ${company} failed. TSC still holds the money.`
          : `A refund of ${amount ?? "a payment"} to ${company} on ${order} failed. TSC still holds the money.`,
        cta: "Open payments",
        url: payments(data.tab),
      };
    }
    default:
      return null;
  }
}

/**
 * The email one admin gets for one event (claim_admin_emails). English: it is
 * read by staff. Same frame as every other email here.
 * @returns {{ subject, html, text }}, or null for an unknown kind
 */
export function adminEmail(row, env) {
  const content = adminEmailContent(row, env.appUrl);
  if (!content) return null;
  const name = String(row.recipient_name ?? "").trim();
  const greeting = name ? `Hi ${name},` : "Hi,";
  const why = "Sent to every platform admin of The Sourcing Club.";
  const text = [greeting, "", content.title, content.body, "", `${content.cta}: ${content.url}`, "", why].join("\n");
  let html = emailHtml({
    locale: "en", title: content.title, eyebrow: content.eyebrow, greeting, body: content.body,
    url: content.url, cta: content.cta, why, questions: null,
  }, env);
  // An order number never breaks at its hyphen on a phone. In the body only:
  // <title> and the hidden preview line are text, not markup.
  const order = String(row.data?.order_number ?? "").trim();
  if (order) {
    const hidden = html.indexOf('<div style="display:none');
    const at = html.indexOf("</div>", hidden) + "</div>".length;
    const shown = escapeHtml(order);
    html = html.slice(0, at) + html.slice(at).replaceAll(shown, `<span style="white-space:nowrap;">${shown}</span>`);
  }
  // A test site's staff email says so, so nobody acts on it as a customer's.
  const subject = `${env.subjectPrefix ?? ""}${content.title}`;
  return { subject, html, text };
}
