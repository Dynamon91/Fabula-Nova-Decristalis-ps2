![Fabula Nova Decristalis PS2 project banner](./b08b45c4-24ba-4d36-9a5a-df34422e4188.webp)

# Final Fantasy XIII on PlayStation 2

The goal is to make the full game, **Final Fantasy XIII**, playable from beginning to end on real PlayStation 2 hardware. **Fabula Nova Decristalis PS2** is the repository name only.

The conversion tools and model previews are intermediate milestones. A playable PS2 build is not yet available.

## Latest release — V27

[Download V27 BAT](tools/FFXIII_Auto_PS2_Converter_V27.bat) (use Download raw file).

Run the BAT on Windows with your own PC game installation. The tool produces a V27_Diagnostics.zip archive and retains the 500 MB output-limit check.

## Development status

| Milestone | Status |
| --- | --- |
| V27 diagnostic archive integrity | Passed: 112 files |
| Character mesh coverage | 20 groups |
| Named ENVD bone envelopes | 426 |
| Vertex influence cross-check | 50,627 exact matches |
| Original bind matrices and position dequantization | Unresolved |
| Texture decoding | Not fully validated |
| Skeletal deformation and animation | Pending |
| Native PS2 playable build | Not yet available |

Results above are from the V27 diagnostic archive for the selected character, not the entire game.

## Next milestone — V28

Investigate original bind matrices and coordinate scaling, implement candidate weighted skeletal deformation, and validate test poses and visual previews.

## Previous tools

[V26](tools/FFXIII_Auto_PS2_Converter_V26.bat) · [V25](tools/FFXIII_Auto_PS2_Converter_V25.bat)

Original game files are not distributed with the conversion tool. Use your own legally obtained game installation. This project is unofficial and is not affiliated with Square Enix or Sony.
