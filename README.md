# Milo

Private, offline-first companion for iPhone.

## Character redesign (1 December 2026)

Milo now uses native 3D geometry with soft lighting, touch-following gaze, tap reactions, idle dozing, and conversation expressions. The creator retains the saved body, palette, face, accessory and motion choices; existing appearance exports still work. Reduce Motion disables movement. No remote assets or web renderer are used.

Care and games have been retired from the app experience: no feeding, bathing, needs bars, care nudges or needs-derived expressions. The widget shows the character, and Siri offers a greeting. Legacy care records remain readable for backup compatibility. The old pixel renderer/art guide and phase roadmap below describe the previous implementation.

The 3D bodies have separate sculpted core meshes and species proportions (sitting cat, narrow-chested fox, crouching frog, long-necked dinosaur, broad-headed axolotl, upright penguin, bell-shaped ghost, round and blob). Geometry and fit anchors live in `Packages/CharacterEngine/Sources/CharacterEngine/Rendering/CharacterBody.swift`.

The wardrobe offers 37 pieces across seven categories, 20 palettes with independent outfit colour, three surface finishes, and 12 complete looks. The creator keeps its preview visible and swaps conflicting pieces automatically. Clothing follows the actual body mesh. Geometry lives in `CharacterWardrobe.swift`; curated looks and categories live in `Catalog/CharacterLooks.swift`. New optional appearance fields (`outfitPaletteID`, `finish`) preserve older JSON imports.

Home and chat show short reaction bubbles for greetings, touch, dozing, new outfits, listening and thinking. These are local character asides: they are not AI answers, not spoken aloud and not saved in the conversation. They disappear after five seconds.

For an optional rendered lookbook and bare-body comparison, run `MILO_LOOKBOOK_DIRECTORY="/absolute/output/path" swift test --package-path Packages/CharacterEngine` on the Mac. Ordinary test runs write no preview files.

- Phase 1: app shell, Home screen, pixel renderer.
- Phase 2: character creator, asset manifest, art pipeline, appearance saved in SQLite (GRDB), JSON import/export.
- Phase 3: chat with a mock model (streaming, stop, retry, copy), conversation history in SQLite, crash recovery, whole-database backup and restore via the Files app (Settings tab).
- Phase 5: memories ("remember that…", suggestions you approve, recall into prompts, Settings > Memories).
- Phase 6: reminders from chat with a confirmation card, local notifications, Settings > Reminders, signing-expiry warning.
- Phase 7: document library (PDF, text, Markdown, photos with OCR), "use my documents" in chat with page citations.
- Phase 8: push-to-talk with on-device speech recognition, replies read aloud.
- Phase 9: encrypted full backup and restore, privacy page, delete all data, audit of every executable, build record.
- Phase 10: bodies are data (manifest + PNGs); new dinosaur, axolotl, fox, penguin and frog with their own idle animations.
- Phase 11: care: needs, feed/play/bath/bed/pet, Snack Catch and Peekaboo, gentle nudges, Home Screen widget.
- Phase 12: calendar (add with confirmation, "what's on tomorrow?"), message drafts you send yourself, Siri and Shortcuts, Share to Milo, permissions screen.
- Phase 4: on-device model via MLX (Settings > Model): import a model folder from Files, checksums, model switching, prompt builder with a token budget, memory diagnostics, memory-limit entitlement for the sideload IPA.

## Layout
- `Docs/spikes/`: decision records from spikes (Phase 4 runtime choice).
- `Docs/roadmap-phases-10-12.md`: post-v1 plan (more bodies, care and activities, phone integration).
- `Milo/`: the app (Features, Persistence).
- `Packages/MLXEngine/`: the MLX runtime (`MLXModelProvider`, Hub-free tokenizer). Real models run only on an iPhone, not the simulator.
- `Packages/AIEngine/`: the `LocalModelProvider` protocol and `MockModelProvider`. In chat, a message containing "long" gets a long reply and "fail" makes the mock fail, for testing stop and retry.
- `Packages/CharacterEngine/`: models, manifest, renderer and sprites, as a local Swift package. Drawing new art: see `Packages/CharacterEngine/ART.md`.
- Package tests run fast on the Mac too: `cd Packages/CharacterEngine && swift test` (same for `Packages/AIEngine`).

## First run (MacBook)
1. `brew install xcodegen`, and from Phase 4 on: `xcodebuild -downloadComponent MetalToolchain` (MLX compiles GPU kernels; about 840 MB)
2. `cd Milo && make project`  (generates Milo.xcodeproj from project.yml)
3. Open Milo.xcodeproj > Milo target > Signing & Capabilities > pick your Personal Team.
4. Plug in the iPhone, enable Developer Mode, press Run. (Or `make device`.)

