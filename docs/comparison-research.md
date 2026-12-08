# Comparison research: JustSayIt vs Typeless vs Wispr Flow vs Apple Dictation

Researched 2026-12-08 for the homepage comparison table. Official pages first; reviews only where noted.
"Unclear" means we could not confirm it from an official source. Do not turn "unclear" into a claim on the homepage.
Each source is tagged with the date shown on the page, or "undated" where the page shows none.

## 1. Full table

| # | Row | JustSayIt (Desktop) | Typeless | Wispr Flow | Apple Dictation (Mac) |
|---|-----|---------------------|----------|------------|-----------------------|
| 1 | Price | US$19 one time. Cloud plan (US$5/mo or annual) is coming soon. | Free (limited words per week). Pro US$12/mo billed yearly or US$30/mo billed monthly. Ultra US$200/mo. Enterprise: custom. No one-time purchase listed. | Free (limited words per week). Pro US$15/mo or US$12/mo billed annually (US$144/yr). Team plans from US$23 to US$33 per user. No one-time purchase listed. | Free, built into macOS. |
| 2 | Platforms | Mac (Apple silicon, macOS 14+). Windows and Linux planned. | Mac, Windows, iPhone, Android. Linux is listed on the pricing page and the FAQ, but the vendor's own Aug 2026 comparison post lists only Mac, Windows, iOS, Android. | Mac, Windows, iPhone, Android. No Linux. | Apple devices (Mac, iPhone, iPad). Not Windows, Linux or Android. |
| 3 | Works offline? | Fully offline. | No. Cloud required, per Typeless's own comparison post. | No. Transcription "always occurs on the cloud." | Partly. On Apple silicon, on-device for supported languages (about 22 languages, including Cantonese and Mandarin; see sources). Other languages are sent to Apple. |
| 4 | Where audio is processed / privacy | On the device. Audio never leaves it. | Typeless cloud servers (named providers: Microsoft, Google). Audio "immediately discarded" after the result returns. Not used for training. History text stays on the device unless you turn on cloud sync. | Wispr cloud. Storage and model-training sharing are controlled in Settings > Data and Privacy. The page does not state the default. Subprocessors cannot train on your data. | On-device where supported. Otherwise sent to Apple. Audio is not stored unless you opt in to "Improve Siri & Dictation". |
| 5 | Languages / Cantonese / mixing | 99 languages. Cantonese yes. Cantonese + English in one sentence yes. | "100+". Cantonese: unclear (not named in any official page we could open). Mixing: advertised on the homepage ("mixing languages"). Cantonese + English specifically: unclear. | "100+". Cantonese yes (selectable, and one of 23 auto-detected languages). Mixing: Wispr's docs say "one language per dictation, not per word" and mixed speech is "less reliable". Its marketing page says it can "switch languages as it writes". | About 34 languages and regions on the Dictation list. Cantonese yes (Hong Kong, China mainland). Mixing: you switch language by hand as you dictate. Automatic mixing is not documented. |
| 6 | AI cleanup / rewriting | On-device (Qwen3 4B). Spoken, Written and Raw modes. | Yes (cloud). Removes fillers and repetition, keeps the final version after a self-correction, formats lists, adapts tone per app. | Yes (cloud). Removes fillers, applies mid-sentence corrections, formats lists and paragraphs, per-app styles. | Basic. Voice commands for punctuation. macOS 27 adds an on-device model for spelling, punctuation and capitalization, English only, on M3 or later with 12 GB of memory. No filler or self-correction cleanup documented. |
| 7 | Custom vocabulary | Yes. | Yes (personal dictionary, on the Free plan too). | Yes (personal dictionary and snippets on all plans). Shared dictionary on team plans. | Unclear. Apple's Dictation docs do not describe a custom dictionary. |
| 8 | Account required | No. | Yes in practice (the billing page speaks of "accounts"; the privacy policy mentions sign-in with Google). Not stated as an explicit requirement. | Unclear. Not stated explicitly. The privacy policy lists email as collected data and says some services may not work if you withhold information. | Not stated on Apple's Dictation pages. Nothing in them asks you to sign in. |
| 9 | Usage limits | None. | Free: limited words per week. The pricing page gives no number. Typeless's own Aug 2026 blog says 8,000 per week. Pro: unlimited. | Free: limited words per week. The pricing page gives no number now. Older docs and Typeless's Aug 2026 post say 2,000 per week on desktop, 1,000 on iOS. Pro: unlimited. | No word cap. Stops after 30 seconds without speech. |

## 2. Sources per cell

