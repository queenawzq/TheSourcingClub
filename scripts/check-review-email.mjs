/**
 * Queena's shape for "ask for changes" (Nov 5): a summary, bullets of what to
 * upload, a friendly close. Pins that a note staff typed becomes that in the
 * real builder, that nothing typed is lost or unescaped, and that Test emails
 * shows the same shape, so the sample cannot go back to one sentence.
 */
import { readFileSync } from "node:fs";
import { accountApprovedEmail, declinedEmail, needsInformationEmail } from "./generate-account-approved-email.mjs";
import { noteHasList, parseReviewNote, reviewNoteHtml, reviewNoteText } from "../src/shared/review-note.mjs";

let failures = 0;
const check = (name, ok, detail = "") => {
  if (!ok) {
    failures += 1;
    console.error(`FAIL  ${name}${detail ? `: ${detail}` : ""}`);
  }
};
const list = (note) => parseReviewNote(note).filter((block) => block.type === "list").flatMap((block) => block.items);

for (const [typed, text] of [
  ["- item", "item"], ["* item", "item"], ["• item", "item"], ["•item", "item"], ["· item", "item"],
  ["・营业执照", "营业执照"], ["– item", "item"], ["— item", "item"], ["－ 营业执照", "营业执照"],
  ["1. item", "item"], ["1) item", "item"], ["1、营业执照", "营业执照"], ["（1）营业执照", "营业执照"],
  ["(2) item", "item"], ["一、营业执照", "营业执照"], ["十二、营业执照", "营业执照"],
]) check(`"${typed}" is a list item`, list(typed).join() === text, JSON.stringify(parseReviewNote(typed)));

for (const typed of ["-5 units", "well-made", "2026 年", "-", "- ", "1.5 kg of cotton", "2026. Next", "*important*", "3.5"]) {
  check(`"${typed}" is not a list item`, !noteHasList(typed), JSON.stringify(parseReviewNote(typed)));
}

const shaped = "Summary line.\r\n\r\n- First\r\n\r\n- Second\r\n  carries on\r\n\r\nWe look forward to it.";
const blocks = parseReviewNote(shaped);
check("summary, one list, close", blocks.map((block) => block.type).join() === "paragraph,list,paragraph", JSON.stringify(blocks));
check("a blank line keeps one list", blocks[1]?.items?.length === 2);
check("an indented line joins its item", blocks[1]?.items?.[1] === "Second carries on");
check("a note of markers only keeps its words", parseReviewNote("-\n-").flatMap((block) => block.lines ?? block.items).join() === "-,-");

const evil = '<script>alert(1)</script>\n\n- <img src=x onerror="alert(1)"> & more\n1. "quoted"';
const evilHtml = reviewNoteHtml(evil);
check("nothing typed reaches HTML unescaped", !/<script|<img/.test(evilHtml), evilHtml);
check("the ampersand is escaped", evilHtml.includes("&amp; more"));
check("numbers keep their place", reviewNoteHtml("3. third").includes('start="3"'));
check("Chinese is marked as Chinese", reviewNoteHtml("- 营业执照").startsWith('<div lang="zh">'));
check("English is not", !reviewNoteHtml("- licence").includes("lang="));

