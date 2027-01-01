extends "res://simulation/match.gd"

## The offline controller and the host share these rules. In fog the
## observation layer must verify detection before forwarding an attack.
const Gun := preload("res://simulation/tank_aim.gd")
const Shell := Gun.Shell
const COMBAT_REVISION := 22
const SCOUT_FIELDS := ["id","target","suppressed"]
const VEHICLE_FIELDS := ["id","target","ammo","mg"]
const ATGM_FIELDS := ["id","target","missile","rifles"]
const SQUAD_FIELDS := ["id","target","rifles","light_at","mg"]
var winner := -1
var last_attack: Dictionary = {}

# The confirmed opening and preset changes let local tests reconstruct the
# exact branch, including a test saved again after a balance comparison.
var test_setup := PackedInt32Array()
var opening_armies: Array = []
var opening_side := 0
var preset_changes: Dictionary = {}

func _init(settings: Dictionary = {},deploy: bool = true,picks: Array = [],armies: Array = [],first: int = 0) -> void:
	super(settings,deploy,picks,armies,first)
	opening_armies = armies.duplicate(true)
	opening_side = first
	if deploy and not picks.is_empty() and Deck.unarmed(reserves.decks[0]) and Deck.unarmed(reserves.decks[1]):
		winner = Deck.DRAW

## A living command can potentially return to a spawn and earn income.
## Count every unspent copy, and include passengers and reloading guns.
## Use optimistic damage against every possible enemy type. An uncertain
## route, temporary shortage or blocked spawn must never force a draw.
func damage_possible() -> bool:
	return sandbox or can_still_fight(self)

## On a filtered board, only known living units and one's own stock can
## contradict a draw. A command on both sides is guaranteed during play.
static func can_still_fight(board: Gun.Rules) -> bool:
	var config_data := board.config
	var slots := board.reserves
	var pieces := board.units
	var potential: Array[Dictionary] = [{},{}]
	for id in pieces.size():
		var unit := pieces[id]
		if unit.has("pos") or unit.has("aboard"):
			potential[unit.team][unit.code] = config_data.roster[slots.types[id]]
	for side in 2:
		for i in config_data.roster.size():
			var spec: Dictionary = config_data.roster[i]
			if spec.code=="CMD" or (not potential[side].has(spec.code) and not slots.available(pieces,side,i).is_empty()):
				potential[side][spec.code] = spec
	for side in 2:
		for code: String in potential[side]:
			if not Gun.armed(code):
				continue
			for victim: Dictionary in potential[1-side].values():
				if code=="SPG":
					var he: Dictionary = config_data.howitzer
					var top := int(victim.armor.top) if victim.vehicle else -1
					if Gun.Volley._base(he,he.penetration,top)>0 and maxf(he.center,maxf(he.inner,he.outer))>0:
						return true
				elif Gun.Volley.damage_cap(config_data,code,victim)>0:
					return true
	return false

func conclude(reason: End) -> void:
	if winner>=0 or decision_winner(reason)<0:
		return
	end_reason = reason
	winner = decision_winner(reason)
	revision += 1

func rules_revision() -> int:
	return COMBAT_REVISION

## Both participants know the direct hit. Never forward the authority's
## shot event, which includes the shooter's position and reload clock.
static func impact_report(shot: Dictionary) -> Dictionary:
	var victim: Dictionary = shot.changes[1]
	return {"kind":"hit","turn":shot.turn,"id":victim.id,"pos":victim.pos,
		"before":shot.before,"remaining":shot.remaining}

func can_act(id: int) -> bool:
	return winner<0 and super.can_act(id)

func last_command(target: int) -> bool:
	var defender := units[target]
	if sandbox or defender.code!="CMD" or not defender.has("pos"):
		return false
	for index in range(units.size()):
		var unit := units[index]
		if index!=target and unit.team==defender.team and unit.code=="CMD" and unit.has("pos"):
			return false
	return true

