extends RefCounted

## Host authority and filtered seat views share the same admission boundary.
const Host := preload("res://simulation/drill_host.gd")
const View := preload("res://network/drill_view.gd")
const Link := preload("res://network/drill_link.gd")
const PORT := Link.LOCAL_PORT
const Codec := preload("res://network/drill_codec.gd")
const FogCodec := preload("res://network/fog_codec.gd")
const FogView := preload("res://network/fog_view.gd")
const PROTOCOL := 35
const FOG_PROTOCOL := 36
const Plan := View.Plan
const Clock := preload("res://simulation/deployment_clock.gd")
const DRAFT := 13
const ACK := 14
const STATUS := 15
const LOCK := 16
const OFFER := 17
const CHOICE := 18
const CONSENT := 19
const REMATCH := 20
const NEXT_MATCH := 21
const DRAW_VOTE := 25
const DRAW_STATE := 26
const FINISH := 27
const MatchClock := preload("res://simulation/match_clock.gd")
const End := Host.MatchState.End
const Vote := MatchClock.Vote
var timer: MatchClock
var pending_vote := -1
signal draw_changed
signal rematch_changed
signal rematch_started
var match_number: int:
	get: return _link.match_number
var rematch_ready := false
var opponent_rematch := false
enum Review { NONE, HOST, GUEST, CONFIRM, WAIT }
var review := Review.NONE
var differences: Array[Array] = []
var _selected: Dictionary
var _choice := PackedInt32Array()
signal balance_changed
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

func _init(player: int,with_fog: bool = false,crossings: bool = false,settings: Dictionary = {}) -> void:
	seat = player
	_link.crossings = crossings
	var fixture := settings if not settings.is_empty() else Host.settings(with_fog,crossings)
	_link.balance = Link.Balance.new(fixture)
	_selected = _link.balance.fixture
	_set_view(with_fog)
	_link.admitted.connect(_admitted)
	_link.received.connect(_on_data)
	_link.stopped.connect(_stop)

func _set_view(with_fog: bool) -> void:
	view = FogView.new(seat,_selected) if with_fog else View.new(seat,_selected)

func start(code: String, port: int = PORT, secure: bool = false) -> void:
	_link.start(seat==0,code,secure,port,protocol,RULES)

func start_online(value: String) -> void:
	_link.start(seat==0,value,true,Link.Route.PORT,protocol,RULES,Link.Route.new())

func seconds_left() -> int:
	return maxi(0,ceili((_link._deadline-Time.get_ticks_msec())/1000.0))

func estimates() -> Dictionary:
	return _link.estimates() if live else {}

func close() -> void:
	_clear_review()
	_selected = _link.balance.fixture
	_reset_match()
	_link.close()

## Release the old authority and all setup state. Keep the final seat view
## readable on disconnect. A rematch replaces it before publishing setup.
func _reset_match() -> void:
	timer = null
	pending_vote = -1
	_authority = null
	_guest_revision = -1
	_sequence = 0
	_last_status.clear()
	_locked_armies = false
	deployment_seconds = -1
	rematch_ready = false
	opponent_rematch = false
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

func _stop(reason: String) -> void:
	if failure.is_empty():
		failure = reason
		close()
		stopped.emit(reason)

func _admitted() -> void:
	var local := _link.balance
	if not _link.proposal.is_empty() and _link.proposal!=local.values:
		review = Review.HOST
		differences = local.differences(local.values,_link.proposal)
		if _send_values(OFFER,local.values):
			balance_changed.emit()
		return
	_open_game()

func _send_values(tag: int,values: PackedInt32Array) -> bool:
	return _link.send(Codec._pack([tag])+values.to_byte_array())

func _clear_review() -> void:
	review = Review.NONE
	_choice = PackedInt32Array()
	_link.proposal = PackedInt32Array()
	differences.clear()

func choose_balance(use_guest: bool) -> void:
	if review!=Review.HOST:
		return
	_choice = _link.proposal if use_guest else _link.balance.values
	review = Review.WAIT
	if _send_values(CHOICE,_choice):
		balance_changed.emit()

func confirm_balance() -> void:
	if review==Review.CONFIRM and _send_values(CONSENT,_choice):
		_apply_balance()
		_deadline = _now()+Link.TIMEOUT_MS
		balance_changed.emit()

func _apply_balance() -> void:
	_selected = _link.balance.resolve(_choice)
	_set_view(fog)
	_clear_review()