### Typeless

- Price (row 1): https://www.typeless.com/pricing (fetched 2026-12-08; undated). It shows Free, Pro US$12/mo billed yearly or US$30/mo monthly, Ultra US$200/mo, and Enterprise on request. It lists no one-time purchase and no weekly word number.
- Platforms (row 2): https://www.typeless.com/pricing says "Desktop (macOS, Windows, Linux) and mobile (iOS, Android)". https://www.typeless.com (homepage, undated) says "Mac, Windows, Linux, iOS, and Android". https://www.typeless.com/help/faqs (undated, uses "early access" wording) lists macOS (Apple Silicon / Intel), Windows, Linux, iOS and Android. https://www.typeless.com/blog/typeless-vs-wispr-flow (Aug 2, 2026) lists only Mac, Windows, iOS, Android. The two disagree on Linux.
- Offline (row 3): https://www.typeless.com/blog/typeless-vs-wispr-flow (Aug 2, 2026): "Typeless requires an internet connection for all features." https://www.typeless.com/data-controls (undated): "Transcription is performed on the cloud".
- Audio and privacy (row 4):
  - https://www.typeless.com/data-controls (undated): "Your voice audio is not stored", "immediately discarded once the result is returned", "not used for model training by us or any third party", "History text remains on your device unless you enable optional cloud sync".
  - https://www.typeless.com/privacy (last updated Dec 2, 2026): audio is processed on Typeless cloud servers. It names Microsoft and Google as cloud AI providers. It says LLM providers never train on the data. If you opt in to sharing corrections, Typeless may use them to improve the product.
- Languages (row 5): https://www.typeless.com homepage: "100+ languages", automatic detection, "mixing languages". Cantonese is not named on any official page we reached. The help center index (https://www.typeless.com/help) has no language page. A review search also found no confirmation.
- AI cleanup (row 6): https://www.typeless.com homepage: removes fillers and repetition, keeps only the final version after a self-correction, formats lists and steps, adapts tone to the app.
- Dictionary (row 7): the homepage describes a "Personal dictionary". https://www.typeless.com/pricing lists a personal dictionary on the Free plan.
- Account (row 8): https://www.typeless.com/help/billing (undated): "Accounts start on a free tier". The privacy policy (Dec 2, 2026) mentions email, name and third-party sign-in such as Google.
- Limits (row 9): https://www.typeless.com/help/billing: "limited words each week". The 8,000 figure comes only from https://www.typeless.com/blog/typeless-vs-wispr-flow (Aug 2, 2026). That is the vendor's own marketing post, so label it as such or leave the number out.

### Wispr Flow

- Price (row 1): https://wisprflow.ai/pricing (fetched 2026-12-08): Pro US$12 per person/month billed annually or US$15 monthly, Growth US$18 to US$33, Enterprise on request. https://docs.wisprflow.ai/articles/9559327591-flow-plans-and-what-s-included (undated) gives Pro US$15/mo or US$144/yr, Growth US$23 or US$33/mo. It lists no one-time purchase.
- Platforms (row 2): https://wisprflow.ai/pricing says dictation on Mac, Windows, iPhone, Android (Notetaker is not on Android yet). The plans doc agrees: "Available on: Mac, Windows, iOS, Android." No Linux anywhere.
- Offline (row 3): https://wisprflow.ai/data-usage (last updated Aug 18, 2026): "Transcription always occurs on the cloud". https://docs.wisprflow.ai/articles/4048537120-What-to-expect-from-Flow:-accuracy-and-known-limitations (undated): "An internet connection is required."
- Audio and privacy (row 4):
  - https://wisprflow.ai/data-usage (Aug 18, 2026): "Dictation Cloud Storage" controls whether Wispr stores audio and transcripts. If you allow sharing, "audio, transcript, edits may be used to evaluate, train, or improve AI models". Subprocessors are barred from training. Enterprise has sharing off. The page does not state the defaults.
  - https://wisprflow.ai/data-controls (undated): the old "Privacy Mode" setting is now called something else, and users who had it on stay opted out of training.
  - https://docs.wisprflow.ai/articles/6274675613-privacy-mode-data-retention appeared in search, but the page returned 404 when fetched. A search snippet said Privacy Mode is off by default. We could not confirm that on the page itself, so do not state a default.
  - https://wisprflow.ai/privacy-policy (last updated Aug 19, 2026).
