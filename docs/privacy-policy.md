# SayLah privacy policy

_Last updated: 26 December 2026_

SayLah is published by Jeremy ("we"). Contact: epsilondesignsg@gmail.com.

## The short version

SayLah has no server and we receive none of your data. Your recordings are
sent from your iPhone straight to Google's Gemini service, using an API key
that belongs to you. Everything else stays on your iPhone.

## What SayLah stores on your iPhone

- Your Gemini API key, in the iOS Keychain. While "Record inside the
  keyboard" is on, a copy is also kept in the private storage that only
  SayLah and its keyboard can open, so the keyboard can reach Gemini. That
  copy is left out of backups and is removed when you switch the setting off.
- Your dictation history (the text, not the audio).
- Your practice recordings and the sentences they belong to.
- While "Learn from my corrections" is on, the sound of your 20 most recent
  dictations of 30 seconds or less, so that a correction can become a voice
  sample. Older ones are deleted automatically.
- While "Learn from my corrections" is on, the keyboard compares the text
  field with a dictation it has just typed, for up to ten minutes, to notice
  a misheard word that you correct there. This happens on your iPhone. Only
  the corrected word and the word it replaced are kept (in My words, where
  you can delete them); like your other words, they are sent to Gemini with
  later dictations so that it spells them your way. Nothing else in the text
  field is stored or sent.
- Voice notes you record, as text files in the Files app.
- The words you teach it, your settings and the optional "About you" note.
- The Whisper speech model, if you download it, in the storage SayLah shares
  with its keyboard. It is left out of backups.
- How quickly the keyboard's keys respond: a count of key presses and how
  many milliseconds they took, shown under Settings > Keyboard speed. It
  holds no letters or words, stays on your iPhone and is never sent anywhere.

You can delete all of it at any time in Settings > Delete all my data, or by
deleting the app. "Delete all my data" also empties the keyboard's own small
lists described below, the next time the keyboard opens with Full Access on;
with Full Access off the keyboard cannot be told, and deleting the app
removes them.

## What leaves your iPhone

When you dictate, SayLah sends the following to Google Gemini
(generativelanguage.googleapis.com) so that it can return text:

- the recording you just made
- a few of your practice recordings and their sentences, if voice samples are on
- the words you have taught it
- your "About you" note, if you wrote one

This is sent under your own Gemini API key and is handled by Google under the
terms you accepted with Google. On Gemini's free tier, Google may use this
content to improve its products and people at Google may review it. Do not
dictate confidential, medical or other sensitive information on a free key.
See https://ai.google.dev/gemini-api/terms.

Nothing is sent anywhere else, apart from the one-time download described
under "Whisper on this iPhone". SayLah contains no advertising, no analytics
and no tracking.

## Live text

While "Live text while I speak" is on (the default), the sound of a dictation
made on the keyboard is sent to Gemini as you speak, so that your words can
be shown on the keyboard while you talk. It goes to the same Google service,
with the same key and under the same terms. When you stop, the words it
heard are sent to Gemini once more, as text, to be tidied. The recording
itself is sent again only if live text heard nothing, or if you switch on
"Hear the recording a second time"; your practice recordings travel only
with a recording, so they are not sent otherwise. If you tap Cancel, sending
stops at once and nothing is typed or kept, but the sound sent up to that
moment has already reached Google. Switch live text off and nothing is sent
until you stop; the recording is then sent when you do.

## Tidying on this iPhone

Under Settings, "Tidy with" can be set to use the language model that Apple
builds into iPhones with Apple Intelligence (iOS 26 or later), alone or
together with Gemini. When that model tidies a dictation, the words are
handled on your iPhone by iOS and are not sent to Gemini or to anyone else.
With "This iPhone only", the words of a keyboard dictation are never sent to
Gemini to be tidied; live text, if it is on, still sends the sound as you
speak. With either "then" setting, the words go to Gemini only when the
setting says Gemini is to tidy them.

## Whisper on this iPhone

If you choose to download Whisper (Settings > Whisper on this iPhone), the
model file is fetched once from Hugging Face (huggingface.co), which, like
any website, sees your iPhone's internet address when it is downloaded. Nothing
about you or your dictations is sent to it.

When Whisper does the listening, the recording stays on your iPhone. Only the
words it heard are sent to Gemini, as text, to be tidied, together with the
words you have taught it and your "About you" note. With no connection,
nothing is sent at all.

Which of the two listens depends on "When it listens":

- "For every dictation": the recording is never sent to Gemini. If Whisper
  cannot make out any words, or cannot run where you are dictating, you are
  told so and nothing is sent. On the keyboard, where Whisper usually cannot
  run: with live text on, the words the live text heard are sent to Gemini as
  text to be tidied, and the recording is still not sent; with live text off,
  the keyboard hands the dictation to the app, where Whisper listens.
- "When Gemini's best is used up, or no signal": Gemini normally hears the
  recording, and Whisper steps in only then. If Whisper in turn hears
  nothing, the recording may still go to Gemini.

Live text is separate from both. While it is on, the sound goes to Gemini as
you speak; switch live text off if you want recordings to stay entirely on
the phone.

## The keyboard and "Allow Full Access"

The SayLah keyboard needs Full Access for dictation only: to record after
you tap its microphone button, to send that recording to Gemini, and to pass
messages to the SayLah app on your iPhone. The keyboard does not keep a
record of what you type and does not send your typing anywhere. It counts
key presses and times them, without the letters, so that slow typing can be
found and fixed. It also notes how each of the last few dictations ended
("Tidied text typed", for example), without any of their words. To type the way you do, it keeps three small lists on your
iPhone: words it corrected that you changed back twice (so it leaves them
alone), which Chinese character you picked for a pinyin spelling, and pairs
of everyday words you corrected once after a dictation (so it can tell a
habit from a slip). These lists never leave your iPhone. Typing works
without Full Access.

## Microphone

SayLah uses the microphone only after you tap a microphone button, in the
app or on the keyboard. A recording made on the keyboard stops by itself if
the keyboard is dismissed. What you had said up to then is kept on your
iPhone, in the keyboard's own temporary storage, so that it is not lost. If
the keyboard comes back in the same text field within a minute, it carries
on listening by itself and the whole dictation is written up when you tap
stop. Otherwise the part already recorded is written up when the keyboard
next appears, or deleted unheard if that is more than an hour later. Tap
Cancel if you want a recording thrown away instead. While the keyboard is
writing a recording up, it also keeps a copy in that temporary storage, so
the words survive if iOS closes the keyboard first; the copy is deleted as
soon as the write-up ends. If Gemini could not be reached and nothing could
be typed, the recording is kept there for up to an hour so that you can send
it again with Retry; it is deleted when you do, when a later dictation is
typed, or when the hour is up. If you record through the app and turn on "Keep
the microphone ready", iOS shows its orange microphone indicator during that
time; nothing is recorded or sent until you tap the microphone.

## Saving to a folder

If you turn on "Save each dictation to a file", the text is written to the
folder you chose. If that folder belongs to a cloud storage service, that
service's own privacy policy applies to those files.

## Age

SayLah is for adults aged 18 and over, as Google's Gemini API terms require.

## Changes

We will update this page if the app changes how it handles data.
