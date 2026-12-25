extends Resource
## Exports load the baked index and blob as a .res produced by pack_volume_resources.gd.
## The project's own muzzle_puff_sim.py, muzzle_puff_bake.py and muzzle_puff_pack.py
## generate the density without game data.

@export var index: Dictionary = {}
## `index.stored_bytes` bytes, `index.encoding` encoded.
@export var payload: PackedByteArray = PackedByteArray()
## The pack file it was converted from and the sha256 of its bytes.
@export var provenance: String = ""