- Languages (row 5):
  - https://wisprflow.ai/post/supporting-languages (Jan 19, 2026): "100+ languages", Cantonese (粵語) named.
  - https://docs.wisprflow.ai/articles/3191899797-use-flow-with-multiple-languages (undated): Cantonese is one of the 23 auto-identified languages. "Flow detects one language per dictation, not per word."
  - https://docs.wisprflow.ai/articles/4048537120-What-to-expect-from-Flow:-accuracy-and-known-limitations (undated): accuracy is strongest in English, Cantonese and Chinese. "Mixed-language speech is less reliable".
  - https://wisprflow.ai/dictation/flow-for-bilingual-professionals (undated): "Flow can detect and switch languages as it writes". This is marketing wording and it disagrees with the docs, so we call mixing "partly" or leave it out.
- AI cleanup (row 6): https://wisprflow.ai homepage (undated): removes fillers, applies mid-sentence corrections, adds lists and paragraphs, per-app styles.
- Dictionary (row 7): https://wisprflow.ai/pricing (personal dictionary and snippets on all plans) and the homepage ("Add to vocabulary").
- Account (row 8): not stated. https://wisprflow.ai/privacy-policy (Aug 19, 2026) lists email as collected. https://docs.wisprflow.ai/articles/9559327591-flow-plans-and-what-s-included mentions synced subscriptions and invites. Mark "unclear".
- Limits (row 9): https://wisprflow.ai/pricing: "Limited words per week". https://docs.wisprflow.ai/articles/4760791189 (about 9 days old when fetched): a single weekly total across devices, the allowance varies by platform and account, and the page gives no number. The 2,000 desktop and 1,000 iOS figures come from the Typeless post (Aug 2, 2026). A search result said an older Wispr docs page gave 2,000, with a hard block at 5,000. Neither is on the current Wispr pricing page. Pro and trials have no weekly limit.

### Apple Dictation (macOS)

- Price (row 1): built into macOS. https://support.apple.com/guide/mac-help/mh40584 (current version, macOS 26/27 era) shows no charge or separate purchase. We found no Apple page that states "free", so say "built in".
- Platforms (row 2): the Mac page above. Apple also publishes "Dictate text on iPhone" at https://support.apple.com/guide/iphone/dictate-text-iph2c0651d2/ios (the article body did not load, only the title and iOS 27 to 12 version list). Dictation is an Apple-platform feature. No Apple page we read mentions Windows, Linux or Android.
- Offline (row 3):
  - https://support.apple.com/en-us/guide/mac-help/mchlc480652b/14.0/mac/14.0 (macOS 14 version): "Dictation requests are processed on your device for supported languages", no internet needed on Apple silicon. On Intel Macs, or in a language without on-device support, "your dictated utterances are sent to Apple". The current macOS 26 page instead says Keyboard settings show whether input is "processed on your device and not sent to Siri servers". It dropped the Apple silicon sentence.
  - https://www.apple.com/macos/feature-availability/ (page title "macOS Golden Gate – Feature Availability", undated): the "Dictation: On-Device and Modeless Dictation" list holds about 22 languages in many regional variants. These include Cantonese (Hong Kong), Cantonese (Simplified, China mainland), Mandarin Chinese (China mainland), English, Japanese, Korean, French, German, Spanish. It says "Requires download of speech models". Mandarin for Taiwan is not on that list.
  - The main Dictation list on the same page has about 34 languages. It adds Catalan, Croatian, Czech, Greek, Hindi, Hungarian, Indonesian, Polish, Romanian, Slovak, Shanghainese, Ukrainian and others, plus Mandarin (Taiwan).
- Audio and privacy (row 4): https://www.apple.com/legal/privacy/data/en/ask-siri-dictation/ (undated): "Your audio data is not stored by Apple unless you opt in." If you opt in to "Improve Siri & Dictation", Apple may store and review audio and text. The data is tied to a random device identifier and not your Apple Account. You can turn it off in Settings > Privacy & Security > Analytics & Improvements. Whether a given dictation went to Apple depends on language and device.
- Languages (row 5):
  - https://www.apple.com/macos/feature-availability/: Cantonese (China mainland, Hong Kong) is on the Dictation list.
  - https://support.apple.com/guide/mac-help/mh40584: "If you set up Dictation for more than one language, you can switch languages as you dictate by clicking the language next to the cursor." Automatic Cantonese + English mixing is not documented. Do not claim it fails either.
