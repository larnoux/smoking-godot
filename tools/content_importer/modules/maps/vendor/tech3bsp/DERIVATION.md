# tech3bsp, vendored

Upstream: <https://github.com/daniel-abbott/tech3bsp>
Commit: `7adf74b7821db7c7c944343c65ae526ceed764f7` (the repository's only commit)
Licence: MIT, `Copyright (c) 2025 Daniel Abbott`; the text is in `LICENSE` beside this file.
Vendored on: 2026-10-09 (owner decision of the same day: this upstream code becomes versioned source).

## What this folder is

The files the map bake reads from the hand-made clone `work/maps/tech3bsp-tool`
(not in any repository), copied unmodified. The files under `upstream/` keep the
upstream relative layout. They are the git blobs of the commit above, not the clone's
working-tree files (the two happen to be byte-identical, see below).

**The files are unmodified.** Each one's SHA-256 and git blob id is in the table and in
`manifest.json`; `tests/content_importer/test_tech3bsp_vendor.py` checks the files against
both, and against the clone's blobs where the clone is present.

`.gdignore` keeps Godot out of this folder. The upstream scripts declare global classes
(`Tech3BSPReader`, `BSPScene` and others) that would collide with the generated copies the
bake stages. `.gitattributes` switches text conversion off for the folder, so a checkout
returns exactly these bytes.

Nothing reads this folder yet. The bake still reads the clone.

## Files (18 files, 88814 bytes)

| Path | Bytes | SHA-256 | Git blob id |
| --- | ---: | --- | --- |
| `LICENSE` | 1070 | `3943be7fbbe6a2c6c036b868ee865e1734148d4983106533a1fb527eb7224b35` | `4a7dafd067cedfb7621cecb4b9d896e94c48bacf` |
| `upstream/addons/tech3bsp/BSPScene.gd` | 1765 | `99699d4022efb6542e41292ba91b10380a8642b5664a0d3f5878b32c3e5ad8da` | `94b2c6d36778d705d1596d2d9ca900bfa0cb5771` |
| `upstream/addons/tech3bsp/examples/entities.cfg` | 234 | `19c828e923843b64288bc78511d5ba24ef189acac4b622a6e6173db19ba82b47` | `6d5c0f357aaa56a45d1d90f4a9a4dfc2fbb3b81a` |
| `upstream/addons/tech3bsp/examples/func_door.tscn` | 3395 | `cfb86a5d4307f4ff196677006c41843ff11883c2ae497cbc6a60b885b8435da3` | `cf9161109b2e40e0f7d34033aa7e19ed7d27694a` |
| `upstream/addons/tech3bsp/examples/func_static.tscn` | 93 | `858eacf2351ec839f785d9854a0e6b322c464219cbb8f87c258efcf7536a1fe3` | `b8a8e892a11492c9711127fc9ced24940065d50e` |
| `upstream/addons/tech3bsp/examples/lava_example_template.tscn` | 241 | `ac41c3b18d1a012a0a93974cc10c60fd68fe3ffc6a331518bff7357bdf36cc16` | `d2b90e31c4874d2cc45ba530056c525b1c407363` |
| `upstream/addons/tech3bsp/examples/slime_example_template.tscn` | 242 | `c7ecff91fc512accc73984a8bb3d944e2a42424d8f0daca6c600abb7c700bd3c` | `b9c61f84fc09e88dd294a280c7379203da69e0da` |
| `upstream/addons/tech3bsp/examples/trigger_example.tscn` | 610 | `2aaf7aa2abcb43245d385cae18363d3680cc29ba5c2101906e32fe8be0956b12` | `a476f31261da9fb403f0228d28a5dbf453b631c5` |
| `upstream/addons/tech3bsp/examples/water_example_template.tscn` | 242 | `dac80ae5b0684db4fc1254678a26fd6df889dbdb14153141616c713dfafe95a4` | `256daae6c6b9409d98fc3ddd5e621a1025c3f819` |
| `upstream/addons/tech3bsp/shaders/example_entity.gdshader` | 2426 | `9f78d486cf63cc1f1cfdbd505f60dd336b0ba76098d12425bfe6cf9a4cb66f43` | `17ad1b570a852c8f9f9188fca61542410a81e001` |
| `upstream/addons/tech3bsp/shaders/example_liquid.gdshader` | 1773 | `72bbad212bfe250678f5f4c3292f2f02076706e33fee73a9f5f2205eedce1db2` | `00982741535c70632b8fa5597b0e232ae1c01e61` |
| `upstream/addons/tech3bsp/shaders/example_missing_texture.gdshader` | 1609 | `54649418fc46d21de35743511a95aed2899664f9bd66f4dc9fe4ece0e8eedf49` | `8d2271349aed73ab25dacaa3c8d1019841425a29` |
| `upstream/addons/tech3bsp/shaders/example_second_pass_lightmap.gdshader` | 414 | `2226d692f5eb2882480fb1bf4dd94ff2b433618772a87727d61abcb58e8aca69` | `e96edc83f862d1840dd0b4ae18340808c79eae88` |
| `upstream/addons/tech3bsp/shaders/example_sky.gdshader` | 808 | `b2de5f37863a2f79caeaac41c40ecfc134163491d41dc313fe9de5f02e197bfb` | `e9c91088ee02d0f8880a2929195f4f2df71ccedd` |
| `upstream/addons/tech3bsp/shaders/example_surface_solid.gdshader` | 1827 | `24908bec5273c56cd993ce978982f8fa22fb7e226fc53942702de666b1d4828c` | `7de1f88f89bedd4be41ceeece5617101f3c28156` |
| `upstream/addons/tech3bsp/shaders/example_surface_translucent.gdshader` | 1376 | `d36ab9ef9c434a65cbf50d3c003c882ab423b209b3764a949c4834a129db5c29` | `40e7b10be638107db075db5c7a51f63bf32a6b74` |
| `upstream/addons/tech3bsp/shaders/example_vertex_lighting.gdshader` | 825 | `25db5212ee9e7acf0880e124ab8fc7b1a0d114319474f27043d964e9a6293f82` | `6a28e7814a4179d7abac1e20b0684438d8c67717` |
| `upstream/addons/tech3bsp/tech3bsp_reader.gd` | 69864 | `db26dec093076b3465b4a6f1639a3467126d41df20b382ca51c0d6ee65201d9b` | `0435daa2ad1955c355e5982a0956655e720e003a` |

## Taken from the clone and not vendored

- `addons/tech3bsp/plugin.cfg`, `setup.gd`, `tech3bsp_importer.gd`, `tech3bsp_plugin.gd` and
  `tech3bsp_icon.png`: `prepare_reference_maps.ps1` (lines 108-111) and
  `prepare_canyon_deathmatch.ps1` (lines 95-98) delete them from the staged copy as stale.
- `.uid` and `.import` files: Godot writes them in the clone; they are not in the commit, and
  both scripts delete them (reference maps lines 105-107).
- `README.md`, `.gitignore`, `.gitattributes` of the upstream repository: no tool reads them.
- `prepare_map_tester.ps1` (line 209) copies the whole `addons/tech3bsp` folder, plugin files
  included, into the map-tester lane. Nothing in the tester project enables the plugin; those
  files are not read by the bake and are left out.

## Where the project's modifications live today

Nothing in this folder has been changed. The changes the project makes are applied to
copies, at bake time, by `tools/maps/prepare_reference_maps.ps1`
(`prepare_canyon_deathmatch.ps1` has an older, near-identical copy of the same steps):

- lines 99-104: copies `tech3bsp_reader.gd`, `BSPScene.gd` and the `examples` and `shaders`
  directories into `<lane>/addons/tech3bsp`;
- lines 105-111: deletes `.uid`/`.import` files and the five stale plugin files;
- line 112: copies `LICENSE` to `<lane>/TECH3BSP-LICENSE`;
- lines 119-127: patches the reader's text: removes `class_name Tech3BSPReader`, inserts
  two `preload` constants after `extends Node`, replaces `Tech3BSPReader.` with
  `RuntimeTech3Math.`, replaces `var bsp_scene: BSPScene` and `BSPScene.new()`, and rewrites
  `res://addons/tech3bsp/` to the lane path; it writes the result without a BOM;
- lines 128-129: patches `BSPScene.gd`: `class_name BSPScene extends Node3D` becomes
  `extends Node3D`;
- lines 130-144: writes a new file `reference_tech3_math.gd` (`tech3_to_gd`, `to_signed32`,
  `UNIT_SCALE`), which is not upstream's file;
- lines 148-156: copies `tools/maps/bsp_test_reader.gd.template` (the bridge, 844 lines,
  `extends Tech3BSPReader`) to `bsp_test_reader.gd` and rewrites its `extends` line, its
  `res://bridge_materials.gd` path and its `res://addons/tech3bsp/examples/` paths. The
  template redefines nine functions that upstream's reader also defines (`parse_entities`,
  `add_entities`, `add_brush_meshes`, `add_patches`, `face_groups`, `parse_lightmaps`,
  `read_bsp`, `parse_textures`, `material_from_texture`), and adds many more of its own;
- lines 229-230 and 235-238: record `source_tool_reader_sha256` and
  `source_tool_scene_sha256` (the hashes of the clone's two working files) and the hashes of
  the patched copies in the lane's `manifest.json`.

Before it stages anything the script requires the clone to be at the commit above and its
`git status --porcelain` to be empty (lines 85-87).
