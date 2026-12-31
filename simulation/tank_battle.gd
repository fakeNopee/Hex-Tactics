extends "res://simulation/match.gd"

## The offline controller and the host share these rules. In fog the
## observation layer must verify detection before forwarding an attack.
const Gun := preload("res://simulation/tank_aim.gd")
const COMBAT_REVISION := 12
const SCOUT_FIELDS := ["id","target","suppressed"]
const VEHICLE_FIELDS := ["id","target","ammo","mg"]
const ATGM_FIELDS := ["id","target","missile","rifles"]
const SQUAD_FIELDS := ["id","target","rifles","light_at","mg"]
var winner := -1
var last_attack: Dictionary = {}

func _init(settings: Dictionary = {},deploy: bool = true,picks: Array = [],armies: Array = [],first: int = 0) -> void:
	super(settings,deploy,picks,armies,first)
	if deploy and not picks.is_empty() and Deck.unarmed(reserves.decks[0]) and Deck.unarmed(reserves.decks[1]):
		winner = Deck.DRAW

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
	if defender.code!="CMD" or not defender.has("pos"):
		return false
	for index in range(units.size()):
		var unit := units[index]
		if index!=target and unit.team==defender.team and unit.code=="CMD" and unit.has("pos"):
			return false
	return true

func submit(command: Dictionary) -> String:
	if winner>=0:
		return "Battle finished"
	if not command.get("kind") is String or command.kind!="attack":
		return super.submit(command)
	var error := order_error(command)
	if error!="":
		return error
	# History includes the rules revision. No supplied hit, facing, HP or
	# projected origin is accepted, even when replaying an order.
	if command.has("rules") and (not command.rules is int or command.rules!=rules_revision()):
		return "Wrong rules"
	var shooter: int = command.id
	var fields := VEHICLE_FIELDS
	match units[shooter].code:
		"INF": fields = SQUAD_FIELDS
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
	if not hit.ammo().is_empty() or command.get("missile",false):
		attacker.primary_ready = Gun.next_primary_turn(self,attacker.code)
	defender.hp = hit.remaining
	_record("attack",[shooter,target])
	if hit.remaining==0:
		occupied.erase(defender.pos)
		defender.erase("pos") # Keep stable unit IDs in orders and events.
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
