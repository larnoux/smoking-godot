extends Resource
## One shipped splat table as a .res, because an export cannot read work/ or a raw .bin. Written only by
## tools/smoke/pack_splat_tables.gd. Provenance: the project's own simulation (tools/smoke/muzzle_puff_sim.py), fitted
## by its own tool; derived from no game data.

## The fit's index, plus "encoding": "rgbah" and the sha256 of the float32 table the halves were made from.
@export var meta: Dictionary = {}
## Image.FORMAT_RGBAH data: [variant][row] rows of splats * 3 texels.
@export var payload: PackedByteArray = PackedByteArray()
@export var provenance: String = ""
