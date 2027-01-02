# The Paper file "SigmaFlow for Mac"

SigmaFlow's design lives in Paper.design since 28 Nov 2026. It replaced the Figma file
"[ SIGMAFLOW ]" (`ucHDq8KTA5W3xmG1ssf1mX`, see [../figma/README.md](../figma/README.md)), which
stays frozen as history.

- File: "SigmaFlow for Mac", id `01M8F5H1CS0853NZ8EJ8X0NE3P`,
  <https://app.paper.design/file/01M8F5H1CS0853NZ8EJ8X0NE3P>
- Where: team SIGMA, folder Projects › SigmaFlow. Beside it: an Archive folder (retired files,
  never deleted) and "SigmaFlow Explorations" (`01M8MWXH1ABKWZQBPGF60QNKNH`, made 30 Nov 2026:
  ideas not built yet, one page per idea, dated; it carries a copy of the `DS` tokens it uses,
  since masters cannot be cloned across files). An idea's chosen design sits alone on its page
  (arrow icon); superseded drafts and directions not taken move to an Archive page at the foot of
  the list (paper icon, below a divider), never beside the chosen screens. Comments are applied
  to the chosen screen in place, never as a "new" copy next to it. "SigmaFlow Website"
  (`01M8P4Q7DKYJ1FV4DCEBSCDG0Z`, made 30 Nov 2026) holds the website: its first page draws the
  page brought up to 1.3.4 in both looks (light `site/index.html`, dark `site/linear.html`), each
  with today's hero and the Right ⌘ key hero, waiting for Gokul's pick before `site/` changes.
- Built fresh from the code and the app's own renders, not imported from Figma: Paper detaches
  components and variables on paste and drops glass, and the Figma file had been drawn by a
  beginner. Gokul asked for the standard an experienced design team would set.

## The rules

1. **Screens and Overlays show only what ships**, in the version on the Cover. A design not built
   yet goes in Explorations and moves here the day it ships.
2. **Draw here first, then code.** When the file and the app disagree, update whichever is behind
   before anything else.
3. **Tokens mirror `DS`** (Sources/SigmaFlow/UI/DesignSystem.swift) and each says which `DS` name
   it is. No literal colour or size in a design; add the token in the app and here in the same
   change. Shadows, blurs and motion have no Paper token; they are written on Tokens, Space and
   shape.
4. **Components.** Since 31 Dec 2026 the file's building blocks are Paper components (the file's
   components panel lists them). Screens use instances and set props; change a component to change
   every screen. A few bespoke overlays are still masters (see the 31 Dec entry).
5. **Names.** Artboards are `Page / Tab / State` (`Meetings / Transcript / Playing`), never
   numbers. Masters are `Kind / Variant / State` (`Button / Secondary / Hover`,
   `Icon / microphone`). Every layer is named for its role; no `Frame 12`.
6. **Content is made up** and plausible (Northwind, Maya Chen, the Q1 launch, a Vercel deploy):
   never a real dictation, meeting, colleague or customer. UI copy is the app's own, verbatim.
   No middle dots or em dashes.
7. **Checked against the app.** Screens are 1160 by 760, the window's size, so the app's renders
   lay over them: `SigmaFlow --snapshot-dir DIR --pages models,styles/custom`. A screen counts as
   done once checked that way.

## Pages

| Page | id | What |
| --- | --- | --- |
| Cover | p-1-0 | Name, the version last checked |
| Read me | p-2-0 | These rules, for whoever opens the file |
| Tokens | p-3-0 | Colour, Type, Space and shape boards |
| Icons | p-4-0 | The 61 Carbon icons in Resources/Icons, 16 px masters |
| Imagery | p-5-0 | The painting, app icon, provider marks, book covers |
| Primitives | p-6-0 | Buttons, inputs, choices, labels, indicators |
| Patterns | p-7-0 | Page head, cards and rows, list card, empty state |
| Shell | p-8-0 | Sidebar parts and the Window master |
| Overlay kit | p-9-0 | Masters for every floating panel |
| 00 First open | p-A-0 | The setup window, step by step |
| 01 Models to 09 Settings | p-B-0 to p-J-0 | One page per sidebar page, in sidebar order |
| 10 Overlays | p-K-0 | The overlays in place on a desktop |
| iPhone app | PaQ | The iPhone app's screens and its kit of components |
| Flows | p-L-0 | Journeys built from copies of the screens |

