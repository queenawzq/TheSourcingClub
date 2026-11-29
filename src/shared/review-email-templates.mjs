/**
 * The three review emails' drafts, Queena's templates as written (her "TSC
 * email template" doc, Nov 27). Only the company's name and the list of open
 * items are filled in. English only.
 */
const SIGN_OFF = "Best regards,\nThe Sourcing Club Admin Team";

export function needMoreInformationDraft(companyName, items) {
  return [
    `Hi ${companyName} team,`,
    "We're excited to share that The Sourcing Club is ready to launch! We apologize for the delay in reviewing your profile and thank you for your patience.",
    "To help us complete your review, please make these updates in your profile:",
    items.map((item) => `- ${item}`).join("\n"),
    "Once you've saved the required updates, we'll continue reviewing your profile. We look forward to welcoming you to The Sourcing Club!",
    SIGN_OFF,
  ].join("\n\n");
}

export function factoryApprovedDraft(companyName) {
  return [
    `Hi ${companyName} team,`,
    "Your factory profile has been approved, and you can now access your dashboard. We apologize for the delay and thank you for your patience during the review.",
    "The Sourcing Club is in its soft launch, so you may see limited activity in your dashboard at first. We're still onboarding brands, and you'll see more activity as they join and start posting projects.",
    "We're glad to have you on board as one of our first factory partners!",
    SIGN_OFF,
  ].join("\n\n");
}

export function brandApprovedDraft(companyName) {
  return [
    `Hi ${companyName} team,`,
    "Your brand profile has been approved! We apologize for the delay and thank you for your patience while we reviewed your profile.",
    "You can now log in to your dashboard to post a project and request quotes from factories. We're in our soft launch, so you may see limited activity at first as we continue onboarding factory partners.",
    "If you have any questions or need help getting started, feel free to email us. We're glad to have you as one of the first brands on The Sourcing Club!",
    SIGN_OFF,
  ].join("\n\n");
}
