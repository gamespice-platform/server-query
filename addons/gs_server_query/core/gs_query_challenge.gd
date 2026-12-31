class_name GSQueryChallenge
extends GSSimQueryChallenge

## Address-bound challenge cookies, stored nowhere.
## Stops the listener being a DDoS amplifier: a forger never sees the cookie, so a forged request gets 26 bytes.
## The cookie is [code]HMAC(secret, address|port|time-bucket)[/code], so nothing is stored; a restart voids all.

const SECRET_BYTES := 32

## Seconds a cookie stays valid for.
## The previous bucket is accepted too (real window is one to two TTLs), or a cookie issued just before a boundary fails.
var ttl_sec: float = 30.0

var _secret: PackedByteArray = PackedByteArray()


func _init(p_ttl_sec: float = 30.0) -> void:
	ttl_sec = maxf(1.0, p_ttl_sec)
	_secret = GSHash.random_bytes(SECRET_BYTES)


## Throws away every outstanding cookie.
func rotate_secret() -> void:
	_secret = GSHash.random_bytes(SECRET_BYTES)


func describe() -> Dictionary:
	return {
		"ttl_sec": ttl_sec,
		"window_sec": ttl_sec * 2.0,
		"stateful": false,
	}
