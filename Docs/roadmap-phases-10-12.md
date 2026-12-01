# Milo: Phases 10 to 12 (after v1)

Version 1.1, 30/11/2026. Status: built and tested in the simulator (Phases 10, 11 and 12); on-phone checks are in `Docs/phone-checklist.md`. Extends the Milo development plan (Phases 1 to 9). Start these only after Phase 9 is finished. The same ground rules and phase gate apply to every phase here: all data on device, no networking code (`make audit`), tests green, an unsigned `.ipa` installed and checked on the phone.

## Roadmap at a glance

| Phase | Name | Main deliverable | Builds on | Rough effort |
|---|---|---|---|---|
| 10 | Character expansion | Data-driven bodies; dinosaur and animal bodies with their own parts and animations | Phase 2 | 1 to 2 weeks, plus art |
| 11 | Care and activities | Needs, activities, mini-games, gentle nudges, Home Screen widget | Phases 2, 6 | 2 to 3 weeks |
| 12 | Phone integration | Calendar and reminders, drafted messages you send yourself, Siri and Shortcuts, share into Milo | Phases 4, 6, 7 | 2 to 3 weeks |

The phases are independent of each other and can be done in any order. Phase 10 is the smallest and has the least risk.

---

## Phase 10: Character expansion

**Goal:** Milo can be a dinosaur, a fox, a bunny and more, and adding a new body needs art and a manifest entry, not code.

### Deliverables
- **Data-driven bodies.** Replace the `BodyShape` enum with string IDs from the manifest (`body.dino`, `body.fox`). Add `CharacterAppearance` schema version 2 with a migration from version 1 (`"blob"` becomes `"body.blob"`). Older exports still import; newer ones are refused with the usual message.
- **New bodies.** First set (decided): **dinosaur** (stomping idle, back spikes), **axolotl** (wiggling gills), **fox** (tail swish), **penguin** (waddle) and **frog** (throat puff, hop). Dinosaur first. Each has face and top anchors, plus optional extra anchors such as `tail`, `back` and `ears`.
- **Body-specific parts.** Horns, spikes, tail tips and ear styles, using the existing `compatibleBodies` and `excludes` rules. Wildcard rules (`acc.hat.*`) keep working.
- **Body-specific animation.** An optional animation profile per body in the manifest, for example `"idle": "stomp"` for the dinosaur and `"waddle"` for the penguin. Extra frames (a tail swish, ear twitch) use the existing state naming: `body_dino_idle1.png`.
- **Creator updates.** The body picker scrolls and groups bodies (Blobs, Animals, Creatures). Thumbnails stay crisp at every size.
- **Placeholders.** Each new body gets a code-drawn placeholder first, so it can ship before its art is finished.

### Exit criteria
- A new body added through the manifest and PNGs alone (no code change) appears in the creator and passes the combination tests.
- Every valid body, part and expression combination renders without gaps or floating parts; the existing combination tests cover the new bodies automatically.
- A version 1 appearance (saved or exported) migrates to version 2 and looks identical.

### Risks
- **Art time.** Five bodies, each with expressions and extra frames, is the bulk of the work. Ship one animal end to end first, then add the others.
- **Face placement.** Long snouts and side-on heads don't suit the current face-centred eyes and mouth. Allow a per-body face offset and eye spacing in the manifest.

---

## Phase 11: Care and activities

**Goal:** Milo has simple needs you look after, small things to do together, and reacts to your day, in the spirit of a Tamagotchi but gentle.

### Deliverables
- **Needs model.** Hunger, energy, happiness and cleanliness, each 0 to 100, stored in SQLite. Values are worked out from timestamps when the app opens (`value = old - rate × hours since`), so nothing runs in the background. Rates are kept in one tuning table.
- **Activities.** Feed, play, bathe, put to bed and pet. Each has an animation, a cooldown, and an effect on needs and mood. Activities are interruptible like all animation.
- **Mood.** Derived from needs and shown through the existing expressions (sleepy, sad, happy, excited). A day and night cycle follows the phone's clock: Milo yawns late at night and is perky in the morning.
- **Mini-games.** Two, each under a minute and playable one-handed (decided):
  - **Snack Catch:** drag Milo left and right to catch falling snacks; the odd sock is best avoided. Raises hunger and happiness.
  - **Peekaboo:** Milo hides under one of three cups, the cups shuffle, and you find him. Gets faster each round. Raises happiness.
  Rewards are happiness and cosmetic only.
