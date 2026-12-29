# Test checklist for a real iPhone

None of these can be checked in the simulator. Tick each off on your own
iPhone, and note what happened for any that fail.

## Setup
- [ ] App opens to the welcome screen
- [ ] Cannot continue until both switches are on
- [ ] A wrong Gemini key gives a clear message when you dictate
- [ ] The right key saves, and "Load models from my key" lists models

## Dictating inside the app
- [ ] First tap on "Start dictating" asks for microphone permission
- [ ] Level bars move while you speak
- [ ] Text appears after you tap Stop
- [ ] Mixed English and Mandarin comes out in both scripts
- [ ] "Clean up + shorten rambling" shortens a long, repetitive message and keeps the facts
- [ ] Saying "there are three reasons, number one..." produces a numbered list
- [ ] "Show my exact words" shows the untidied version

## Voice training
- [ ] Recording a sentence saves it and moves to the next
- [ ] Play works
- [ ] Importing a .txt file adds your sentences
- [ ] Accuracy check runs to the end and shows two percentages

## Keyboard
- [ ] SayLah appears under Settings > SayLah > Keyboards
- [ ] Typing letters, numbers, symbols, shift, caps lock and delete works
- [ ] Each key shows a bubble and gives a light vibration (needs Full Access)
- [ ] Typing fast with two thumbs does not drop letters, and they come out in the order typed (try "the", "and", "you" as fast as you can, ten times)
- [ ] Letters appear as fast as on the Apple keyboard, in English and in pinyin. The suggestions may trail the typing by a moment; the letters must not
- [ ] The keys at the left and right edges (q, a, p, l) respond as quickly as the middle ones
- [ ] After a minute of typing, SayLah > Settings > Keyboard speed shows the keys typed, and "Usual" times of a few milliseconds. Send a screenshot if typing feels slow
- [ ] Touch o, slide to p and lift: p is typed, and the enlarged letter follows the finger
- [ ] After fast typing, Keyboard speed shows "Taps between keys" above 0 (iOS only passes a keyboard the touches on something it has drawn; 0 after a lot of fast typing means taps in the gaps are being lost again)
- [ ] In a chat: "adn", "taht", "nkw", "recieve", "istigator" and "sungkish" are fixed on space (to and, that, now, receive, instigator, Singlish); "tmr", "pls", "thks", "teh" and "lah" are left alone
- [ ] Type fast and carelessly: "how long does jt tsje to retain car plate ans get issued another one" comes out as "how long does it take to retain car plate and get issued another one"
- [ ] Dictate "eh tomorrow can meet or not lah, I very sian today": it is typed in plain English with no lah or sian. With Settings > Writing > Singlish set to "Keep it as spoken", the same words keep them
- [ ] In a browser's search or address bar (which asks for no auto-correction): nothing changes on space, but the fix shows above the keys and a tap applies it
- [ ] Undo the same correction twice with delete: from then on that word is kept as typed
- [ ] No tap is lost: tapping between two keys, between two rows, or at the very edge of the screen beside q, p, a and l still types the nearest letter
- [ ] Typing "recieve" then space gives "receive"; delete straight after puts "recieve" back
- [ ] "lah", "paiseh", and a name from My words are left alone
- [ ] Dictate a message with a name it gets wrong, fix the name in the message box, send: the keyboard shows "Learned …" and the next dictation spells the name right. The pair is in My words after opening SayLah
- [ ] Dictate, then reword a few ordinary words and send: nothing is learned
- [ ] Suggestions appear above the keys while typing a word, and tapping one inserts it
- [ ] Holding the space bar and sliding moves the cursor
- [ ] Holding delete speeds up
- [ ] A text replacement from iPhone Settings > General > Keyboard works
- [ ] In a password field iOS shows its own keyboard instead (expected)
- [ ] 中 switches to pinyin; typing "nihao" shows the letters inside the text (underlined or highlighted, as on the Apple keyboard) and offers 你好 from the left edge of the bar; space picks the first choice and the letters turn into the word
- [ ] The same in WhatsApp, Notes, Safari's address bar and a web page's text box: in each, the letters appear while typing and nothing is left behind or doubled after choosing a word
- [ ] Type "ni", tap somewhere else in the text, then type "hao": the first letters stay as "ni" and the new word starts at the cursor
- [ ] Typing "jintiantianqihenhao" offers 今天天气很好 as the first choice
- [ ] Without Full Access, typing still works and the mic explains what to turn on
- [ ] With Full Access, the mic starts listening right in the keyboard, without leaving WhatsApp
- [ ] The first time, if it says SayLah may not use the microphone, opening SayLah once and allowing it fixes that
- [ ] While it listens, the keys give way to your words, about a second behind your voice
- [ ] Mixed English and Mandarin shows in both scripts in the live text
- [ ] Tapping the red button shows "Writing…", then types the tidied text, and "Undo" appears
- [ ] SayLah > Settings > Keyboard speed lists that dictation as "Tidied text typed after N s." with the model's name
- [ ] The words appear in the message the moment you tap stop, with "Typed. Tidying…", and the tidied version replaces them a second or two later; Keyboard speed says "The tidied text came N s after the stop"
- [ ] In flight mode with live text on (start dictating, then switch flight mode on before you stop): the words are still typed the moment you stop, and the keyboard says "Kept the live text."
- [ ] With "Hear the recording a second time" on and "Type it at once" off: tidied text appears within about 2 seconds with "Typed. Checking the recording…", and may change slightly within the next few seconds
- [ ] The keyboard never shows "Writing…" for more than about 8 seconds
- [ ] Settings > "Model on this iPhone" says Ready (it needs Apple Intelligence switched on in the iPhone's Settings)
- [ ] "Tidy with" set to "This iPhone only": a dictation is typed, then tidied; Keyboard speed names "on this iPhone" and the seconds. Try a short message, a long one, a list, one with Mandarin, and one that is a question
- [ ] The same in flight mode switched on just before stop: it is still tidied
- [ ] "This iPhone, then Gemini": when the iPhone's model is turned away, Keyboard speed says "The first choice did not do it" and why
- [ ] "Gemini only": Keyboard speed shows about 2 seconds, not 4, from the second dictation on
- [ ] In flight mode with live text off: after a dictation the keyboard says the recording is kept, and the Last button reads Retry. Flight mode off, tap Retry: the text is typed
- [ ] With a very weak signal: after about 8 seconds the live text is typed as heard, with "Typed. Tidying…"
- [ ] With "Type it at once, tidy after" switched on: tapping the red button types the live text at once, and a second or two later the tidied version takes its place (status goes from "Typed. Tidying…" to "Typed"). If it does not, note what the keyboard says and what Keyboard speed lists
- [ ] In WhatsApp, if you tap Send before the tidied version arrives, nothing else changes
- [ ] If you type a letter before the tidied version arrives, your text is left alone
- [ ] Holding the mic key while speaking and letting go types the text; the first word is not cut off
- [ ] A quick tap on the mic still starts, and a second tap stops
- [ ] With mobile data and Wi-Fi off, dictation says it cannot reach Gemini and the keyboard keeps working
- [ ] A dictation of over a minute shows live text all the way through
- [ ] Dismissing the keyboard while it listens turns the orange microphone dot off within a few seconds
- [ ] In WhatsApp, with some text already in the message box, start dictating, then scroll the chat so the keyboard closes (the orange dot goes off). Tap the message box again within a minute: the keyboard is listening again by itself, the timer carries on from where it was, and with live text on your earlier words are still shown. Say more, tap stop: both parts are typed as one piece
- [ ] The same with an empty message box. Note which happens: the keyboard carries on by itself (iOS told it this is the same text field), or it shows "Paused. Tap the mic to carry on." and carries on at the tap. Either is correct; which one tells us how iOS identifies text fields
- [ ] The same, but wait more than a minute before tapping the message box: the microphone stays off, the keyboard shows "Writing…", then types what you said, with Undo
- [ ] The same, but tapping the message box of a different chat that has a draft in it: the microphone stays off, nothing is typed, and Last types it
- [ ] With airplane mode on, dictate and tap stop: Cancel is offered while it shows "Writing…", and tapping it frees the mic at once
- [ ] Turn the phone on its side in Notes: the keyboard is lower and every key can still be tapped
- [ ] Tap stop, then scroll so the keyboard closes while it shows "Writing…". Tap the message box again: what you said is typed
- [ ] The dictation shows in the app's History the next time you open SayLah
- [ ] A 90-second dictation still comes back (the keyboard has little memory)
- [ ] Typing stays smooth after several dictations, and the keyboard does not disappear by itself

With Settings > Keyboard > "Record inside the keyboard" switched off:
- [ ] The mic opens SayLah and it starts listening
- [ ] After "Done", going back to WhatsApp types the text by itself
- [ ] Going back to WhatsApp while still listening, then tapping stop on the keyboard, types the text
- [ ] Within the keep-ready time, the mic works again without opening SayLah
- [ ] "Undo" removes the text just typed
- [ ] Chat / Work / As said changes how the same sentence comes out
- [ ] It works in WhatsApp, Claude, Grok and Notes

## Whisper on this iPhone
- [ ] Settings > Whisper on this iPhone > Download finishes (about 630 MB) and the model shows as on this iPhone
- [ ] The first load finishes and "Time to load" appears under "In the app"
- [ ] "Test with my last dictation" shows what Whisper heard and how long it took
- [ ] Set to "For every dictation": a dictation in the app comes back, and History shows "whisper-large-v3-turbo + ..." as the model
- [ ] A spoken list ("there are three parts, number one...") still comes out as a numbered list
- [ ] Mixed English and Mandarin: note what Whisper does with the Mandarin parts
- [ ] In flight mode, a dictation in the app still types the words (untidied) and says so
- [ ] "Try it in the keyboard", then bring up the keyboard in another app and wait: note whether it says Works or Does not work, and the memory figures
- [ ] With "For every dictation" and live text on: the keyboard's mic records in the keyboard, without opening SayLah, and types tidied text
- [ ] With "For every dictation" and live text off: the keyboard's mic opens SayLah. If Whisper is still loading it says "Loading Whisper…", and the text comes when it is ready
- [ ] With "For every dictation": closing SayLah completely and opening it again does not make it close by itself
- [ ] If the keyboard vanishes during the trial, it comes back and typing still works

## Things that should not happen
- [ ] The orange microphone dot does not stay on after the keep-ready time ends
- [ ] A phone call during dictation does not crash the app
- [ ] Locking the phone during dictation does not lose the app's history

## Newer features
- [ ] Saying "let's meet Thursday, no wait, Friday" types only "Friday"
- [ ] While listening, the keyboard shows a timer counting up and bars that move with your voice
- [ ] Cancel while listening types nothing, and the orange microphone dot goes off
- [ ] After a dictation, "Last" types it again; holding "Last" types your exact words
- [ ] History shows which model answered; the first dictations of the day use gemini-3.8-flash
- [ ] After the daily limit message appears once, later dictations go straight to the next model without a delay
- [ ] In History, changing "What you really said" and saving adds a recording under Voice > My recordings
- [ ] My words > Share my words sends a file by WhatsApp or AirDrop; Import a word list reads it on another phone
- [ ] Home > Record a voice note for two minutes gives notes with a title, and a file appears in Files > On My iPhone > SayLah > Notes

## Other
- [ ] "Hey Siri, dictate with SayLah" opens the app listening
- [ ] Saved files appear in Files > On My iPhone > SayLah
- [ ] "Delete all my data" returns the app to the welcome screen
