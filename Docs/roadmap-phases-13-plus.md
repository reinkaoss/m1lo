# Milo: Phases 13 onwards

Version 1.0, 01/12/2026. Extends `roadmap-phases-10-12.md`. The same ground rules apply to every phase: all data on the device, no networking code (`scripts/network-audit.sh`), tests green, an unsigned `.ipa` installed and checked on the iPhone.

## Where Milo is going

Milo starts as a small general model with the world knowledge it shipped with. Over time it becomes a personal assistant shaped by what its owner gives it: documents and books, past conversations, personal facts, and what the phone knows (calendar, contacts, messages where iOS allows). It should use all of that naturally, without being told where to look, and it should be reachable from anywhere on the phone by voice, as a replacement for Siri as far as iOS permits. The Tamagotchi side (needs, feeding, games) goes; the character stays, as a 3D figure with reactions.

## Roadmap at a glance

| Phase | Name | Main deliverable | Status |
|---|---|---|---|
| 13 | Voice | Hands-free talk mode; Kokoro on-device voice | Talk mode built (0.18); Kokoro in progress |
| 14 | Simplify | Remove needs, feed/bath/bed, games, nudges and mood status | Not started |
| 15 | Knowledge that's always on | Milo answers from books, documents, past chats and personal facts without a button | Not started |
| 16 | 3D character | A 3D Milo with reactions, still customisable | Owned by another agent |
| 17 | Milo everywhere | Talk to Milo from the Action Button, Lock Screen, Control Centre and widget; floating Milo spike | Not started |
| 18 | Phone knowledge | Contacts, Apple Reminders, photos, location, your Shortcuts, incoming texts | Not started |
| 19 | Sight | Milo looks at photos and the camera | Not started |
| 20 | Personal tuning (research) | Whether a small adapter trained on your own data is worth it | Research only |

Suggested order: 13, 14, 15, 17, 18, 19. Phase 16 runs in parallel under its own agent. Phase 15 gives the most day-to-day benefit.

## What iOS allows, and what it doesn't

These limits shape several phases. They apply to every third-party app, however it is installed.

| Wish | Possible? | How |
|---|---|---|
| Answer from a book without pressing anything | Yes | Phase 15 |
| "Read the latest message from John" (Messages) | Partly | iOS never lets an app read the Messages database. A Shortcuts automation can hand each incoming text from chosen people to Milo as it arrives, so Milo keeps its own copy from then on. |
| The same for WhatsApp, Telegram, email | No, not directly | No app can read another app's messages or notifications. You can share or export a chat into Milo. |
| Send a message | Yes, with a tap | Milo drafts; you press send. |
| Character floating over other apps | Not as an overlay | iOS has no "draw over other apps". The one floating window iOS offers is Picture-in-Picture; Phase 17 tests whether Milo can live in one. |
| Hold the widget to talk | No | Widgets can't use the microphone. A widget button can open Milo straight into talk mode. |
| Replace Siri | Partly | The Action Button, a Lock Screen control, a Control Centre control and "Hey Siri, talk to Milo" can all start talk mode. Nothing can replace the Siri wake word itself. |
| Milo thinking while another app is open | Uncertain | The model needs the GPU, which iOS normally stops in the background. Phase 17 tests the options. |

---

## Phase 13: Voice

**Goal:** talk to Milo and hear a natural voice, with no internet.

- **Talk mode (built, 0.18).** Listens until you pause, replies out loud, listens again. Tap to interrupt. Cards answered by saying yes or no. Microphone off after 45 seconds of silence.
- **Kokoro voice (in progress).** Kokoro-82M via MLX, vendored in `Packages/KokoroEngine`. The model is copied in through Milo's Models folder and checked against a known checksum. With Kokoro, Milo finishes writing a reply before speaking it, because MLX can't safely run two models at once.
- **Later:** interrupting by speaking (needs echo cancellation), Kokoro for "read replies aloud", speaking while the reply is still being written.

**Exit criteria:** a five-minute spoken conversation in airplane mode with the Kokoro voice, no crash, memory within the limit with both models loaded.

## Phase 14: Simplify

**Goal:** remove the parts that aren't earning their place.

- Remove needs (hunger, energy, happiness, cleanliness), Feed/Play/Bath/Bed, Snack Catch and Peekaboo, care nudges, quiet hours and the mood line on Home.
- Keep reactions: the character still looks thoughtful, talks, is pleased or sorry, driven by the conversation.
- The widget stops showing needs. Until Phase 17 it shows the character and opens Milo.
- The "How is Milo?" Siri phrase goes. Old backups that contain care data still restore; the data is ignored.
- Coordinate with Phase 16: the Home screen is shared with the character work.

**Exit criteria:** no care code or settings left; backups from 0.18 restore cleanly; tests green.

## Phase 15: Knowledge that's always on

**Goal:** if Milo has been given a book, a document or a fact, it uses it when relevant, without a book button and without special wording.

