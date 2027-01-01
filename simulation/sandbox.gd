extends "res://simulation/match.gd"

## Public staging board, shared only after consent. It cannot process game
## orders. Edits are fixed-width integers and never reference a private deck.
const Tuning := preload("res://simulation/tuning.gd")
var tuning: Tuning
enum Edit { PLACE, MOVE, ERASE, FACE, HEALTH, RELOAD, SIDE, FUNDS, FIRST, READY, PROPOSE, APPROVE, DECLINE, WITHDRAW }
const HEADER := 6
const WIDTH := 8
var funds: Array[int] = [0,0]
var ready: Array[bool] = [false,false]
var history: Array[String] = []

func _init(settings: Dictionary) -> void:
	super(settings,false)
	funds.fill(int(terrain.preset.budget))
	team = color_id(0)

func submit(_order: Dictionary) -> String:
	return "Editing a scenario"

func can_act(_id: int) -> bool:
	return false

func _ground(index: int,p: Vector2i,side: int) -> String:
	if not cells.has(p):
		return "Choose a map hex"
	if occupied.has(p):
		var carrier: int = occupied[p]
		if units[carrier].team==side and units[carrier].code=="IFV" and not config.roster[index].vehicle \
				and passenger(carrier)<0:
			return ""
		return "Hex already occupied"
	return terrain.entry_error(p,config.roster[index].mobility)

func _position(unit: Dictionary,p: Vector2i) -> void:
	if unit.has("pos"):
		occupied.erase(unit.pos)
	unit.erase("aboard")
	unit.erase("pos")
	if occupied.has(p):
		unit.aboard = occupied[p]
	else:
		unit.pos = p

func _index(id: int) -> int:
	return Deck.catalogue(config.roster).find(units[id].code)

func _remove(id: int) -> void:
	var rider := passenger(id)
	if rider>=0:
		units[rider] = {}
	if units[id].has("pos"):
		occupied.erase(units[id].pos)
	units[id] = {}

func can_reload(code: String) -> bool:
	return code in ["MBT","ATGM","SPG"]

## Each command has exactly one shape. Validate before mutating, including
## cargo ownership and the requested cell. A rejected edit keeps both votes.
func edit(actor: int,words: Array,commit: bool = true) -> String:
	if actor not in [0,1] or words.is_empty():
		return "Invalid editor input"
	for value: Variant in words:
		if not value is int or value< -2147483648 or value>2147483647:
			return "Invalid editor value"
	var kind: int = words[0]
	if kind>=Edit.PROPOSE:
		return _balance_edit(actor,words,commit)
	if kind<0 or words.size()!=[8,4,2,3,3,3,3,3,2,2][kind]:
		return "Invalid editor input"
	var id: int = words[1]
	if kind in [Edit.READY,Edit.FIRST,Edit.FUNDS,Edit.PLACE]:
		if id not in [0,1]:
			return "Choose Blue or Red"
	elif id<0 or id>=units.size() or units[id].is_empty():
		return "Select a unit"
	var value: int = words[2] if words.size()>2 else 0
	var desc := ""
	match kind:
		Edit.READY:
			if tuning and tuning.author>=0:
				return "Review or close the balance offer first"
			if ready[actor]==bool(id):
				return "Already set"
			if commit:
				ready[actor] = bool(id)
			return ""
		Edit.PLACE:
			if value<0 or value>=config.roster.size() or words[5]<0 or words[5]>5 or words[6]<1 or words[7]<0:
				return "Invalid placement"
			var spec: Dictionary = config.roster[value]
			if words[7]>0 and not can_reload(spec.code):
				return "This unit has no reload"
			var p := Vector2i(words[3],words[4])
			var error := _ground(value,p,id)
			if error!="":
				return error
			desc = "Placed "+side_name(id)+" "+spec.code+" at "+label(p)
			if commit:
				var u := spec.duplicate(true)
				u.merge({"team":id,"facing":words[5],"reload":words[7]})
				u.hp = words[6]
				_position(u,p)
				var slot := units.find({})
				if slot<0:
					slot = units.size()
					units.append(u)
				else:
					units[slot] = u
				if u.has("pos"):
					occupied[p] = slot
		Edit.MOVE:
			var p := Vector2i(value,words[3])
			var error := _ground(_index(id),p,units[id].team)
			if error!="":
				return error
			desc = "Moved "+units[id].code+" to "+label(p)
			if commit:
				_position(units[id],p)
				if units[id].has("pos"):
					occupied[p] = id
		Edit.ERASE:
			desc = "Removed "+units[id].code
			if commit:
				_remove(id)
		Edit.FUNDS:
			if value<0:
				return "Credits cannot be negative"
			desc = "%s credits  %d" % [side_name(id),value]
			if commit:
				funds[id] = value
		Edit.FIRST:
			desc = side_name(id)+" moves first"
			if commit:
				team = id
		_:
			if (kind==Edit.HEALTH and value<1) or (kind==Edit.FACE and (value<0 or value>5)) \
					or (kind==Edit.RELOAD and (value<0 or not can_reload(units[id].code))) \
					or (kind==Edit.SIDE and (value not in [0,1] or units[id].has("aboard"))):
				return "Invalid unit setting"
			var field: String = {Edit.FACE:"facing",Edit.HEALTH:"hp",Edit.RELOAD:"reload",Edit.SIDE:"team"}[kind]
			desc = "%s  %s  %d" % [units[id].code,field,value]
			if commit:
				units[id][field] = value
				if kind==Edit.SIDE and passenger(id)>=0:
					units[passenger(id)].team = value
	if commit:
		if tuning and tuning.author>=0:
			tuning.record(turn,side_name(actor),"Cancelled by edit",tuning.offered)
			tuning.clear_offer()
			desc += "    /    Balance offer cancelled"
		_changed(actor,desc)
	return ""