## The host can select only one of the two complete proposals. Echo the
## exact choice on the ordered stream before accepting any lobby message.
func _review_packet(data: PackedByteArray) -> bool:
	var local := _link.balance
	if data.size()!=4+4*local.values.size():
		return false
	var tag := data.decode_s32(0)
	var values := data.slice(4).to_int32_array()
	if tag==OFFER and match_number==1 and seat==1 and review==Review.NONE and not selecting and not plan and not live and _deadline==0:
		if not local.valid(values) or values==local.values:
			return false
		_link.proposal = values
		differences = local.differences(values,local.values)
		review = Review.GUEST
		balance_changed.emit()
		return true
	if tag==CHOICE and review==Review.GUEST:
		if values!=local.values and values!=_link.proposal:
			return false
		_choice = values
		review = Review.CONFIRM
		if values==local.values:
			confirm_balance()
		else:
			balance_changed.emit()
		return true
	if tag==CONSENT and review==Review.WAIT and values==_choice:
		_apply_balance()
		_open_game()
		return true
	return false

func _open_game() -> void:
	_deadline = 0
	if _link.crossings:
		selecting = true
		if _send_lobby(0):
			lobby_changed.emit()
		return
	_authority = Host.new(fog,false,[],[],view.first_side,_selected)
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
		_deadline = 0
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
	return _link.send(Codec._pack(words),words[0]==FINISH)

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
	var first := _coin() if match_number==1 else view.first_side
	var decks := [plan.reserves.decks[0],_red_plan.reserves.decks[1]]
	var armies := [plan.formation,_red_plan.formation]
	_clock = null
	_locked_armies = true
	view.first_side = first
	view.opening = plan
	_authority = Host.new(fog,true,decks,armies,first,_selected)
	_red_plan = null
	timer = MatchClock.new(_selected.terrain.clock,first,fog)
	if _send_setup([LOCK,_sequence,mask,first]):
		_publish()
		_resume_play(true,true)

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
	if match_number>1 and extra!=view.first_side:
		return false
	if value!=3 and not plan.expire():
		return false
	_in_flight.clear()
	_locked_armies = true
	view.first_side = extra
	timer = MatchClock.new(_selected.terrain.clock,extra,fog)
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
	_check_expiry(_now())
	if _deadline != 0 and Time.get_ticks_msec() >= _deadline:
		_stop("Request timed out")
		return
	_link.poll()

func request_rematch() -> void:
	if not live or view.winner<0 or rematch_ready:
		return
	rematch_ready = true
	if _send_setup([REMATCH]):
		_check_rematch()

func _check_rematch() -> void:
	if rematch_ready and opponent_rematch:
		if seat==0:
			# Queue the commitment under the old number. Reliable ordering
			# puts the next opening after it, even with simultaneous votes.
			var first := 1-view.first_side
			if _send_setup([NEXT_MATCH,match_number+1,first]):
				_begin_rematch(first)
			return
		_deadline = _now()+Link.TIMEOUT_MS
	rematch_changed.emit()

func _begin_rematch(first: int) -> void:
	_reset_match()
	_link.match_number += 1
	_set_view(fog)
	view.first_side = first
	rematch_started.emit()
	if _link.crossings:
		# NEXT_MATCH itself opens both selectors. No cards are retained.
		selecting = true
		lobby_changed.emit()
	elif seat==0:
		_open_game()
	else:
		_deadline = _now()+Link.TIMEOUT_MS

func _after_result(data: PackedByteArray) -> void:
	if not live or data.size()<4:
		return
	match data.decode_s32(0):
		REMATCH:
			if data.size()!=4:
				_stop("Invalid rematch request")
			elif not opponent_rematch:
				opponent_rematch = true
				_check_rematch()
		NEXT_MATCH:
			if seat!=1 or not rematch_ready or not opponent_rematch or data.size()!=12 \
					or data.decode_s32(4)!=match_number+1 or data.decode_s32(8)!=1-view.first_side:
				_stop("Unexpected rematch")
				return
			_begin_rematch(data.decode_s32(8))
		# Late gameplay packets cannot change a finished result.

func _on_data(data: PackedByteArray) -> void:
	if view.winner>=0:
		_after_result(data)
		return
	if review!=Review.NONE or (data.size()>=4 and data.decode_s32(0) in [OFFER,CHOICE,CONSENT]):
		if not _review_packet(data):
			_stop("Invalid balance negotiation")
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
	if live and timer and data.size()>=4 and data.decode_s32(0) in [DRAW_VOTE,DRAW_STATE,FINISH]:
		if not _draw_packet(data):
			_stop("Invalid match decision")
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
	if timer and seat==1 and (not snapshot.has("timing") or not timer.valid_change(snapshot.timing,view.revision<0,snapshot.team)):
		_stop("Invalid match clock")
		return
	if not view.apply_snapshot(snapshot,expected):
		_stop("Snapshot mismatch")
		return
	if timer and seat==1:
		timer.sync(snapshot.timing,view.team,_now())
		if view.winner>=0:
			timer.hold(_now())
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
		if timer:
			red.timing = timer.red_words()
		if not _send(red):
			return
		_guest_revision = red.revision
	var blue := _authority.view_for(0,maxi(0,view.revision))
	if blue.revision!=view.revision:
		_accept(blue)