func submit(command: Dictionary) -> String:
	if winner>=0:
		return "Battle finished"
	if not command.get("kind") is String or command.kind not in ["attack","shell"]:
		return super.submit(command)
	var error := order_error(command)
	if error!="":
		return error
	# History includes the rules revision. No supplied hit, facing, HP or
	# projected origin is accepted, even when replaying an order.
	if command.has("rules") and (not command.rules is int or command.rules!=rules_revision()):
		return "Wrong rules"
	var shooter: int = command.id
	if command.kind=="shell":
		return _shell(command,shooter)
	if units[shooter].code=="SPG":
		return "Invalid attack"
	var fields := VEHICLE_FIELDS
	match units[shooter].code:
		"INF","HAT": fields = SQUAD_FIELDS
		"ATGM": fields = ATGM_FIELDS
		"SCT": fields = SCOUT_FIELDS
	if command.size()!=fields.size()+3+int(command.has("rules")) or not command.has_all(fields) \
			or not command.get("target") is int:
		return "Invalid attack"
	var target: int = command.target
	if not Gun.available(self,shooter) or target<0 or target>=units.size():
		return "Attack unavailable"
	var defender := units[target]
	if defender.team==team or not defender.has("pos") or occupied.get(defender.pos,-1)!=target:
		return "Target unavailable"
	var shot := Gun.new(self,shooter).inspect(defender.pos)
	if not shot or not shot.can_target():
		return "Target outside firing arc"
	var hit := shot.volley
	if not hit.select_order(command):
		return "Weapons unavailable"
	if hit.damage<=0:
		return "No damage"

	var attacker := units[shooter]
	var eliminates := hit.remaining==0 and last_command(target)
	attacker.facing = hit.fire_facing
	if hit.ammo() in ["AP","HE"] or command.get("missile",false):
		attacker.primary_ready = Gun.next_primary_turn(self,attacker.code)
	recovery.jobs.erase(target)
	defender.hp = hit.remaining
	_record("attack",[shooter,target])
	if hit.remaining==0:
		_remove_unit(target)
		if eliminates:
			winner = team
	last_attack = events.back()
	last_attack.merge(hit.selection())
	last_attack.merge({"signature":hit.signature,"sector":hit.sector,
		"damage":hit.damage,"before":hit.hp,"remaining":hit.remaining,
		"primary_ready":attacker.get("primary_ready",0),"winner":winner})
	active = -1
	if winner<0:
		_advance_turn()
	_accept(command)
	return ""

func _remove_unit(id: int) -> void:
	var rider := passenger(id)
	if rider>=0:
		units[rider].hp = 0
		units[rider].erase("aboard")
		units[rider].erase("primary_ready")
		units[rider].lost_aboard = true
	occupied.erase(units[id].pos)
	units[id].erase("pos")

func _shell(command: Dictionary,id: int) -> String:
	if command.size()!=5+int(command.has("rules")) or not command.get("dest") is Vector2i or units[id].code!="SPG":
		return "Invalid attack"
	var dest: Vector2i = command.dest
	var gun := units[id]
	var he: Dictionary = config.howitzer
	if not cells.has(dest):
		return "Target unavailable"
	var steps := distance(gun.pos,dest)
	if steps<int(he.min_range) or steps>int(he.max_range):
		return "Target outside firing arc"
	if turn<gun.get("primary_ready",0):
		return "Weapons unavailable"

	# Snapshot every impact before removing any observer, passenger or command.
	var hits := Shell.hits(self,dest)
	gun.primary_ready = Gun.next_primary_turn(self,"SPG")
	gun.facing = Gun.Volley.firing_direction(dest-gun.pos,gun.facing)
	_record("shell",[id])
	last_attack = events.back()
	last_attack.merge({"signature":int(he.signature),"pos":dest,"hits":hits,
		"trail":Shell.path(self,gun.pos,dest)})
	for hit in hits:
		recovery.jobs.erase(hit.id)
		units[hit.id].hp = hit.remaining
		if hit.remaining==0:
			_remove_unit(hit.id)
	var alive := [false,false]
	for piece in units:
		if piece.code=="CMD" and piece.has("pos"):
			alive[piece.team] = true
	if not sandbox and (not alive[0] or not alive[1]):
		winner = Deck.DRAW if alive[0]==alive[1] else int(alive[1])
	active = -1
	if winner<0:
		_advance_turn()
	_accept(command)
	return ""