func _changed(actor: int,desc: String) -> void:
	revision += 1
	ready.fill(false)
	history.append("%d   %s   /   %s" % [revision,side_name(actor),desc])

func _install(candidate: PackedInt32Array,actor: int,action: String) -> void:
	tuning.install(candidate,turn,"Local" if action=="Applied" else side_name(actor),action)
	config = tuning.resolve(candidate)
	# Refresh the staging preview without changing slot IDs, manually set
	# HP, facing or reload counters. Actual play rebuilds from export_setup.
	terrain = Terrain.new(config.terrain,width,height)
	reserves = Reserves.new(config.roster)
	for id in units.size():
		var unit := units[id]
		if unit.is_empty():
			continue
		var hp: int = unit.hp
		unit.merge(config.roster[_index(id)],true)
		unit.hp = hp
	_changed(actor,"Balance revision %d applied" % tuning.revision)

## The single-screen path is intentionally outside the network command set.
func apply_local(candidate: PackedInt32Array) -> String:
	if not tuning or not tuning.allowed(candidate) or candidate==tuning.current or tuning.author>=0:
		return "Check the proposed values"
	_install(candidate,0,"Applied")
	return ""

func _balance_edit(actor: int,words: Array,commit: bool) -> String:
	if not tuning or words.size()<2:
		return "Invalid balance request"
	var kind: int = words[0]
	if kind==Edit.PROPOSE:
		if words.size()!=2+tuning.values.size() or words[1]!=tuning.revision or tuning.author>=0:
			return "Balance changed. Review the current values."
		var candidate := PackedInt32Array(words.slice(2))
		if not tuning.allowed(candidate) or candidate==tuning.current:
			return "Invalid or unchanged balance"
		if commit:
			_changed(actor,"Proposed balance changes")
			tuning.author = actor
			tuning.offered = candidate
			tuning.offer_id = revision
			tuning.record(turn,side_name(actor),"Proposed",candidate)
		return ""
	if kind not in [Edit.APPROVE,Edit.DECLINE,Edit.WITHDRAW] or words.size()!=2 or tuning.author<0 \
			or words[1]!=tuning.offer_id or (actor==tuning.author)!=(kind==Edit.WITHDRAW):
		return "Offer no longer available"
	if not tuning.allowed(tuning.offered):
		return "Invalid balance offer"
	if commit:
		if kind==Edit.APPROVE:
			_install(tuning.offered,actor,"Approved")
		else:
			var decision := "Withdrawn" if kind==Edit.WITHDRAW else "Declined"
			tuning.record(turn,side_name(actor),decision,tuning.offered)
			tuning.clear_offer()
			_changed(actor,decision+" balance offer")
	return ""

