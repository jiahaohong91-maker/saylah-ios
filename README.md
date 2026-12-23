# SayLah for iPhone

Voice dictation for Singapore English and mixed Chinese-English, with a keyboard
that types the result into any app. Each user brings their own free Google
Gemini API key. There is no server: everything else stays on the phone.

> **Status: builds and passes its tests on GitHub's cloud Macs; not yet run
> on a real iPhone.** The full test compiles everything with Xcode and runs
> it in the iPhone simulator (see "What is tested" below). Three things can only be
> proven on a real iPhone with your own Gemini key: the real microphone, real
> Gemini replies, and the keyboard running inside other apps. The TestFlight
> upload has not run yet, because it needs your Apple account.

## What is in here

| Folder | What it is |
|---|---|
| `Packages/SayLahCore` | The engine: Gemini requests, the instructions sent to Gemini, accuracy scoring, storage. Has unit tests. |
| `App` | The iPhone app: setup, recording, voice training, accuracy check, history, My words, settings. |
| `Keyboard` | The keyboard: English typing, basic Chinese (pinyin) typing, and the microphone bar. |
| `Shared` | How the app and keyboard talk to each other. |
| `Tests` | Tests that run inside the app: the keyboard's keys, Chinese typing, and the keyboard-to-app hand-off. |
| `UITests` | Walk-throughs of the app in the iPhone simulator, including whole dictations. |
| `Tools` | Helpers used by the workflows (signing, screenshots, checks). |
| `.github/workflows` | `engine.yml` runs the quick engine tests on every push. `ci.yml` is the full Mac test, started by hand. `accent-test.yml` tests real Singaporean speech. `testflight.yml` uploads to TestFlight. |
| `Config/Shared.xcconfig` | The few values that identify your copy of the app. |
| `docs` | Privacy policy draft, App Store notes, and a test checklist for a real iPhone. |

## How dictation works on iPhone

iOS does not let a keyboard use the microphone. So:

1. You tap the mic on the SayLah keyboard.
2. The first time, the SayLah app opens and starts listening. You can speak
   there and tap Done, or go straight back to your app (tap the small
   "back" arrow at the top left) and tap stop on the keyboard.
3. The app sends the recording to Gemini and hands the text to the keyboard,
   which types it. It is also copied, so you can paste if needed.
4. If "Keep the microphone ready" is on (default 3 minutes), the next mic tap
   works without opening the app.

## What is tested

Every push runs the engine unit tests on a Linux machine (`Engine tests`).
The rest of this table is `Build and test`, which runs on a cloud Mac and is
started by hand from the Actions tab, because Mac minutes count ten times
over on a private repository. Run it before every TestFlight upload.

| Test | What it proves |
|---|---|
| Engine unit tests (19) | Request building, reply parsing, model fallback, scoring, storage |
| Keyboard tests (12) | English typing, capitals, auto-correction and suggestions, your own words, numbers and symbols, Chinese pinyin including whole sentences, key sizes on four screen widths, dictation status and Undo |
| Hand-off test | The keyboard's mic opens the app, the app listens, the keyboard's stop button ends it and the text is typed; then again with the microphone kept ready; cancel; too-short recordings |
| Simulator walk-throughs (4) | First-run setup, every tab, dictating, fixing a word, practice recordings, the accuracy check, opening by the keyboard's link |
| Release build check | The App Store build compiles, the keyboard is embedded, and the settings Apple checks are present |

The simulator has no microphone and the tests must not use anyone's Gemini
key, so these tests use a generated tone and a canned Gemini reply. That
stand-in code is left out of the App Store build. Screenshots from each run
are saved to the `ci-screenshots` branch.

## Testing real Singaporean speech

`Singapore accent test` (Actions tab) is the one test that uses real Gemini.
It downloads a few recordings of Singaporean speakers from IMDA's National
Speech Corpus, makes Singlish sentences with words such as Kor Kor, Alamak,
Pai Seh and Wa Lao Eh in a synthetic voice, runs them all through the app's
engine and prints what was said next to what Gemini heard.

To run it, save a Gemini API key as the repository secret `GEMINI_API_KEY`
(Settings > Secrets and variables > Actions), then Actions > Singapore accent
test > Run workflow. The key is used only by that workflow, on GitHub's
machine, to call Google. On a free key Google may use the audio sent.

The synthetic voice is only a stand-in for trying the Singlish word list. The
real test of your own accent is the Accuracy check in the app, on your
iPhone, with your own practice recordings.

## Singlish words

`Packages/SayLahCore/Sources/SayLahCore/Singlish.swift` lists about 55
everyday Singlish words with the spelling SayLah types and the other
spellings people use. Gemini is given the list with every dictation, and the
accuracy check counts every spelling of a word as the same word. A person's
own My words always win over this list.

## Which Gemini model

