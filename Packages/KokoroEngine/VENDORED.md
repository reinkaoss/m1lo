# Vendored sources

Copied in on 01/12/2026 because the upstream packages pin mlx-swift 0.30.2 exactly, and Milo uses 0.33.0.
Changes from upstream are limited to what's needed to build against mlx-swift 0.33 and are marked `// Milo:`.

| Target | Upstream | Commit | Licence |
|---|---|---|---|
| KokoroSwift | https://github.com/mlalma/kokoro-ios | 4d6d1d8ff8cd012014180c9cd4cf0151e7682354 | MIT |
| MisakiSwift | https://github.com/mlalma/MisakiSwift | b7477b15fc46cf8e20b32c008126611b38ec6b79 | Apache-2.0 |
| MLXUtilsLibrary (MToken, Log, debug print only; NpyzReader left out) | https://github.com/mlalma/MLXUtilsLibrary | 66f7cd58026f335c46699f0f8030cb3bda495c54 | Apache-2.0 |

Not included: eSpeak-NG (KokoroSwift only uses it behind `#if canImport(eSpeakNGLib)`), ZIPFoundation and
NpyzReader (Milo reads the voices from a safetensors file instead of `voices.npz`).

The model, `kokoro-v1_0.safetensors` (327,115,152 bytes, SHA-256
4e9ecdf03b8b6cf906070390237feda473dc13327cb8d56a43deaa374c02acd8), comes from
https://github.com/mlalma/KokoroTestApp (Kokoro-82M by hexgrad, Apache-2.0). It is never bundled or downloaded by
the app: the user copies it into Milo's Models folder.
