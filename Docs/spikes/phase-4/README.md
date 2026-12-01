# Phase 4 spike: runtime and first model

30/11/2026. Goal: settle the runtime and first model before building Phase 4, and check they fit Milo's rules (no networking code, local model files only, Swift 6 strict concurrency).

## Recommendation

| Decision | Choice |
|---|---|
| Runtime | **MLX Swift LM 3.33.0** (`MLXLLM` + `MLXLMCommon`), pinned exactly, with mlx-swift 0.33.0 |
| Tokenizer | **DePasqualeOrg/swift-tokenizers 0.7.5** through a small adapter (`code/LocalTokenizerAdapter.swift`), not Hugging Face's swift-transformers |
| First model | **Qwen3.5-2B, MLX 4-bit** (`mlx-community/Qwen3.5-2B-MLX-4bit`), Apache 2.0, about 1.6 GB on disk |
| Fallback | Same stack with a smaller model (for example LFM2.5-1.2B) before changing runtime; llama.cpp only if MLX fails on the phone |

Decided 30/11/2026: allow MLX's unused distributed-backend socket calls in the audit, documented (see "Networking symbols from MLX").

## What was tested

Three throwaway iOS apps, built Release for `generic/platform=iOS` with Xcode 27.2, Swift 6 strict concurrency. Each contains the same draft `MLXModelProvider` (`code/MLXModelProvider.swift`), which implements Milo's `LocalModelProvider` on top of `ChatSession.streamResponse`, loading only from a local folder.

| Variant | Tokenizer | Builds | App size | Network symbols (`nm -u`) |
|---|---|---|---|---|
| A | stub (none) | yes | 40 MB | 11 BSD socket calls, all from MLX (see below) |
| B | huggingface/swift-transformers 1.4.0 | yes | 49 MB | the same **plus URLSession** (Hub downloader) |
| C | DePasqualeOrg/swift-tokenizers 0.7.5 | yes | 45 MB | the same 11 MLX calls only |

Milo's current IPA is 3.2 MB, so Phase 4 adds roughly 42 MB to the app. The model itself is never in the IPA.

Not tested here: running a model. MLX needs the phone's GPU, so tokens per second, peak memory and the memory entitlement can only be measured on the iPhone. Those are already Phase 4 exit criteria.

## Findings

### MLX Swift LM no longer needs a downloader
Since 3.x the core libraries depend only on `mlx-swift` (and `swift-syntax` for macros). `loadModelContainer(from: URL, using: any TokenizerLoader)` loads config, weights and tokenizer from a folder, which fits "model files are copied onto the phone by the user".

### Hugging Face's tokenizer links download code
`swift-transformers`' `Tokenizers` target depends on `Hub`, which depends on `swift-huggingface`, an HTTP client with OAuth and an inference client. Using it (variant B) links URLSession into the app even though Milo would never call it. That breaks the "no networking code" rule, so B is out.

### The Hub-free tokenizer works, with two caveats
- `swift-tokenizers` is tokenisation only (Rust `tokenizers` core via a prebuilt static library). Its `Tokenizers` product links no Hub client; `swift-hf-api` appears in its manifest only for its own tests and was not even resolved.
- Its sister package `swift-tokenizers-mlx` is **not** usable: it depends on a fork of mlx-swift-lm (branch `main`) and on `swift-hf-api`. The 30-line adapter in `code/LocalTokenizerAdapter.swift` replaces it.
- It and swift-transformers both define a module called `Tokenizers`, so they can never be in the same app.
- It ships a prebuilt binary (Rust). That's a supply-chain trust decision; pin the exact version and checksum (SwiftPM does this via `Package.resolved`).

### Networking symbols from MLX (decided: allow, documented)
MLX's distributed "ring" backend, for running across several Macs over TCP, is compiled into mlx-swift unconditionally. It lives in two files, `mlx/distributed/ring/ring.cpp` and `mlx/distributed/utils.cpp`, which import 11 BSD socket functions: `socket`, `connect`, `getaddrinfo`, `freeaddrinfo`, `bind`, `listen`, `accept`, `send`, `recv`, `setsockopt`, `shutdown`. Every one was traced to those two object files; nothing else in the app imports them. The backend only runs if code calls MLX's distributed init with a host file; Milo's single-device chat never does.

A first, narrower check found only `socket`, `connect` and `getaddrinfo`; the full set of 11 was found when writing the audit allow-list.

Decision (30/11/2026): allow exactly these 11 symbols in `scripts/network-audit.sh`, with this explanation beside them. Any other networking symbol (URLSession, Network.framework, CFNetwork or another socket call) still fails the audit. Runtime proof stays on the phone: the App Privacy Report and a full airplane-mode session.

Rejected alternative: fork mlx-swift to use MLX's `no_ring.cpp` stub, which removes the symbols but means maintaining a fork of the GPU runtime.

### Swift 6 and platforms
mlx-swift-lm needs `swift-tools-version: 6.2` and iOS 17+, both fine. Its default-on `FoundationModelsIntegration` trait needs the iOS 27 SDK, which Xcode 27.2 has; it compiled with Milo's iOS 26.0 deployment target.

### Speed and memory: unverified
Reported Qwen3.5-2B figures on recent iPhones range from about 17 to 44 tokens per second across different runtimes and quantisations, all self-reported. Treat as a rough range until measured on your phone.

### Build machine
MLX's GPU kernels need Xcode's Metal toolchain (installed 30/11/2026 with `xcodebuild -downloadComponent MetalToolchain`, 839 MB). Anyone building Milo from Phase 4 on needs it too; add it to the README.

## Before building Phase 4
- Download the model (about 1.6 GB) on the Mac and copy it to the phone through Files. Check the folder has `config.json`, `*.safetensors`, `tokenizer.json` and `tokenizer_config.json` (and `chat_template.jinja` if present).
- Get a build onto the phone: either fix Xcode signing, or sideload a test IPA. The memory entitlement (`increased-memory-limit`) and GetMoreRam only matter on the device.

## Sources
- mlx-swift-lm: https://github.com/ml-explore/mlx-swift-lm (README, Package.swift, MLXLMCommon docs)
- swift-tokenizers: https://github.com/DePasqualeOrg/swift-tokenizers
- Example of the same tokenizer swap: https://github.com/intrusive-memory/SwiftBruja/pull/59
- Model card and licence: https://huggingface.co/mlx-community/Qwen3.5-2B-MLX-4bit
- Self-reported speeds: https://huggingface.co/trymirai/Qwen3.5-2B-M, https://huggingface.co/mlboydaisuke/qwen3.5-2B-CoreAI
- WWDC26 MLX session: https://developer.apple.com/videos/play/wwdc2026/328/
