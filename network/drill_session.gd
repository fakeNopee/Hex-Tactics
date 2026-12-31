extends RefCounted

## Host authority and filtered seat views share the same admission boundary.
const Host := preload("res://simulation/drill_host.gd")
const View := preload("res://network/drill_view.gd")
const Link := preload("res://network/drill_link.gd")
const PORT := Link.LOCAL_PORT
const Codec := preload("res://network/drill_codec.gd")
const FogCodec := preload("res://network/fog_codec.gd")
const FogView := preload("res://network/fog_view.gd")
const PROTOCOL := 19
const FOG_PROTOCOL := 20
const Plan := View.Plan
const Clock := preload("res://simulation/deployment_clock.gd")
const DRAFT := 13
const ACK := 14
const STATUS := 15
const LOCK := 16
signal deployment_changed
var plan: Plan
var deployment_seconds := -1
var editing: bool:
	get: return not _in_flight.is_empty()
var _in_flight: Array = []
var _red_plan: Plan
var _clock: Clock
var _sequence := 0
var _last_status := []
var _locked_armies := false
const Deck := Codec.Reserves.Deck
signal lobby_changed
const RULES := Host.Battle.COMBAT_REVISION
signal updated
signal rejected(reason: String)
signal stopped(reason: String)

var seat: int
var view: View
var fog: bool:
	get: return view is FogView
var protocol: int:
	get: return FOG_PROTOCOL if fog else PROTOCOL
var selecting := false
var locked := false
var other_ready := false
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
var _guest_revision := -1

func _init(player: int,with_fog: bool = false,crossings: bool = false) -> void:
	seat = player
	_link.crossings = crossings
	var fixture := Host.settings(with_fog,crossings)
	view = FogView.new(seat,fixture) if with_fog else View.new(seat,fixture)
	_link.admitted.connect(_admitted)
	_link.received.connect(_on_data)
	_link.stopped.connect(_stop)

func start(code: String, port: int = PORT, secure: bool = false) -> void:
	_link.start(seat==0,code,secure,port,protocol,RULES)

func start_online(value: String) -> void:
	_link.start(seat==0,value,true,Link.Route.PORT,protocol,RULES,Link.Route.new())

func seconds_left() -> int:
	return maxi(0,ceili((_link._deadline-Time.get_ticks_msec())/1000.0))

func close() -> void:
	plan = null
	_red_plan = null
	_clock = null
	_in_flight.clear()
	selecting = false
	locked = false
	other_ready = false
	live = false
	pending = 0
	view.pending_order.clear()
	_deadline = 0
	_link.close()
	_authority = null

func _stop(reason: String) -> void:
	if failure.is_empty():
		failure = reason
		close()
		stopped.emit(reason)

func _admitted() -> void:
	if _link.crossings:
		selecting = true
		if _send_lobby(0):
			lobby_changed.emit()
		return
	_authority = Host.new(fog)
	_publish()

## 0 opens the selector. Each seat sends 1 to lock. The guest sends
## its cards to the authority only after BOTH seats have locked.
func _send_lobby(value: int) -> bool:
	return _link.send(Codec._pack([Codec.LOBBY,value]))

func lock_deck(cards: Array) -> void:
	if not selecting or locked or not Deck.error(view.config.roster,cards).is_empty():
		return
	view.reserves.decks[seat] = cards.duplicate()
	locked = true
	if _send_lobby(1):
		_ready_changed()

func _ready_changed() -> void:
	if locked and other_ready:
		_deadline = Time.get_ticks_msec()+Link.TIMEOUT_MS
		if seat==1 and not _send_lobby(Codec.pack_cards(view.reserves.decks[seat])):
			return
	lobby_changed.emit()

func _receive_lobby(value: int) -> void:
	if seat==1 and not selecting and value==0:
		selecting = true
		lobby_changed.emit()
	elif selecting and not other_ready and value==1:
		other_ready = true
		_ready_changed()
	elif selecting and seat==0 and locked and other_ready:
		var cards := Codec.unpack_cards(value)
		if Deck.error(view.config.roster,cards).is_empty():
			_start_deployment(cards)
		else:
			_stop("Invalid deck")
	else:
		_stop("Unexpected deck message")

