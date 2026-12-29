# SayLah for iPhone

Voice dictation for Singapore English and mixed Chinese-English, with a keyboard
that types the result into any app. Each user brings their own free Google
Gemini API key. There is no server: everything else stays on the phone.

> **Status: builds and passes its tests on GitHub's cloud Macs; not yet run
> on a real iPhone.** The full test compiles everything with Xcode and runs
> it in the iPhone simulator (see "What is tested" below). Four things can only be
> proven on a real iPhone with your own Gemini key: the real microphone, real
> Gemini replies, the keyboard running inside other apps, and recording
> inside the keyboard without opening the app. The TestFlight upload has not
> run yet, because it needs your Apple account.

## What is in here

| Folder | What it is |
|---|---|
| `Packages/SayLahCore` | The engine: Gemini requests, the instructions sent to Gemini, accuracy scoring, storage. Has unit tests. |
| `App` | The iPhone app: setup, recording, voice training, accuracy check, history, My words, settings. |
| `Keyboard` | The keyboard: English typing, basic Chinese (pinyin) typing, the microphone bar, and recording inside the keyboard. |
| `Shared` | How the app and keyboard talk to each other. |
| `Tests` | Tests that run inside the app: the keyboard's keys, Chinese typing, and the keyboard-to-app hand-off. |
| `UITests` | Walk-throughs of the app in the iPhone simulator, including whole dictations. |
| `Tools` | Helpers used by the workflows (signing, screenshots, checks). |
| `.github/workflows` | `engine.yml` runs the quick engine tests on every push. `ci.yml` is the full Mac test, started by hand. `live-test.yml` plays recordings into Google's streaming speech model to measure live text. `whisper-test.yml` compares Whisper with Gemini, and `tidy-test.yml` checks lists, paragraphs and shortening with real Gemini. `accent-test.yml` tests real Singaporean speech. `testflight.yml` uploads to TestFlight. |
| `Config/Shared.xcconfig` | The few values that identify your copy of the app. |
| `docs` | Privacy policy draft, App Store notes, and a test checklist for a real iPhone. |

## How dictation works on iPhone

1. You tap the mic on the SayLah keyboard, or hold it while you speak. It
   starts listening right there; you stay in the app you are typing in.
2. While you speak, your words show on the keyboard in place of the keys
   (live text).
3. You tap the red button, or let go. The words on show go into your
   message at that instant: no request is made first, so no slow model and
   no loss of signal can hold the typing up. A fraction of a second later
   Google has settled the last words and they are put right where they
   stand. The words then go to a Flash-Lite model as text to be tidied, and a
   second or two later the tidied version takes their place, as long as you
   have not touched or sent the message; if the keyboard cannot make that
   swap, it says so and the tidied text is under Last. If Gemini cannot be
   reached, the words simply stay as typed. The recording is not uploaded.
   "Tidy with" chooses who does that tidying: Gemini (the default), the
   language model Apple builds into iPhones with Apple Intelligence (iOS 26
   or later; nothing is sent, no signal is needed, but it is a far smaller
   model and an experiment here), or one and then the other. What the
   iPhone's model returns is checked before it is used: an answer to the
   message, a refusal or anything much longer or shorter than what was said
   is turned away. Of Gemini's models, the one that answered last time is
   asked first, and the next is asked as well after 0.7 seconds of silence.
   Two switches change the rest. With "Type it at once, tidy after" off, nothing
   is typed until the tidied words are ready (a second or two), or after 8
   seconds the live text as heard. With "Hear the recording a second time"
   on, the recording also goes to Gemini's best model, which hears names and
   mixed Mandarin better but takes several seconds; its text replaces what
   was typed if it comes within 8 seconds and nothing has been touched. If
   live text heard nothing, or is off, the recording is always sent, and if
   Gemini cannot be reached then, it is kept for an hour and the Last button
   reads Retry: one tap sends it again.
4. The dictation is added to the app's History the next time you open SayLah.

Live text comes from Google's streaming speech model, Gemini 3.5 Transcribe
Live, on the same key and free of charge on the free tier (December 2026).
The sound is sent as it is recorded; nothing is typed until you stop. If the
connection fails, the dictation carries on without it. If Gemini cannot
write the recording up afterwards (no free allowance left, no signal), the
live text is kept instead of an error. "Live text while I speak", "Type it at
once, tidy after" and "Hold the mic to talk" can each be changed in
Settings. Settings > Keyboard speed also lists how the last few keyboard
dictations ended ("Tidied text typed", "Kept the live text" and why), with
none of their words. Live text works only when the keyboard does the recording, not on
the fall-back path through the app.

