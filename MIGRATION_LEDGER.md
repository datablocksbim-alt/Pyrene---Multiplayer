# PYR-GAME-002 migration ledger

Status: preservation gate pending. No components copied; no Godot project or Git repository initialised.

Official destination: `D:\000_AI Project\0010_Pyrene World - Multiplayer` (confirmed empty before this document).

## Source candidates

| Component | Source | Revision | Disposition |
|---|---|---|---|
| Voxel core, mesher, collision | `D:\000_AI Project\PyreneVoxelPhysics\scripts\world\voxel` | `37bc70b02de06e9741dae0ccf825809b37b65428` | Select committed baseline; working block-types changes require separate review |
| Destruction and debris | `D:\000_AI Project\PyreneVoxelPhysics\scripts\voxels` | Same revision | Candidate; working physics-manager changes require separate review |
| Voxel validation | `D:\000_AI Project\PyreneVoxelPhysics\tests\test_voxel_physics.gd` | Same revision | Migrate after preservation gate; fresh execution pending |
| Textures/shaders | `D:\000_AI Project\PyreneVoxelPhysics\assets` | Same revision | Resolve exact dependency closure; working shader change excluded pending review |
| Future gameplay | `D:\000_AI Project\004_Pyrene (POC)` | `eb0698e22cb3753b16cd2ba0854ddc84552cdaf6` | Deferred beyond foundation checkpoint |

## Preservation checks

Existing backup root: `D:\000_AI Project\_Pyrene_Preservation\2026-11-23`.

Fresh voxel manifest comparison: 270 matched; 30 discrepancies: `.git/index` and 29 generated benchmark `.translation` files. This does not establish an intact byte-for-byte snapshot. Source code was not reported among these discrepancies. No backup files were changed.

Independent off-device backup: unconfirmed. Mounted G: and H: are Google Drive volumes. Top-level inventory and the likely H: personal-backup location did not reveal a Pyrene backup. This is not an exhaustive search or proof that none exists. A cloud mount alone does not establish a completed recoverable upload.

Required before migration: identify and verify independent backup location; reconcile preservation discrepancies; record per-file source hashes and destination paths for the final dependency closure. Current source revisions are candidates, not evidence that all working-tree edits were approved.

## Approved foundation contract

Fresh POC manifest comparison completed: 7,983 matched; one discrepancy, `.git/index`. All other manifest entries matched. Both verification commands completed without modifying the snapshots. These are checksum checks, not fresh Godot test results.

Godot 4.7.2; GDScript 2.0; Jolt; GL Compatibility; host-authoritative ENet; medium-sized destructible arenas; two-player initial validation, scaling toward ten. Asset-production software remains outside gameplay runtime.

Next after gate clearance: initialise local Git and standalone Godot structure, migrate the minimal voxel dependency closure from immutable source, run fresh editor/import and voxel tests, and stop for owner review before player/combat work.