- **Nudges.** Optional local notifications ("Milo's getting sleepy"), using the Phase 6 notification machinery. Quiet hours, at most one a day by default, all of them switchable off.
- **Home Screen widget.** Shows Milo with his current mood and the most urgent need; tapping it opens the right activity. The widget reads a small shared snapshot (App Group), never the full database.
- **Chat awareness.** Milo's persona prompt includes his current mood and needs, so a hungry Milo might mention it.
- **Backup.** Needs and history are included in the Phase 9 backup.

### Exit criteria
- After the phone is off or the app closed for a day, needs are correct on the next open (tested with injected clocks, including time-zone and daylight-saving changes).
- Activities and mini-games run at a steady frame rate with near-idle CPU when nothing is happening.
- The widget updates within its refresh budget and works in airplane mode.
- With nudges off, Milo sends no notifications at all.

### Decided
- **Consequences of neglect:** moods only. Milo never dies or runs away; he gets grumpy, sleepy or sulky and recovers quickly with care.

### Risks
- **Nagging.** Too many nudges turn a companion into a chore. Default to few, and make every one optional.
- **Clock tampering.** Changing the phone's clock can skip decay. For a personal app that's harmless; clamp large jumps rather than trying to detect cheating.

---

## Phase 12: Phone integration

**Goal:** Milo can help with things on the phone where iOS allows it, and always asks before doing anything.

### What iOS allows

| Request | Possible? | How |
|---|---|---|
| Add events to Calendar, items to Reminders | Yes | EventKit, with permission |
| Read messages in WhatsApp, iMessage and other apps | **No** | No API or permission exists for any third-party app, Shortcuts included |
| Type a message for you | Yes, you tap Send | Messages compose sheet or share sheet, pre-filled |
| Be used from Siri and Shortcuts | Yes | App Intents |
| Receive text, links or screenshots you share | Yes | Share extension |
| Contacts, picked photos | Yes, with permission | Contacts framework, photo picker |

### Deliverables
- **Calendar and Reminders.** Milo proposes an event or reminder as a structured tool request (title, date, time, duration, calendar, recurrence). The Phase 6 `ToolRequestValidator` checks it in code, and a confirmation card shows exactly what will be added. Nothing is written without a tap.
- **Reading the calendar (decided: yes).** "What's on tomorrow?" and gentle awareness ("busy day, want a quick break?"). Needs EventKit's full-access permission rather than write-only. Event details go into the prompt on the phone only, are never stored in Milo's memory unless you say so, and are fetched fresh each time.
- **Drafted messages.** "Help me reply to Sam" produces a draft that opens in `MFMessageComposeViewController` or the share sheet, pre-filled. Milo never sends anything itself.
- **Siri and Shortcuts.** App Intents for "Ask Milo", "Tell Milo to remember…", "Add a reminder with Milo" and "How is Milo?". Each runs on device; anything with side effects still asks for confirmation.
- **Share into Milo.** A share extension that accepts text, links and screenshots. A screenshot of a conversation goes through Phase 7's Vision OCR, so you can ask Milo about messages you choose to share, which is the safe workaround for apps iOS won't let Milo read. The extension stores the item for the main app and does no processing of its own.
- **Contacts (optional).** Resolve "Sam" to a contact only after you pick or confirm them.
- **Permissions screen.** One place in Settings listing every permission Milo has, what it's used for, and a button to change it in iOS Settings.

### Exit criteria
- No calendar event, reminder or message is created without an explicit tap on a confirmation card. Covered by tests with a fake EventKit store.
- Ambiguous requests ("lunch with Sam sometime next week") produce a question, not a guess.
- Denying any permission leaves the rest of Milo working, with a clear explanation.
- The share extension and widget pass `make audit` too (audit every target, not just the app).
- App Privacy Report shows no network activity from Milo or its extensions.

### Risks
- **Small-model tool calls are unreliable.** A 2B model will sometimes produce malformed or wrong requests. Validate everything in code, keep a non-AI path for each action (an "Add event" button), and never act without confirmation.
- **Permission fatigue.** Ask for each permission only when the feature is first used, with a one-line reason.
- **Calendar sync.** EventKit writes to whichever calendar you choose; if that's an iCloud or Google calendar, iOS syncs it. That traffic is iOS's, not Milo's, but say so in the confirmation card so it isn't a surprise.

---

## Decisions (made 30/11/2026)

| # | Decision | Status | Choice |
|---|---|---|---|
| 1 | First set of new bodies | Decided | Dinosaur, axolotl, fox, penguin, frog (dinosaur first) |
| 2 | Consequences of neglect | Decided | Moods only; Milo never dies |
| 3 | Which mini-games | Decided | Snack Catch and Peekaboo |
| 4 | Home Screen widget | Decided | Yes |
| 5 | Calendar read access, not just write | Decided | Read and write |
| 6 | Share extension | Decided | Yes, text and screenshots |
