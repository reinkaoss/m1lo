# Milo

A private AI assistant for iPhone that runs entirely on the phone.

Milo is a small 3D character you can talk to. Behind it is a language model running on the iPhone's own chip: no account, no cloud, no analytics, and no networking code in the app at all. It learns about you from your conversations and documents, answers questions from what you've given it, and helps with everyday things on the phone, such as your calendar, reminders, messages and calls.

> **Status:** a personal project, in active development and installed by sideloading (it isn't on the App Store). Expect rough edges: a 2–4 billion parameter model on a phone is far less capable than a cloud assistant.

## What Milo can do

**Chat and talk**
- Chat with a language model running on the iPhone. Replies stream in and are formatted: headings, bold and italic, lists, tables, code blocks and simple maths.
- Talk mode for hands-free conversation, with on-device speech recognition and either the built-in iOS voices or the optional Kokoro voice.
- Attach a PDF, book, text file or photo straight into the chat.

**Remember you**
- Picks up lasting facts as you chat ("I live in Leeds", "my sister is called Ana") and shows a note under the reply whenever it saves one.
- Accepts corrections: "No, I support them, I don't play for them" rewrites the saved fact instead of adding a contradicting one.
- Reads your own documents, such as a CV, for facts about you, and only once it has checked that the document is really about you and not, say, a novel.
- Every memory is visible and editable in Settings → Memories. You can also export them to edit on a computer (see [Editing memories on a computer](#editing-memories-on-a-computer)).

**Know your documents**
- Library of PDFs, EPUB books, text, Markdown and images (the text in images is read on the device).
- Questions are matched to the right passages by meaning and by keywords, and replies show which document and page they came from.
- Ask "where did you get that?" to see whether an answer came from your documents, your memories or the model's general knowledge.

**Work with the phone**
- Calendar: add events (always confirmed with a card first, to any calendar on the phone, Google and Outlook included) and ask "what's on this week?", "and tomorrow?" or "when's my next meeting?".
- Reminders with notifications, set from a sentence ("remind me to call the dentist on Friday at 10").
- Message drafts that open in Messages already addressed, so you send them yourself.
- Call, FaceTime, email or WhatsApp a contact by name; open apps; play music on Spotify or Apple Music; search YouTube, Maps or the App Store; run your Shortcuts; ask for the time or battery level.
- Siri and Shortcuts phrases ("Talk to Milo", "Ask Milo"), a Home Screen widget that opens talk mode, and Share to Milo from other apps.

**Character**
- A customisable 3D character (several body types, outfits, palettes and finishes) that reacts to touch, listening and thinking. Reduce Motion is respected.

### What it can't do

iOS keeps each app's data private from other apps. Milo can't read your WhatsApp, Messages or email, can't float over other apps, and can't send anything on your behalf: it opens the right app with everything filled in and you tap send. Its widget can't use the microphone.

## Privacy

- **Nothing leaves the phone.** The app contains no networking code. `make audit` checks every executable in a build for networking calls; the only exceptions are the socket symbols linked in by MLX, which are listed and documented. You can confirm this in the iPhone's App Privacy Report.
- **No downloads.** Milo never fetches models or anything else. You copy model files onto the phone yourself.
- **Encrypted backups.** Settings → Export backup writes one `.milobackup` file with the database, documents and settings (never the models), encrypted with a passphrase (AES-GCM, key derived with PBKDF2-SHA256). Restoring shows what's inside before replacing anything.
- **You stay in control.** Every memory can be viewed, edited or deleted, learning can be switched off, and Settings has a "delete all data" option.

## How it works

| Part | What it does |
|---|---|
| `Milo/` | The SwiftUI app: chat, talk mode, memories, library, phone actions, settings, backups. Data lives in SQLite through [GRDB](https://github.com/groue/GRDB.swift). |
| `Packages/AIEngine` | The model interface, prompt building and the rules for learning and recalling facts. Includes a mock model for development. |
| `Packages/MLXEngine` | Runs language models and the search model on the iPhone's GPU with [MLX](https://github.com/ml-explore/mlx-swift). |
| `Packages/KokoroEngine` | The optional Kokoro text-to-speech voice (vendored; see its `VENDORED.md`). |
| `Packages/CharacterEngine` | The 3D character, its wardrobe and its reactions. |
| `MiloWidget`, `MiloShare` | The Home Screen widget and the Share to Milo extension. |
| `Tools/memory-editor.html` | An offline page for editing Milo's memories on a computer. |

A few design choices worth knowing:

- **Commands are handled by code, not the model.** Calendar, reminders, phone actions, greetings and "where did you get that?" are understood by the app and answered directly. A small model can't be trusted to claim it did something, so it isn't asked to.
- **Facts are checked before they're kept.** Facts aren't saved from questions. Every name and number in a fact must appear in what you actually said, and a newer fact about where you live, your name or your job replaces the old one.
- **Prompt changes are measured.** `Packages/MLXEngine/Tests/MLXEngineTests/ScenarioTests.swift` replays real conversations against a real model on the Mac and scores the answers, so changes to prompts or memory rules are measured rather than guessed.

## Requirements

- An iPhone running iOS 26 with enough memory for the model you choose (the 4B model needs about 4 GB free). Milo is developed and tested on an iPhone 17 Pro Max.
- A Mac with Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).
- A language model in MLX format (see [Adding a language model](#adding-a-language-model)).

## Building

```bash
brew install xcodegen
```

```bash
xcodebuild -downloadComponent MetalToolchain
```

```bash
make project
```

The second command installs the Metal toolchain MLX needs to compile its GPU kernels (about 840 MB). `make project` generates `Milo.xcodeproj` from `project.yml`; open it in Xcode, choose your team under Signing & Capabilities, and run.

Before installing, change `bundleIdPrefix`, the app's URL name and the App Group (`group.uk.victor.milo`) in `project.yml` and the entitlements files to your own. Once Milo holds real data, don't change the bundle ID again, or the phone treats it as a new, empty app.

Other `make` targets:

| Command | What it does |
|---|---|
| `make test` | Runs the app's tests in the simulator (`SIM="platform=iOS Simulator,id=<UDID>"` picks a simulator). |
| `make device` | Builds a release version and installs it on a connected iPhone. |
| `make ipa PHASE=p27` | Runs the tests, then builds an unsigned `build/p27/Milo-p27-unsigned.ipa` (version 0.27) for sideloading, with checksums, the exact package versions and debug symbols. |
| `make audit PHASE=p27` | Checks that build for networking code. |

The Swift packages can also be tested on their own, which is faster: `cd Packages/AIEngine && swift test`.

Real models only run on an iPhone. In the simulator Milo uses a "practice brain" that gives canned replies, which is enough for working on everything except the answers themselves.

## Installing on an iPhone

**From Xcode:** plug in the iPhone, enable Developer Mode and press Run (or `make device`).

**By sideloading (SideStore or AltStore):** build an IPA with `make ipa`, AirDrop it to the phone and add it in SideStore. With a free Apple ID:
- refresh the app every 7 days (Milo warns you two days before it expires);
- run GetMoreRam on Milo before refreshing, so the app is allowed enough memory for the model (Settings → Model shows "Free memory at launch": about 6 GB means it worked);
- Milo and its two extensions use three of the ten App IDs a free account may register per week.

Pick one install route and keep it: an Xcode install and a SideStore install are separate apps with separate data. Export a backup before changing anything risky.

## Adding a language model

Milo works with MLX-format models. Tested so far:

| Model | Size | Notes |
|---|---|---|
| `mlx-community/Qwen3.5-4B-MLX-4bit` | about 3 GB | Recommended. Clearly better at remembering and at following a conversation. |
| `mlx-community/Qwen3.5-2B-MLX-4bit` | about 1.6 GB | About twice as fast, but makes more mistakes. |

1. Download the model folder on a computer. It needs `config.json`, the `.safetensors` weights and `tokenizer.json`.
2. Copy the folder to the iPhone (AirDrop, or Finder → iPhone → Files).
3. In the Files app, move it into **On My iPhone → Milo → Models**.
4. In Milo: Settings → Model → Install. Milo checks the files, moves them in and switches to the new model.

**Optional Kokoro voice:** copy the `Kokoro-82M` folder (`kokoro-v1_0.safetensors` and `voices.safetensors`) into the same Models folder, install it from Settings → Model, then pick a Kokoro voice under Settings → Voice. Milo checks the file's checksum before accepting it. With Kokoro, Milo finishes writing a reply before it starts speaking, because the voice and the language model can't use the GPU at the same time.

## Editing memories on a computer

1. On the iPhone: Settings → Memories → ⋯ → **Export for editing**, then AirDrop the file to the computer. The file is not encrypted, so delete it when you're done.
2. Open `Tools/memory-editor.html` in a browser and drop the file onto it. The page works offline and can't connect to anything. It shows Milo's memories as a network around you and the sources they came from, and flags clashes, vague facts and facts read from documents that aren't about you.
3. Edit, merge, delete or move memories, and mark documents as about you or not. Then **Save file** and send it back.
4. On the iPhone: ⋯ → **Import edited file**. Milo shows every change before applying it, and keeps anything it learned after the export.

## Testing

- **Unit tests:** `make test`, plus `swift test` in each package.
- **Real-model tests:** link a model folder to `Packages/MLXEngine/.testmodel` and run the `ScenarioTests` suite from `Packages/MLXEngine` with `xcodebuild test`. These are skipped when no model is linked.
- **On the phone:** anything that can only be checked on a real iPhone (permissions, notifications, talk mode, the memory limit) is listed in [`Docs/phone-checklist.md`](Docs/phone-checklist.md).

## Further reading

- [`Docs/roadmap-phases-13-plus.md`](Docs/roadmap-phases-13-plus.md): where Milo is going, and what iOS does and doesn't allow.
- [`Docs/spikes/`](Docs/spikes/): records of technical decisions, such as the choice of MLX.
- [`Packages/CharacterEngine/ART.md`](Packages/CharacterEngine/ART.md): working on the character.

## Third-party software and models

| Component | Licence |
|---|---|
| [GRDB.swift](https://github.com/groue/GRDB.swift) | MIT |
| [mlx-swift](https://github.com/ml-explore/mlx-swift), [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) | MIT |
| [swift-tokenizers](https://github.com/DePasqualeOrg/swift-tokenizers) | Apache-2.0 |
| KokoroSwift, MisakiSwift, MLXUtilsLibrary (vendored) | MIT / Apache-2.0, see `Packages/KokoroEngine/VENDORED.md` |
| bge-small-en-v1.5 search model (bundled) | MIT |
| Qwen3.5 language models (not bundled) | Apache-2.0 |
| Kokoro-82M voice (not bundled) | Apache-2.0 |
