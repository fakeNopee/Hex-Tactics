extends RefCounted

## One admitted guest. Only the opt-in online route can contact a relay.
const Route := preload("res://network/drill_route.gd")
const Invite := preload("res://network/drill_invite.gd")
const Balance := preload("res://simulation/balance.gd")
const MAPS := preload("res://simulation/match.gd").MAPS
const ADDRESS := "127.0.0.1"
const LOCAL_PORT := 38471
const DTLS_PORT := 38472
const TIMEOUT_MS := 10000
const INVITE_MS := 120000
const Codec := preload("res://network/drill_codec.gd")
const FogCodec := preload("res://network/fog_codec.gd")
const MAX_BYTES := Codec.MAX_BYTES
const PART := 28
const MAX_ATTEMPTS := 8
const MAX_CANDIDATES := 3
const PER_POLL := 32

signal admitted
signal received(data: PackedByteArray)
signal stopped(reason: String)

var invitation := ""
var encrypted := false
var online := false
var _route: Route
var _resolving := false
var receiving_map := false
var _rate_window := 0
var _messages := 0
var _hosting := false
var _net: ENetConnection
var _remote: ENetPacketPeer
var _candidates: Dictionary[ENetPacketPeer, int] = {}
var _hello := PackedByteArray()
var _partial := PackedByteArray()
var _total := 0
var _deadline := 0
var _attempts := 0
# A rematch, accepted restore or shared TEST rebuild starts a new stream.
var match_number := 1
var crossings := false
var test_stream := false
var balance: Balance
var proposal := PackedInt32Array()

## The first application packet is fixed bytes, never a decoded Variant.
## Territory games verify the host's public map pool after admission.
## Ridge Pass keeps the single-fixture handshake.
static func hello(protocol: int, secure: bool, build: String, rules: int, fixture: String, secret: PackedByteArray, endpoint: String = "") -> PackedByteArray:
	var tag := "HT/%d/%d/%s/%d/%s" % [protocol,int(secure),build,rules,fixture]
	if not endpoint.is_empty():
		tag += "/online/"+endpoint
	return tag.sha256_buffer() + secret

func start(hosting: bool, code: String, secure: bool, port: int, protocol: int, rules: int, route: Route = null) -> void:
	_hosting = hosting
	_route = route
	online = route != null
	encrypted = secure
	if online:
		if not secure or (hosting and not route.prepare_host(code)):
			_fail("Invalid online address")
			return
		if not hosting:
			code = route.unwrap(code)
	var ticket := Invite.new()
	if secure:
		var valid := ticket.issue() if hosting else ticket.read_invite(code)
		if not valid:
			_fail("Cannot create invitation" if hosting else "Invalid protected invitation")
			return
	elif code.is_empty() or code.length() > 64:
		_fail("Invalid local code")
		return
	if not balance or balance.fingerprint.is_empty():
		_fail("Invalid local balance settings")
		return
	var fixture := "territory/"+",".join(MAPS.keys()) if crossings else balance.fingerprint
	var build: String = ProjectSettings.get_setting("application/config/version")
	_hello = hello(protocol,secure,build,rules,fixture,ticket.secret if secure else code.to_utf8_buffer(),
		route.endpoint if online else "")
	if not hosting and not crossings:
		_hello.append_array(balance.values.to_byte_array())
		if _hello.size()>MAX_BYTES:
			_fail("Balance settings too large")
			return
	var net := ENetConnection.new()
	var bind_port := port if hosting and not online else 0
	var peers := MAX_CANDIDATES if hosting and not online else 1
	if net.create_host_bound(ADDRESS,bind_port,peers,1) != OK:
		_fail("Cannot open localhost connection")
		return
	_net = net
	if online and not route.attach(net.get_local_port()):
		_fail("Cannot open online connection")
		return
	# ENet must be configured before connect_to_host. Never downgrade on failure.
	if hosting:
		if secure and net.dtls_server_setup(ticket.options) != OK:
			_fail("Cannot start protected host")
			return
		invitation = ticket.text if secure else code
		if online:
			if not route.listen(Route.PORT):
				_fail("Cannot open UDP 38473")
				return
			invitation = route.wrap(ticket.text)
		_deadline = Time.get_ticks_msec()+INVITE_MS
	else:
		if secure and net.dtls_client_setup(Invite.NAME,ticket.options) != OK:
			_fail("Cannot verify host")
			return
		if online:
			_resolving = route.resolve()
			if not _resolving:
				_fail("Cannot look up the tunnel")
				return
			_deadline = Time.get_ticks_msec()+Route.LOOKUP_MS
		else:
			_connect_guest(port)