Apple does not officially let a keyboard use the microphone. SayLah records
through a hidden web view inside the keyboard, the method other dictation
keyboards on the App Store adopted in November 2026. It is not a documented
feature, so a future iOS update or App Review could stop it. It has not been
tried on a real iPhone yet.

When it cannot be used (the "Record inside the keyboard" setting is off,
microphone permission is missing, or recording fails), the keyboard falls
back to the older way: the mic opens the SayLah app, which records. You go
back to your app with the small "back" arrow at the top left, and with "Keep
the microphone ready" on (default 3 minutes) the next mic tap works without
opening the app.

For the keyboard to call Gemini by itself, the app shares the Gemini key,
your settings, your words and a few voice samples with it through storage
only the two of them can open (see `Shared/Kit.swift`).

## What is tested

Every push runs the engine unit tests on a Linux machine (`Engine tests`).
The rest of this table is `Build and test`, which runs on a cloud Mac and is
started by hand from the Actions tab, because Mac minutes count ten times
over on a private repository. Run it before every TestFlight upload.

| Test | What it proves |
|---|---|
| Engine unit tests (46) | Request building, reply parsing, model fallback and smart model order, who listens when (Gemini, Whisper, the live text) and what is typed when Gemini fails or there is no signal, scoring, storage, word lists, learning from corrections, the live text messages and the hand-over between stretches of a long dictation, the instructions for notes and for changing your mind |
| Keyboard tests (20) | English typing, capitals, auto-correction and suggestions (swapped letters, neighbouring keys, short forms left alone, fixes offered where a field turns auto-correction off), your own words, numbers and symbols, fast typing with overlapping key presses, no dead spots between keys, a backing so the whole keyboard can be touched, fingers that slide or are taken away by iOS, key timings saved for the app, typing that never waits for suggestions, Chinese pinyin including whole sentences and letters shown inside the text, key sizes on four screen widths, dictation status and Undo |
| Recording inside the keyboard (5) | One tap listens in the keyboard with a timer and sound meter, a second tap sends it and types the text, Undo, Last, the dictation reaches History and a correction becomes a voice sample; Cancel; the microphone stops when the keyboard is dismissed and a recording too short to hold words is dropped; the fall-back when recording is refused; nothing is set up when the setting is off |
| A dictation the keyboard closes on (9) | Scrolling a chat closes the keyboard: the microphone stops and nothing is sent; back in the same text field within a minute, listening carries on by itself (a tap on the mic does the same) and both parts are typed as one piece; live text shows the earlier words again; Cancel throws all of it away; back later, the part recorded is written up and typed with Undo; in a different field, or minutes later, it waits under Last instead; if iOS ended the keyboard meanwhile, the sound is still on disk and is written up, and one left for hours is deleted unheard; stop tapped before the keyboard closed is typed on return; a write-up that fails is reported; a recording another app interrupts is written up as far as it got, with a note |
| Live text and hold to talk (7) | Words show on the keyboard while listening; the settled text is typed the moment speech ends and the tidied version then replaces it; it is not replaced if you have typed since; with "type at once" off the keyboard waits; the live text is kept when Gemini fails; a failed live connection does not stop the dictation; holding the mic key records until it is let go, and a quick tap still toggles. All with stand-ins for the microphone, Google's streaming model and Gemini |
| Live text against Google | On the Mac, the app's own live-text code and Apple's web socket are run against Google's real streaming service with recordings of Singaporean speakers, including one dictation of over a minute. Needs the `GEMINI_API_KEY` secret; a failure is reported but does not stop the build |
| Whisper on the phone (4) | With a stand-in for the model: Whisper listens in the keyboard once the best Gemini models are used up and only the words go to Flash-Lite; with no signal the words are typed as heard; a keyboard that iOS closed twice stops trying and can be asked again; in the app, from downloaded to tested to deleted |
| Learning from edits in the text field (4) | A name corrected letter by letter after a dictation is remembered when the message is sent, shown on the keyboard, and joins My words in the app; the same correction twice adds nothing; rewording, Undo and a different message teach nothing; two everyday words are remembered the second time; nothing is followed with the setting off |
| Safety (11) | Another empty text field gets neither the microphone nor the words without a tap; Undo leaves text alone once it has changed; a dictation made in the app is typed only where it was asked for; a recording being carried on survives a microphone that will not restart; a write-up keeps a copy on disk and can be given up on; set to hear every dictation, Whisper's recordings are never uploaded and the keyboard hands over to the app; Delete all my data empties the keyboard's own lists; a touch that slides off the mic records nothing; delete undoes a correction made by a comma; the keyboard is lower on its side; the keyboard's inbox keeps no more sounds than the app |
| Tidying on this iPhone (3) | Set to this iPhone only, the words are tidied with no request to Gemini at all; when the iPhone's model answers the message instead of tidying it, that is never typed and Gemini tidies; with Gemini out of reach and this iPhone second, the words are still tidied |
| As shipped (3) | The words on show are typed within a fraction of a second of the stop, before any request is answered, the settled words are put right where they stand, and the tidied version then takes their place, with no request carrying the recording; with Gemini out of reach the words are typed all the same and nothing is kept for Retry; with "type at once" off the tidied words are typed once and the recording is still not sent |
| A slow or silent Gemini, with the second hearing on (8) | As shipped, the tidied words are typed within a second or so of the stop, without waiting for the recording to be written up, and the second hearing then takes their place; a better text that comes late changes nothing; a quick tidy that was sent or edited is left alone without a word, with the better text under Last; if the recording cannot be written up the quick tidy stays; with nothing from Gemini at all the live text is typed rather than wait; with no signal the recording is kept, Retry is offered in place of Last, and one tap types it once there is signal |
| Tidied text and the swap (3) | By default the first thing typed is the tidied text; with "Type it at once" on, the live text gives way to the tidied text, and when it cannot (the text changed, or the app shows the keyboard nothing) the keyboard says so and one tap on Last puts it in; how each dictation ended is noted for the app; the live text is found before the cursor even when the app shows only its end or changed a character inside it |
| App features (2) | A voice note is written up and saved as a file; My words can be shared and imported |
| Hand-off test | The fall-back path: the keyboard's mic opens the app, the app listens, the keyboard's stop button ends it and the text is typed; then again with the microphone kept ready; cancel; too-short recordings |
| Simulator walk-throughs (4) | First-run setup, every tab, dictating, fixing a word, practice recordings, the accuracy check, opening by the keyboard's link |
| Release build check | The App Store build compiles, the keyboard is embedded, and the settings Apple checks are present |

