# SayLah design notes

The conventions the screens follow. They come from applying the parts of
ibelick's `baseline-ui` and `fixing-accessibility` skills
(github.com/ibelick/skills) that carry over from web pages to a native iPhone
app. The skills' web-only rules (Tailwind, React, ARIA attributes) have no
equivalent here; iOS provides those behaviours itself.

## Rules

| Rule | How SayLah follows it |
|---|---|
| One accent colour, used sparingly | A single rust accent. Each screen has at most one filled button; list rows use ordinary text colours. |
| No gradients, glows or decorative animation | None. The only motion is the level bars while listening and a 0.2 s fade on confirmations. |
| Respect Reduce Motion | The level bars stop animating when Reduce Motion is on. |
| Confirm anything destructive | Deleting all data, history, recordings, a single dictation, your own sentences and the Gemini key each ask first. |
| Show a problem where it happened | Problems appear in red under the control that caused them (key, models, folder, recording, accuracy check, dictation). A passing message is never the only place a problem is shown. |
| A disabled button says why | Run check, Load models and Save key explain what is needed first. |
| Empty screens offer the next step | An empty History has a "Dictate something" button; other empty lists sit under the form that fills them. |
| Every control has a name | Icon-only buttons and keyboard keys carry spoken labels; decorative icons are hidden from VoiceOver. |
| Confirmations are announced | "Saved", "Copied" and similar messages are also read out by VoiceOver. |
| Touch targets of 44 points | The keyboard's top bar, its suggestions, the microphone button and the play button are at least 44 points tall. |
| Feedback within 200 ms | Keys respond on touch-down with a bubble and a light vibration; nothing animates. |
| Text scales with the reader's setting | Screens use the system text styles, so they follow the iPhone's text size. Numbers that change use fixed-width digits. |
| Readable contrast | White text on the accent colour is 5.7:1 in light mode and 3.4:1 in dark mode (comparable to Apple's own blue); the accent on a dark background is 5:1. |

## Not yet done

- The keyboard's key labels do not scale with the text size setting (the same as Apple's keyboard).
- No iPad layout.
