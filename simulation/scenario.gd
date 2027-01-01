extends RefCounted

## Rebuild on a separate authority from a validated opening and accepted
## inputs. Never trust a saved HP value, sighting, payout or victory claim.
const Battle := preload("res://simulation/tank_battle.gd")
const Fog := preload("res://simulation/fog_drill.gd")
const Balance := preload("res://simulation/balance.gd")
const Editor := preload("res://simulation/sandbox.gd")
const Plan := preload("res://simulation/deployment.gd")
const Clock := preload("res://simulation/match_clock.gd")

static func capture(battle: Battle,fog: Fog,timer: Clock,now: int) -> Dictionary:
	if battle.winner>=0 or (timer and timer.expired(now)):
		return {}
	var balance := Balance.new(battle.config)
	if balance.error!="":
		return {}
	# Index -1 is the opening. Index 0 is after buying the opening army,
	# before the first order. Multiple comparisons may share an index.
	var changes := battle.preset_changes.duplicate(true)
	if changes.is_empty():
		changes[-1] = [balance.values]
	var orders: Array[Dictionary] = []
	for index in battle.orders.size():
		var order := battle.orders[index]
		if fog and fog.issued.has(index):
			order = fog.issued[index]
		orders.append(order.duplicate(true))
	var banks := [timer.remaining(0,now),timer.remaining(1,now)] if timer else []
	var data := {"map":battle.terrain.preset.name,"rules":battle.rules_revision(),"layout":balance.fingerprint,
		"first":battle.opening_side,"armies":battle.opening_armies.duplicate(true),"fog":fog!=null,
		"decks":battle.reserves.decks.duplicate(true),"orders":orders,"changes":changes,
		"turn":battle.turn,"team":battle.team,"banks":banks,"acted":timer!=null and timer._acted}
	if battle.terrain.preset.has("workshop"):
		data.workshop = battle.terrain.preset.workshop
	if battle.sandbox:
		data.sandbox = battle.test_setup.duplicate()
		data.decks = []
	return data

static func _formation(plan: Plan,army: Dictionary) -> bool:
	if plan.setup_error!="":
		return false
	for id: Variant in army:
		if not id is int or id<0 or id>=plan.units.size() or plan.reserves.sides[id]!=plan.team:
			return false
		var place: Variant = army[id]
		if not place is Dictionary:
			return false
		if place.has("aboard"):
			if place.size()!=1 or not place.aboard is int:
				return false
		elif place.size()!=2 or not place.get("pos") is Vector2i or not place.get("facing") is int \
				or place.facing<0 or place.facing>=6:
			return false
		var index := plan.reserves.types[id]
		if id not in plan.reserves.available(plan.units,plan.team,index):
			return false
	if plan._validate(army)!="":
		return false
	plan._install(army)
	return plan.has_command()

## Apply tuning only from this point forward. Keep paid prices, damage,
## absolute reload turns and spent movement. Reject changes needing migration.
static func _tune(battle: Battle,fog: Fog,settings: Dictionary) -> bool:
	if settings.is_empty() or settings.terrain.get("clock")!=battle.config.terrain.get("clock"):
		return false
	for i in settings.roster.size():
		var spec: Dictionary = settings.roster[i]
		var old: Dictionary = battle.config.roster[i]
		if old.hp!=spec.hp or old.mp!=spec.mp:
			return false
	battle.config = settings
	battle.terrain.preset = settings.terrain
	battle.reserves._roster = settings.roster
	for id in battle.units.size():
		var unit := battle.units[id]
		if unit.has("hp"):
			var spec: Dictionary = settings.roster[battle.reserves.types[id]]
			for field: String in ["vision","stealth","optics","price","armor"]:
				if spec.has(field):
					unit[field] = spec[field]
	if fog:
		fog._observe(battle.units,fog._contacts)
		for side in 2:
			for id: int in fog._contacts[side]:
				fog._identify(id)
	return true

static func rebuild(data: Dictionary,current: Balance,use_current: bool = false) -> Dictionary:
	if current.error!="" or data.get("map")!=current.fixture.terrain.name or data.get("rules")!=Battle.COMBAT_REVISION \
			or data.get("layout")!=current.fingerprint or not data.get("first") is int or data.first not in [0,1] \
			or not data.get("fog") is bool or not data.get("decks") is Array or not data.get("armies") is Array \
			or not data.get("orders") is Array or not data.get("banks") is Array or not data.get("acted") is bool \
			or not data.get("changes") is Dictionary or not data.changes.has(-1):
		return {}
	for index: Variant in data.changes:
		if not index is int or index< -1 or index>data.orders.size() or not data.changes[index] is Array:
			return {}
		for preset: Variant in data.changes[index]:
			if not preset is PackedInt32Array or not current.valid(preset):
				return {}
	if data.changes[-1].size()!=1:
		return {}
	var settings := current.resolve(data.changes[-1][0])
	var territory: bool = settings.terrain.has("budget")
	var battle: Battle
	var fog: Fog
	if data.has("sandbox"):
		if not territory or not data.sandbox is PackedInt32Array or not data.decks.is_empty() or not data.armies.is_empty():
			return {}
		var board: Editor = Editor.read_setup(settings,data.sandbox)
		if not board or board.team!=data.first:
			return {}
		battle = board.play()
		if data.fog:
			fog = Fog.new(settings,true,[],[],data.first,battle)
	else:
		if not Plan.Deck.valid_pair(settings.roster,data.decks):
			return {}
		if territory:
			if data.armies.size()!=2:
				return {}
			for side in 2:
				if not data.armies[side] is Dictionary or not _formation(Plan.new(settings,side,data.decks[side]),data.armies[side]):
					return {}
		elif not data.armies.is_empty() or not data.banks.is_empty():
			return {}
		fog = Fog.new(settings,true,data.decks,data.armies,data.first) if data.fog else null
		battle = (fog._state as Battle) if fog else Battle.new(settings,true,data.decks,data.armies,data.first)
	var changes: Dictionary = data.changes.duplicate(true)
	var values: PackedInt32Array = changes[-1][0]
	for index in data.orders.size()+1:
		for preset: PackedInt32Array in changes.get(index,[]):
			values = preset
			if not _tune(battle,fog,current.resolve(values)):
				return {}
		if index==data.orders.size():
			break
		if not data.orders[index] is Dictionary:
			return {}
		var order: Dictionary = data.orders[index].duplicate(true)
		# Private revisions can differ from the simulation's order count.
		if fog:
			order.revision = fog._revisions[battle.team]
		if (fog.submit(order) if fog else battle.submit(order))!="":
			return {}
	if battle.winner>=0 or battle.turn!=data.get("turn") or battle.team!=data.get("team"):
		return {}
	if use_current and values!=current.values:
		if not _tune(battle,fog,current.resolve(current.values)):
			return {}
		changes.get_or_add(battle.revision,[]).append(current.values.duplicate())
	battle.preset_changes = changes
	var timer: Clock
	if territory:
		timer = Clock.new(battle.clock_settings(),battle.team,data.fog)
		if not timer.valid_words(data.banks,false):
			return {}
		timer.bank.assign(data.banks)
		timer._acted = data.acted
	var result := {"battle":battle,"fog":fog,"timer":timer}
	if battle.sandbox and data.has("baseline"):
		var active := Editor.Tuning.new(battle.config)
		if not data.baseline is PackedInt32Array or not active.allowed(data.baseline):
			return {}
		result.baseline = data.baseline.duplicate()
	return result