func _now() -> int:
	return Time.get_ticks_msec()

func _coin() -> int:
	return randi_range(0,1)

func _send_setup(words: Array) -> bool:
	return _link.send(Codec._pack(words))

func _start_deployment(red_cards: Array) -> void:
	plan = Plan.new(view.config,0,view.reserves.decks[0])
	_red_plan = Plan.new(view.config,1,red_cards)
	if plan.setup_error!="" or _red_plan.setup_error!="":
		_stop("Deployment unavailable")
		return
	selecting = false
	_deadline = 0
	_clock = Clock.new(_now())
	_status()

## Only the authority advances the shared clock. With neither ready no
## countdown is published. Edits by Blue never generate a status packet.
func _status() -> void:
	if _clock.locked():
		_lock_armies()
		return
	var status := [_clock.mask,_clock.seconds()]
	if status==_last_status:
		return
	_last_status = status
	other_ready = _red_plan.ready
	deployment_seconds = _clock.seconds()
	if _send_setup([STATUS,_sequence,_clock.mask,deployment_seconds]):
		deployment_changed.emit()

func _tick() -> void:
	if _clock:
		_clock.advance(_now())
		_status()

func _lock_armies() -> void:
	var mask := _clock.mask
	if not plan.expire() or not _red_plan.expire():
		_stop("Cannot complete deployment")
		return
	var first := _coin()
	var decks := [plan.reserves.decks[0],_red_plan.reserves.decks[1]]
	var armies := [plan.formation,_red_plan.formation]
	_clock = null
	_locked_armies = true
	view.first_side = first
	view.opening = plan
	_authority = Host.new(fog,true,decks,armies,first)
	_red_plan = null
	if _send_setup([LOCK,_sequence,mask,first]):
		_publish()

## All setup actions, including readiness, use one reliable ordered stream.
## The guest applies an edit only when the host acknowledges that sequence.
func deploy(kind: int,id: int = -1,p: Vector2i = Plan.NONE) -> String:
	_tick()
	if not plan or _locked_armies or editing:
		return "Waiting for host"
	var error := plan.edit(kind,id,p,seat==0)
	if error!="":
		return error
	if seat==1:
		_in_flight = [kind,id,p]
		_deadline = _now()+Link.TIMEOUT_MS
		_send_setup([DRAFT,_sequence+1,kind,id,p.x,p.y])
	elif kind in [Plan.Edit.READY,Plan.Edit.UNREADY]:
		_clock.set_ready(0,plan.ready)
		_status()
	else:
		deployment_changed.emit()
	return ""

func _from_guest(data: PackedByteArray) -> bool:
	if not _clock or data.size()!=24 or data.decode_s32(0)!=DRAFT or data.decode_s32(4)!=_sequence+1:
		return false
	var kind := data.decode_s32(8)
	var p := Vector2i(data.decode_s32(16),data.decode_s32(20))
	var accepted := _red_plan.edit(kind,data.decode_s32(12),p)==""
	_sequence += 1
	if _send_setup([ACK,_sequence,int(accepted)]) and accepted and kind in [Plan.Edit.READY,Plan.Edit.UNREADY]:
		_clock.set_ready(1,_red_plan.ready)
		_status()
	return true