- AI cleanup (row 6): https://support.apple.com/guide/mac-help/mh40584: voice commands for punctuation, emoji and "new line". "With Apple Intelligence in macOS 27, dictation uses an on-device model to improve spelling, punctuation, and capitalization", "available in English on Mac models with M3 and later and at least 12GB of unified memory". No filler or self-correction removal is documented.
- Dictionary (row 7): not documented on the pages we read. We found no Apple page that describes a Dictation dictionary. Mark "unclear".
- Account (row 8): not stated. Nothing in the pages we read asks for an Apple Account.
- Limits (row 9): https://support.apple.com/guide/mac-help/mh40584: "You can dictate text of any length without a timeout." It stops "when no speech is detected for 30 seconds".

### JustSayIt

- All JustSayIt cells come from the product facts supplied for this task, true as of 2026-12-08. JustSayIt Cloud is coming soon, so describe it as "coming soon" and not as a shipped feature.

## 3. Where competitors are stronger than us

- Platforms: Typeless and Wispr Flow run on Windows, iPhone and Android today. We ship Mac only. Apple Dictation works on iPhone, iPad and Mac with no install.
- Price at entry: Apple Dictation is free and built in. Typeless and Wispr Flow have free tiers (limited weekly words) that need no payment.
- Team features: Wispr Flow and Typeless both sell team plans with SSO, admin controls, usage reporting and HIPAA options. We have none of these. Both also list security certifications (Wispr: SOC 2 Type II, ISO 27001, HIPAA; Typeless: ISO 27001, GDPR, HIPAA), from their own homepages.
- Sync across devices: both cloud tools offer sync, and Wispr has a shared team dictionary and snippets. Our sync is part of Cloud, which is not out yet.
- Extra products: Wispr Flow has a meeting Notetaker (Mac, Windows, iOS), and both offer translation while you speak. We have neither.
- Cloud model strength: cloud tools run larger models, so their rewriting may be more capable than a 4B on-device model. We have not tested this.
- Language count: Typeless and Wispr both claim "100+" languages against our 99. This is roughly a tie, but do not state that we have more.
- Apple Dictation: no setup, no model download of our size, and deep system integration. Cantonese is on Apple's on-device list.
- Cantonese: Wispr Flow names Cantonese on a supported list and in its docs. It is a real alternative for Cantonese users, so avoid wording like "only app with Cantonese".

## 4. Homepage version (5 rows)

| | JustSayIt | Typeless | Wispr Flow | Apple Dictation |
|---|---|---|---|---|
| Price | US$19 once | Free tier, then from US$12/mo | Free tier, then from US$12/mo | Free (built in) |
| Works offline | Yes, fully | Cloud only | Cloud only | Partly (on-device in supported languages) |
| Audio stays on your Mac | Always | No, sent to cloud (not stored) | No, sent to cloud (settings control storage) | Where on-device; otherwise sent to Apple |
| Cantonese + English in one sentence | Yes | Unclear | Not reliable (one language per dictation) | Switch by hand |
| AI cleanup, on-device | Yes (Spoken / Written / Raw) | Cloud | Cloud | Basic, English only |

Notes for the homepage:
- Row 4 is the riskiest. We could not verify Typeless's behaviour on Cantonese + English, so "Unclear" is accurate. If we want a firmer cell, test it in the app first. Wispr's own docs say mixed speech is "less reliable", and its marketing says it can switch languages as it writes, so "Not reliable" quotes the docs. "One language per dictation" is also from the docs.
- Typeless "from US$12/mo" means billed yearly. Monthly billing is US$30. Wispr's US$12 is also the yearly price (US$15 monthly). Add "billed yearly" in a footnote.
- Add a footnote date: "Competitor details checked 8 Dec 2026 from their public pages. Plans change."

## 5. Facts we could not confirm

- Typeless: Cantonese support, Cantonese + English mixing, an explicit account requirement, the free weekly word cap (the 8,000 figure is from Typeless's own blog only), and whether Linux ships (pricing page and FAQ list it, the Aug 2026 blog does not).
- Wispr Flow: an explicit account requirement, the current free weekly cap (no number on the pricing page), and the privacy default for training and cloud storage (the page does not state it). The docs page for Privacy Mode returned 404.
- Apple Dictation: whether Cantonese + English mixing works within one dictation, whether Dictation supports a custom dictionary, and the explicit account requirement. We also could not tie the Apple silicon on-device rule to the current macOS 26 page. The wording appears only in the macOS 14 page. The Feature Availability page we fetched is titled "macOS Golden Gate" and has no date. We did not read its last 32,786 characters.
- Apple Dictation "free": we found no Apple page that says so. It is a built-in feature.
- Review sites were not used as sources for any cell. A few search results from review sites and competitor blogs (for example Voibe, Spokenly, Lume) were seen but are not cited.
