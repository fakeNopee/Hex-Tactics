extends RefCounted

## A new identity for one protected drill. Never serialize the private key.
const NAME := "hex-tactics.invalid"
const PREFIX := "HT2"
const SECRET_BYTES := 32
const MAX_TEXT := 2400

var options: TLSOptions
var text := ""
var secret := PackedByteArray()

static func _date(unix: int) -> String:
	var stamp := Time.get_datetime_string_from_unix_time(unix)
	return stamp.replace("-","").replace("T","").replace(":","")

func issue() -> bool:
	var crypto := Crypto.new()
	var key := crypto.generate_rsa(2048)
	if not key:
		return false
	var now := int(Time.get_unix_time_from_system())
	var cert := crypto.generate_self_signed_certificate(key, "CN="+NAME+",O=Hex Tactics,C=XX",
		_date(now-86400),_date(now+86400))
	if not cert:
		return false
	secret = crypto.generate_random_bytes(SECRET_BYTES)
	if secret.size() != SECRET_BYTES:
		return false
	options = TLSOptions.server(key,cert)
	var public_cert := Marshalls.raw_to_base64(cert.save_to_string().to_ascii_buffer())
	text = PREFIX+"."+public_cert+"."+secret.hex_encode()
	return options != null and text.length() <= MAX_TEXT

## Only accept a single canonical certificate. The invitation supplies trust,
## so the player must receive it through a trusted, private channel.
func read_invite(value: String) -> bool:
	if value.length() > MAX_TEXT:
		return false
	var parts := value.split(".")
	if parts.size() != 3 or parts[0] != PREFIX or parts[1].is_empty():
		return false
	if parts[2].length() != SECRET_BYTES*2 or parts[2][0] in ["+","-"] or not parts[2].is_valid_hex_number(false):
		return false
	var pem := Marshalls.base64_to_raw(parts[1])
	if pem.is_empty() or Marshalls.raw_to_base64(pem) != parts[1]:
		return false
	var encoded := pem.get_string_from_ascii()
	if not encoded.begins_with("-----BEGIN CERTIFICATE-----") or encoded.count("-----BEGIN") != 1:
		return false
	var cert := X509Certificate.new()
	if cert.load_from_string(encoded) != OK or cert.save_to_string() != encoded:
		return false
	options = TLSOptions.client(cert)
	secret = parts[2].hex_decode()
	return options != null and secret.size() == SECRET_BYTES
