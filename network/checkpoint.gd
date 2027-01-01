extends RefCounted

## Private, in-memory copy for one connected seat. Never encoded as a packet.
## The host also retains the authority. The guest has no reference to it.
const ScenarioEditor := preload("res://simulation/sandbox.gd")
const Host := preload("res://simulation/drill_host.gd")
const View := preload("res://network/drill_view.gd")
const FogView := preload("res://network/fog_view.gd")
const Clock := View.MatchClock
const BOARD := ["units","occupied","economy","turn","team","active","revision","end_reason","winner","events","orders"]
const SEAT := ["spotted","last_seen","paused","impact","observed","first_side","last_request","_health","_identified"]
const FOG := ["_contacts","_revisions","_updates","_economies","_aliases","_sources","_confirmed",
	"issued","_observed_action","_paused","_fired_by","_signature"]

var id: int
var turn: int
var side: int
var guest_revision: int
var preset := PackedInt32Array()
var banks: Array
var _acted := false
var _seat: Dictionary
var _authority: Dictionary = {}

static func _copy(source: RefCounted,fields: Array) -> Dictionary:
	var data := {}
	for key: String in fields:
		data[key] = source.get(key)
	return data.duplicate(true)

static func _apply(target: RefCounted,data: Dictionary) -> void:
	var fresh := data.duplicate(true)
	for key: String in fresh:
		target.set(key,fresh[key])

static func _capture(board: Host.MatchState) -> Dictionary:
	var data := {"board":_copy(board,BOARD),"decks":board.reserves.decks.duplicate(true),
		"recovery":_copy(board.recovery,["jobs","payments","spent"])}
	if board.sandbox:
		data.slots = _copy(board.reserves,["types","sides","commands"])
	if board.territory:
		data.territory = _copy(board.territory,["credits","_ready_after"])
	return data

static func _restore(board: Host.MatchState,data: Dictionary) -> void:
	_apply(board,data.board)
	board.reserves.decks = data.decks.duplicate(true)
	_apply(board.recovery,data.recovery)
	if board.sandbox:
		_apply(board.reserves,data.slots)
	if board.territory:
		_apply(board.territory,data.territory)

func _init(number: int,view: View,clock: Array,revision: int) -> void:
	id = number
	turn = view.turn
	side = view.team
	guest_revision = revision
	banks = clock.duplicate()
	_seat = _capture(view)
	_seat.view = _copy(view,SEAT)
	if view is FogView:
		_seat.fog = _copy(view,["_previous","_observed_action"])

func capture_host(host: Host,timer: Clock) -> void:
	var battle := host.battle()
	_authority = _capture(battle)
	_authority.requests = host._last_request.duplicate()
	_authority.attack = battle.last_attack.duplicate(true)
	if battle.sandbox:
		_authority.setup = battle.test_setup.duplicate()
	if host._fog:
		_authority.fog = _copy(host._fog,FOG)
	if timer:
		_acted = timer._acted

## This never runs on the guest. Build fresh terrain, rules, observation
## caches and movement limits before restoring a differently tuned battle.
func test_host(settings: Dictionary,with_fog: bool) -> Host:
	var editor: ScenarioEditor = ScenarioEditor.read_setup(settings,_authority.setup)
	return Host.new(with_fog,true,[],[],editor.team,settings,editor.play())

func restore(view: View,host: Host,timer: Clock,now: int) -> void:
	_restore(view,_seat)
	_apply(view,_seat.view)
	view.pending_order.clear()
	if view is FogView:
		_apply(view,_seat.fog)
	if host:
		var battle := host.battle()
		_restore(battle,_authority)
		host._last_request = _authority.requests.duplicate()
		battle.last_attack = _authority.attack.duplicate(true)
		if battle.sandbox:
			battle.test_setup = _authority.setup.duplicate()
		if host._fog:
			_apply(host._fog,_authority.fog)
	if timer:
		timer._acted = _acted
		timer.sync(banks,side,now)