func _from_host(data: PackedByteArray) -> bool:
	if _locked_armies or data.size()<12:
		return false
	var tag := data.decode_s32(0)
	var seq := data.decode_s32(4)
	var value := data.decode_s32(8)
	if tag==ACK:
		if not plan or data.size()!=12 or not editing or seq!=_sequence+1 or value not in [0,1]:
			return false
		if value==1 and plan.edit(_in_flight[0],_in_flight[1],_in_flight[2])!="":
			return false
		_sequence = seq
		_in_flight.clear()
		_deadline = 0
		deployment_changed.emit()
		if value==0:
			rejected.emit("Deployment order rejected")
		return true
	if data.size()!=16 or seq!=_sequence:
		return false
	var extra := data.decode_s32(12)
	if not plan:
		if tag!=STATUS or value!=0 or extra!=-1 or not selecting or not locked or not other_ready:
			return false
		plan = Plan.new(view.config,1,view.reserves.decks[1])
		if plan.setup_error!="":
			return false
		selecting = false
		_deadline = 0
	if bool(value&2)!=plan.ready:
		return false
	if tag==STATUS and value in [0,1,2]:
		if (value==0 and extra!=-1) or (value!=0 and (extra<1 or extra>90)):
			return false
		other_ready = bool(value&1)
		deployment_seconds = extra
		deployment_changed.emit()
		return true
	if tag!=LOCK or value not in [1,2,3] or extra not in [0,1]:
		return false
	# All accepted edits precede this lock. A crossing request which did
	# not make the deadline has no ACK and cannot affect the final board.
	if value!=3 and not plan.expire():
		return false
	_in_flight.clear()
	_locked_armies = true
	view.first_side = extra
	view.opening = plan
	_deadline = _now()+Link.TIMEOUT_MS
	return true

func _send(packet: Dictionary) -> bool:
	var data := FogCodec.encode(packet) if fog else Codec.encode(packet)
	if data.is_empty():
		_stop("Cannot encode packet")
		return false
	# Send the final result before the host's Leave button becomes available.
	return _link.send(data,packet.get("winner",-1)>=0)

func poll() -> void:
	_tick()
	if _deadline != 0 and Time.get_ticks_msec() >= _deadline:
		_stop("Request timed out")
		return
	_link.poll()

func _on_data(data: PackedByteArray) -> void:
	if view.winner>=0:
		return
	if _link.crossings:
		var was_deploying := _clock!=null
		_tick()
		if not failure.is_empty() or (was_deploying and _locked_armies):
			return
		if seat==0 and _locked_armies and data.size()==24 and data.decode_s32(0)==DRAFT:
			return # Crossed the host deadline on the reliable channel.
		if not live and not _locked_armies:
			if not plan and data.size()==8 and data.decode_s32(0)==Codec.LOBBY:
				_receive_lobby(data.decode_s32(4))
			elif not (_from_guest(data) if seat==0 else _from_host(data)):
				_stop("Invalid deployment message")
			return
	var packet := FogCodec.decode(data,seat==0,view.config.roster) if fog else Codec.decode(data,seat==0,view.config.roster)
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
		view.pending_order.clear()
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
	plan = null
	selecting = false
	live = true
	pending = 0
	_deadline = 0
	updated.emit()

func _publish() -> void:
	# Only publish changes to this recipient's view.
	var red := _authority.view_for(1,maxi(0,_guest_revision))
	if red.revision!=_guest_revision:
		if not _send(red):
			return
		_guest_revision = red.revision
	var blue := _authority.view_for(0,maxi(0,view.revision))
	if blue.revision!=view.revision:
		_accept(blue)

func _resolve(player: int, request: Dictionary) -> void:
	var error := _authority.submit(player,request)
	if error.is_empty():
		_publish()
	elif player == 0:
		pending = 0
		view.pending_order.clear()
		rejected.emit(error)
	elif request.get("request_id") is int:
		_send({"error":error,"request_id":request.request_id,"revision":_guest_revision})
	else:
		_stop("Invalid request")

func submit(intent: Dictionary) -> void:
	if not live or pending != 0 or view.team != seat or view.winner>=0:
		return
	var request := intent.duplicate()
	pending = view.last_request+1
	request.request_id = pending
	request.revision = view.revision
	view.pending_order = intent.duplicate(true)
	if seat == 0:
		_resolve(0,request)
	else:
		_deadline = Time.get_ticks_msec()+Link.TIMEOUT_MS
		_send(request)