const note = "Nearly there.\n\n- Registration\n- Website\n\nWe look forward to it.";
const options = { companyName: "A & B Ltd", recipientName: "", locale: "en", loginUrl: "https://tsc.test/app.html", note };
const needs = needsInformationEmail(options);
check("the request has one introduction: the note's", !/We've reviewed|What we need from you/.test(needs.html + needs.text), needs.text);
check("the request still says which company", needs.text.includes("About A & B Ltd") && /About A &amp; B Ltd/.test(needs.html));
check("the request has a real list", /<ul[^>]*>.*Registration.*Website.*<\/ul>/s.test(needs.html));
check("the request's text part is exactly as typed", needs.text.includes(note));
check("the request is in the designed frame", needs.html.includes("email-shell") && needs.html.includes("<img"));
check("the company name is escaped", needs.html.includes("A &amp; B Ltd"));

const declined = declinedEmail({ ...options, note: "The name differs.\n\n- Licence" });
check("the decline has the logo and the frame", declined.html.includes("email-shell") && declined.html.includes("<img"));
check("the decline carries its reason", /Reason given.*The name differs.*<ul/s.test(declined.html) && declined.text.includes("The name differs."));
check("the decline's subject", declined.subject === "We could not verify your profile");
const noReason = declinedEmail({ ...options, note: "" });
check("a decline with no reason draws no empty card", !noReason.html.includes("Reason given") && !noReason.text.includes("Reason given"));
check("the decline in Chinese", declinedEmail({ ...options, locale: "zh" }).subject === "你的资料未能通过审核");

const approved = accountApprovedEmail({ ...options, note: "" });
check("an approval with no note has no note box", !approved.html.includes("A note from our team"));

// The approval pop-up's suggested messages: each reaches the email as typed, in its own box.
// Chinese follows the English only for a vendor likely to read it; a brand's is English.
// The bell draws text only: "- " lines read as the bullets the pop-ups promise, nothing else changes.
check("bell text: dashes become bullets", reviewNoteText("Welcome.\n\n- Add photos\n- Add capacity") === "Welcome.\n\n• Add photos\n• Add capacity");
check("bell text: numbered stays numbered", reviewNoteText("1. One\n2. Two") === "1. One\n2. Two");
check("bell text: a sentence is unchanged", reviewNoteText("Order 30 - 40 units.") === "Order 30 - 40 units.");
check("bell text: empty is empty", reviewNoteText(null) === "");
const { needMoreInformationDraft, factoryApprovedDraft, brandApprovedDraft } = await import("../src/shared/review-email-templates.mjs");
const { suggestedApprovalMessage, readsChinese, draftLanguage } = await import("../src/shared/approval-message.mjs");
for (const [reader, expected] of [
  [{ countryCode: "CN" }, true], [{ countryCode: "hk" }, true], [{ countryCode: "TW" }, true], [{ countryCode: "MO" }, true],
  [{ countryCode: "TR" }, false], [{ countryCode: "PT", locales: ["en"] }, false], [{}, false],
  [{ countryCode: "GB", locales: ["en", "zh"] }, true], [{ countryCode: null, locales: ["zh-CN"] }, true],
]) check(`reads Chinese: ${JSON.stringify(reader)}`, readsChinese(reader) === expected);
const hasChinese = (text) => /[\u4e00-\u9fff]/.test(text);
// The items are the checks' own English; the rest of a draft is one language.
const proseOf = (text) => text.split("\n").filter((line) => !line.startsWith("- ")).join("\n");
const hasLatinProse = (text) => /[A-Za-z]{4,}/.test(proseOf(text).replace(/The Sourcing Club/g, "").replace(/Acme/g, ""));
// One language per company, never two: Chinese in CN/HK/TW/MO or when every member who chose a language chose 中文.
// Members who chose differently: the company's language wins. A member who never chose (null) does not count.
for (const [reader, expected] of [
  [{ countryCode: "CN", locales: ["zh"] }, "zh"], [{ countryCode: "CN", locales: ["zh-CN", "zh"] }, "zh"],
  [{ countryCode: "TR", locales: ["en", null] }, "en"], [{ countryCode: "US", locales: [] }, "en"],
  [{ countryCode: "HK", locales: ["en"] }, "zh"], [{ countryCode: "CN", locales: [null] }, "zh"], [{ countryCode: "CN", locales: [] }, "zh"],
  [{ countryCode: "GB", locales: ["en", "zh"] }, "en"], [{ countryCode: "GB", locales: ["zh-CN"] }, "zh"], [{ countryCode: "GB", locales: ["zh", null] }, "zh"],
]) check(`draft language ${JSON.stringify(reader)}: ${expected}`, draftLanguage(reader) === expected, draftLanguage(reader));
check("draft language is never \"both\"", [{}, { countryCode: "HK", locales: ["en", "zh"] }, { countryCode: "US", locales: ["zh", "en"] }].every((reader) => ["en", "zh"].includes(draftLanguage(reader))));
for (const type of ["Brand", "Factory", "Trading company"]) {
  for (const reader of [{ countryCode: "CN", locales: ["zh"] }, { countryCode: "TR", locales: ["en"] }, { countryCode: "HK", locales: ["en"] }, { countryCode: "CN", locales: [null] }]) {
    const message = suggestedApprovalMessage(type, { companyName: "Acme", ...reader });
    const language = draftLanguage(reader);
    const label = `${type} (${reader.countryCode}/${reader.locales})`;
    const draft = type === "Brand" ? brandApprovedDraft("Acme", language) : factoryApprovedDraft("Acme", language);
    check(`${label}'s suggested message has no "TSC"`, !/\bTSC\b/.test(message));
    check(`${label}'s message is Queena's template, ${language} only`, message === draft
      && (language === "zh" ? !hasLatinProse(message) && hasChinese(message) : !hasChinese(message)));
  }
}
check("an empty company name greets \"Hi there,\" / \"你好，\"", suggestedApprovalMessage("Brand", { companyName: " ", countryCode: "US" }).startsWith("Hi there,\n")
  && suggestedApprovalMessage("Brand", { companyName: "", countryCode: "CN", locales: ["zh"] }).startsWith("你好，\n")
  && !/your team|your 团队/.test(needMoreInformationDraft("", ["x"], "en") + needMoreInformationDraft("", ["x"], "zh")));
for (const language of ["en", "zh"]) {
  const request = needMoreInformationDraft("Acme", ["Upload your licence (Verification)."], language);
  check(`the request draft (${language}) is one language, the list kept`, language === "zh" ? hasChinese(request) && !hasLatinProse(request) : !hasChinese(request));
  for (const [label, build, note] of [
    ["Need more information", needsInformationEmail, request],
    ["factory approved", accountApprovedEmail, factoryApprovedDraft("Acme", language)],
    ["brand approved", accountApprovedEmail, brandApprovedDraft("Acme", language)],
  ]) {
    for (const locale of ["en", "zh"]) {
      const email = build({ ...options, locale, note });
      check(`${label} (${language} draft, ${locale} layout): the draft's own words arrive once`, email.text.split(note.split("\n")[0]).length === 2);
    }
  }
}
// Exactly one greeting in each of the three emails whose note is Queena's text (hers; the layout adds none).
const count = (text, part) => text.split(part).length - 1;
for (const language of ["en", "zh"]) {
  const own = language === "zh" ? "Acme团队你好，" : "Hi Acme team,";
  for (const [label, build, note] of [
    ["Need more information", needsInformationEmail, needMoreInformationDraft("Acme", ["Upload your licence (Verification)."], language)],
    ["factory approved", accountApprovedEmail, factoryApprovedDraft("Acme", language)],
    ["brand approved", accountApprovedEmail, brandApprovedDraft("Acme", language)],
  ]) {
    for (const locale of ["en", "zh"]) {
      const email = build({ ...options, locale, recipientName: "Pat", note });
      const layoutOwn = (text) => count(text, "Hi Pat,") + count(text, "Pat 你好，");
      check(`${label} (${language} draft, ${locale} layout): exactly one greeting, the draft's own`,
        count(email.text, own) === 1 && count(email.html, own.replace("'", "&#039;")) === 1 && layoutOwn(email.text) === 0 && layoutOwn(email.html) === 0, email.text.slice(0, 120));
      // It opens the email: the first line of the text, and right under the title in the page, before the intro and the note.
      const body = email.html.slice(email.html.indexOf("</h1>"));
      const next = note.split("\n\n")[1].split("\n")[0];
      check(`${label} (${language} draft, ${locale} layout): the greeting opens the email`,
        email.text.startsWith(`${own}\n\n`) && body.indexOf(own) > 0 && body.indexOf(own) < body.indexOf(next.replace("'", "&#039;")) && body.indexOf(own) < body.indexOf("<table"), email.text.slice(0, 80));
    }
  }
}
// In the app (bell, onboarding request, finish card) a draft reads without its letter's greeting and sign-off.
{
  const { noteOnScreen } = await import("../src/shared/review-email-templates.mjs");
  for (const language of ["en", "zh"]) {
    for (const draft of [needMoreInformationDraft("Acme", ["Upload your licence (Verification)."], language), factoryApprovedDraft("Acme", language), brandApprovedDraft("", language)]) {
      const shown = noteOnScreen(draft);
      check(`on screen (${language}): no greeting, no sign-off, the rest kept`, !/Hi (Acme team|there),|团队你好，|^你好，|Best regards|祝好/m.test(shown) && shown.length > 40 && draft.includes(shown.split("\n\n")[0]), shown.slice(0, 80));
    }
  }
  check("on screen: a note staff typed is untouched", noteOnScreen("Hi Acme team, please send the licence.\n\n- Licence") === "Hi Acme team, please send the licence.\n\n- Licence");
  for (const [file, use] of [["src/app/home/use-activity.jsx", "noteOnScreen(notificationBody("], ["src/app/onboarding/ReviewRequestPanel.jsx", "noteOnScreen(note)"], ["src/app/onboarding/review-completion.js", "noteOnScreen(note)"]]) {
    check(`${file} shows the note without the letter's greeting and sign-off`, readFileSync(new URL(`../${file}`, import.meta.url), "utf8").includes(use));
  }
}
// A note staff edited down to no greeting keeps the layout's own.
check("an edited note with no greeting keeps the layout's greeting", accountApprovedEmail({ ...options, recipientName: "Pat", note: "Welcome aboard." }).html.includes("Hi Pat,"));
check("a decline keeps the layout's greeting", declinedEmail({ ...options, recipientName: "Pat", note: "Hi Acme team, we could not." }).html.includes("Hi Pat,"));
check("the brand's message works in the bell too (no \"this email\")", !/this email/i.test(suggestedApprovalMessage("Brand")));
check("Test emails sends the factory's suggested message", /"review-approved-message"[\s\S]{0,400}suggestedApprovalMessage\("Factory"/.test(readFileSync(new URL("../api/send-test-email.js", import.meta.url), "utf8")));

// Test emails: its sample is parsed from the file, so importing it needs no keys.
const testEmails = readFileSync(new URL("../api/send-test-email.js", import.meta.url), "utf8");
for (const locale of ["en", "zh"]) {
  const sample = testEmails.match(new RegExp(`${locale}: "((?:[^"\\\\]|\\\\.)*\\\\n\\\\n- (?:[^"\\\\]|\\\\.)*)"`))?.[1];
  const parsed = sample ? parseReviewNote(JSON.parse(`"${sample}"`)).map((block) => block.type).join() : "";
  check(`Test emails' ${locale} sample is summary, list, close`, parsed === "paragraph,list,paragraph", parsed);
}
check("Test emails sends the sample for a request", /needs_information", locale, name, SAMPLE_REQUEST/.test(testEmails));

const suggest = await import("../api/suggest-review-request.js");
const ITEMS = ["Upload your licence (Verification)."];
const draft = needMoreInformationDraft("Acme", ITEMS);
check("the request draft is Queena's template, with the name and the list", draft.startsWith("Hi Acme team,\n\nWe're excited to share that The Sourcing Club is ready to launch!") && draft.includes("make these updates in your profile:\n\n- Upload your licence (Verification).\n\nOnce you've saved the required updates") && draft.endsWith("Best regards,\nThe Sourcing Club Admin Team"), draft);
check("the factory approved draft is her template", factoryApprovedDraft("Acme").includes("Your factory profile has been approved, and you can now access your dashboard.") && factoryApprovedDraft("Acme").startsWith("Hi Acme team,"));
check("the brand approved draft is her template", brandApprovedDraft("Acme").includes("Your brand profile has been approved!") && brandApprovedDraft("Acme").startsWith("Hi Acme team,"));

// F15: a company under review sees only its onboarding steps, so nothing else may be asked.
const asked = (label, result, detail, type = "Factory") => suggest.requestItem({ label, result, detail }, type);
for (const [why, item] of [
  ["a member address on the domain", asked("Contact domain", "Review", "No member address uses acme.com.")],
  ["a public-provider address", asked("Contact domain", "Review", "Every member address uses a public email provider, so nothing corroborates acme.com.")],
  ["no address on file", asked("Contact domain", "Missing", "No member email address is on file, so a decision cannot be sent.")],
  ["a registration waiting for staff", asked("Business registration", "Review", "Uploaded 06 Nov 2026. Not yet reviewed. Contents are not checked against any registry.")],
  ["terms already signed", asked("Terms accepted", "Clear", "Signed")],
  ["certificates all on file", asked("Certification evidence", "Review", "2 claimed, 2 with a document, 0 already verified.")],
  ["a check nobody mapped", asked("A new check", "Missing", "Something")],
]) check(`the company is not asked about ${why}`, item === null, item);
check("a missing website is asked for", /website.*Factory details/.test(asked("Contact domain", "Missing", "No website was given, so member addresses cannot be compared against one.")));
check("a brand is sent to its own sections", /Trust/.test(asked("Business registration", "Missing", "", "Brand")));
check("a trading company has no walkthrough section", !/walkthrough/i.test(asked("Production evidence", "Missing", "0 files", "Trading company")));
// The AI truth test (Dec 1): a missing licence is asked for, never put under "Not asked".
{
  const licence = suggest.requestItems([{ label: "Licence", result: "No licence uploaded", detail: "Business registration" }], "Factory", "zh");
  check("a missing licence is asked for, in the draft's language", licence.items.length === 1 && /商业登记证书/.test(licence.items[0]) && !licence.notAsked.includes("Licence"), licence);
  const en = suggest.requestItem({ label: "Licence", result: "No licence uploaded", detail: "Business registration" }, "Factory");
  check("and in English", /Upload a clear scan or photo of your original business registration certificate/.test(en ?? ""), en);
  const screen = readFileSync(new URL("../src/admin-prototype/main.jsx", import.meta.url), "utf8");
  check("a vendor's blank profile fields reach the draft", /label === "Company details" && !\["Verified", "Clear"\]\.includes\(result\)/.test(screen));
}
check("missing fields are named", /Fill in your website, MOQ/.test(asked("Company details", "Review", "Not filled in: website, MOQ.")));
check("one missing field reads as one", asked("Company details", "Review", "Not filled in: website.") === 'Fill in your website: your profile marks it "Not added yet".', asked("Company details", "Review", "Not filled in: website."));
check("several missing fields read as several", /marks each one/.test(asked("Company details", "Review", "Not filled in: MOQ, website. Onboarding was never submitted.")));

// The re-test on the preview: the website was asked for twice, from two checks.
const NO_WEBSITE = { label: "Contact domain", result: "Missing", detail: "No website was given, so member addresses cannot be compared against one." };
const companyGap = (fields) => ({ label: "Company details", result: "Review", detail: `Not filled in: ${fields}.` });
const DUPLICATE = { label: "Duplicate company signal", result: "Review", detail: "Shares a legal name or website domain with at least one other company on the platform." };
// Nov 12: the score card's weak sub-checks become what the company can do, never the registry.
check("the score card's unreadable licence asks for the original", /original business registration certificate/.test(asked("Licence", "Can't be read", "Business registration") ?? ""));
check("but never the registry, which is staff's to check", asked("Official registry", "Not checked yet", "Business registration") === null);
check("weak photos ask for their own", /own facility/.test(asked("Photos", "None of the 4 is their own", "Company information") ?? ""));
check("an expired certificate asks for the current one", /current certificate for GOTS/.test(asked("GOTS", "Expired on the issuer's list", "Certification evidence") ?? ""));
const twice = suggest.requestItems([companyGap("website"), NO_WEBSITE], "Factory");
check("a missing website is one bullet", twice.items.length === 1 && twice.items[0].includes("website"), twice.items);
check("the merged check is not reported as not asked", twice.notAsked.length === 0, twice.notAsked);
const order = suggest.requestItems([NO_WEBSITE, companyGap("MOQ, website")], "Factory");
check("it is one bullet in either order, the other fields kept", order.items.length === 1 && /MOQ, website/.test(order.items[0]), order.items);
const alone = suggest.requestItems([NO_WEBSITE], "Factory");
check("the website is still asked for when only Contact domain says so", alone.items.length === 1 && /website/.test(alone.items[0]), alone.items);
const other = suggest.requestItems([companyGap("MOQ"), NO_WEBSITE], "Factory");
check("a website no field names keeps its own bullet", other.items.length === 2, other.items);
const checked = suggest.requestItems([companyGap("website"), DUPLICATE], "Factory");
check("the website is not asked for again by the duplicate check", checked.items.filter((item) => /website/.test(item)).length === 1 && checked.items.some((item) => /legal company name is correct/.test(item)), checked.items);
const full = suggest.requestItems([DUPLICATE], "Factory");
check("the duplicate check names both when both are filled in", /legal company name and website are correct/.test(full.items[0] ?? ""), full.items);
const notTheirs = suggest.requestItems([{ label: "Contact domain", result: "Review", detail: "No member address uses acme.com." }], "Factory");
check("what the company cannot do is still reported as not asked", notTheirs.notAsked.join() === "Contact domain" && !notTheirs.items.length, notTheirs);

// Nov 13: a brand in the factory layout is still asked for details, terms and images, never its optional registration.
{
  const { brandRequestGaps } = await import("../src/shared/brand-verification.mjs");
  const willow = [
    ["Business registration", "Missing", 0, "No business registration document has been uploaded."],
    ["Company details", "Missing", 13, "Not filled in: business email, website, year founded."],
    ["Terms accepted", "Missing", 0, "No signed terms acceptance is recorded for this company."],
    ["Contact domain", "Missing", 0, "No website was given, so member addresses cannot be compared against one."],
    ["Duplicate company signal", "Clear", 100, "No other company on the platform shares this legal name or website domain."],
    ["Brand evidence", "Review", 50, "2 image or walkthrough file(s) uploaded."],
  ];
  const brand = suggest.requestItems(brandRequestGaps(willow), "Brand");
  check("a brand is asked to fill in its missing details", brand.items.some((item) => /Fill in your business email, website, year founded/.test(item)), brand.items);
  check("a brand is no longer asked to sign the terms", !brand.items.some((item) => /terms/i.test(item)) && !brand.notAsked.includes("Terms accepted"), brand);
  check("a brand is asked for images of its products", brand.items.some((item) => /images or a video showing your own products/.test(item)), brand.items);
  check("a brand is never asked for its optional registration", !brand.items.some((item) => /registration/i.test(item)) && !brand.notAsked.length, brand);
  const done = suggest.requestItems(brandRequestGaps([["Business registration", "Missing", 0, ""], ["Company details", "Clear", 100, "Every profile field asked for is filled in."], ["Terms accepted", "Clear", 100, "Signed"], ["Brand evidence", "Clear", 100, "4 files"]]), "Brand");
  check("a complete brand has nothing to ask", done.items.length === 0 && done.notAsked.length === 0, done);
  const rejected = suggest.requestItems(brandRequestGaps([["Business registration", "Rejected", 0, "The most recent registration was rejected."]]), "Brand");
  check("a rejected registration is still asked for again", /new business registration certificate.*Trust/.test(rejected.items[0] ?? ""), rejected.items);
  check("the score card's optional registration row asks nothing", asked("Registration document", "Not uploaded (optional for brands)", "Business registration", "Brand") === null);
  const note = needMoreInformationDraft("Willow", brand.items);
  check("the brand's draft lists its asks in Queena's template", /- Fill in your/.test(note) && !/Sign the terms/.test(note) && !/registration/i.test(note.split("profile:")[1] ?? ""), note);
}

// One language per draft and per email: no Chinese in English, no Latin sentence in Chinese. Names
// (the company's, The Sourcing Club, a certificate's, TSC's postal address), email addresses and links are not sentences.
const NAMES = /The Sourcing Club|Acme|OEKO-TEX|BSCI|New York, USA|https?:\/\/\S+|[\w.+-]+@[\w.-]+/g;
function mixedLanguage(text, language) {
  const words = String(text).replace(NAMES, " ");
  if (language === "zh") return words.match(/[A-Za-z]{3,}(?:[\s,.'-]+[A-Za-z]{2,})+/)?.[0] ?? null;
  return words.match(/[\u3400-\u9fff]+/)?.[0] ?? null;
}
check("the language check catches English in Chinese and Chinese in English",
  mixedLanguage("请上传营业执照。Please upload it.", "zh") && mixedLanguage("Please upload 营业执照.", "en") && !mixedLanguage("请上传 OEKO-TEX 证书，发至 a@b.com。", "zh"));

// Dec 20: after an earlier request, "Suggest with AI" drafts a reminder of it instead of nothing.
{
  const { followUpDraft, splitDraftGreeting } = await import("../src/shared/review-email-templates.mjs");
  const deps = { parseReviewNote, splitDraftGreeting };
  const ASKED = "Please upload your business licence and two or three photos of your production floor, then confirm your profile.";
  const decision = { kind: "decision", at: "2026-12-14T10:00:00Z", data: { state: "needs_information", note: ASKED } };
  check("an unanswered request is open", suggest.openRequest([decision, { kind: "submitted", at: "2026-12-01T00:00:00Z" }]).request?.note === ASKED);
  check("a request answered by sending the profile back is not", suggest.openRequest([{ kind: "resubmitted", at: "2026-12-15T00:00:00Z" }, decision]).request === null);
  check("a later approval closes it", suggest.openRequest([{ kind: "decision", at: "2026-12-16T00:00:00Z", data: { state: "approved" } }, decision]).request === null);
  check("no history, no request", suggest.openRequest([]).request === null && suggest.openRequest(null).request === null);
  check("a note with no list is reused as one item, as written", suggest.earlierItems(ASKED, "en", deps).join() === ASKED);
  const drafted = needMoreInformationDraft("Acme", ["Upload your licence (Verification).", "Add photos (Factory context)."]);
  check("a drafted note gives back its own list, not its greeting or close", suggest.earlierItems(drafted, "en", deps).join("|") === "Upload your licence (Verification).|Add photos (Factory context).", suggest.earlierItems(drafted, "en", deps));
  const both = `${drafted}\n\n${needMoreInformationDraft("Acme", ["上传你的执照（验证）。"], "zh")}`;
  check("a note in two languages gives each draft only its own language", suggest.earlierItems(both, "zh", deps).join() === "上传你的执照（验证）。" && suggest.earlierItems(both, "en", deps).length === 2);
  const HARBOUR = "1. A clear scan of your certificate of commercial registration. The number cannot be read.\n2. Your current OEKO-TEX certificate.\n3. A website or a public listing for the company.";
  check("a registration already asked for is not asked again", suggest.askedBefore("Upload a clear scan or photo of your original business registration certificate (Verification).", HARBOUR));
  check("nor a website", suggest.askedBefore('Fill in your website: your profile marks it "Not added yet".', HARBOUR));
  check("photos the note never asked for are added", !suggest.askedBefore("Add photos of your own facility and products, taken by you (Factory context).", HARBOUR));
  check("a registration certificate is not a certification", !suggest.askedBefore("Upload the certificate for each certification you listed (Verification).", "Upload your business registration certificate."));
  check("a field the note never named is added", !suggest.askedBefore('Fill in your MOQ, website: your profile marks each one "Not added yet".', HARBOUR));
  // A letter without a list: only its asks come back, never its greeting, closing, name or the template's own lines.
  const LETTERS = [
    ["Dear …, a closing line and a first name", "Dear Mr. Wang,\n\nPlease upload your business licence.\n\nWe look forward to hearing from you.\n\nBest regards,\nYoussef", "en", ["Please upload your business licence."]],
    ["Hello … Thanks, a name, in one paragraph", "Hello,\nCould you send the certificate?\nThanks,\nJohn", "en", ["Could you send the certificate?"]],
    ["Sincerely, a full name and a team", "Please add your address.\n\nSincerely,\nJohn Smith\nTSC Operations", "en", ["Please add your address."]],
    ["the request template with its dashes removed", "Hi X team,\n\nWe're excited to share that The Sourcing Club is ready to launch! We apologize for the delay in reviewing your profile and thank you for your patience.\n\nTo help us complete your review, please make these updates in your profile:\n\nPlease upload your licence.\n\nOnce you've saved the required updates, we'll continue reviewing your profile. We look forward to welcoming you to The Sourcing Club!\n\nBest regards,\nThe Sourcing Club Admin Team", "en", ["Please upload your licence."]],
    ["a Chinese letter: 您好, 谢谢, 此致 敬礼", "王总您好，\n\n请上传营业执照。\n\n谢谢！\n此致\n敬礼", "zh", ["请上传营业执照。"]],
    ["the same Chinese letter, for an English draft: nothing in Chinese", "王总您好，\n\n请上传营业执照。\n\n谢谢！\n此致\n敬礼", "en", []],
    ["Chinese pleasantries with 请 are not asks", "你好，\n\n请上传营业执照。\n\n如有问题请随时联系我们。", "zh", ["请上传营业执照。"]],
    ["nor in a list", "你好，\n\n- 请上传营业执照。\n- 请随时与我们联系\n- 如需帮助请告知", "zh", ["请上传营业执照。"]],
    ["nor in the same line", "你好，\n\n请上传营业执照。如需帮助请告知。欢迎随时咨询。", "zh", ["请上传营业执照。"]],
    ["a signature as a dash line after a letter", "Hi team,\n\nPlease add photos of your factory.\n\nThanks!\n\n— youssef", "en", ["Please add photos of your factory."]],
    ["a signature as a dash line, capitalised", "Hi team,\n\nPlease add photos of your factory.\n\n- John", "en", ["Please add photos of your factory."]],
    ["a signature at the end of the list itself", "Hi,\n\n- please add photos\n- youssef", "en", ["please add photos"]],
    ["a signature with the team's name", "Hi,\n\n- please add photos\n- John, TSC", "en", ["please add photos"]],
    ["a list with a letter around it", "Dear Mr. Wang,\n\n- Upload your business licence\n- Add photos\n\nWe look forward to hearing from you.\nKind regards,\nAnna Chen", "en", ["Upload your business licence", "Add photos"]],
    ["a greeting and nothing else", "Hi Harbour Line Apparel team,", "en", []],
    ["a lead-in with nothing after it", "Thank you for submitting your profile. Before we can verify Harbour Line Apparel we need a few more things from you:", "en", []],
  ];
  for (const [why, note, language, expected] of LETTERS) {
    const got = suggest.earlierItems(note, language, deps);
    check(`a letter is reduced to its asks: ${why}`, JSON.stringify(got) === JSON.stringify(expected), got);
  }
  const nothingListed = followUpDraft("Acme", "December 14, 2026", []);
  check("a request with nothing to list still gets its reminder, as one bullet that does not repeat the date",
    nothingListed.includes("We're following up on our request of December 14, 2026.") && nothingListed.includes("\n- Complete the updates we asked for in our earlier request.\n") && nothingListed.split("December 14").length === 2, nothingListed);
  const nothingListedZh = followUpDraft("Acme", "2026年12月14日", [], "zh");
  check("and in Chinese", nothingListedZh.includes("\n- 完成我们上次请求中列出的更新。\n") && nothingListedZh.split("2026年12月14日").length === 2, nothingListedZh);

  // Every request draft has one shape: a short summary, bullets of what to upload or do, a short close (then the sign-off).
  // A paragraph of prose, a second list, or a bullet that is a greeting, pleasantry, sign-off or name fails.
  const SIGN_OFF_START = /^(?:Best regards|祝好)/;
  const sentenceCount = (text) => (text.match(/[^.!?。！？]+(?:[.!?。！？]+|$)/g) ?? []).filter((part) => part.trim()).length;
  const shapeProblems = (draft) => {
    const blocks = parseReviewNote(splitDraftGreeting(draft).rest)
      .filter((block) => !(block.type === "paragraph" && SIGN_OFF_START.test(block.lines[0])));
    const at = blocks.findIndex((block) => block.type === "list");
    const problems = [];
    if (at < 0 || blocks.filter((block) => block.type === "list").length !== 1) problems.push("not exactly one list");
    const before = blocks.slice(0, at);
    const after = blocks.slice(at + 1);
    if (before.length < 1 || before.length > 2) problems.push(`summary of ${before.length} paragraphs`);
    if (after.length !== 1) problems.push(`close of ${after.length} paragraphs`);
    for (const block of [...before, ...after]) {
      const text = block.lines.join(" ");
      if (sentenceCount(text) > 2) problems.push(`a paragraph: ${text.slice(0, 50)}`);
    }
    for (const item of blocks[at]?.items ?? []) if (suggest.isPleasantry(item)) problems.push(`a bullet that asks nothing: ${item}`);
    return problems;
  };
  const DRAFTS = [
    ["the first request", needMoreInformationDraft("Acme", ["Upload your licence (Verification).", "Add photos (Factory context)."])],
    ["the first request in Chinese", needMoreInformationDraft("Acme", ["请上传你的商业登记证书（验证）。"], "zh")],
    ["the follow-up", followUpDraft("Acme", "December 14, 2026", [ASKED])],
    ["the follow-up in Chinese", followUpDraft("Acme", "2026年12月14日", ["请上传营业执照。"], "zh")],
    ["the follow-up with nothing listable", followUpDraft("Acme", "December 14, 2026", [])],
    ["the follow-up with nothing listable, in Chinese", followUpDraft("Acme", "2026年12月14日", [], "zh")],
    ...LETTERS.flatMap(([why, note, language]) => ["en", "zh"].map((lang) => [`the follow-up to ${why} (${lang})`,
      followUpDraft("Acme", lang === "zh" ? "2026年12月14日" : "December 14, 2026", suggest.earlierItems(note, lang, deps), lang)])),
  ];
  for (const [why, draft] of DRAFTS) {
    const problems = shapeProblems(draft);
    check(`${why} is a summary, bullets and a close`, problems.length === 0, problems);
    const lang = /(?:in Chinese|\(zh\))$/.test(why) ? "zh" : "en";
    check(`${why} is in one language (${lang})`, !mixedLanguage(draft, lang), mixedLanguage(draft, lang));
  }
  // The check itself catches both failures.
  check("the shape check fails a prose draft", shapeProblems("Hi Acme team,\n\nWe looked at your profile. It is missing a licence. Please upload it soon.\n\nThanks.").length > 0);
  check("the shape check fails a bullet that is a name or a pleasantry",
    shapeProblems(followUpDraft("Acme", "December 14, 2026", ["Upload your licence.", "Youssef"])).length > 0
    && shapeProblems(followUpDraft("Acme", "December 14, 2026", ["We look forward to hearing from you."])).length > 0
    && shapeProblems(followUpDraft("Acme", "2026年12月14日", ["谢谢！"], "zh")).length > 0);
  // The reader's day, not UTC's: 23:30Z on Nov 30 is Dec 1 in China; 02:00Z on Dec 1 is still Nov 30 in Los Angeles.
  check("a China company reads the date on its own day", suggest.askedOnWords("2026-11-30T23:30:00Z", "en", suggest.readerTimeZone("CN", "America/Los_Angeles")) === "December 1, 2026");
  check("a company in a country of several zones reads it on the reviewer's day", suggest.askedOnWords("2026-12-01T02:00:00Z", "en", suggest.readerTimeZone("US", "America/Los_Angeles")) === "November 30, 2026");
  check("the Chinese date too", suggest.askedOnWords("2026-11-30T23:30:00Z", "zh", suggest.readerTimeZone("CN")) === "2026年12月1日");
  check("an unknown zone falls back to UTC, never throws", suggest.readerTimeZone("US", "Not/AZone") === "UTC" && suggest.askedOnWords("2026-11-30T23:30:00Z", "en", "Not/AZone") === "November 30, 2026");
  check("the date is in words", suggest.askedOnWords("2026-12-14T10:00:00Z") === "December 14, 2026" && suggest.askedOnWords("2026-12-14T10:00:00Z", "zh") === "2026年12月14日");
  const reminder = followUpDraft("Acme", "December 14, 2026", [ASKED]);
  check("the reminder says when it was asked, lists it, and keeps the template's close", reminder.startsWith("Hi Acme team,\n\nWe're following up on our request of December 14, 2026.")
    && reminder.includes(`profile:\n\n- ${ASKED}\n\nOnce you've saved`) && reminder.endsWith("Best regards,\nThe Sourcing Club Admin Team"), reminder);
  check("the reminder parses as summary, list, close, sign-off", parseReviewNote(splitDraftGreeting(reminder).rest).map((block) => block.type).join() === "paragraph,list,paragraph,paragraph");
  check("the Chinese reminder is Chinese", /^Acme团队你好，\n\n我们在2026年12月14日请你更新资料/.test(followUpDraft("Acme", "2026年12月14日", ["上传"], "zh")));
}

// A Chinese draft is Chinese all through: its items too (the profile's own field names stay as they are).
{
  const gapsZh = [
    { label: "Business registration", result: "Missing", detail: "" },
    { label: "Company details", result: "Review", detail: "Not filled in: website, MOQ." },
    { label: "Certification evidence", result: "Review", detail: "2 claimed, 0 with a document" },
    { label: "Production evidence", result: "Missing", detail: "" },
  ];
  for (const type of ["Factory", "Brand", "Trading company"]) {
    const zh = suggest.requestItems(gapsZh, type, "zh").items;
    const en = suggest.requestItems(gapsZh, type, "en").items;
    check(`${type}: every item has a Chinese version, and no English words`, zh.length === en.length && zh.length > 0 && zh.every((item) => /[\u4e00-\u9fff]/.test(item) && !/[A-Za-z]{3,}/.test(item)), zh);
    const draft = needMoreInformationDraft("Acme", zh, "zh");
    check(`${type}: the Chinese request draft has no English prose`, !/[A-Za-z]{4,}/.test(draft.replace(/The Sourcing Club/g, "").replace(/Acme/g, "")), draft);
  }
  // Every field a profile can be missing has a Chinese name.
  const fields = "MOQ, business email, business type, country, headquarters, introduction, lead time, legal name, location, order size, team size, website, year founded";
  const items = suggest.requestItems([{ label: "Company details", result: "Review", detail: `Not filled in: ${fields}.` }], "Factory", "zh").items;
  check("every missing field is named in Chinese", items.length === 1 && !/[A-Za-z]{3,}/.test(items[0].replace(/MOQ/g, "")), items);
}

// One language per company in the review emails too: a member who never chose gets the company's language.
{
  const { companyReaders, inReadersLanguage, messageFor } = await import("../api/_review-decision-sender.js");
  const { draftLanguage: languageOf } = await import("../src/shared/approval-message.mjs");
  // A service that answers the four reads the sender makes.
  const fakeService = ({ country, type = "factory", profiles }) => ({
    from: (table) => {
      const answer = {
        factory_profiles: { data: type === "factory" ? { country_code: country } : null, error: null },
        brand_profiles: { data: type === "brand" ? { country_code: country } : null, error: null },
        org_members: { data: profiles.map((profile) => ({ user_id: profile.id })), error: null },
        user_profiles: { data: profiles, error: null },
      }[table];
      const chain = { select: () => chain, eq: () => chain, in: () => chain, maybeSingle: () => Promise.resolve(answer), then: (resolve, reject) => Promise.resolve(answer).then(resolve, reject) };
      return chain;
    },
  });
  const DONGGUAN = "东莞托晟服饰有限公司";
  const unchosen = [{ id: "u1", locale: "en", locale_chosen_at: null }, { id: "u2", locale: "en", locale_chosen_at: null }];
  const readersCn = await companyReaders(fakeService({ country: "CN", profiles: unchosen }), "org");
  const note = needMoreInformationDraft(DONGGUAN, suggest.requestItems([{ label: "Business registration", result: "Missing", detail: "" }], "Factory", "zh").items, languageOf(readersCn.company));
  const row = { org_id: "org", recipient_user_id: "u1", recipient_name: "王明", locale: "en", decision: "needs_information", note, orgs: { name: DONGGUAN, type: "factory" } };
  const resolved = await inReadersLanguage(row, readersCn);
  check("a member who never chose, at a CN company, is emailed in Chinese", resolved.locale === "zh", resolved.locale);
  const email = await messageFor(resolved, { appUrl: "https://app.example.com" });
  check(`${DONGGUAN}'s request email is Chinese all through`, !mixedLanguage(`${email.subject}\n${email.text}`, "zh") && /[\u4e00-\u9fff]/.test(email.subject), mixedLanguage(`${email.subject}\n${email.text}`, "zh"));
  check("and its link opens the app in Chinese", email.text.includes("lang=zh"));
  const chosenEn = [{ id: "u1", locale: "en", locale_chosen_at: "2026-12-01T00:00:00Z" }, ...unchosen.slice(1)];
  const readersChosen = await companyReaders(fakeService({ country: "CN", profiles: chosenEn }), "org");
  check("a member who chose English keeps English", (await inReadersLanguage(row, readersChosen)).locale === "en");
  check("a member who chose 中文 keeps it, anywhere", (await inReadersLanguage({ ...row, locale: "zh" }, await companyReaders(fakeService({ country: "US", profiles: [{ id: "u1", locale: "zh", locale_chosen_at: "2026-12-01T00:00:00Z" }] }), "org"))).locale === "zh");
  check("a member who never chose, at a US company, gets English", (await inReadersLanguage(row, await companyReaders(fakeService({ country: "US", type: "brand", profiles: unchosen }), "org"))).locale === "en");
  check("a GB company whose members chose 中文: a newcomer who never chose gets Chinese",
    (await inReadersLanguage({ ...row, recipient_user_id: "u2" }, await companyReaders(fakeService({ country: "GB", profiles: [{ id: "u1", locale: "zh", locale_chosen_at: "2026-12-01T00:00:00Z" }, unchosen[1]] }), "org"))).locale === "zh");
  check("a read that fails keeps the queued language", (await inReadersLanguage(row, null)).locale === "en"
    && (await companyReaders({ from: () => { throw new Error("down"); } }, "org")) === null);
  // The English email to an English company is English all through.
  const english = await messageFor({ ...row, locale: "en", note: needMoreInformationDraft("Acme", ["Upload your licence (Verification)."], "en"), orgs: { name: "Acme", type: "factory" } }, { appUrl: "https://app.example.com" });
  check("an English request email has no Chinese", !mixedLanguage(`${english.subject}\n${english.text}`, "en"), mixedLanguage(`${english.subject}\n${english.text}`, "en"));
}

if (failures) {
  console.error(`\ncheck:review-email: ${failures} failed`);
  process.exit(1);
}
console.log("check:review-email: ok");