The simulator has no microphone and the tests must not use anyone's Gemini
key, so these tests use a generated tone and a canned Gemini reply. That
stand-in code is left out of the App Store build. The recorder that works
inside the keyboard is also replaced by a stand-in here, so everything around
it is tested but the recording itself is not: only a real iPhone can show
whether iOS lets it record. Screenshots from each run are saved to the
`ci-screenshots` branch.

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

## Would Whisper on the phone be good enough?

`whisper-test.yml` (started by hand) runs the same recordings through Whisper,
the open speech model that can run on an iPhone, and compares it with Gemini.
Result of 24 December 2026, on 17 recordings with a usable reference (9 of
Singaporean English, 8 of real speakers mixing Mandarin and English, who were
not Singaporean):

| Listener | Words or characters wrong |
|---|---|
| Whisper small | 19% |
| Whisper large-v3-turbo | 14% |
| Gemini hearing the sound (mostly 3.6 Flash that day) | 16% |
| Whisper large-v3-turbo, then Gemini given only its text | 13% |

On so few recordings, a gap of a few points means nothing: the large Whisper
model was level with Gemini, and the small one was behind. Three things to
know before building on it:

- Left to pick the language itself, Whisper took Singaporean English for
  Malay and wrote Malay (the small model in 11 of 22 recordings, the large in
  3). Made to choose between English and Chinese only, it did not.
- Whisper writes one language per recording. When it chose English, short
  Mandarin phrases were sometimes dropped or turned into English.
- Giving it the Singlish word list as a hint made it worse, not better. Names
  and your own words would have to be fixed in a text step afterwards.

This was run on a Linux machine with the full-size models, so it says what
Whisper hears, not how it runs on a phone. The app can now use Whisper (next
section), but that has not run on a real iPhone.

## Singlish words

Singlish is always *understood*. Whether it is *typed* is a setting (Settings
> Writing > Singlish in what is typed), and the default is plain English
everywhere: "eh tomorrow can or not lah, I very sian" is typed as "Can we meet
tomorrow? I'm very tired." Particles are dropped, Singlish grammar becomes
standard grammar and slang becomes its plain meaning. Names, what people are
called (Kor Kor, Ah Ma), dishes and places are kept, and Mandarin is never
translated. The other choices are plain English in Work style only, or keep
it as spoken. The word-for-word transcript in History always keeps the
Singlish. Text typed while Gemini cannot be reached is not tidied, so it
keeps the Singlish too.

