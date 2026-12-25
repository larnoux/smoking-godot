# Source provenance and rights

The combined program is distributed under [GPL-3.0-or-later](../LICENSE).
Original contributions to the Godot port are copyright (C) 2026 larnoux.
Files marked GPL-2.0-or-later retain that permission, including the option to
use version 2 for those files. Third-party components keep their own terms.
The code license grants no rights to separately licensed game content.

The [official engine repository](https://github.com/smokin-guns/SmokinGuns) contains the
[`v1.1` release](https://github.com/smokin-guns/SmokinGuns/tree/v1.1) and the later [`ioq3-synchro` branch](https://github.com/smokin-guns/SmokinGuns/tree/f5d9ecf2ff10d4ebdf27782cd8c262cd98c19de5)
used for comparison. Setup's optional [asset download](CONTENT_IMPORTER.md)
comes from a different repository, `perpetual-hydrofoil/smokinguns`, tag `v1.1-1`.

Game logic derives from Smokin' Guns 1.1, upstream tag `v1.1`, commit `633725a6276cf2ab1be878d37fde0c953e79668a` in `https://github.com/smokin-guns/SmokinGuns`. Source headers specify GPL version 2 or later. Most port files with derived logic carry an SPDX line and source or function references. [Further derived files](#further-derived-files) lists others found without one. Retained notice and license text:

- `tools/release/notices/SMOKINGUNS-NOTICE.txt`
- `tools/release/notices/SMOKINGUNS-LICENSE.txt`

The notice also ships in binary packages and describes the source archive that accompanies them. This checkout is a curated source snapshot, with the imported development commit recorded by synchronization state. It contains production source and importer dependencies, without the development tests, planning documents or full development history. It is not an assertion that the binary package's complete-source offer or every distribution obligation is satisfied by this reduced tree.

Examples of retained derivation:

| Area | Upstream basis / current treatment |
| --- | --- |
| Movement | `bg_pmove.c`, `bg_local.h`, `bg_slidemove.c` parameters and movement ordering; original Godot collision adapters plus source-derived rules. |
| Weapon timing, ammo and reload | `bg_misc.c` and `bg_pmove.c` weapon actions and animation lengths; per-file source references retained. |
| Ballistics and damage | `g_weapon.c` spread/falloff and `g_combat.c` location damage; Godot queries and RNG are port adaptations, not evidence of matching original random sequences. |
| Character animation/presentation | Source-derived timing and lower-body rendering relationships; original model/texture/animation media absent. |
| Importer collision tracing | `tools/reference_validation/bsp_trace.py` reproduces source collision routines and documents its deviations; it is required by navigation conversion. |

Copyright notices for the referenced Smokin' Guns files name Id Software, Iron Claw Interactive and Smokin' Guns. The sound code (`snd_main.c`, `snd_openal.c`) also names Stuart Dalton, copyright (C) 2005. The shot rewind (`g_unlagged.c`) is based on Unlagged 2.01 code by Neil "haste" Toronto. Original Godot code mixed with derived logic is not claimed clean-room. Consult the individual files for exact functions, revisions, deviations and notices; this table is not an exhaustive rights determination.

### Further derived files

These files contain logic or tables taken from the Smokin' Guns 1.1 source at the
commit above and may carry no license header of their own. The derived parts are
GPL-2.0-or-later and keep the copyright notices of their upstream files. The list
comes from a review and is not guaranteed to be exhaustive.

| File | Upstream source | What was taken |
| --- | --- | --- |
| `scripts/adapters/maps/map_visibility.gd` | `tr_world.c` R_PointInLeaf; `cm_test.c` CM_PointLeafnum_r, CM_BoxLeafnums_r; `q_math.c` BoxOnPlaneSide; `sv_world.c` SV_LinkEntity; `sv_snapshot.c` SV_AddEntitiesVisibleFromPoint | Leaf lookup, box leaf lists, PVS test |
| `scripts/adapters/weapons/projectile_world.gd` | `g_missile.c` G_MissileImpact, G_BounceMissile, SprotzThink, WhiskeyThink; `g_items.c`; `g_combat.c` | Missile, bounce, fuse and fire rules |
| `scripts/domain/ai/throw_arc.gd` | `g_missile.c` fire_dynamite; `bg_misc.c` BG_ModifyEyeAngles | Launch formula and eye offset |
| `scripts/domain/movement/movement_profile.gd` | `bg_pmove.c`, `bg_local.h` | Movement constants |
| `scripts/domain/movement/movement_rules.gd` | `bg_pmove.c` PM_Friction, PM_Accelerate, PM_CmdScale, PM_DropTimers; `g_combat.c` G_Damage | Friction, acceleration, speed caps, knockback |
| `scripts/domain/movement/movement_settings.gd` | `bg_pmove.c`, `bg_public.h`, `bg_local.h` | Movement constants and bounds |
| `scripts/domain/view/view_bob.gd` | `bg_pmove.c` PM_Footsteps, PM_CrashLand; `cg_view.c` CG_OffsetFirstPersonView; `cg_weapons.c` CG_CalculateWeaponPosition | Bob cycle, gun sway and pitch pose |
| `scripts/domain/weapons/data/weapon_registry.json` | `bg_pmove.c` and `g_weapon.c` weapon switches; `bg_public.h` weapon_t | Per-weapon traits and order |
| `scripts/presentation/maps/map_deform_stages.gd` | `tr_shade_calc.c` RB_CalcDeformVertexes; `tr_shader.c` ParseDeform | Wave deformation |
| `scripts/presentation/maps/map_materials.gd` | `tr_shader.c` FinishShader, ParseStage, ParseSkyParms; `tr_image.c` Upload32 | Shader sort, fog and image size rules |
| `scripts/presentation/maps/map_mover_phase.gd` | `g_mover.c` SP_func_train, Reached_Train, G_MoverTeam; `bg_misc.c` BG_EvaluateTrajectory | Train timing |
| `scripts/presentation/maps/map_sky.gd` | `tr_sky.c`; `tr_shade.c` ComputeTexCoords; `tr_shade_calc.c` RB_CalcScrollTexCoords | Cloud stage transforms |
| `scripts/presentation/maps/map_triggered_doors.gd` | `g_trigger.c` multi_trigger; `g_mover.c` Use_BinaryMover, Reached_BinaryMover, ReturnToPos1 | Rotating door state and side |
| `scripts/presentation/maps/map_vertex_lighting.gd` | `tr_backend.c` GL_Cull; `tr_shader.c` ParseStage, CollapseMultitexture | Culling and stage colours |
| `scripts/presentation/maps/map_vis_culler.gd` | `tr_world.c` R_MarkLeaves, R_RecursiveWorldNode; `cg_ents.c` CG_Mover; `sv_game.c` SV_AdjustAreaPortalState | World and entity visibility |
| `scripts/presentation/maps/quake_sky.gdshader` | `tr_sky.c` MakeSkyVec, R_InitSkyTexCoords, FillCloudySkySide; `tr_shader.c` ParseSkyParms | Sky box and cloud mapping |
| `scripts/presentation/match/match_hud_text.gd` | `cg_newdraw.c` CG_GameTypeString; `g_main.c` Du_PrintVSMessage; `g_cmds.c` Cmd_Team_f | Message text and selection |
| `scripts/presentation/match/match_presenter.gd` | `cg_event.c`, `cg_weapons.c` | Landing shake, muzzle light and smoke rules |
| `scripts/presentation/player/first_person_bob.gd` | `bg_pmove.c` PM_CrashLand, PM_Footsteps | Fall factors and bob order |
| `scripts/presentation/weapons/projectile_world_view.gd` | `cg_ents.c` CG_Missile | Missile spin and fuse animation |
| `scripts/presentation/weapons/registered_weapon_view.gd` | `bg_pmove.c` PM_WeaponIdle; `cg_weapons.c` CG_CalculateWeaponPosition | Idle and landing rules |
| `scripts/presentation/weapons/weapon_sound_families.gd` | `cg_sg_utils.c` CG_PlayReloadSound | Reload sound choice |
| `tools/installer/src/bsp/trace.rs` | `cm_trace.c` CM_TraceThroughBrush | Box against brush trace |
| `tools/maps/build_navgraph.py` | `bg_pmove.c` CheckLadder; `cm_trace.c` CM_TraceThroughBrush | Ladder reach and brush offset |
| `tools/reference_validation/bsp_trace.py` | `cm_trace.c` CM_TraceThroughBrush; `tr_world.c` R_PointInLeaf | Box against brush trace, leaf lookup |

Tech3 parser source and its MIT license are retained under `tools/content_importer/modules/maps/vendor/tech3bsp/`, with manifest hashes and original derivation notes. Its `DERIVATION.md` records the initial vendoring stage; the current `derive_reader.py` consumes the vendor directly, so its historical sentence that nothing reads it is superseded by the implementation. Godot MIT/third-party notices and the importer package's OpenSSL/component notices are also retained.

The nine binary resources in the [inventory](../.release-sync.json) are
smoke data generated by larnoux. Four weapon classes each have a volume and
a splat table. The ninth resource is a seeded blue-noise tile. These contain
no original game assets. Four generated tables,
`scripts/presentation/smoke/baked/smoke_baked_{colt,revolver,sharps,shotgun}.gd`,
come from the same work. The simulation and baking tools for all of them are
maintained separately and are not included here.

The Setup graphics of both systems come from the menu artwork. The included
[branding script](../tools/installer_v2/branding/art.py) crops and converts them.

## Artwork and media

See [credits](CREDITS.md) for artwork and media provenance, terms and notices.

## Original game content

No original asset files are included: no PK3, BSP, QVM, executable, image, sound, converted model, map bundle or navigation graph. README images do show original artwork. Some data tables hold measurements taken from the original models and maps. References to `_restricted_` resource paths in scripts and recipes are identities used by the resolver and importer, not included content. Locally generated stores and reports stay ignored. Content rights vary and remain unresolved; converting your own installation does not create permission to distribute the outputs.

The game's own `LICENSE.txt` sets archive-wide terms. It says that Creative
Commons by-nc-sa covers most but not all of the raw artwork, without naming the
files. No per-file license statement from the rights holders is available, so
the project treats the license of each original and fan-pack file as unknown.
An author is known only where a readme bundled with the game names one.

For each binary release, verify that recipients get the applicable license
texts, notices and complete corresponding source for that build. Check the
permissions and attribution for every bundled asset and third-party runtime
separately. This document does not state that every bundled asset is cleared
for redistribution.