## Canonical map order, with a rider immediately after its vehicle. Stable
## even after a deletion, a change of side or revisiting a saved position.
func export_setup() -> PackedInt32Array:
	var data := PackedInt32Array([turn,team,funds[0],funds[1],funds[0]>>32,funds[1]>>32])
	var points := occupied.keys()
	points.sort()
	for p: Vector2i in points:
		var id: int = occupied[p]
		for index: int in [id,passenger(id)]:
			if index<0:
				continue
			var u := units[index]
			data.append_array(PackedInt32Array([Edit.PLACE,u.team,_index(index),p.x,p.y,u.facing,u.hp,u.reload]))
	return data

func stamp() -> PackedInt32Array:
	var parts := [Array(export_setup())]
	if tuning:
		parts.append_array([tuning.fingerprint,tuning.revision,Array(tuning.current)])
	return JSON.stringify(parts).sha256_buffer().to_int32_array()

static func read_setup(settings: Dictionary,data: PackedInt32Array) -> RefCounted:
	if data.size()<HEADER or (data.size()-HEADER)%WIDTH!=0 or data[0]<1 or data[1] not in [0,1] \
			or data[4]<0 or data[5]<0:
		return null
	var board := new(settings)
	if data.size()>HEADER+2*WIDTH*board.cells.size():
		return null
	board.turn = data[0]
	board.team = data[1]
	for side in 2:
		board.funds[side] = (data[2+side]&0xffffffff)|(data[4+side]<<32)
	for i in range(HEADER,data.size(),WIDTH):
		if data[i]!=Edit.PLACE or board.edit(0,Array(data.slice(i,i+WIDTH)))!="":
			return null
	if board.export_setup()!=data:
		return null
	board.revision = 0
	board.history.clear()
	return board

## Convert surviving pieces into a new staging position. No stale contacts,
## queued orders, deployment cards or authority IDs become part of it.
static func from_battle(source: RefCounted) -> PackedInt32Array:
	var credits: Array = source.territory.credits
	var data := PackedInt32Array([source.turn,source.team,credits[0],credits[1],credits[0]>>32,credits[1]>>32])
	var points: Array = source.occupied.keys()
	points.sort()
	for p: Vector2i in points:
		var id: int = source.occupied[p]
		for index: int in [id,source.passenger(id)]:
			if index<0:
				continue
			var u: Dictionary = source.units[index]
			var next: int = source.turn+int(u.team!=source.team)
			var reload := maxi(0,ceili((u.get("primary_ready",next)-next)/2.0))
			data.append_array(PackedInt32Array([Edit.PLACE,u.team,source.reserves.types[index],p.x,p.y,
				u.get("facing",source.terrain.inward(u.team)),u.hp,reload]))
	return data

## Only canonical boards returned by read_setup reach this boundary.
## Start at the chosen activation with a fresh identity space and full MP.
func install(board: RefCounted) -> void:
	board.sandbox = true
	board.turn = turn
	board.team = team
	board.reserves.reset_test()
	for id in units.size():
		var u := units[id].duplicate(true)
		board.reserves.add_test_slot(u.team,_index(id))
		if u.has("pos"):
			board.occupied[u.pos] = id
			u.left = int(u.mp)
		else:
			u.erase("facing")
		if u.reload>0:
			u.primary_ready = turn+int(u.team!=team)+2*u.reload
		u.erase("reload")
		board.units.append(u)
	board.extend_test_slots(team)
	board.territory = Territory.new(board.terrain,board.units,team)
	board.territory.credits = funds.duplicate()
	for id: int in board.territory._ready_after:
		if board.territory._ready_after[id]>0:
			# Away from home, a placed command is waiting for its first
			# stationary activation. It has no movement order to serve out.
			board.territory._ready_after[id] = turn+int(board.units[id].team!=team)
	board.economy = board.territory.summary(board.units,turn,team)

func play() -> RefCounted:
	var battle := preload("res://simulation/tank_battle.gd").new(config,false)
	install(battle)
	battle.test_setup = export_setup()
	battle.opening_side = team
	return battle
