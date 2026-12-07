# SigmaFlow on the Chrome Web Store

What the developer dashboard asks for, field by field, ready to paste. The upload is
`make extension-zip FIRST=1` the first time (it carries the private key so the store keeps the
ID `gcaepogaaolbllpamlfmbdnliikmmgfj`), then `make extension-zip` for every update. Raise
`version` in `BrowserExtension/manifest.json` for each update.

Once it is published, set `BrowserBridge.storeURL` to the listing's address, and Add in
Settings opens the store in place of the Developer mode steps.

## Store listing

**Name:** SigmaFlow

**Summary** (132 characters at most, the manifest's description):
Records calls and conversations, shows your recordings, and fixes typos as you type. Works with SigmaFlow on your Mac.

**Description:**

SigmaFlow types what you say, anywhere on your Mac. This extension makes it just as good in
your browser.

Records your calls. On Google Meet, Zoom, Zoho Meeting or any call in your browser, press With
video or Audio only. SigmaFlow records the meeting on your Mac and writes the transcript the
moment it ends. With video, only that tab is filmed, even while you use other tabs.

Records the conversation in the room. Two or three people talking in front of your Mac: start
it from the side panel, and watch the lines appear as they speak.

Your recordings in the browser. Meetings, conversations and dictations in a tab of their own:
search them, open a transcript, play it from any line.

Ask about your meetings. Type a question at the foot of the side panel, like "what did we decide
about pricing last week?" SigmaFlow answers from your meetings and conversations and lists the
moments it used. Click one to open the transcript right there.

Fixes typos as you type. Finish a word with a typo and it is fixed before your next letter,
using your Mac's own spelling and your SigmaFlow dictionary. Press Delete right after to keep
your word, and it is never changed again.

Learns from your fixes. When you correct a word SigmaFlow got wrong in Gmail, a chat or a help
desk, SigmaFlow remembers it, and gets it right next time. Your saved dictation keeps the words
you actually sent.

Autowrite reads the whole conversation. Hold the Autowrite key and say what you want written.
SigmaFlow reads the whole thread, not just what fits on your screen, and writes a reply that
fits.

Works with SigmaFlow for Mac, free and open source: github.com/itsgrj/SigmaFlow

Click the toolbar icon to open the side panel. Switch it off for any site from the panel's
settings. It never reads password boxes, and the extension sends nothing over the internet: what
it reads goes to SigmaFlow on your Mac. Autowrite and Ask use the AI model you picked in
SigmaFlow; on your Mac it stays there, and with Claude or OpenRouter it goes to them with your
own key.

**Category:** Productivity, Tools
**Language:** English

**Pictures:**
- Icon: `BrowserExtension/icons/128.png`
- Screenshots: 1280 x 800, at least one, up to five
- Small promo tile: 440 x 280

## Privacy tab

**Single purpose:**
Brings the SigmaFlow Mac app into the browser: it records calls and conversations with the app,
shows the app's recordings and answers questions about them, fixes typos as you type, gives the app the text box it just typed
into so it can learn from corrections, and, while the Autowrite key is held, the words of the
page so it can write replies that fit.

**Permission justifications:**

- `nativeMessaging`: the only way the extension talks to the SigmaFlow app on the same Mac.
  Nothing it reads leaves through any other route.
- Content script on every page: notices when a word is finished in a text box and sends that
  one word, with the few words before it, to the SigmaFlow app, which answers with a spelling
  fix or nothing. Nothing typed is kept.
- `scripting`: reads the focused text box after SigmaFlow types into it, and the page's words
  while the Autowrite key is held, only when the SigmaFlow app asks.
- `storage`: keeps the list of sites the person switched the extension off for, the sites
  they chose to always record, and the extension's few switches.
- `tabCapture`: films the call's tab, and only that tab, after the person presses With video
  in the side panel, so the recording shows the meeting even while another tab is in front.
- `activeTab`: the click on the toolbar icon that opens the side panel is what lets the
  extension film that tab, if the person then records the call with video. Nothing else uses it.
- `offscreen`: the page that turns that tab's picture into video pieces for the SigmaFlow app
  while the call records.
- `sidePanel`: opened by the toolbar icon, it holds everything the extension shows: Record
  this meeting? on a call, recording in the room, the lines as they are said, the person's
  recent recordings, Ask (questions about their recordings, answered by the app) and the
  extension's settings.
- `alarms`: reconnects to the SigmaFlow app if it was quit and opened again.
- Host permission `<all_urls>`: SigmaFlow types into any website the person uses (mail, chat,
  help desks, documents), so the extension has to be able to read the box it typed into on any
  of them. Each site can be switched off from the toolbar.

**Remote code:** No, I am not using remote code.

**Data usage:** Website content (each word as you finish typing it, with the few words before
it, for a spelling fix; the text box SigmaFlow typed into; the page's words for Autowrite; the
picture of a call's tab while the person records it with video; the addresses of open tabs,
read when a call starts to name its site; the questions typed into Ask).
All of it goes only to the SigmaFlow app on the same Mac. Not sold to third parties; not used or transferred for purposes unrelated to the
single purpose; not used to determine creditworthiness or for lending.

**Privacy policy:** https://github.com/itsgrj/SigmaFlow/blob/main/PRIVACY.md
