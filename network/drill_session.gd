extends RefCounted

## Host authority and filtered seat views share the same admission boundary.
const Host := preload("res://simulation/drill_host.gd")
const View := preload("res://network/drill_view.gd")
const Link := preload("res://network/drill_link.gd")
const PORT := Link.LOCAL_PORT
const Codec := preload("res://network/drill_codec.gd")
const PROTOCOL := 3
signal updated
signal rejected(reason: String)
signal stopped(reason: String)

var seat: int
var view: View
var live := false
var pending := 0
var invitation: String:
	get: return _link.invitation
var online: bool:
	get: return _link.online
var encrypted: bool:
	get: return _link.encrypted
var failure := ""
var _authority: Host
var _link := Link.new()
var _deadline := 0

func _init(player: int) -> void:
	seat = player
	view = View.new(seat)
	_link.admitted.connect(_admitted)
	_link.received.connect(_on_data)
	_link.stopped.connect(_stop)

func start(code: String, port: int = PORT, secure: bool = false) -> void:
	_link.start(seat==0,code,secure,port,PROTOCOL,View.RULES_REVISION)

func start_online(value: String) -> void:
	_link.start(seat==0,value,true,Link.Route.PORT,PROTOCOL,View.RULES_REVISION,Link.Route.new())

func seconds_left() -> int:
	return maxi(0,ceili((_link._deadline-Time.get_ticks_msec())/1000.0))

func close() -> void:
	live = false
	pending = 0
	_deadline = 0
	_link.close()
	_authority = null

func _stop(reason: String) -> void:
	if failure.is_empty():
		failure = reason
		close()
		stopped.emit(reason)

func _admitted() -> void:
	_authority = Host.new()
	_publish(0)

func _send(packet: Dictionary) -> bool:
	var data := Codec.encode(packet)
	if data.is_empty():
		_stop("Cannot encode packet")
		return false
	return _link.send(data)

func poll() -> void:
	if _deadline != 0 and Time.get_ticks_msec() >= _deadline:
		_stop("Request timed out")
		return
	_link.poll()

func _on_data(data: PackedByteArray) -> void:
	var packet := Codec.decode(data,seat == 0,view.config.roster)
	if packet.is_empty():
		_stop("Invalid packet")
		return
	if seat == 0:
		_resolve(1,packet)
	elif packet.has("error"):
		if pending == 0 or packet.request_id != pending or packet.revision != view.revision:
			_stop("Unexpected rejection")
			return
		pending = 0
		_deadline = 0
		rejected.emit(packet.error)
	elif live and view.team == seat and pending == 0:
		_stop("Unexpected result")
	else:
		_accept(packet)

func _accept(snapshot: Dictionary) -> void:
	var expected := pending if pending != 0 else view.last_request
	if not view.apply_snapshot(snapshot,expected):
		_stop("Snapshot mismatch")
		return
	live = true
	pending = 0
	_deadline = 0
	updated.emit()

func _publish(previous: int) -> void:
	if _send(_authority.view_for(1,previous)):
		_accept(_authority.view_for(0,previous))

func _resolve(player: int, request: Dictionary) -> void:
	var error := _authority.submit(player,request)
	if error.is_empty():
		_publish(view.revision)
	elif player == 0:
		pending = 0
		rejected.emit(error)
	elif request.get("request_id") is int:
		_send({"error":error,"request_id":request.request_id,"revision":view.revision})
	else:
		_stop("Invalid request")

func submit(intent: Dictionary) -> void:
	if not live or pending != 0 or view.team != seat:
		return
	var request := intent.duplicate()
	pending = view.last_request+1
	request.request_id = pending
	request.revision = view.revision
	if seat == 0:
		_resolve(0,request)
	else:
		_deadline = Time.get_ticks_msec()+Link.TIMEOUT_MS
		_send(request)
