# Milo: on-phone checklist

Everything below needs the real iPhone; the simulator can't check it. Tick each as you go. Install the newest `build/pN/Milo-pN-unsigned.ipa` with SideStore (see the README).

## Phase 1: visual foundation
- [ ] Zoom a screenshot on the Mac: every sprite pixel is an identical square, for every body and expression.
- [ ] Display Zoom (Default and Larger Text) and Dynamic Type from smallest to AX5: nothing overlaps or clips.
- [ ] Reduce Motion on: Milo stops bouncing, swaying and wiggling; blinking continues.
- [ ] Low Power Mode on: animation still smooth.
- [ ] Instruments (Time Profiler, Animation Hitches): near-idle CPU on Home, no hitches.

## Phase 2: character creator
- [ ] Customise, save, force-quit and reopen: the look is kept.
- [ ] Export an appearance to Files, change it, import it back: identical.

## Phase 3: chat
- [ ] Settings > Developer > Add 1,000 test messages: chat scrolls smoothly.
- [ ] Force-quit while Milo is replying, reopen: the reply is kept and marked "Interrupted".

## Phase 4: on-device model
- [ ] Settings > Model > Free memory at launch: about 6 GB with GetMoreRam (about 3 GB without).
- [ ] Settings shows version 0.14.
- [ ] Move Qwen3.5-2B-MLX-4bit into Milo's Models folder in Files; Settings > Model lists it under Ready to install; Install finishes in seconds and the folder disappears from Files.
- [ ] A multi-turn conversation in airplane mode.
- [ ] Record Last reply speed (tokens/s) and Peak memory: ______ tok/s, ______ GB.
- [ ] Switch to another app mid-reply and back: no crash; the reply shows "Stopped".
- [ ] 10 minutes of continuous chat: the phone gets warm, not hot; speed doesn't collapse.

## Phase 5: memory
- [ ] "Remember that…", force-quit, then ask about it: Milo answers using it.
- [ ] Approve or dismiss a suggested memory in chat; delete one in Settings > Memories.

## Phase 6: reminders
- [ ] A reminder fires with Milo closed, in airplane mode, and after restarting the phone.
- [ ] Change the time zone in Settings > General > Date & Time: a 9am reminder still fires at 9am local.
- [ ] Home shows the expiry warning two days before the install expires.

## Phase 7: documents
- [ ] Add a 100-page PDF: it indexes without a crash; answers cite the right page.
- [ ] Add a photo of printed text: Milo can answer from it.

## Phase 8: voice
- [ ] Hold the microphone in chat, speak, release: the text is sent (airplane mode on).
- [ ] Read replies aloud; a phone call mid-sentence stops it cleanly.
- [ ] With the model loaded and voice in use, no out-of-memory crash.

## Phase 9: backup and privacy
- [ ] Export an encrypted backup to Files; try restoring with a wrong passphrase (fails, nothing changed); restore with the right one.
- [ ] Delete all Milo data, then restore the backup: everything returns.
- [ ] App Privacy Report (Settings > Privacy & Security): no network activity from Milo.
- [ ] A full week of daily use across at least one SideStore refresh, with no data loss.

## Phase 10: new bodies
- [ ] Each new body (dinosaur, axolotl, fox, penguin, frog) animates: stomp, gills, tail, waddle, hop.

## Character redesign: 3D companion
- [ ] Home, chat, talk, creator and widget show the same saved 3D appearance.
- [ ] Change each body, colour, face and accessory; save and reopen, then export/import the appearance.
- [ ] Browse all 12 looks and seven wardrobe categories; check clothing fit, independent outfit colour and all three finishes.
- [ ] Check touch, idle, outfit and chat reaction bubbles; they disappear after five seconds and do not enter chat history.
- [ ] Drag across Milo: gaze and body follow; release: a brief happy reaction.
- [ ] Leave Home idle for 30 seconds: dozes; touch: wakes. Chat thinking/talking expressions remain responsive.
- [ ] Reduce Motion: no bobbing, turning, blinking or tap motion; expressions still change.
- [ ] No care controls, games, needs bars or care notifications, including after upgrading an old install.
- [ ] Check frame rate, battery use and memory alongside a loaded model on the real phone.