func _resolve(player: int, request: Dictionary) -> void:
	var received := _now()
	if _check_expiry(received):
		return
	var error := _authority.submit(player,request)
	if error.is_empty():
		var changed := _authority.battle().team!=player
		if timer:
			timer.accepted(received,request.kind,_authority.battle().team,_authority.quiet_for(1-player))
		_publish()
		_resume_play(changed,request.kind in ["attack","shell"])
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

## The monotonic deadline is checked on idle frames and at each incoming
## decision. Neither rejection nor a draw request resets the allowance.
func _check_expiry(now: int) -> bool:
	if seat==0 and live and timer and view.winner<0 and timer.expired(now):
		_conclude(End.TIME)
		return true
	return false

func _resume_play(new_turn: bool,check_damage: bool) -> void:
	if not live or not timer or view.winner>=0:
		return
	if check_damage and not _authority.battle().damage_possible():
		_conclude(End.EXHAUSTED)
		return
	var delay := int(estimates().get("rtt_ms",0)) if new_turn and view.team==1 else 0
	timer.resume(_now(),delay)

func vote(action: int) -> void:
	if not live or not timer or view.winner>=0 or pending_vote>=0 or not timer.allowed(seat,action):
		return
	if seat==0:
		_decide(0,action)
	else:
		pending_vote = action
		if _send_setup([DRAW_VOTE,timer.serial,action]):
			draw_changed.emit()

func _decide(player: int,action: int) -> void:
	if _check_expiry(_now()):
		return
	if action==Vote.ACCEPT:
		_conclude(End.AGREEMENT)
		return
	timer.change_offer(player if action==Vote.OFFER else -1)
	if _send_setup([DRAW_STATE,timer.serial,timer.offer]):
		draw_changed.emit()

## An offer generation is independent of board revisions. A hidden move
## cannot invalidate a proposal, and a delayed accept cannot match a new one.
func _draw_packet(data: PackedByteArray) -> bool:
	var tag := data.decode_s32(0)
	if tag==FINISH:
		return seat==1 and data.size()==28 and _receive_finish(data.to_int32_array())
	if data.size()!=12:
		return false
	var serial := data.decode_s32(4)
	var value := data.decode_s32(8)
	if seat==0:
		if tag!=DRAW_VOTE or serial<0 or serial>timer.serial or value not in Vote.values():
			return false
		if serial<timer.serial:
			return true # The crossing decision already has a reply on this stream.
		if not timer.allowed(1,value):
			return false
		_decide(1,value)
	elif tag==DRAW_STATE and serial==timer.serial+1:
		if timer.offer<0:
			if value!=0 and not (value==1 and pending_vote==Vote.OFFER):
				return false
		elif value!=-1:
			return false
		timer.change_offer(value)
		pending_vote = -1
		draw_changed.emit()
	else:
		return false
	return true

## Announce a decision after all previous accepted results on this match's
## ordered stream. Bind it to Red's last permitted revision, never Blue's.
func _conclude(reason: End) -> void:
	var decks := _authority.battle().reserves.decks
	var words := [FINISH,_guest_revision,view.turn,reason,timer.serial,
		Codec.pack_cards(decks[0]),Codec.pack_cards(decks[1])]
	if not _send_setup(words):
		return
	_authority.conclude(reason)
	if not _finish_view(reason,decks):
		_stop("Invalid final decks")

func _receive_finish(words: PackedInt32Array) -> bool:
	if words[1]!=view.revision or words[2]!=view.turn or words[4]!=timer.serial:
		return false
	match words[3]:
		End.TIME:
			if not timer.timed():
				return false
		End.AGREEMENT:
			if timer.offer!=1 and not (timer.offer==0 and pending_vote==Vote.ACCEPT):
				return false
		End.EXHAUSTED:
			if view.revision!=0 and view.active!=-1:
				return false
		_: return false
	return _finish_view(words[3] as End,[Codec.unpack_cards(words[5]),Codec.unpack_cards(words[6])])

func _finish_view(reason: End,decks: Array) -> bool:
	if not view.conclude(reason,decks):
		return false
	timer.hold(_now())
	if reason==End.TIME and timer.bank[view.team]>=0:
		timer.bank[view.team] = 0
	pending_vote = -1
	pending = 0
	_deadline = 0
	updated.emit()
	return true
