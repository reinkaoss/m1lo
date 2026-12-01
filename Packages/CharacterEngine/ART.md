# Milo art pipeline

Code-drawn placeholders cover every part, so you can replace them one at a time. Any part without a PNG keeps its placeholder.

## Drawing rules

- Canvas: **64×64**, drawn at native size. No scaling, no dithering, no anti-aliasing.
- Alpha: every pixel fully opaque or fully transparent.
- Colour: use only the five key greys. The engine swaps them for the chosen palette.

| Grey      | Slot      |
|-----------|-----------|
| `#202020` | outline   |
| `#505050` | shadow    |
| `#808080` | base      |
| `#B0B0B0` | highlight |
| `#E0E0E0` | accent    |

Eyes and mouths are recoloured with the fixed features palette (dark outline, white highlight); bodies, markings and accessories with the character's palette.

## Positioning

- **Bodies** are drawn in place on the full canvas. Keep the feet on the ground line (row 58), and update the body's `face` and `top` anchors in `manifest.json` to match your drawing.
- **Parts** (eyes, mouth, markings, accessories) are drawn with their anchor at the canvas centre, pixel **(32, 32)**. The engine moves them to the body's `face` or `top` anchor, so one drawing works on every body.

## Files and names

Put PNGs in `Sources/CharacterEngine/CharacterAssets/Sprites/` (a folder reference, copied byte-for-byte, so nothing gets compressed or smoothed).

- Name: `<kind>_<name>.png`, or `<kind>_<name>_<state>.png` for one state only.
- States: an expression (`idle`, `happy`, `thinking`, `talking`, `surprised`, `sad`, `sleepy`, `excited`, `focused`), `blink` (eyes closed) or `talk1` (second talking mouth frame).
- Lookup: `<base>_<state>.png` first, then `<base>.png`, then the placeholder.
- Point the manifest at the art with `"file": "<kind>_<name>"` (no state, no `.png`):

```json
{ "id": "eyes.round", "kind": "eyes", "name": "Round", "anchor": "face", "file": "eyes_round" }
```

Then add, for example, `eyes_round.png`, `eyes_round_blink.png` and `eyes_round_happy.png`.

## Checking your art

Run the tests (`make test`). The manifest and every PNG are validated: wrong size, soft alpha, stray colours, unreferenced files and missing files are all reported by name. In debug builds the same list appears as a red banner on Home.

## Exporting from Aseprite

With one layer per part, this exports each layer as its own 64×64 PNG at 1×:

```bash
aseprite -b milo.aseprite --split-layers --save-as "Sources/CharacterEngine/CharacterAssets/Sprites/{layer}.png"
```

Name the layers after the files (for example `eyes_round_blink`). Check the flags against your Aseprite version's `--help`.
