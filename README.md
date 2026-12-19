![Fabula Nova Decristalis PS2 project banner](./b08b45c4-24ba-4d36-9a5a-df34422e4188.webp)

# Final Fantasy XIII on PlayStation 2

The goal is to make the full game, **Final Fantasy XIII**, playable from beginning to end on real PlayStation 2 hardware. **Fabula Nova Decristalis PS2** is the repository name only.

The conversion tools and model previews are intermediate milestones. A playable PS2 build is not yet available.

## Latest tool — [V38](tools/FFXIII_Auto_PS2_Converter_V38.bat) animated GLB preview

V38 creates a six-second animation from four exported poses. The model moves from rest to each leg pose and the left shoulder pose, returning to rest between movements. The GLB contains the mesh, six candidate texture maps and three morph targets.

### Run the preview exporter

Use Windows with Python 3.8 or newer. Open the linked BAT files on GitHub and select **Download raw file**.

1. **If you already have a V37 Models ZIP**, drag it onto the [V38](tools/FFXIII_Auto_PS2_Converter_V38.bat) BAT. Keep the ZIP compressed. The V37 Diagnostics ZIP contains reports only.
2. **If you have V31 diagnostics**, drag `V31_Diagnostics.zip` onto [V37](tools/FFXIII_Auto_PS2_Converter_V37.bat) first. Use the resulting `V37_Models_*.zip` with V38. You can skip V32 through V36 because V37 repeats their relevant pose calculations.
3. **If you need the V31 archive**, run [V31](tools/FFXIII_Auto_PS2_Converter_V31.bat) with your own PC installation. Its automatic detection looks for `XboxGames\FINAL FANTASY XIII\Content` at a drive root. Then follow step 2.

V38 writes two timestamped files beside the input ZIP. Open `V38_PosePreview_*.glb` in a viewer with morph animation support. The accompanying `V38_Diagnostics_*.zip` contains the transition measurements and GLB structure.

## Verified progress

These measurements cover one test model. The animation uses linear vertex interpolation between exported poses.

| Stage | Result |
| --- | --- |
| V27 skin data | 20 mesh groups, 426 named envelopes and 50,627 matched influences |
| V36 deformation tests | 243 simulated pose and angle combinations from −20° to +20° in 0.5° steps. No edges outside the test limits. |
| V37 static exports | Four OBJ meshes, each with 23,027 vertices and 25,527 triangles. UV bindings and six texture maps preserved. |
| V38 animation | Godot loaded 10 material surfaces and three morph targets. All seven keyframes matched the intended sequence. |
| V38 transition checks | All 47,043 unique edges stayed between 50% and 150% of their rest length throughout each of the three transitions. |

The edge test does not check surface flips or self-intersections. Original bind matrices, skeletal motion and texture appearance remain unverified.

## Next milestones for real PS2 hardware

- Measure geometry, texture and animation memory use after loading. The compressed file size alone cannot establish memory requirements.
- Test texture resizing and material batching against the existing preview.
- Verify skeletal animation and native rendering on real hardware. A full playthrough remains the long-term goal.

## Tool archive

[All converter scripts](tools/) · [V38](tools/FFXIII_Auto_PS2_Converter_V38.bat) · [V37](tools/FFXIII_Auto_PS2_Converter_V37.bat) · [V36](tools/FFXIII_Auto_PS2_Converter_V36.bat) · [V35](tools/FFXIII_Auto_PS2_Converter_V35.bat) · [V34](tools/FFXIII_Auto_PS2_Converter_V34.bat) · [V33](tools/FFXIII_Auto_PS2_Converter_V33.bat) · [V32](tools/FFXIII_Auto_PS2_Converter_V32.bat) · [V31](tools/FFXIII_Auto_PS2_Converter_V31.bat) · [V30](tools/FFXIII_Auto_PS2_Converter_V30.bat) · [V29](tools/FFXIII_Auto_PS2_Converter_V29.bat) · [V28_Fixed3](tools/FFXIII_Auto_PS2_Converter_V28_Fixed3.bat) · [V27](tools/FFXIII_Auto_PS2_Converter_V27.bat) · [V26](tools/FFXIII_Auto_PS2_Converter_V26.bat) · [V25](tools/FFXIII_Auto_PS2_Converter_V25.bat)

Original game files are not distributed with the conversion tool. Use your own legally obtained game installation. This project is unofficial and is not affiliated with Square Enix or Sony.