## Phase 12: phone integration
- [ ] "What's on tomorrow?" asks for calendar access once, then lists your events.
- [ ] "Add … to my calendar on Friday at 1pm" > Add to calendar: the event appears in Calendar.
- [ ] "Text Sam saying …" > Open in Messages: you choose the recipient and send it yourself.
- [ ] Siri: "Ask Milo", "Tell Milo to remember", "Add a reminder with Milo" (confirms first), "How is Milo".
- [ ] Share text, a link and a screenshot to Milo from another app: Milo opens with a draft about it.
- [ ] Settings > Permissions shows the right states.

## Phase 13: voice
- [ ] Tap the waveform in chat: Milo listens, replies out loud after you pause, then listens again.
- [ ] Tap while Milo is speaking: it stops and listens. Say "remind me to stretch in ten minutes", then "yes": the reminder is set.
- [ ] Leave talk mode silent for 45 seconds: the microphone turns off.
- [ ] Copy `Models/Kokoro-82M` (two files) into Milo's Models folder in Files; Settings > Model shows "Voice ready to install"; Install.
- [ ] Settings > Voice > Milo's voice: choose a Kokoro voice (for example Emma). Talk mode now uses it.
- [ ] Time from the end of your sentence to Milo's first word with Kokoro: ______ s. Free memory during talk mode: ______ GB.
- [ ] Five minutes of talk mode in airplane mode with Kokoro: no crash.

## Phase 15: knowledge that's always on
- [ ] Add a book (EPUB or PDF). Ask something from the middle of it with no special wording: Milo answers and shows the source.
- [ ] Ask in different words from the book's ("where did she grow up?" for "raised in..."): still found.
- [ ] Ask ten unrelated things ("tell me a joke"): no sources appear under the replies.
- [ ] Start a new conversation and ask about something decided in an earlier one.
- [ ] Library: swipe a document > Remove original. Milo still answers from it.
- [ ] Adding a 300-page book: time until questions by meaning work ______ min; phone stays responsive.


## Phase 16 (p22): cleaner chat, calendars, talk shortcuts, other apps

- [ ] Open Milo after 30+ minutes away: the chat starts empty (the old conversation is still under the list button).
- [ ] In the new conversation ask "What's my name?": Milo answers with your name and no "I feel happy…" line.
- [ ] "Book a meeting on my Google calendar for Friday 1pm": the card is titled "Meeting" and names the calendar it will use. If Milo says it can't see a Google calendar, add the Google account in Settings → Apps → Calendar → Calendar Accounts and try again.
- [ ] "Book a meeting tomorrow", then answer "1 pm": a card for tomorrow at 13:00.
- [ ] Talk mode, same request: Milo says one short line ("Meeting, Friday at 1 pm. Add it?") and "yes" adds it.
- [ ] Remove and re-add the Milo widget: it shows only the character; tapping it opens Milo already listening.
- [ ] Settings → Action Button → Shortcut → "Talk to Milo": pressing the button opens Milo listening. "Talk to Milo" also works with Siri.
- [ ] "Open WhatsApp", "WhatsApp Sam saying I'm running late", "Directions to King's Cross", "Search the web for …": each opens the right app.
- [ ] "What are my messages on WhatsApp?": Milo says plainly that iOS doesn't allow it.

## Phase 16b (p23): learning from you

- [ ] After installing, send any message. Shortly after the reply, Milo posts "I read “…CV” and learned a few things about you" with the facts listed. They also appear in Settings → Memories.
- [ ] "What do I do for work?" and "Where do I live?": answered from those facts, with no need to mention documents.
- [ ] "What's my football team?", then correct him if he's wrong ("I don't play for them, I support them"): a "Memory updated" note appears under the reply, and asking again gives the corrected answer.
- [ ] "Update your memory" straight after a correction: Milo says what he saved and what it replaced.
- [ ] "Add this to your memory: my sister is called Ana": saved straight away, no approval step.
- [ ] "What's my favourite food?" (something never told): Milo says he doesn't know yet instead of inventing one.
- [ ] Settings → Memories: no pin switch any more; every memory is always in mind.
- [ ] Replies no longer start with "Ah, Victor!" or end by offering reminders and text messages.

## Phase 16c (p24): greetings and the larger model

