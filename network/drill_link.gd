extends RefCounted

## One admitted guest. Only the opt-in online route can contact a relay.
const Route := preload("res://network/drill_route.gd")
const Invite := preload("res://network/drill_invite.gd")
const Rules := preload("res://simulation/match.gd")
const ADDRESS := "127.0.0.1"
const LOCAL_PORT := 38471
const DTLS_PORT := 38472
const TIMEOUT_MS := 10000
const INVITE_MS := 120000
const MAX_BYTES := preload("res://network/drill_codec.gd").MAX_BYTES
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
var _expires := 0
var _rate_window := 0
var _messages := 0
var _hosting := false
var _net: ENetConnection
var _remote: ENetPacketPeer
var _candidates: Dictionary[ENetPacketPeer, int] = {}
var _hello := PackedByteArray()
var _deadline := 0
var _attempts := 0
var crossings := false

## The first application packet is fixed bytes, never a decoded Variant.
## The protocol, mode, build, rules and fixture must agree before admission.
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
	var fixture := FileAccess.get_sha256(Rules.BASE_DATA)
	var layout := FileAccess.get_sha256(Rules.CROSSINGS_DATA) if crossings else "ridge"
	if fixture.is_empty() or layout.is_empty():
		_fail("Missing drill data")
		return
	fixture += "/"+layout
	var build: String = ProjectSettings.get_setting("application/config/version")
	_hello = hello(protocol,secure,build,rules,fixture,ticket.secret if secure else code.to_utf8_buffer(),
		route.endpoint if online else "")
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
	_deadline = 0
	_expires = 0
	_resolving = false
	invitation = ""
	_hello.clear()
	_candidates.clear()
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

func send(data: PackedByteArray,immediate: bool = false) -> bool:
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
		send(_hello)
		_hello.clear()

func _packet(peer: ENetPacketPeer, channel: int) -> void:
	var data := peer.get_packet()
	if _hosting and peer != _remote:
		if not _candidates.has(peer):
			_dismiss(peer)
			return
		if channel != 0 or data.size() != _hello.size() or not Crypto.new().constant_time_compare(_hello,data):
			_reject(peer)
			return
		_remote = peer
		_candidates.erase(peer)
		for other: ENetPacketPeer in _candidates.keys():
			_dismiss(other)
		if encrypted:
			_net.refuse_new_connections(true)
		_deadline = 0
		if online:
			_route.handshake_deadline = 0
			_expires = Time.get_ticks_msec()+Route.SESSION_MS
		_hello.clear()
		invitation = ""
		admitted.emit()
		return
	if peer != _remote or channel != 0 or data.is_empty() or data.size() > MAX_BYTES:
		_fail("Invalid packet")
		return
	if online:
		var now := Time.get_ticks_msec()
		if _expires == 0:
			_expires = now+Route.SESSION_MS
		if now >= _rate_window:
			_rate_window = now+1000
			_messages = 0
		_messages += 1
		if _messages > 24:
			_fail("Too many messages")
			return
	_deadline = 0
	received.emit(data)

func poll() -> void:
	if not _net:
		return
	var now := Time.get_ticks_msec()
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
		if _expires and now >= _expires:
			_fail("One-hour playtest finished")
			return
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