`Packages/SayLahCore/Sources/SayLahCore/Singlish.swift` lists about 55
everyday Singlish words with the spelling SayLah types and the other
spellings people use. Gemini is given the list with every dictation, and the
accuracy check counts every spelling of a word as the same word. A person's
own My words always win over this list.

## Who listens: Gemini, Whisper on the phone, or the live text

Gemini's two most accurate models hear best but allow few free requests a
day. So that dictation stays good when they run out, something else can do
the listening, and Gemini then only tidies the words (lists, paragraphs,
shortening), as a small text request to a Flash-Lite model, which has the
large allowance. The order is decided in one place, `WriteUp.swift`:

1. **Whisper on this iPhone**, if its model has been downloaded (Settings >
   Whisper on this iPhone; about 630 MB, once) and it is set to listen. By
   default that is when both of the best Gemini models are used up for the
   day, or Gemini cannot be reached. It can also be set to every dictation,
   or never. Set to every dictation, the app loads it as soon as it starts.
   The keyboard, where Whisper usually cannot run, then has the live text's
   words tidied instead and stays in the app you are typing in; only with
   live text off does it hand the dictation to SayLah.
2. Otherwise, when the best models are used up, **the live text**: Gemini's
   streaming model has already heard the recording, and in testing it heard
   about as well as the best model.
3. Otherwise **Gemini hears the recording**, with whichever model is left.

With no signal, Whisper's words are typed as heard, without tidy-up.

Whisper runs through WhisperKit. It writes one language per recording, so its
choice is narrowed to English or Mandarin (left alone it took Singaporean
English for Malay), and it is given no word list (in testing a hint made it
worse).

**Inside the keyboard** is the open question. A keyboard is allowed far less
memory than an app and iOS closes one that uses too much. Every use of
Whisper in the keyboard is marked before it starts; a mark still there at
the next start means iOS closed the keyboard, and after two such stops the
keyboard stops trying and uses the live text or Gemini instead. The Whisper
screen has a "Try it in the keyboard" button and shows the result, with the
load time and the memory iOS left it. None of this has run on a real iPhone;
the automated tests use a stand-in for the model.

`tidy-test.yml` (started by hand) checks the tidy-from-text step with real
Gemini: on 24 December 2026, Flash-Lite turned a spoken list into a numbered
list (in English and in mixed Mandarin and English), split two topics into
two paragraphs, shortened a rambling message while keeping its time, amount
and name, and applied a change of mind. Five of six cases; the miss was a
short all-lowercase message left without its capital letter.

## Which Gemini model

With "Smart model order" on (the default), each dictation goes to the most
accurate model that still has free allowance left today:

1. `gemini-3.8-flash`
2. `gemini-3.6-flash`
3. `gemini-3.5-flash-lite`
4. `gemini-3.1-flash-lite`