- [ ] "Hey" or "Good morning": a short hello back straight away, with no list of what Milo knows about you.
- [ ] Optional, larger model: on the Mac get `mlx-community/Qwen3.5-4B-MLX-4bit` (about 3 GB), move the folder into Milo's Models folder in Files, then Settings → Model → Install and select it. Replies are roughly half as fast as with the 2B model.
- [ ] With the 4B model selected: "What's my football team?", "Do I play for them?", "What do I do for work?" are all right. In talk mode, check the wait before Milo speaks is acceptable.
- [ ] If Settings → Model says there isn't enough memory for the 4B model, note the message: it hasn't been tried on the iPhone yet.

## Phase 17 (p25): phone actions, attachments, formatting and cleaner memory

Memory and answers
- [ ] After installing, Settings → Memories: the Tolkien/Mordor facts, "lives in the United States", "has shown me a few items" and "referring to a literal phrase" are gone; the CV facts, height and football team remain.
- [ ] "Who's Nietzsche?", "Was his sister a Nazi?": no mention of you, Mordor or the book.
- [ ] "Where do I live" teaches nothing new (no "Remembered" note under the reply).
- [ ] "I live in Manchester now": the note says the London fact was replaced. Change it back afterwards.
- [ ] "What was my first job?" / "Where did I study?": answered from the CV straight away, no second message later.
- [ ] After a general answer, "Where did you get that from?": says it came from general knowledge. After a book answer: names the book and pages.

Calendar
- [ ] "Do I have any meetings this week?", "Check my calendar", then "And tomorrow?" and "Are you sure?": all answered from the calendar, listing which calendars were looked at.
- [ ] "What's on my Google calendar tomorrow?" shows only that calendar; "When's my next meeting?" names it.

Phone
- [ ] "What's my latest WhatsApp message?" / "Read my texts": a plain answer that iOS doesn't allow it, offering to open the app.
- [ ] "Call <a contact>": asks for Contacts access the first time, then the call screen opens for that person.
- [ ] "WhatsApp <a contact> saying on my way": WhatsApp opens on that person's chat with the text ready.
- [ ] "Text <a contact> saying hi" → Open in Messages: the recipient is already filled in.
- [ ] "Email <a contact> about lunch", "Play Radiohead on Spotify", "Search YouTube for sourdough", "Run my <name> shortcut", "Open Duolingo", "How much battery?", "What time is it?"

Chat
- [ ] Paperclip next to the message box → Files: pick a PDF; Milo says it was added and is being read; ask about it a minute later.
- [ ] Paperclip → Photos: pick a screenshot with text; it's added and can be asked about.
- [ ] "Give me a recipe with a list of ingredients", "Show me a table of three planets", "Write a Swift function": headings, bold, lists, tables and code blocks show formatted; code has a copy button.
- [ ] "Show me the Bhaskara formula": maths shows as symbols (±, √), not $…$.

## p26: the right model, and replies kept as written

- [ ] Settings → Model: tap the 4B model (Qwen3.5-4B-MLX-4bit) to make it the active one. Until now the phone has been answering with the 2B.
- [ ] From now on, a model you install becomes the active one straight away.
- [ ] "Write a maths matrix", then "Not bad": Milo takes the compliment rather than saying it can't write one.

## p27: editing Milo's memories on the Mac

- [ ] Settings → Memories → ⋯ → Export for editing → Export: a note warns the file isn't encrypted; save "Milo memories DD-MM-YYYY.json" and AirDrop it to the Mac.
- [ ] On the Mac, open `Tools/memory-editor.html` in a browser and drop the file on it. The map shows you in the middle, each source (your CV, the Tolkien book, chats, added by you) around you, and every memory around its source.
- [ ] "Worth a look" lists clashes (two places you live), facts from a document marked not about you, and chat notes that aren't facts.
- [ ] Click a memory to rewrite it, change its kind or source, delete it, or merge it with another. Drag a memory onto a source to move it there. Click a document to rename it or mark it as about you or not. ⌘Z undoes.
- [ ] Save file, AirDrop it back, then ⋯ → Import edited file: the preview lists what's added, changed, removed and which documents change. Import applies it.
- [ ] Memories Milo learned after the export are kept. Delete both JSON files afterwards.