## Simulator choice
`make test` and `make ipa` use `SIM` (default `name=iPhone 17 Pro Max`). If you have two simulators with that name, pass one by ID:
`SIM="platform=iOS Simulator,id=<UDID>" make test`

## Install, sign and refresh (SideStore)
1. `make ipa PHASE=pN` (or take the newest `build/pN/Milo-pN-unsigned.ipa`).
2. AirDrop the IPA to the iPhone, save to Files, then SideStore > My Apps > + > pick it.
3. Run GetMoreRam on Milo, then refresh Milo in SideStore.
4. **Refresh every week** in SideStore. Free signing lasts 7 days; Milo warns two days ahead and sends a notification the day before.
5. Stick with SideStore for real data. An Xcode install is a different app with its own, empty data.
6. Before anything risky (a new install route, a reset), export a backup: Settings > Export backup.

## Extensions and SideStore
Milo has two extensions: a Home Screen widget (`MiloWidget`) and Share to Milo (`MiloShare`). They share an App Group (`group.uk.victor.milo`) for the widget snapshot and the share inbox. With a free Apple ID, SideStore registers one App ID per app and extension (three for Milo) and free accounts can register only 10 a week, so avoid repeatedly installing different test builds in one week.

## On-phone checks
Everything that can only be checked on the iPhone is listed in `Docs/phone-checklist.md`.

## Backups
Settings > Export backup makes one `.milobackup` file: database, documents and settings (never models), encrypted with your passphrase by default (AES-GCM, key from PBKDF2-SHA256). Restore shows what's inside before replacing anything, refuses a wrong passphrase without changing anything, and keeps a copy of the replaced data in the app. Phase 3 `.sqlite` backups still restore.

## Build record
Each `build/pN/` holds the IPA, `SHA256SUMS`, `toolchain.txt` (Xcode version), `Package.resolved` (exact package versions) and `dSYMs`. Packages are pinned exactly in `project.yml` and `Packages/*/Package.swift`.

## Getting a model onto the phone
1. On the Mac, get an MLX model folder, e.g. `mlx-community/Qwen3.5-2B-MLX-4bit` (about 1.6 GB). It must contain `config.json`, `*.safetensors` and `tokenizer.json`.
2. Copy the folder to the iPhone (Finder > iPhone > Files, or AirDrop to Files).
3. In the Files app, move the folder into On My iPhone > Milo > Models (under LiveContainer, Milo's Documents/Models inside LiveContainer's Data folder; the Model screen shows the path). In Milo: Settings > Model > Install. Milo checks it, moves it in with checksums, and switches to it. "Pick a folder instead" (the file picker, which copies) is the fallback.

### Kokoro voice (optional)

Talk mode works with the built-in iOS voices. For a more natural voice, add Kokoro-82M:

1. The folder `Models/Kokoro-82M` on the Mac holds `kokoro-v1_0.safetensors` (327 MB) and `voices.safetensors` (14 MB, 28 voices).
2. Copy that folder to the iPhone and move it into Milo's Models folder, the same place as the language model.
3. In Milo: Settings > Model > Install (under "Voice ready to install"). Milo checks the model's SHA-256 before accepting it.
4. Settings > Voice > Milo's voice: pick a Kokoro voice.

With Kokoro, Milo finishes writing a reply before speaking it, because the language model and the voice can't use MLX at the same moment. The Kokoro code is vendored in `Packages/KokoroEngine`; sources and licences are in its `VENDORED.md`.

## Memory limit
The sideload IPA carries `com.apple.developer.kernel.increased-memory-limit` (`Milo/Milo-sideload.entitlements`, applied by `scripts/build-ipa.sh`). Run GetMoreRam, then refresh or reinstall. Check Settings > Model > "Free memory at launch": roughly 6 GB means it's active, about 3 GB means it isn't. Builds installed from Xcode with a free Apple ID don't get it.

## Per-phase IPA
`make ipa PHASE=p1` -> build/p1/Milo-p1-unsigned.ipa (+ SHA256SUMS), ready for SideStore/AltStore.

## Rules
- Never change the bundle ID (uk.victor.milo) once real data exists; pick ONE install route (Xcode or SideStore).
- No networking code in the app. Xcode fetches the pinned GRDB package at build time; the app itself never connects. Audit: `make audit PHASE=p1` (checks URLSession, nw_, CFNetwork, socket). Also check the App Privacy Report on the phone.