How it works: a 2B model can read only a few pages at a time, so it can never hold a whole book in its head. What makes it feel like Milo "knows" the book is finding the right passages quickly and putting them in front of the model for each question. That is what Milo already does when the book button is on; this phase makes it automatic and much better at finding the right passage.

- **Storage.** A book is already stored the light way: its text is pulled out once, split into passages and kept in the SQLite database with a search index. A 300-page book is about 1 MB of text. JSON would be bigger and slower to search. New: an option to discard the original file after reading, keeping only the passages.
- **Automatic retrieval.** Every message is checked against the knowledge base. Passages are added only when they score as relevant, so ordinary chat stays ordinary. The book button goes.
- **Search by meaning.** Add on-device embeddings so "where did he grow up?" finds a passage that says "raised in Leeds". Test Apple's built-in sentence embeddings first; fall back to a small MLX embedding model if quality isn't enough.
- **More formats.** EPUB and long PDFs with chapter-aware splitting, so answers can cite chapter and page.
- **Conversations as knowledge.** Past chats are searchable the same way, so "what did we decide about the trip?" works.
- **Personal profile.** A short always-included summary of who the owner is, built from approved memories.
- **What Milo knows.** One screen listing books, documents, memories and connected phone data, each removable.

**Exit criteria:** with three books loaded, 20 test questions answered from the right passage with the book button gone; 20 unrelated questions get no passages; adding a 500-page book takes under two minutes and under 5 MB.

## Phase 16: 3D character

Owned by another agent. Recorded here so the other phases fit around it.

- A 3D Milo in the spirit of a soft, rounded mascot, replacing the pixel sprites.
- Reactions (listening, thinking, talking, pleased, sorry, asleep), not needs.
- Still customisable; existing appearances migrate where they can.
- Everything else uses the character through the existing `CharacterView` interface, so chat, talk mode and the widget don't change when the renderer does.

## Phase 17: Milo everywhere

**Goal:** start talking to Milo from anywhere on the phone in one gesture.

- **Action Button, Lock Screen control, Control Centre control:** each opens Milo straight into talk mode. "Hey Siri, talk to Milo" does the same.
- **Widget:** the character, with a talk button that opens talk mode. Small, medium and Lock Screen sizes.
- **Live Activity:** while a conversation is going, Milo sits in the Dynamic Island and on the Lock Screen with its state (listening, thinking, speaking).
- **Spike A, floating Milo.** Test whether the character can be drawn into a Picture-in-Picture window that floats over other apps and can be tucked to the edge of the screen. Sideloaded builds aren't subject to App Store review, so the question is only technical.
- **Spike B, thinking in the background.** Test whether the model can run while Milo isn't the front app: with Picture-in-Picture active, with a background audio session, and with iOS 26's background GPU task. If none works, floating Milo can listen and react, then bring the app forward to answer.

**Exit criteria:** talk mode reachable in one press from the Lock Screen; a written result for each spike saying what worked on the real iPhone.

## Phase 18: Phone knowledge

**Goal:** Milo knows what the phone knows, as far as iOS lets it, and uses it without being told.

- **Contacts:** who people are, numbers for drafts, birthdays.
- **Apple Reminders:** read and add to-dos, alongside Milo's own reminders.
- **Calendar:** choose which calendar new events go to; all accounts added to the iPhone are already read.
- **Photos:** search by date and place; read text in photos.
- **Location:** "remind me when I get home".
- **Your Shortcuts:** "run my Morning shortcut". Shortcuts can drive many other apps, so this is the widest door.
- **Incoming texts:** a Shortcuts automation hands messages from chosen people to Milo. Milo then keeps its own searchable copy, so "what did John last say?" works for those people from then on. Includes a guided setup, because iOS requires the owner to create the automation.
- **Other messaging apps:** share or export a chat into Milo. Stated plainly in the app, so Milo never pretends it can read WhatsApp.
- Each source has its own permission and its own off switch in "What Milo knows" (Phase 15).

**Exit criteria:** each source works on the iPhone with permission granted and fails politely without; nothing leaves the phone.

## Phase 19: Sight

**Goal:** show Milo something and ask about it.

- The current model, Qwen3.5-2B, ships with image and video processor settings, so it may be able to look at pictures with no second model. First step: a spike loading it through MLX's vision support and measuring speed and memory.
- **Photo questions:** attach or take a photo and ask about it.
- **Live look:** point the camera, hold to ask.
- Apple's on-device text and object recognition as a cheaper first pass.
- Nothing is saved unless the owner asks.

**Exit criteria:** ten photo questions answered sensibly on the iPhone in airplane mode, memory within the limit.

## Phase 20: Personal tuning (research)

Whether training a small adapter on the owner's own conversations and writing would make Milo noticeably better than Phase 15's retrieval does. Training would run on the Mac, not the phone. Only worth doing if Phase 15 leaves clear gaps; retrieval is cheaper, can be undone, and always reflects the latest data.
