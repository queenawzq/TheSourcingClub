/**
 * The three review emails' drafts, the design's templates as written. Only
 * the company's name and the list of open
 * items are filled in. Each builds one language; approval-message.mjs
 * draftLanguage decides which, and joins English and Chinese when members and
 * the company differ. The Chinese is a translation of her English, for her to check.
 */
const SIGN_OFF = {
  en: "Best regards,\nThe Sourcing Club Admin Team",
  zh: "祝好，\nThe Sourcing Club 管理团队",
};
const greeting = (name, language) => {
  const company = String(name ?? "").trim();
  if (language === "zh") return company ? `${company}团队你好，` : "你好，";
  return company ? `Hi ${company} team,` : "Hi there,";
};

/**
 * The greeting each draft opens with. The email layout puts it where its own
 * greeting goes, first under the title, and adds none of its own.
 */
export const DRAFT_GREETING = /^(?:Hi [^\n]+ team,|Hi there,|[^\n]+团队你好，|你好，)[ \t]*(?=\n|$)/;

/** `{ greeting, rest }`: a draft's opening greeting line, and the note after it. */
export function splitDraftGreeting(note) {
  const text = String(note ?? "").trim();
  const match = DRAFT_GREETING.exec(text);
  if (!match) return { greeting: "", rest: text };
  return { greeting: match[0].trim(), rest: text.slice(match[0].length).trim() };
}

export function needMoreInformationDraft(companyName, items, language = "en") {
  const list = items.map((item) => `- ${item}`).join("\n");
  return (language === "zh" ? [
    greeting(companyName, language),
    "我们很高兴地告诉你，The Sourcing Club 已经准备好上线！对于审核你的资料所延误的时间，我们深表歉意，并感谢你的耐心等待。",
    "为了帮助我们完成审核，请在你的资料中完成以下更新：",
    list,
    "完成并保存所需更新后，我们将继续审核你的资料。期待欢迎你加入 The Sourcing Club！",
    SIGN_OFF.zh,
  ] : [
    greeting(companyName, language),
    "We're excited to share that The Sourcing Club is ready to launch! We apologize for the delay in reviewing your profile and thank you for your patience.",
    "To help us complete your review, please make these updates in your profile:",
    list,
    "Once you've saved the required updates, we'll continue reviewing your profile. We look forward to welcoming you to The Sourcing Club!",
    SIGN_OFF.en,
  ]).join("\n\n");
}

/**
 * A reminder of a request the company has not answered: when it was asked,
 * then the same list (what was asked before, and anything open since) and the
 * same close as needMoreInformationDraft. `askedOn` is the date already in words.
 */
export function followUpDraft(companyName, askedOn, items, language = "en") {
  const list = items.map((item) => `- ${item}`).join("\n");
  // Nothing listable: the reminder asks for the earlier request as it was sent.
  const ask = items.length
    ? (language === "zh" ? ["为了帮助我们完成审核，请在你的资料中完成以下更新：", list] : ["To help us complete your review, please make these updates in your profile:", list])
    : [language === "zh" ? "请在你的资料中完成我们之前要求的更新。" : "Please complete the updates we asked for in your profile."];
  return (language === "zh" ? [
    greeting(companyName, language),
    `我们在${askedOn}请你更新资料，目前尚未收到你的更新，特此跟进。`,
    ...ask,
    "完成并保存所需更新后，我们将继续审核你的资料。期待欢迎你加入 The Sourcing Club！",
    SIGN_OFF.zh,
  ] : [
    greeting(companyName, language),
    `We're following up on our request of ${askedOn}. We haven't received the updates to your profile yet.`,
    ...ask,
    "Once you've saved the required updates, we'll continue reviewing your profile. We look forward to welcoming you to The Sourcing Club!",
    SIGN_OFF.en,
  ]).join("\n\n");
}

export function factoryApprovedDraft(companyName, language = "en") {
  return (language === "zh" ? [
    greeting(companyName, language),
    "你的工厂资料已通过审核，现在可以进入你的控制台。对于审核的延误，我们深表歉意，并感谢你在审核期间的耐心等待。",
    "The Sourcing Club 目前处于软启动阶段，因此你的控制台起初可能只有少量动态。我们仍在邀请品牌加入，随着品牌陆续加入并开始发布项目，你会看到更多动态。",
    "很高兴你成为我们首批工厂合作伙伴之一！",
    SIGN_OFF.zh,
  ] : [
    greeting(companyName, language),
    "Your factory profile has been approved, and you can now access your dashboard. We apologize for the delay and thank you for your patience during the review.",
    "The Sourcing Club is in its soft launch, so you may see limited activity in your dashboard at first. We're still onboarding brands, and you'll see more activity as they join and start posting projects.",
    "We're glad to have you on board as one of our first factory partners!",
    SIGN_OFF.en,
  ]).join("\n\n");
}

export function brandApprovedDraft(companyName, language = "en") {
  return (language === "zh" ? [
    greeting(companyName, language),
    "你的品牌资料已通过审核！对于审核的延误，我们深表歉意，并感谢你在我们审核资料期间的耐心等待。",
    "你现在可以登录控制台发布项目，并向工厂征询报价。我们正处于软启动阶段，随着我们继续邀请工厂合作伙伴加入，起初你可能只会看到少量动态。",
    "如果你有任何问题或需要入门帮助，欢迎给我们发邮件。很高兴你成为 The Sourcing Club 首批品牌之一！",
    SIGN_OFF.zh,
  ] : [
    greeting(companyName, language),
    "Your brand profile has been approved! We apologize for the delay and thank you for your patience while we reviewed your profile.",
    "You can now log in to your dashboard to post a project and request quotes from factories. We're in our soft launch, so you may see limited activity at first as we continue onboarding factory partners.",
    "If you have any questions or need help getting started, feel free to email us. We're glad to have you as one of the first brands on The Sourcing Club!",
    SIGN_OFF.en,
  ]).join("\n\n");
}

/**
 * A note as the company reads it in the app (the bell, the onboarding request
 * and finish card): the drafts' own greeting lines and sign-offs left out,
 * since those are a letter's and the screen already says who it is from. The
 * stored note and the email keep them. Anything staff typed stays.
 */
export function noteOnScreen(note) {
  const signOffs = Object.values(SIGN_OFF);
  return String(note ?? "")
    .replace(/\r\n?/g, "\n")
    .split(/\n{2,}/)
    .filter((block) => {
      const text = block.trim();
      return text && !DRAFT_GREETING.test(text) && !signOffs.includes(text);
    })
    .join("\n\n");
}
