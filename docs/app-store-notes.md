# App Store and TestFlight notes

This is practical guidance, not legal advice.

## Review notes to paste in (Beta App Review and App Review)

> SayLah is a dictation app. Each user supplies their own Google Gemini API
> key, which is why there is no account or login. For your review, use this
> key: [PASTE A WORKING GEMINI KEY CREATED FOR THE REVIEWER].
>
> To test: open the app, accept the notice, paste the key, then tap
> "Start dictating" on the Home tab and speak. To test the keyboard: Settings >
> SayLah > Keyboards > turn on SayLah and Allow Full Access, then in Notes
> switch to the SayLah keyboard and tap the microphone.
>
> Full Access: the keyboard uses it only to exchange small status files with
> its containing app through the shared App Group, so the app can do the
> recording (keyboards cannot use the microphone). The keyboard does not use
> the network and does not log keystrokes. Typing works without Full Access.
>
> Background audio: used only while the user is dictating, or for the short
> "keep the microphone ready" time the user chooses in Settings, so that a
> dictation started from the keyboard can be recorded while another app is in
> front.
>
> Third-party AI: before any audio is sent, the first-run screen explains that
> recordings go to Google Gemini under the user's own key, and requires
> explicit agreement.

Create a separate Gemini key for the reviewer and delete it after approval.

## Questions App Review may raise

| Topic | Why it may come up | What is already in place |
|---|---|---|
| Keyboard must work without Full Access | Guideline 4.4.1 | Typing works without it; only dictation needs it |
| Sharing data with third-party AI | Guideline 5.1.2 | Consent screen names Google Gemini before first use |
| Keyboard opening its own app | Not an official keyboard feature | Used by other dictation keyboards; if refused, dictation still works by opening the app yourself |
| Background audio | Must be user-visible and justified | Only during dictation or the chosen keep-ready time |
| "Requires an API key" | Reviewers need a way to test | Provide a key in the review notes |

## App privacy answers ("nutrition label")

SayLah's developer receives no data. Recordings go to Google under the user's
own key. Apple's form asks about data that leaves the device for the developer
or its partners; whether a user's own Google key counts is a judgement call.
The cautious answer is to declare:

- **Audio Data**: used for App Functionality, not linked to identity, not used for tracking
- **Other User Content** (the taught words and "About you" note): same

and state "Data is not used to track you".

## Age rating

Google's Gemini API terms do not allow use by under-18s. Answer the age-rating
questions so the app lands in the highest band, and keep the "I am 18 or
older" confirmation in the app.

## Availability

Google does not offer the Gemini API in mainland China or Hong Kong, and
requires the paid tier for users in the UK, EEA and Switzerland. Consider
limiting the countries the app is sold in to match.

## Export compliance

The app only uses the encryption built into iOS (HTTPS). `Info.plist` already
declares `ITSAppUsesNonExemptEncryption = NO`, so App Store Connect will not
ask again.

## What you still need to prepare for the App Store

- Screenshots for a 6.9-inch iPhone (at least 3)
- A subtitle, description and keywords
- A support web address and the privacy policy address
- App category (Productivity or Utilities)
