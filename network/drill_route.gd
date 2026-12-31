extends RefCounted

## One opt-in playit route. Both ENet sockets stay on loopback. The outer
## socket carries opaque DTLS datagrams with a public, random routing label.
## The label filters stray traffic. Only DTLS and the seat secret admit Red.
const LOCAL := "127.0.0.1"
const PORT := 38473
const PREFIX := "HTO1"
const MAX_TEXT := 2600
const LABEL_BYTES := 16
const MAX_DATAGRAM := 2048
const PER_POLL := 32
const PER_SECOND := 128
const BUFFER_BYTES := 65536
const LOOKUP_MS := 8000
const HANDSHAKE_MS := 15000
const SESSION_MS := 60*60*1000

var endpoint := ""
var label := PackedByteArray()
var outside := PacketPeerUDP.new()
var inside := PacketPeerUDP.new()
var _lookup := IP.RESOLVER_INVALID_ID
var _source := 0
var _source_ip := ""
var _window := 0
var _incoming := 0
var _outgoing := 0
var handshake_deadline := 0

## Accept only one playit tunnel name, then a canonical decimal UDP port.
static func valid_endpoint(value: String) -> bool:
	if value.length() > 80:
		return false
	var fields := value.split(":")
	if fields.size() != 2 or not fields[0].ends_with(".tun.ply.gg"):
		return false
	var name := fields[0].trim_suffix(".tun.ply.gg")
	if name.is_empty() or name.length() > 63 or name.begins_with("-") or name.ends_with("-"):
		return false
	for c in name:
		if not "abcdefghijklmnopqrstuvwxyz0123456789-".contains(c):
			return false
	var port := fields[1]
	return port.length() <= 5 and port.is_valid_int() and str(port.to_int()) == port \
		and port.to_int() > 0 and port.to_int() <= 65535

static func preview(value: String) -> String:
	if value.length() > MAX_TEXT:
		return ""
	var fields := value.split("|")
	if fields.size() != 4 or fields[0] != PREFIX or not valid_endpoint(fields[1]):
		return ""
	if fields[2].length() != LABEL_BYTES*2:
		return ""
	for c in fields[2]:
		if not "0123456789abcdef".contains(c):
			return ""
	return fields[1] if fields[3].begins_with("HT2.") else ""

func prepare_host(address: String) -> bool:
	if not valid_endpoint(address):
		return false
	endpoint = address
	label = Crypto.new().generate_random_bytes(LABEL_BYTES)
	return label.size() == LABEL_BYTES

func wrap(ticket: String) -> String:
	return "|".join([PREFIX,endpoint,label.hex_encode(),ticket])

func unwrap(value: String) -> String:
	endpoint = preview(value)
	if endpoint.is_empty():
		return ""
	var fields := value.split("|")
	label = fields[2].hex_decode()
	return fields[3]

## DNS is resolved once per attempt. Never pass a name to the UDP socket.
func resolve() -> bool:
	var name := endpoint.get_slice(":",0)
	IP.clear_cache(name)
	_lookup = IP.resolve_hostname_queue_item(name,IP.TYPE_IPV4)
	return _lookup != IP.RESOLVER_INVALID_ID

static func public_ipv4(ip: String) -> bool:
	if not ip.is_valid_ip_address() or ip.contains(":"):
		return false
	var octets := ip.split_floats(".")
	if octets.size() != 4:
		return false
	var a := int(octets[0])
	var b := int(octets[1])
	var c := int(octets[2])
	if a in [0,10,127] or a >= 224 or (a == 100 and b >= 64 and b <= 127):
		return false
	if (a == 169 and b == 254) or (a == 172 and b >= 16 and b <= 31):
		return false
	if a == 192 and (b == 168 or (b == 0 and c in [0,2]) or (b == 88 and c == 99)):
		return false
	return not ((a == 198 and (b in [18,19] or (b == 51 and c == 100))) or (a == 203 and b == 0 and c == 113))

## ERR_BUSY keeps the render loop responsive while the system resolver works.
func finish_resolve() -> Error:
	var status := IP.get_resolve_item_status(_lookup)
	if status == IP.RESOLVER_STATUS_WAITING:
		return ERR_BUSY
	var ip := IP.get_resolve_item_address(_lookup) if status == IP.RESOLVER_STATUS_DONE else ""
	_clear_lookup()
	if not public_ipv4(ip):
		return ERR_CANT_RESOLVE
	return _connect_socket(ip,endpoint.get_slice(":",1).to_int())

func _clear_lookup() -> void:
	if _lookup != IP.RESOLVER_INVALID_ID:
		IP.erase_resolve_item(_lookup)
		_lookup = IP.RESOLVER_INVALID_ID

func _connect_socket(ip: String, port: int) -> Error:
	if outside.bind(0,"0.0.0.0",BUFFER_BYTES) != OK:
		return ERR_CANT_CREATE
	return outside.connect_to_host(ip,port)

func listen(port: int) -> bool:
	return outside.bind(port,LOCAL,BUFFER_BYTES) == OK

func attach(enet_port: int) -> bool:
	return inside.bind(0,LOCAL,BUFFER_BYTES) == OK and inside.connect_to_host(LOCAL,enet_port) == OK

## playit may distinguish external clients with different 127/8 addresses.
## Lock both parts of the agent's return address after the first label match.
func _accept_source(ip: String, port: int, now: int) -> bool:
	if _source != 0:
		return port == _source and ip == _source_ip
	if not ip.is_valid_ip_address() or not ip.begins_with("127.") or port <= 0:
		return false
	if ip == LOCAL and port == outside.get_local_port():
		return false
	if outside.set_dest_address(ip,port) != OK:
		return false
	_source_ip = ip
	_source = port
	handshake_deadline = now+HANDSHAKE_MS
	return true

func receive(now: int) -> void:
	if now >= _window:
		_window = now+1000
		_incoming = 0
		_outgoing = 0
	for i in range(mini(PER_POLL,outside.get_available_packet_count())):
		var data := outside.get_packet()
		if data.size() <= LABEL_BYTES or data.size() > MAX_DATAGRAM+LABEL_BYTES:
			continue
		if _incoming >= PER_SECOND or data.slice(0,LABEL_BYTES) != label:
			continue
		# The host locks one agent source for this invitation. A guest has
		# already connected its outer socket to the confirmed destination.
		if not outside.is_socket_connected():
			if not _accept_source(outside.get_packet_ip(),outside.get_packet_port(),now):
				continue
		_incoming += 1
		inside.put_packet(data.slice(LABEL_BYTES))

func flush() -> void:
	if not outside.is_socket_connected() and _source == 0:
		return
	for i in range(mini(PER_POLL,inside.get_available_packet_count())):
		var data := inside.get_packet()
		if data.is_empty() or data.size() > MAX_DATAGRAM or _outgoing >= PER_SECOND:
			continue
		_outgoing += 1
		outside.put_packet(label+data)

func close() -> void:
	_clear_lookup()
	outside.close()
	inside.close()
	endpoint = ""
	label.clear()
	handshake_deadline = 0
	_source = 0
	_source_ip = ""
