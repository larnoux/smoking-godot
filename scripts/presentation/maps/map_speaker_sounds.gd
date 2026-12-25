# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Where the sounds the shipped `target_speaker` entities name live, and what each file
## must hash to. Keys are `map_speaker_rules.normalise_noise` output, lowercased as the
## original's filesystem hashes them; the path keeps the real case (`Gate_Squeak.wav`).
## Some sounds ship in `included_fanpak0.pk3`, not `sg_pak0.pk3`. A sound absent from the
## table or the lane leaves its speaker silent and reported, not an error.
## Regenerate with `tools/maps/audit_speaker_sounds.py`.

## `normalised noise -> [res:// path, sha256]`.
const SOUNDS := {
	"sound/ambient/aceshigh.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/aceshigh.wav",
			"8578fca40c67120fce446a956284df6890676c874fe81d22f4e2ec7f28287407"],
	"sound/ambient/bellplay1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/bellplay1.wav",
			"8e28c145e20ba5c7a8e49f4c208e8625461700ef54d70d57f643e5beca79e00b"],
	"sound/ambient/boat_bell.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/boat_bell.wav",
			"7b08792b714fc147cce5832d4ce3092afa0a781de4b37da1bad4473cd78f61c3"],
	"sound/ambient/boat_creak1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/boat_creak1.wav",
			"8b5426f212cd3a9dfa3a32de7ba5fb63739a28903d5e8246f41ea0a1056afac8"],
	"sound/ambient/boat_creak2.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/boat_creak2.wav",
			"9db6d03d4622efb55af80902224f6dd619f8837f26293cb69bb3f0c493b8eb6e"],
	"sound/ambient/boat_creak3.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/boat_creak3.wav",
			"8c7d2c7ad7908608ccdd625f67f83bf06877cf06f1e188be749ba732396f6d18"],
	"sound/ambient/boat_creak4.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/boat_creak4.wav",
			"76d88a7a5ae7e212e4b818738e31eb35eb0f0dab36b06b3c5f9509fb31262104"],
	"sound/ambient/boat_creak5.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/boat_creak5.wav",
			"37ee44ddc013a7cc94d9266b401bd17edadce150295ea31969e61953453d4566"],
	"sound/ambient/boat_engine.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/boat_engine.wav",
			"cb2ebe01d3a96921023340d144dab0c917ae538cf5c07bc75dc4f163ea4e696b"],
	"sound/ambient/boat_steamout.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/boat_steamout.wav",
			"411141d1307dc827758e35a5e6b0776f471cefc774fe13ee1f93bbb6e01ec953"],
	"sound/ambient/boat_water.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/boat_water.wav",
			"b82b943b41edc82c5f6172f1b94679debb142d14fba6a8ddc72b0e374ff55790"],
	"sound/ambient/cave_drip1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/cave_drip1.wav",
			"55dd8989bffa14590f9136350e697367d99af355cfa27816ab4bb32ee78eb2a8"],
	"sound/ambient/churchbell1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/churchbell1.wav",
			"14fc8646efeb6897b6acf72f0dff1462458032fc58615b7a96f34192da598b7b"],
	"sound/ambient/churchbell1_short.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/churchbell1_short.wav",
			"54fb717391355689f0282ca621b83ea8ad032b054bfd73d95c613318d0257184"],
	"sound/ambient/fire1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/fire1.wav",
			"0b94b052695fc038555b384f36e88108cd2f3f6630aed4f843774039376857e0"],
	"sound/ambient/fireplace.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/fireplace.wav",
			"ca898e1d1b2fdfda8930ad6dd9efac563d00388de5fb40506f9cfa61127a7659"],
	"sound/ambient/jungle_loop_01.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/jungle_loop_01.wav",
			"d4a912fd534be8ad73f3483584daf212c44aaab4b0255373d064b5a79edc05a4"],
	"sound/ambient/laredo.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/laredo.wav",
			"3944d76e9d8ac84f2cdf920d8574be3eb4dc9a93085c169a9ee73a0debf009a2"],
	"sound/ambient/lok.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/lok.wav",
			"1214e0819c7b65ffb5e6a3bc6642e7ac6f51b9ef9a0ee24f64080ee55ef80416"],
	"sound/ambient/river1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/river1.wav",
			"8b4d203690328422bd9e8392fff2f3b3c98f2b96c06038e2c8b760cb1bcef179"],
	"sound/ambient/stonemill1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/stonemill1.wav",
			"4fa1bcc23ff942bb9caafc48271f88f06737e29e2eaf0052d028cca028a763ca"],
	"sound/ambient/thunder3.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/thunder3.wav",
			"9cd9c7e030336b40d8b5d15b685fc721d5c47b1c59fd2309ec2206d279b86553"],
	"sound/ambient/thunder_01.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/thunder_01.wav",
			"6499c42d3b29ddd27360aa441e74c37ac21062e1dcca127df9dbe0b84e7a571b"],
	"sound/ambient/thunder_02.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/thunder_02.wav",
			"7111bf3a508ca97da01b7054f0fdf23a7f06b0617074ada283f6ca73d6e33ef2"],
	"sound/ambient/thunder_03.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/thunder_03.wav",
			"9cd9c7e030336b40d8b5d15b685fc721d5c47b1c59fd2309ec2206d279b86553"],
	"sound/ambient/train.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/train.wav",
			"7ce7939b79525aee8672bd43c3c031dcb1758bfdee2dfb4aa86c3886fc11f724"],
	"sound/ambient/train1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/train1.wav",
			"76cb5b99f31a282c7f3f096933ff2c84870525862e66b5ca1b3a20767a0bfa20"],
	"sound/ambient/water_splash.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/water_splash.wav",
			"65ffd09345e9ffe4b913504b980c9471fb122b8ad404f5ab3b9818ef94e1cc1f"],
	"sound/ambient/whistle1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/whistle1.wav",
			"bbc6288f1a148aec6a3188ea823c4f5b7ccdac3eadf4792479455c1cfa764511"],
	"sound/ambient/windmill1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/ambient/windmill1.wav",
			"dfc5472b23d0c094d5f095252c75c133e11c6dc89d517939b18eb7836cba6b70"],
	"sound/animal/bat1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/bat1.wav",
			"eb703792ae1f0b5f7121e45ff888cd2468fa41f517e27377db01bec11b22bb3c"],
	"sound/animal/bat2.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/bat2.wav",
			"f5b892b793c700d5128f050ba2009cb8ea2c570be986ba36d114724a88713d31"],
	"sound/animal/bird1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/bird1.wav",
			"edd696aa079d3309355934c174ec8d0a9983c8d2f4304e27a72fa849f633d3fd"],
	"sound/animal/bird2.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/bird2.wav",
			"337a7694d8618f82c7b319ba73f8124e2c799b395281dbc2c5499b64014e31f8"],
	"sound/animal/bird3.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/bird3.wav",
			"b6288ec4840ee0cf4bf7baa2b5a61e2f595753ca8b366f7b9851ea4c5ca90184"],
	"sound/animal/bird4.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/bird4.wav",
			"a6e753f54d0097e5bf388f6e30e32848409119a89a3a2cd957aa3e7c529bfa09"],
	"sound/animal/bird5.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/bird5.wav",
			"d18ada0b1681e0774bf04449eb3667bdadabe78d6cfb582db6c90e01216cc64f"],
	"sound/animal/bird6.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/bird6.wav",
			"e2b57e945adce217555892266e78e33999ffc096735dddf3e05029b78f267390"],
	"sound/animal/bobcat.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/bobcat.wav",
			"b7e5b2d2a5ebe61b51af6d7db1512c706ea1f853d4450d5a10db78167a3ea019"],
	"sound/animal/coyote4.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/coyote4.wav",
			"6d1fd70d1fa34998049bf2b6fd74d11c273b2481a5ef0960e34412a0ea43d96f"],
	"sound/animal/eagle1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/eagle1.wav",
			"4168cd6c81d12b2034a205e43f0d4a2e7da5838152eaaa41b7166e9f7e238e5d"],
	"sound/animal/grillen.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/grillen.wav",
			"8b4a543238d24943d1193f15599b88769a4d96c8c4d2f59a052bc69ae6e96a82"],
	"sound/animal/hoot_owl.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/hoot_owl.wav",
			"e0a2a97cf46f455bdbf90b791a27d8446f9b1bb610396e161b0c756763afb707"],
	"sound/animal/horse3.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/horse3.wav",
			"055b798b3c4082ac96731cab39c49180c58ee7dd2f24779286bd5124ad2bc6fe"],
	"sound/animal/horse_snort.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/horse_snort.wav",
			"9f92e32cd1e649c390e89bfea4b2c2d4c578cb2c5430e25ba71277116a39e3b1"],
	"sound/animal/horse_snort2.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/horse_snort2.wav",
			"099e1190572875d9fb6f58259ace736c7affa1255b1a097ca2dcb9e4f5d45817"],
	"sound/animal/howl_1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/howl_1.wav",
			"96a24b4e01cd9b3ac208fc1b8852222c56f3c3534156810d39b4372824fceec7"],
	"sound/animal/owl2.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/owl2.wav",
			"208690bac54d3eb52efc85fcb43d35f740d34a15bc5936aacd0855df5a5b834e"],
	"sound/animal/pig.wav":
		["res://assets/_restricted_upstream/included_fanpak0/sound/animal/pig.wav",
			"99910529a988a3f7cd1b78b8022e5eff70cb2fd238dcc6e922645f2cce89da92"],
	"sound/animal/pig2.wav":
		["res://assets/_restricted_upstream/included_fanpak0/sound/animal/pig2.wav",
			"de959aa6b95c5783a54618414d7474d5a09b58f84c5f52a30633b194b3c7190e"],
	"sound/animal/rattler.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/rattler.wav",
			"037d71fc6fd30e0bd80f7734f6b94d45814769a6c2e5457e8351d97054a0de8f"],
	"sound/animal/whipoorwhil.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/whipoorwhil.wav",
			"6d3882bb676c753d37534be2ea4c990cfd0bef966fe42e9f32dd364482a92256"],
	"sound/animal/wolf7.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/animal/wolf7.wav",
			"a9813e6b2696dd5b8126ade6253bdf2b9e585ed1f4a9235ca107e78a19c6a8f5"],
	"sound/donut/clock1.wav":
		["res://assets/_restricted_upstream/included_fanpak0/sound/donut/clock1.wav",
			"e988eb83d475738268ceb149a3b57976bf9b62d9f967477cf45d60c439e191b2"],
	"sound/donut/clock2.wav":
		["res://assets/_restricted_upstream/included_fanpak0/sound/donut/clock2.wav",
			"7f8954086786a76ef242363f63b2b047ceae072688e450c80d07566ca142a6d4"],
	"sound/donut/cow-moo1.wav":
		["res://assets/_restricted_upstream/included_fanpak0/sound/donut/cow-moo1.wav",
			"382de2457d14d4a7c1e4fd1675bc19c22351306867dea342376b67931790649c"],
	"sound/donut/cow-moo2.wav":
		["res://assets/_restricted_upstream/included_fanpak0/sound/donut/cow-moo2.wav",
			"b4e8150a42a020eed6c16f9309cc7d483c38ecff91f8c710da43e7825e5fe44e"],
	"sound/donut/cow-moo3.wav":
		["res://assets/_restricted_upstream/included_fanpak0/sound/donut/cow-moo3.wav",
			"32178a2f5e7f9a6dabc505a332b56caac8420cc81fddcc2a549ede65ea7f3460"],
	"sound/donut/cow-moo4.wav":
		["res://assets/_restricted_upstream/included_fanpak0/sound/donut/cow-moo4.wav",
			"0d47216422eef9e53e7ff9cf3ae6403a04b8f7414141a69d43edd914672a213f"],
	"sound/donut/cow-moo5.wav":
		["res://assets/_restricted_upstream/included_fanpak0/sound/donut/cow-moo5.wav",
			"33a7fa160e2af8f69df1fd4e51d95f7f2f58664ab8d3f02f806cfce2aa5879af"],
	"sound/donut/footstep.wav":
		["res://assets/_restricted_upstream/included_fanpak0/sound/donut/footstep.wav",
			"53b6f2dd7923a5342434f9f3b4ee04616c6680b3e1d5d28d10f2986656e6e5c6"],
	"sound/donut/gate_squeak.wav":
		["res://assets/_restricted_upstream/included_fanpak0/sound/donut/Gate_Squeak.wav",
			"a702319dfffee479eb97b6e574c314a36b329863dfc1951b8b399f4bc0d766d2"],
	"sound/donut/rats.wav":
		["res://assets/_restricted_upstream/included_fanpak0/sound/donut/rats.wav",
			"14edc47bfa18ac928ad7f34704b9251cc640bd7128fba85d2158a8643a34ba88"],
	"sound/joekari/bird1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/joekari/bird1.wav",
			"8c8cd8a0981733650f2e2812956bf7d7a87d1f56893ab8893fd887b5ed9f6ea8"],
	"sound/joekari/bird2.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/joekari/bird2.wav",
			"e57eefba33d683e80d581627f2ad3d1be53f6ce7e52e12e9c92910db118fed51"],
	"sound/joekari/horse2.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/joekari/horse2.wav",
			"061c84689d09deace844ef6c3cfb57853c2034802cccb67fd00c4e894ff41f2e"],
	"sound/player/male/pain25_1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/player/male/pain25_1.wav",
			"9d6a2a25c672851e84074a6a9bc388239daff223be75a79d92ffc597c4165a82"],
	"sound/wind/wind1.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/wind/wind1.wav",
			"f8e1da1c4908ca60519ee5d2c54945d9c43ab395e25092d73a38f7f7d3984492"],
	"sound/wind/wind_gust_04.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/wind/wind_gust_04.wav",
			"70bba089f1d86da81e7a3a732ac506362a78ce92a722482e545d1c8fae4fee7f"],
	"sound/wind/wind_gust_05.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/wind/wind_gust_05.wav",
			"80392dbc0ead03944b1d9048da6e204c98c640ffba85ad6b05d8fe1f13756c03"],
	"sound/wind/wind_gust_06.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/wind/wind_gust_06.wav",
			"d350b25050428c91e7066b6181c8d77e33346c1ece5b7853d41813dc7d8f9b02"],
	"sound/wind/wind_gust_07.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/wind/wind_gust_07.wav",
			"dca9fc290b97d1fd0141ef5ec01175c79c86a9c659edb05c168ec105da92b2e8"],
	"sound/wind/wind_gust_08.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/wind/wind_gust_08.wav",
			"ab7bc2495de7388acdcd127bc9534be55be583d6d2af3d62a56aec3e5151523c"],
	"sound/wind/wind_loop_01.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/wind/wind_loop_01.wav",
			"113c6608c1b86393a5e6766ce4bf4f0aaf091f25d0352e96dbd7da4d29282a9c"],
	"sound/wind/wind_loop_05.wav":
		["res://assets/_restricted_upstream/sg_pak0/sound/wind/wind_loop_05.wav",
			"82efd47d9d29a0266f78c30c0b56b25df47019b1a659feec37a8f0eb4e0e4f73"],
}


## The `{path: sha256}` map `private_sound_bank.load_sources` takes. Unknown names are
## skipped; `missing_for` names them.
static func sources_for(noises: PackedStringArray) -> Dictionary:
	var sources := {}
	for noise: String in noises:
		if SOUNDS.has(noise):
			var row: Array = SOUNDS[noise]
			sources[str(row[0])] = str(row[1])
	return sources


static func path_for(noise: String) -> String:
	return str((SOUNDS[noise] as Array)[0]) if SOUNDS.has(noise) else ""


static func missing_for(noises: PackedStringArray) -> PackedStringArray:
	var absent := PackedStringArray()
	for noise: String in noises:
		if not SOUNDS.has(noise):
			absent.append(noise)
	return absent