Dividers separate Foundations, Components, Screens, the iPhone app and Flows in the page list.

What the screen pages held on 28 Nov 2026, when the file was first built against 1.3.3:
First open 14 (every step and its states), Models 3, Dictations 6 (History in five states,
Insights), Meetings 9 (list, recording, transcribing, search, drop veil; transcript, playing,
video, delete question), Conversations 2, Dictionary 4, Snippets 4, Styles 8 (defaults, custom,
choosing a model, editing, your own model's four states), Autowrite 3, Settings 5 (each tab, the
Dictation tab at full length, a browser not yet added), Overlays 12 on a 1440 by 900 desktop.
The Overlay kit holds 31 masters. Meetings and Conversations were checked against renders of a
made-up SigmaFlow folder (`--snapshot-root`); states the renderer cannot reach (an open editor,
the AI model chooser, every overlay) were built from the code alone.

## Making a screen

1. Duplicate the Window frame (`18E-0` on Shell) onto the screen's page
   (`duplicate_nodes` with `parentId: "root_node_<pageId>"`). It carries the painting under its
   scrim, a Sidebar and a TrafficLights instance, and an empty Content frame with the page insets
   (24 top, 28 sides and foot) and the 28 gap between header, tabs, toolbar and card.
2. Set the Sidebar's `selected` prop to the screen's page (`update_props`), and `recording` when
   a meeting records. Its foot is the version line; pass a RelaunchCard as `foot` only for the
   update states.
3. Fill Content with instances of the components (`import X from 'paper:components/<id>'` in
   `write_jsx`), set through their props. Build by hand only what no component draws yet, and
   name it `Kind / Variant / Label` like the rest.
4. Place it: a page's tabs are rows 1000 apart (760 + 240), a tab's states run left to right
   1320 apart (1160 + 160), in the order they happen.
5. Compare with the render at the same scale and fix before calling it done.

Component ids worth knowing:

| Group | Components |
|---|---|
| Primitives | Icon `Ca7`, Button `Ca8`, Field `Ca9`, Popup `CaA`, Search `CaB`, TextArea `CaC`, Toggle `CaD`, Radio `CaE`, Tick `CaF`, Eyebrow `CaG`, KeyChip `CaH`, TagChip `CaI`, StatusLine `CaJ`, CopyButton `CaK`, Meter `CaL`, GaugeLine `CaM`, ProgressLine `CaN`, FaintDelete `CaO`, PathBar `CaP` |
| Shell | NavItem `CaQ`, TrafficLights `CaR`, RelaunchCard `CaS`, Sidebar `CaT` |
| Patterns | PageHeader `CaU`, TabStrip `CaV`, ListToolbar `CaW`, CardRow `CaX`, Card `CaY`, CardFooter `CaZ`, EmptyCard `Ca10`, EditActions `Ca11`, EditBox `Ca12`, EntryRow `Ca13`, LabeledField `Ca14` |
| Overlays | HUD `Ca15`, CorrectionNotice `Ca16`, CallPrompt `Ca17`, BrowserAsk `Ca18` |
| iPhone | PhoneStatusBar `Ca1`, PhoneHomeIndicator `Ca2`, PhoneMeetingRow `Ca3`, PhoneRecordButton `Ca4`, PhonePauseButton `Ca5`, PhoneRecordingStatus `Ca6` |

Button covers every AppButton: `kind` inverted, secondary, tertiary, outline or answer; `size`
regular (32), compact (26) or prominent (36); `state`; `icon` before the label and `trailingIcon`
after it; `iconDimmed`; `fill`. Icon's `name` takes every Carbon icon in `Resources/Icons`; the
Icons page still shows them all as `Icon / <name>` frames.

## Fonts