When a model answers that its free daily limit is used up, SayLah remembers
that and skips it until the limits reset at midnight Pacific time (3 to 4 pm
in Singapore). The app and the keyboard share that record. On a free key the
two Flash models are reported to allow about 20 requests a day each and the
Flash-Lite models about 500 (December 2026; your own figures are on AI
Studio's rate-limit page).

Accuracy is why the order matters. In the accent test of 23 December 2026,
Gemini 3.8 Flash got real Singaporean read speech right apart from two
unusual names, while Flash-Lite misheard more ("Strata Titles Board" became
"strata title bowl"). With billing turned on for the key, the first model
never runs out. Switch "Smart model order" off in Settings to choose a main
and a backup model yourself.

## Other things it does

| Feature | How it works |
|---|---|
| Change your mind mid-sentence | "Thursday, no wait, Friday" is typed as "Friday" (not in the Exact words level) |
| Live text | While the keyboard listens, your words appear in place of the keys, about a second behind your voice |
| Typed at once | The moment you stop, the live text goes in; the tidied version replaces it a second or two later if the text is untouched |
| Hold to talk | Hold the mic key while you speak and let go to finish. A quick tap still starts and stops |
| Cancel | While listening, Cancel on the keyboard throws the recording away; nothing more is sent |
| Scrolling mid-dictation | If the keyboard closes while it listens (scrolling a chat does this), the microphone stops but your words are kept. When the keyboard is back in the same text field within a minute, it carries on listening by itself. When it cannot tell (two empty message boxes look alike), it shows "Paused. Tap the mic to carry on." and waits for the tap. Everything is typed as one piece when you tap stop. What you say while the keyboard is closed is not heard. After a minute, or in a different text field, the part already recorded is written up and typed or waits under Last |
| Where a dictation is typed | Only where the keyboard can tell it was meant to go: you tapped the mic on this keyboard, the app was listening while this keyboard showed, or the keyboard is back in the same text field. Otherwise it says "Your dictation is ready. Tap Last to type it here." Undo removes a dictation only while it is still the last thing in the text field |
| Slow or unreachable Gemini | Cancel stays while the keyboard writes; tapping it frees the mic at once, and the text goes under Last if it arrives after all. Each model gets 40 seconds in the keyboard before the next is tried. While a recording is written up, a copy is kept on the phone so it survives iOS closing the keyboard |
| Timer and sound meter | The keyboard shows "Listening 0:07" and five bars that move with your voice |
| Last | Types the most recent dictation again; touch and hold for your exact words |
| Learn from my corrections | SayLah keeps the sound of your last 20 dictations of 30 seconds or less. Fix a word in History, or rewrite "what you really said", and that recording becomes a voice sample with the corrected words |
| Learn from edits in the text field | After a dictation is typed, the keyboard follows it for ten minutes. If you correct a word in the message box to one that sounds like it ("Davy" to "Devi", "pie say" to "paiseh"), it was misheard: when the message is sent or the keyboard closes, the pair is saved, the keyboard shows "Learned …", and Gemini is told about it from the next dictation on. The app adds it to My words when next opened, where it can be deleted. Rewording, added or deleted words, changed figures, endings and capitals teach nothing. Two everyday words ("tree" to "three") are learned only the second time the same correction is made. Off with "Learn from my corrections" |
| Share a word list | My words > Share my words makes a file to send; Import a word list reads one, or a plain text file with one word per line |
| Voice notes | Home > Record a voice note takes up to 5 minutes, writes it up as notes with a title, and saves a text file in Files under SayLah > Notes |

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

Capital letters count. The `APP_BUNDLE_ID` secret in step 6 must be spelled
exactly like the App ID, capitals included. The App Group may be capitalised
differently; the upload uses whatever spelling Apple has.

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
**Upload to TestFlight** > Run workflow. It refuses a commit that has not
passed Build and test, so run that first. When it finishes, the
build appears in App Store Connect under TestFlight after Apple processes it.
The first upload went through on 26 December 2026 (build 5), after three
fixes found along the way. If a later run stops, its log says what went wrong.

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
| Double space types a full stop | Auto-correction works out which everyday word a slip of the fingers was meant to be: a neighbouring key (even two: "tsje" becomes "take"), swapped letters, a missed or doubled letter, a missed vowel ("jt" becomes "it"). It leaves short forms (tmr, pls) and Singlish alone and knows local names (Singlish, Tampines). It does not use the sentence so far, as Apple's does, so a slip that makes another real word ("form" for "from") is not caught |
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
- Recording inside the keyboard is limited to 2 minutes a time and sends
  fewer voice samples than the app does, because iOS gives a keyboard far less
  memory than an app.
- On the fall-back path, after the app opens to start the microphone, going
  back to your app is a manual tap. iOS offers no approved way to do it for
  you.
- "Hey Siri, dictate with SayLah" starts a dictation. Handing your words on to
  Siri to carry out is not possible.
- Saving into Google Drive depends on Google's Files integration, which often
  refuses other apps. iCloud Drive and "On My iPhone" work.

## Credits

Whisper on the phone runs through WhisperKit by Argmax (MIT),
https://github.com/argmaxinc/WhisperKit. The Whisper model is by OpenAI (MIT);
its iPhone version is downloaded from
https://huggingface.co/argmaxinc/whisperkit-coreml when the user asks for it.
The mixed-language test recordings come from ASCEND (CC BY-SA 4.0),
https://huggingface.co/datasets/CAiRE/ASCEND; they are fetched when the test
runs and are not stored here.

Chinese word list derived from jieba (MIT) with pinyin from pypinyin (MIT).
See `Tools/build_pinyin_db.py`.

The keyboard's list of everyday English words (`Keyboard/Resources/words-en.txt`)
is adapted from the English 1-gram list in
https://github.com/orgtre/google-books-ngram-frequency, which is taken from the
Google Books Ngram Corpus and licensed under Creative Commons Attribution 3.0
Unported (https://creativecommons.org/licenses/by/3.0/). Changes made: put in
small letters, with the counts, two-letter non-words, Roman numerals and rude
words removed.

Recording inside the keyboard (`Keyboard/WebAudioCapture.swift`) is adapted
from ios-keyboard-dictation by Stephan Cilliers (MIT),
https://github.com/stephancill/ios-keyboard-dictation.