func _connect_guest(port: int) -> void:
	_remote = _net.connect_to_host(ADDRESS,port,1)
	if not _remote:
		_fail("Cannot connect to host")
		return
	_deadline = Time.get_ticks_msec()+(Route.HANDSHAKE_MS if online else TIMEOUT_MS)

func close() -> void:
	receiving_map = false
	_partial = PackedByteArray()
	_total = 0
	_deadline = 0
	_resolving = false
	invitation = ""
	_hello.clear()
	_candidates.clear()
	proposal.clear()
	if _remote and _remote.is_active():
		_remote.peer_disconnect_now()
		if _route:
			_route.flush()
	_remote = null
	if _net:
		_net.destroy()
		_net = null
	if _route:
		_route.close()
		_route = null

func _fail(reason: String) -> void:
	close()
	stopped.emit(reason)

## Read existing ENet estimates only. Never return peer identity or an endpoint.
func estimates() -> Dictionary:
	if not _remote or not _remote.is_active() or _remote.get_state()!=ENetPacketPeer.STATE_CONNECTED:
		return {}
	return {"rtt_ms":_remote.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME),
		"loss":_remote.get_statistic(ENetPacketPeer.PEER_PACKET_LOSS)/ENetPacketPeer.PACKET_LOSS_SCALE}

## Keep the invitation outside the match stream. Every later message,
## including lobby and deployment, carries a four-byte match number.
func send(data: PackedByteArray,immediate: bool = false) -> bool:
	if data.size()+4<=MAX_BYTES:
		return _transmit(Codec._pack([match_number])+data,immediate)
	# Only an already-filtered result can use the multi-packet envelope.
	if not _hosting or data.size()>Codec.MAX_RESULT or data.decode_s32(0) not in [Codec.SNAPSHOT,FogCodec.SNAPSHOT]:
		_fail("Invalid result size")
		return false
	for offset in range(0,data.size(),Codec.CHUNK):
		var header := Codec._pack([match_number,PART,data.size(),offset])
		var end := mini(data.size(),offset+Codec.CHUNK)
		if not _transmit(header+data.slice(offset,end),immediate and end==data.size()):
			return false
	return true

func _transmit(data: PackedByteArray,immediate: bool = false) -> bool:
	if _remote and _remote.get_state() == ENetPacketPeer.STATE_CONNECTED and data.size() <= MAX_BYTES:
		if _remote.send(0,data,ENetPacketPeer.FLAG_RELIABLE) == OK:
			if immediate:
				_net.flush()
				if _route:
					_route.flush()
			return true
	_fail("Connection lost")
	return false

func _dismiss(peer: ENetPacketPeer) -> void:
	_candidates.erase(peer)
	if peer.is_active():
		peer.peer_disconnect()

func _reject(peer: ENetPacketPeer) -> void:
	_dismiss(peer)
	_attempts += 1
	if online:
		_fail("Join failed. Host a new invitation.")
	elif _attempts >= MAX_ATTEMPTS:
		_fail("Too many failed attempts")

func _connected(peer: ENetPacketPeer) -> void:
	if online and peer.get_remote_port() != _route.inside.get_local_port():
		_dismiss(peer)
		return
	peer.set_timeout(8,2000,TIMEOUT_MS)
	if _hosting:
		if _remote:
			_dismiss(peer)
		else:
			_candidates[peer] = Time.get_ticks_msec()+TIMEOUT_MS
	elif peer == _remote:
		# DTLS has validated the invited host before this event can fire.
		_transmit(_hello)
		_hello.clear()