Geist Pixel ships its five shapes as one family at one weight, which Paper cannot tell apart, so
it falls back to a system font. On a new Mac: install Geist, Geist Mono and Geist Pixel from
`Resources/Fonts`, run `python3 Tools/paper-fonts.py` (installs Square and Circle as families of
their own), then quit and reopen Paper. Circle is only for the website; the app's wordmark is all
Square since 28 Nov 2026.

## Things that look wrong and are not

- **Text with padding gains a wrapper frame** named "Frame" when written as HTML. Pad the parent
  instead, or rename the wrapper.
- **SVG patterns do not render in Paper.** The Insights squares are one path for the empty days
  under an SVG of the active ones, in a "Year grid" frame.
- **Toggles are drawn**, matching the native small macOS switch tinted blue-700; the app uses
  the system control.
- **The traffic lights** sit on every screen; the app's own renders leave them out.
- **The sidebar is the rail tint over the painting**, as the renders draw it; in the app it is
  native vibrancy with that tint over it.
- **A transcript's path bar ends in "…"** where the app trims the recording's name in the
  middle; Paper can only trim the end. Since 1.3.8 it sits with Delete in the card's fixed
  foot, as in the app.
- **Some text sits 1 to 3 px off the renders**, and the ⌥ chips on style tiles draw about
  8 px wide: Paper measures Geist Pixel a hair differently and draws ⌥ in a fallback face.
  The tokens are the code's.

## Changes since the first build

- 28 Nov 2026, after the first build turned up bugs in the app: Dictionary rows carry the
  LEARNED tag and the footer Delete all learned (screens, the Patterns master and the
  learning flow); the overlay notices read NOTHING HEARD and MIC STOPPED with no timer or
  meter, and the words dim while writing; Models' failed row offers Try again; the version
  line reads After this; Autowrite's Saved is at full ink; the hands-free steps show only
  their own dictation; transcripts end with the recording's path beside Delete; the Styles
  chooser says OpenRouter.
- 30 Nov 2026: Delete all learned asks first ("Delete all 65 learned words?", the delete
  question) and the Dictionary footer then reads "65 learned words deleted" with Undo for
  six seconds, as Meetings does. Drawn as Dictionary / List / Learned deleted. Delete all
  learned sits in its own row at the card's foot on the right, like every page's delete, on
  every Dictionary screen, the List card master and the learning flow.
