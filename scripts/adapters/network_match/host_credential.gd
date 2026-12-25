# SPDX-License-Identifier: GPL-2.0-or-later
## The host and server share a launch secret. Answer each fresh connection nonce with
## its keyed digest so a captured reply cannot authenticate another connection.
extends RefCounted

## Not a command-line word: any process on the machine can list those.
const ENVIRONMENT: String = "SG_HOST_SECRET"
const SECRET_BYTES: int = 32
const NONCE_BYTES: int = 32
const PROOF_BYTES: int = 32
const PROOF_CONTEXT: String = "smoking-host-proof-1:"


static func mint() -> PackedByteArray:
	return Crypto.new().generate_random_bytes(SECRET_BYTES)


static func nonce() -> PackedByteArray:
	return Crypto.new().generate_random_bytes(NONCE_BYTES)


## The caller unsets it as soon as the child exists, or every later child would inherit it.
static func put_in_environment(secret: PackedByteArray) -> void:
	OS.set_environment(ENVIRONMENT, secret.hex_encode())


static func clear_environment() -> void:
	OS.unset_environment(ENVIRONMENT)


## Empty unless it holds exactly one secret. It is gone from the environment afterwards.
static func take_from_environment() -> PackedByteArray:
	var text: String = OS.get_environment(ENVIRONMENT)
	clear_environment()
	if text.length() != SECRET_BYTES * 2 or not text.is_valid_hex_number():
		return PackedByteArray()
	return text.hex_decode()


## Empty when either input is not of the full size.
static func proof(secret: PackedByteArray, challenge: PackedByteArray) -> PackedByteArray:
	if secret.size() != SECRET_BYTES or challenge.size() != NONCE_BYTES:
		return PackedByteArray()
	var message: PackedByteArray = PROOF_CONTEXT.to_utf8_buffer()
	message.append_array(challenge)
	return Crypto.new().hmac_digest(HashingContext.HASH_SHA256, secret, message)


static func accepts(secret: PackedByteArray, challenge: PackedByteArray, answer: PackedByteArray) -> bool:
	var wanted: PackedByteArray = proof(secret, challenge)
	if wanted.size() != PROOF_BYTES or answer.size() != PROOF_BYTES:
		return false
	return Crypto.new().constant_time_compare(wanted, answer)
