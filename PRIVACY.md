# Privacy

SigmaFlow runs on your Mac. It has no account, no server of its own and no analytics. This
page covers the SigmaFlow app, the SigmaFlow browser extension and the SigmaFlow website.

## The browser extension

The extension helps the SigmaFlow app on your Mac at these moments, and does nothing at any
other time.

- **While you type in a text box on a website.** Each time you finish a word, it sends that one
  word, with the few words before it, to SigmaFlow on your Mac, which checks the spelling and
  sends back a fix if there is one. Nothing you type is kept, and nothing is sent over the
  internet. You can turn this off in SigmaFlow's Settings, Connections, or from the toolbar
  button. It never reads password boxes.
- **Right after SigmaFlow types into a text box on a website.** It reads that one box for up
  to three minutes, so SigmaFlow can learn when you fix a word it got wrong, and so your
  saved dictation matches what you sent. It never reads password boxes.
- **While you hold the Autowrite key.** It reads the words on the page in front of you, so
  SigmaFlow can write a reply that fits the whole conversation, not only the part on your
  screen.
- **When you record a call.** Only after you press With video or Audio only in its toolbar
  button, or when you have switched on Always record for that site. The sound is recorded by
  the SigmaFlow app, as any meeting is. With video, the extension films that one tab with
  your browser's tab capture, and sends the picture to SigmaFlow on your Mac while the call
  is recorded; other tabs are never filmed. Your browser shows that the tab is being shared.
- **When a call starts in your browser.** SigmaFlow asks which site the call is on, so the
  recording can say "Google Meet" and so Always record knows the site. The extension looks at
  the addresses of your open tabs and answers with the site's name only.
- **When you open your recordings.** The side panel and the recordings tab show the meetings,
  conversations and dictations in your SigmaFlow folder, and while you record, the side panel
  shows that recording's lines, photos and screenshots as they come. Their sound, video and pictures come
  from the SigmaFlow app over a connection that only works on this Mac (127.0.0.1) and only
  until SigmaFlow quits.

What it reads goes to the SigmaFlow app on the same Mac, through your browser's own
connection to it (native messaging). The extension sends nothing over the internet, and it
keeps nothing except, saved in your browser: the sites you switched it off for, the sites you
chose to always record, and its own few switches.

You can switch it off for any site from its toolbar button, or remove it from SigmaFlow's
Settings, Connections.

## What the SigmaFlow app does with it

- A call or conversation you record is saved as files in the SigmaFlow folder in your home
  folder, and transcribed on your Mac, as any recording made in the app.
- A fix you make can become a word in your SigmaFlow dictionary, which you can see and
  delete on the Dictionary page. A word you keep by pressing Delete right after SigmaFlow
  fixed its spelling is only remembered until SigmaFlow quits, and is never saved. Your
  dictations are saved as files in the SigmaFlow folder in your home folder.
- Autowrite gives the page to the AI model you chose on SigmaFlow's Styles page. With Apple's
  model or your own model on this Mac, it stays on your Mac. With Claude or OpenRouter, it is
  sent to that company with your own key, under that company's terms, and only while you
  hold the key and ask.
- A meeting or conversation is summarized only when you press Summarize on it, by the same AI
  model. With Apple's model or your own model on this Mac, its transcript stays on your Mac.
  With Claude or OpenRouter, its transcript is sent to that company with your own key, under
  that company's terms. The summary is saved in that recording's file in your SigmaFlow
  folder, and nowhere else.
- Ask, in the browser extension's side panel, answers a question about your meetings and
  conversations only when you send one, with the same AI model. SigmaFlow picks the parts of
  your transcripts that fit the question and gives them, with the question, to that model.
  With Apple's model or your own model on this Mac, they stay on your Mac. With Claude or
  OpenRouter, they are sent to that company with your own key, under that company's terms.
  The chat is kept only in your browser until it closes, and nowhere else.

SigmaFlow never sells, shares or uses any of this for advertising, and nobody at SigmaFlow
can see it.

## Speech models

SigmaFlow turns what you say into words on your Mac. A model you pick on the Models page
downloads once from Hugging Face and then works with no connection. TinyASR downloads one
language pack, about 30 to 40 MB, from Hugging Face when you pick that language on the Models
page, or the first time you dictate in it, the same way. These downloads only fetch the model's files: nothing you say, type or
record is sent with them, and the sound of your dictation never leaves your Mac.

## The website

The website lets you try SigmaFlow before you download it: hold Right ⌘ and talk, and what you
said is typed on the page.

- **While you hold the key.** The page asks your browser for the microphone and turns what you
  say into words with the browser's own speech recognition, because a web page can't run
  SigmaFlow's models. Your browser decides where that happens: Chrome sends the sound to
  Google to be turned into words, and Safari uses Apple's speech recognition, under that
  company's terms. The SigmaFlow app does this on your Mac instead.
- **What the page keeps.** Nothing. The words stay on the page until you leave it. The only
  thing saved is whether you picked the light or the dark look, in your browser.
- The website has no analytics and no cookies, and sends what you say nowhere else.

## Questions

Open an issue at [github.com/itsgrj/SigmaFlow](https://github.com/itsgrj/SigmaFlow/issues).