- 30 Nov 2026: the delete question says what leaves the Mac (Explorations, "Delete question:
  five directions", option 3). The Overlay kit's "In the window" section holds a master per
  kind (meeting, several meetings, conversation, photo just opened, dictations, all learned,
  each fix as “heard” → “written” fading out past the box), and Meetings / Transcript /
  Delete question uses the meeting one.
- 3 Dec 2026: the meetings list draws each name in columns (Explorations, "Meetings list: names
  in columns, B shipped"). The date, day, time and length each sit in a column as wide as the
  widest of its kind in the made-up library (date 79, day 36, time 64, length 51 on the
  Meetings screens; 78, 34, 61, 52 on Conversations), times and lengths on the right, the stamp
  in ink-secondary and the title in ink. Every "Name" row was rebuilt as a Name frame holding a
  Stamp frame and a Title: Meetings / List / Default, Drop veil, Search, Recording and
  Transcribing, Conversations / List / Default, and the flows Record a call, Transcribe a dropped
  recording, Live notes in a room and Find a moment. Transcript headers and the delete
  question keep the name as one line, as the app does.
- 3 Dec 2026, drawing what 1.3.6 shipped. **Open in Finder** (Carbon `folder`, Secondary) is
  the first header button on every Meetings and Conversations list screen and in the flows Record
  a call, Transcribe a dropped recording, Find a moment and Live notes in a room. While a meeting
  records, only Transcribe meeting and Record with key are hidden; Open in Finder stays. On
  Conversations the "Notes control" frame is now a row holding the button and "Take notes with
  key". **Styles**: the engine row reads Test key, Change (Change key is gone) on Custom styles /
  Default, Editing a style and the Make a custom style flow; the open key is a "Key block" with
  the key, Test key and Save key on one line and the Workspace ID field under it; new screens
  Custom styles / Key works and Key not accepted carry the line Test key writes. **Updates**:
  Your data now ends with the Updates card (it shipped in 1.3.4 but was only in Explorations):
  Default shows it below the fold as the app does, and two new screens, Your data / Updates and
  Update available, show the page scrolled to it. Update available has the sidebar's Update
  SigmaFlow card with the silver badge drawn still (tokens `--color-badge-white`,
  `--color-badge-hairline`, `--color-badge-ink`, `--spacing-badge-height`,
  `--spacing-updates-app-icon`). Icons gained `checkmark--outline`.
- 3 Dec 2026, the file brought up to 1.3.6. The Cover reads Matches 1.3.6 and every sidebar's
  Version layer says 1.3.6 (the layers were named "1.3.3" after their text; now "Version"). The
  Icons page holds all 59 files in Resources/Icons, in order (14 added: ai-generate, anthropic,
  arrow--up-right, chevron--down, claude, document, in-progress, maximize, pause--filled,
  play--filled--alt, popup, restart, volume--mute--filled, volume--up--filled). The call card's
  second button is Audio only in the Overlay kit, on Overlays and in Record a call. The UPDATED
  notice (removed from the app on 30 Nov) is gone from the Overlay kit and the Overlays page, and
  the kit's note no longer names it. Every Dictionary row has a Learned column
  (`--container-tag-column`, 96) between the word and Edit, empty on rows without the tag, as
  1.3.6 draws it: the screens, the List card master and Fix a word and SigmaFlow learns it. A
  fourth Your data screen, Ready to relaunch, has the card's "1.3.7 is downloaded and ready" with
  Relaunch to update to 1.3.7 and the sidebar's Relaunch card.
- 3 Dec 2026: the call app on the meetings list is a pill in a lane of its own before Open
  transcript (Explorations, "Meetings list: where the call app goes, pill shipped"), no longer a
  phone and a name after the title. Each "Row / Meeting" has a "Call lane" (91 wide, the widest
  pill, Google Meet, plus its padding and border) holding a "Call pill" (caption, ink-secondary,
  `--spacing-hair` by `--spacing-field-label-gap`, `--color-border-strong`, `--radius-chip`)
  between the Name line and the row's button; rows that were not calls, and a row still
  transcribing, have an empty "Call lane / Empty" of the same width. The Name frame and its Title
  now fill and truncate (flex 1 1 0). The "Call source" frames and their phones are gone from
  Meetings / List / Default, Recording, Transcribing, Search and Drop veil, and from the flows
  Record a call (both list screens), Transcribe a dropped recording (both) and Find a moment.
  The recording row has no lane, as in the app. Live notes in a room and Conversations had no
  call rows.
- 7 Dec 2026, the call card hurried by a click elsewhere: 10 Overlays has "Overlays / Call
  prompt / After a click elsewhere" beside Asking. Explorations: "Call card: a click elsewhere
  hurries it" and its Archive page hold the ten directions.
- 8 Dec 2026 (1.3.10), the call card as built: no answer line; the answers 36 tall, sharing the
  row, `--color-selected-fill` and `--color-border-strong`. The Overlay kit has a new master
  "Call prompt / Pointer on" with the quiet close chip half outside the top right corner (22 px,
  `DS.Material.callCloseSize`); 10 Overlays has "Overlays / Call prompt / Pointer on the card",
  and the click-elsewhere board's card is "Call prompt / Fading", at 50%, a still from the 3 s
  fade. The Record a call flow's copy follows. Explorations: "Call card: a quieter close icon,
  1C built", the six places and 1A and 1B on the call card Archive page.
- 8 Dec 2026, the whole file checked against 1.3.10 (renders over the made-up folder, and the
  code for states the renderer can't reach). The Cover reads Matches 1.3.10 and 71 Version
  layers say 1.3.10, the Updates card's own version too (the Update available and Ready to
  relaunch pair stay at 1.3.6 with 1.3.7 waiting, as an example). First open, Models,
  Dictionary, Snippets, Autowrite and Settings already matched.
  **Meetings and Conversations** (1.3.7 and 1.3.8): every transcript's header is Summarize
  (ai-generate) then Ask Claude with Claude's mark (it was Anthropic's, on the list pages' Ask
  Claude bars too); the bar is the player row (play, sound, time played, track, time left,
  speed), on Video drawn on the picture with picture in picture and full screen; the lines sit
  in a clipped Lines frame; the path bar and Delete sit in the card's fixed foot. New screens
  on 03 Meetings: Transcript / Summary, Editing a line, Change these too, Split here, Changed
  line (pencil, As heard, Put back, a mark on the track) and Transcribe again asks. The player's
  sizes and the summary's 26 px leading are still literal values, like 96 / 44 / 28 before.
  The four flows that open a transcript (Record a call 4, Transcribe a dropped recording 3,
  Find a moment 2, Live notes in a room 3) carry the new transcript.
  **Dictations**: History / Empty says Right ⌘; Deleted counts what is left; Insights' captions
  are micro in dim, its sentences dim, and an empty Width strip gives the squares their 32 gap.
  **Styles**: new Custom styles / No styles yet (Add the three starters), what a fresh install
  shows. **Overlays**: the HUD's MIC DIDN'T START, as an Overlay kit master and a board (it
  goes through `fail()`, so it stays 3 s, not 4).
  **Icons and colour**: `cut` and `reset` added (61). Masters and every copy now colour icons
  as the code does: unselected sidebar icons ink-secondary (1,887 paths, and the Window and Nav
  item masters), tertiary buttons and row Edit / Delete ink-secondary, the search icon dim and
  its clear icon ink-secondary. The Popup master reads Right Command ⌘ and the Card master's
  row Dictation key.
- 8 Dec 2026 (1.3.11), the mic fixes: Settings / Dictation (Default and Full length) shows the
  Microphone popup as Automatic and its new caption (the Mac's own mic while AirPods or another
  Bluetooth headset is connected). 10 Overlays has "Overlays / HUD / Mic sent nothing" at the end
  of the mic row, a copy of No words heard with its own words; no new master, since it is the
  same HUD. The Cover, every sidebar and the Updates card read 1.3.11.
- 8 Dec 2026, the states that shipped but were never drawn, built from the code (the renderer
  can't reach any of them). 03 Meetings: Transcript / Speaker menu (the line's speaker as the
  menu button, a native dark menu of the meeting's speakers with a check, a separator, New
  speaker; the menu's values are literal, `DS` has none for system controls), Undo after a
  change (a compact secondary Undo beside the pencil, held `DS.Motion.undoHold`), and Summary
  beside a video (Transcript and Summary tabs over the column beside the video, Write again and
  one Copy icon, no foot while the summary shows). Overlay kit: HUD / Style rewrite / Rewriting
  (the busy glyph, the style's name in place of REC, Rewriting, no timer or meter, until the
  rewrite is pasted) and Couldn't rewrite (the reason, held 4 s); 10 Overlays: HUD / Style
  rewriting and Couldn't rewrite over a made-up Mail draft (the selection is blue-700 at 45%, a
  stand-in for the system's). 05 Dictionary: List / Editing a word; 06 Snippets: List / Editing
  a snippet (the row filled into the editor, Save in place of Add; the row in the list is drawn
  unchanged, as the code leaves it). 00 First open: Permissions / Microphone refused (Open
  Settings on the microphone; only it can be refused).
- 10 Dec 2026 (1.3.12), built from the code (the renderer reaches none of the edit or recording
  states). 03 Meetings: every transcript header and the four flows that copy it lose the
  Speakers fact (the chips show them); List / Recording loses its Recording caption, keeps
  Transcribe meeting and Record meeting in place at `--opacity-disabled`, and its hint reads
  Press ⌃⌥M to stop at full strength (the Record a call flow's copy too). Transcript / Summary
  and Summary beside a video: Write again and Copy are two 34 by 28 icon buttons level with the
  paragraph's first line, nothing of the summary's in the bar, each point's time plain `02:21`
  in a 44 px right-aligned column. Editing a line and Split here use the tighter box (4 px top
  and bottom, `DS.Material.editBoxPadY`). New screens: List / Renaming a title (the title boxed
  in place, Cancel and Save at the row's end over the faded call pill and Open transcript),
  Transcript / Renaming the title (Cancel and Save after the box; a long title wraps), and
  Transcript / Renaming a speaker (the chip itself is the box, Cancel and Save after the last
  chip). Patterns has a new Edit in place section with the title and line masters. The Cover
  and 87 Version layers read 1.3.12. In Explorations, the side panel's REC dots are gone from
  "Browser extension version 1" (its panel was already black); the picks live on "10 Dec list"
  and "Double-click to edit", the options on their Archive pages.
- 20 Dec 2026 (1.3.13), nothing drawn changes: the release is the microphone opened by device,
  so AirPods never drop to call mode, and the start and stop ticks played through the system's
  sound player. The Cover and 84 Version layers read 1.3.13, the Updates card's own version on
  Your data / Default and Updates too.
- 31 Dec 2026 (1.3.16), an audit and the iPhone app. **iPhone app** is a page of its own
  after 10 Overlays, behind its own divider: five 402 by 874 screens as built in
  iOS/SigmaFlowPhone (iPhone / Meetings / Default, Empty, Microphone off; iPhone / Recording /
  Recording, Paused) and an "iPhone kit" board. They are built from the file's **first Paper
  components** (Paper ships them now): PhoneStatusBar, PhoneHomeIndicator, PhoneMeetingRow
  (`named`, `divider`), PhoneRecordButton (`kind` record or stop), PhonePauseButton (`paused`),
  PhoneRecordingStatus (`time`, `paused`, `lit`). Change one and every screen follows. New tokens
  mirror the iPhone's `DS`: `--text-phone-title`, `--leading-phone-title`, `--radius-phone-card`,
  `--spacing-phone-*`, `--container-phone`. Live words, the transcript, sending to the Mac and
  the Lock Screen stay in Explorations until they ship. The Mac masters are still masters:
  turning them into components (rule 4) is its own job. **Models / Multilingual** carries TinyASR
  (73 languages, 33 MB for English) and the Language line under Cohere ("All 14 come with it") and
  TinyASR ("SigmaFlow listens for English only"), checked against the 1.3.16 render; Nemotron
  reads 16 languages and its new line on both Multilingual screens. The Cover, 84 Version layers
  and the Updates card read 1.3.16. The 60 unnamed "Frame" layers in the delete question masters
  and Meetings / Transcript / Delete question are named (Picture, Files, Chips, Chip, Footer,
  Button / Cancel, Button / Delete).
- 31 Dec 2026, the masters became Paper components. 45 components: Icon (all 61 Carbon icons, one
  `name` prop), Button (kind inverted, secondary, tertiary, outline, answer; size regular, compact, prominent;
  state; icon; trailingIcon; iconDimmed; fill), Field, Popup, Search, TextArea, Toggle, Radio, Tick, Eyebrow,
  KeyChip, TagChip, StatusLine, CopyButton, Meter, GaugeLine, ProgressLine, FaintDelete, PathBar,
  NavItem, Sidebar (`selected`, `recording`, `foot`; the version line is its default foot, so a
  release bump is one edit in the component), RelaunchCard, TrafficLights, PageHeader, TabStrip,
  ListToolbar, Card, CardRow, CardFooter, EmptyCard, EntryRow, LabeledField, EditActions, EditBox,
  HUD, CorrectionNotice, CallPrompt, BrowserAsk, and the six iPhone ones. The Primitives, Patterns,
  Shell and Overlay kit pages show instances in place of masters, and every screen and flow was
  converted, about 1,000 copies, each checked against a before screenshot. Still built by hand, on
  purpose until the components grow: Meetings and Conversations page headers (key hint under the buttons),
  transcript path bars (truncate the last part), multi-line text areas, Settings rows (caption
  measure), Transcribe again (28 tall), the player bar, speaker chips, call pills, and the Overlay
  kit's Autowrite overlays, Live notes card, Delete question, photo peek and Call prompt / Recording.
  Meetings / List / Recording's sidebar now shows the live dot the Nav item / Recording master draws.
  On 2 Jan 2027 Button gained `trailingIcon` (AppButton's, after the label) and the `outline` kind
  (border, no fill, the Ask Claude bar's Add to Claude), and the last 61 copies became instances:
  46 Open transcript, 2 What's new, 13 Add to Claude.