func _packet(peer: ENetPacketPeer, channel: int) -> void:
	var data := peer.get_packet()
	if _hosting and peer != _remote:
		if not _candidates.has(peer):
			_dismiss(peer)
			return
		var size := _hello.size()
		if channel!=0 or data.size()>MAX_BYTES or data.size()!=size+(0 if crossings else 4*balance.values.size()) \
				or not Crypto.new().constant_time_compare(_hello,data.slice(0,size)):
			_reject(peer)
			return
		var candidate := data.slice(size).to_int32_array()
		if not crossings and not balance.valid(candidate):
			_reject(peer)
			return
		proposal = candidate
		_remote = peer
		_candidates.erase(peer)
		for other: ENetPacketPeer in _candidates.keys():
			_dismiss(other)
		if encrypted:
			_net.refuse_new_connections(true)
		_deadline = 0
		if online:
			_route.handshake_deadline = 0
		_hello.clear()
		invitation = ""
		admitted.emit()
		return
	if peer != _remote or channel != 0 or data.is_empty() or data.size() > MAX_BYTES:
		_fail("Invalid packet")
		return
	if online:
		var now := Time.get_ticks_msec()
		if now >= _rate_window:
			_rate_window = now+1000
			_messages = 0
		# Count a validated, ordered multipart test result once. Guest
		# commands and all ordinary matches retain the normal message rate.
		# Guest only, between explicit consent and the final strictly ordered
		# map block. Bad offsets, excess bytes or repeated offers end setup.
		var block := not _hosting and receiving_map and data.size()>=16 and data.decode_s32(4)==44 \
			and data.decode_u32(0)==match_number
		if not block and (_hosting or not test_stream or data.size()<16 or data.decode_s32(4) not in [41,42] or data.decode_s32(12)==0):
			_messages += 1
		if _messages > 24:
			_fail("Too many messages")
			return
	_deliver(data)

func _deliver(data: PackedByteArray) -> void:
	if data.size()<8 or data.size()>MAX_BYTES:
		_fail("Invalid packet")
		return
	var number := data.decode_u32(0)
	if number==0 or number>match_number:
		_fail("Unexpected match number")
		return
	if number<match_number:
		return
	if data.decode_s32(4)==PART:
		if not _append_part(data):
			_fail("Invalid result part")
		return
	if _total!=0:
		_fail("Incomplete result")
		return
	_deadline = 0
	received.emit(data.slice(4))

## ENet orders every message on one reliable channel. Never expose a
## partial revision or accept a second message inside the first one.
func _append_part(data: PackedByteArray) -> bool:
	if _hosting or data.size()<=16:
		return false
	var total := data.decode_s32(8)
	var offset := data.decode_s32(12)
	if total<=MAX_BYTES-4 or total>Codec.MAX_RESULT or offset!=_partial.size() \
			or data.size()!=16+mini(Codec.CHUNK,total-offset):
		return false
	if offset==0:
		if data.decode_s32(16) not in [Codec.SNAPSHOT,FogCodec.SNAPSHOT]:
			return false
		_total = total
		_deadline = Time.get_ticks_msec()+TIMEOUT_MS
	elif total!=_total:
		return false
	_partial.append_array(data.slice(16))
	if _partial.size()==total:
		var result := _partial
		_partial = PackedByteArray()
		_total = 0
		_deadline = 0
		received.emit(result)
	return true

func poll(now: int = Time.get_ticks_msec()) -> void:
	if not _net:
		return
	if _deadline != 0 and now >= _deadline:
		_fail("Invitation expired" if _hosting else "Connection timed out")
		return
	if _resolving:
		var status := _route.finish_resolve()
		if status == ERR_BUSY:
			return
		if status != OK:
			_fail("Cannot reach the playit address")
			return
		_resolving = false
		_connect_guest(_route.inside.get_local_port())
		if not _net:
			return
	if online:
		if _route.handshake_deadline and now >= _route.handshake_deadline:
			_fail("Join timed out. Host a new invitation.")
			return
		_route.receive(now)
	for peer: ENetPacketPeer in _candidates.keys():
		if now >= _candidates[peer]:
			_reject(peer)
			if not _net:
				return
	for i in range(PER_POLL):
		var event := _net.service(0)
		var peer: ENetPacketPeer = event[1]
		match event[0]:
			ENetConnection.EVENT_NONE:
				break
			ENetConnection.EVENT_CONNECT:
				_connected(peer)
			ENetConnection.EVENT_RECEIVE:
				_packet(peer,event[3])
			ENetConnection.EVENT_DISCONNECT:
				if peer == _remote:
					_fail("Could not join. Check invitation and build." if _deadline else "Connection lost")
				else:
					_candidates.erase(peer)
			_:
				_fail("Connection failed")
		if not _net:
			return
	if online:
		_route.flush()