The app starts on `gemini-3.5-flash-lite`, with `gemini-3.1-flash-lite` as the
backup. On a free key Google allows the Flash-Lite models far more requests a
day than Gemini 3.8 Flash or 3.6 Flash (reported in December 2026 as about 500
a day against about 20; your own figures are on AI Studio's rate-limit page).

The price is accuracy. In the accent test of 23 December 2026, Gemini 3.8
Flash got real Singaporean read speech right apart from two unusual names,
while Flash-Lite misheard more ("Strata Titles Board" became "strata title
bowl"). Anyone who dictates little, or has billing turned on for their key,
can pick Gemini 3.8 Flash under Settings > Main model after tapping "Load
models from my key".

## What you need to do

### 1. Let the code be built and tested (done)

The code lives in this repository. Every push runs the quick `Engine tests`.
The full `Build and test` on a cloud Mac is started by hand: Actions tab >
Build and test > Run workflow. It takes about 15 minutes, and on GitHub's free
plan a private repository gets a limited number of Mac minutes each month.

### 2. Join the Apple Developer Program (US$99 a year)

Enrol at https://developer.apple.com/programs/ with your Apple Account.
Approval can take a day or two. Nothing can be installed on an iPhone or sent
to TestFlight without it.

### 3. Pick your identifiers

Choose a bundle ID that nobody else uses, for example `com.yourname.saylah`.
At https://developer.apple.com/account/resources/identifiers/list create:

- App Group: `group.com.yourname.saylah`
- App ID `com.yourname.saylah` with the **App Groups** capability, using that group
- App ID `com.yourname.saylah.keyboard` with the **App Groups** capability, using that group

### 4. Create the app record

In App Store Connect (https://appstoreconnect.apple.com) choose Apps, then the
plus button, then New App: platform iOS, your bundle ID, and a name. The name
must be unique on the App Store, so have a second choice ready in case
"SayLah" is taken.

### 5. Create an upload key

App Store Connect > Users and Access > Integrations > App Store Connect API >
generate a key with the **Admin** role. Download the `.p8` file (you only get
one chance) and note the Key ID and Issuer ID. Treat this file like a password.

This key is all the signing set-up there is. Each upload creates its own
distribution certificate and provisioning profiles with it, and removes the
ones from the upload before.

### 6. Give GitHub the values

In the repository: Settings > Secrets and variables > Actions.

| Kind | Name | Value |
|---|---|---|
| Secret | `ASC_KEY_ID` | the Key ID |
| Secret | `ASC_ISSUER_ID` | the Issuer ID |
| Secret | `ASC_KEY_P8` | the whole contents of the `.p8` file |
| Secret | `APPLE_TEAM_ID` | your 10-character Team ID (developer.apple.com > Membership) |
| Secret | `APP_BUNDLE_ID` | for example `com.yourname.saylah` |
| Variable | `PRIVACY_URL` | where you host the privacy policy (step 7) |

Never paste these into a chat or commit them to the repository.

### 7. Host the privacy policy

Fill in `docs/privacy-policy.md` (your name and contact email) and put it on
any public web page. Apple requires a working link for TestFlight testers
outside your team and for the App Store.

### 8. Upload

Run **Build and test** first and check it is green. Then Actions tab >
**Upload to TestFlight** > Run workflow. When it finishes, the
build appears in App Store Connect under TestFlight after Apple processes it.
This workflow has never run (it needs your Apple account), so expect the
first attempt to need a fix or two; its log says what went wrong.

### 9. Test on your own iPhone

Add yourself as an internal tester, install the TestFlight app, install SayLah,
and work through `docs/device-test-checklist.md`. Microphone, background
recording, the keyboard hand-off and real Gemini calls can only be tested on a
real iPhone.

### 10. Invite friends and family

Create an external testing group, add the build, fill in the test information
and submit for Beta App Review. Give the reviewer a working Gemini key in the
review notes (see `docs/app-store-notes.md`). Once approved, share the public
link.

### 11. App Store

See `docs/app-store-notes.md` for screenshots, the privacy questions, the age
rating and the questions App Review is likely to ask.

## Building on your own Mac (optional)

```
brew install xcodegen
xcodegen generate
open SayLah.xcodeproj
```

Set `SL_BUNDLE_ID` and `SL_TEAM_ID` in `Config/Shared.xcconfig` first.

## The keyboard compared with Apple's

No other company's keyboard can be identical to Apple's: Apple does not share
its prediction, swipe typing or Chinese conversion with other keyboards. This
is what SayLah's keyboard does and does not do.

| Works like the Apple keyboard | Different or missing |
|---|---|
| Letters, numbers, symbols, shift, caps lock (double tap) | No swipe typing |
| Capital letter at the start of a sentence | Suggestions come from the iOS spelling dictionary: completions and corrections for the word being typed, but no next-word prediction |
| Double space types a full stop | Auto-correction is more cautious than Apple's, so Singlish and names are left alone |
| Auto-correction, with delete to undo it | No long-press accents or alternate characters yet |
| A suggestion bar while typing | Emoji and stickers: tap the globe key to reach Apple's |
| Your iPhone's text replacements | Chinese is pinyin with Simplified characters. It writes out whole sentences by word frequency, with no sense of grammar, so long sentences need more corrections than on Apple's keyboard. No handwriting, stroke or Traditional yet |
| Key bubble and a light vibration on each press | Password fields always use Apple's keyboard (an iOS rule) |
| Hold the space bar and slide to move the cursor | iPhone only. No iPad layout |
| Hold delete to erase faster, then by whole words | |
| Return key shows send, search, go, done | |
| Light and dark appearance | |

## Other known gaps

- iOS does not tell a keyboard which app it is in, so the writing style
  (Chat / Work / As said) is a button on the keyboard rather than automatic.
- After the app opens to start the microphone, going back to your app is a
  manual tap. iOS offers no approved way to do it for you.
- "Hey Siri, dictate with SayLah" starts a dictation. Handing your words on to
  Siri to carry out is not possible.
- Saving into Google Drive depends on Google's Files integration, which often
  refuses other apps. iCloud Drive and "On My iPhone" work.

## Credits

Chinese word list derived from jieba (MIT) with pinyin from pypinyin (MIT).
See `Tools/build_pinyin_db.py`.
