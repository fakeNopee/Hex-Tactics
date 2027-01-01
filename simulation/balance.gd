extends RefCounted

## A complete match preset. Only values in the schema can differ. The layout,
## stock, identities, other settings and ordered schema must match at admission.
const Shell := preload("res://simulation/howitzer.gd")
var fixture: Dictionary
var fingerprint := ""
var error := ""
var values := PackedInt32Array()
var _fields: Array[Dictionary] = []
var _ranges: Dictionary[String,int] = {}

func _init(settings: Dictionary) -> void:
	if settings.is_empty():
		error = "Cannot read the game data"
		return
	fixture = settings.duplicate(true)
	if fixture.terrain.has("budget"):
		_group("terrain.clock",["seconds"],0,36000)
		_group("terrain.clock",["increment","pass_increment"],0,600)
		_choice("terrain.clock","capped",[false,true])
		_group("terrain.clock",["allowance_ms"],0,1000)
		_group("terrain.recovery",["hp"],1,15)
		_group("terrain.recovery",["percent"],0,100)
	_group("",["road_cost","turn_cost"],1,12)
	_group("",["reverse_extra","swap_extra"],0,12)
	for mobility: String in ["tracks","wheels","foot"]:
		var tiles := ["open","forest","rock","buildings"]
		if mobility=="foot":
			tiles.append("ford")
		_group("terrain.costs."+mobility,tiles,1,24)
		_group("terrain.costs."+mobility,["uphill"],0,12)
	for kind: String in ["infantry","vehicle"]:
		_group("terrain.cover."+kind,["open","rock","forest","dense","buildings","bridge","ford"],0,100)
	_group("terrain.cover",["road_reduction"],0,100)
	_group("terrain.sight",["eye_height","canopy_height"],1,500,100)
	_group("terrain.sight",["bonus_per_level","light_cost"],0,3)
	_group("terrain.sight",["tower_levels"],0,4)
	_group("terrain.sight",["dense_depth"],1,12)
	_group("detection",["base","light","dense","buildings","road_reduction"],0,6)
	for i in fixture.roster.size():
		var prefix := "roster."+str(i)
		_group(prefix,["price"],1,200)
		_group(prefix,["mp"],1,12)
		_group(prefix,["hp"],1,15)
		_group(prefix,["vision"],1,15)
		_group(prefix,["optics","stealth"],1,6)
		if fixture.roster[i].vehicle:
			_group(prefix+".armor",["front","side","rear","top"],0,60)
	for key: String in ["tank_gun","tank_gun.ap","tank_gun.he","tank_gun.mg","squad.rifles",
			"squad.light_at","atgm.missile","atgm.rifles","suppressed_rifles","heavy_squad.rifles","heavy_squad.light_at","autocannon","howitzer"]:
		if key not in ["tank_gun.ap","tank_gun.he"]:
			_ranges[key] = _fields.size()
			_group(key,["min_range","max_range"],3 if key=="howitzer" else 1,Shell.MAX_RANGE if key=="howitzer" else 20)
		if key!="tank_gun":
			_group(key,["infantry","cap","penetration","signature"],0,60)
			_group(key,["cover_percent"],0,100)
	_group("howitzer",["cooldown"],0,10)
	_group("howitzer",["center","inner","outer"],0,100)
	_group("autocannon",["bonus_interval"],1,20)
	_group("tank_gun.ap",["bonus_interval"],1,20)
	_group("tank_gun",["cooldown"],0,10)
	_group("atgm.missile",["cooldown"],0,10)
	_group("tank_gun",["elevation_percent","depression_percent"],0,200)
	_group("tank_gun",["level_height","hex_spacing"],1,500)
	_choice("terrain.sight","edge_requires_both",[false,true])
	_choice("damage","per_weapon",[false,true])
	_choice("damage","rounding",["nearest","up","down"])
	var fixed := fixture.duplicate(true)
	for field: Dictionary in _fields:
		var parent := _parent(fixed,field)
		var value: Variant = parent.get(field.key)
		if field.has("choices"):
			value = field.choices.find(value)
		if not (value is float or value is int) or not is_finite(value):
			error = "Expected a number for "+field.label
			return
		var scaled: float = value*field.scale
		if scaled<field.low or scaled>field.high or absf(scaled-roundf(scaled))>0.000001:
			error = "Invalid balance value for "+field.label
			return
		values.append(roundi(scaled))
		parent[field.key] = 0
	if not valid(values):
		error = "Check weapon ranges and ATGM rifle / missile separation"
		return
	fingerprint = JSON.stringify([fixed,_fields],"",true,true).sha256_text()
	fixture = resolve(values)

func _group(prefix: String,keys: Array,low: int,high: int,scale: int = 1) -> void:
	var path := Array(prefix.split(".",false))
	var label := prefix
	if path.size()>=2 and path[0]=="roster":
		path[1] = int(path[1])
		label = prefix.replace("roster."+str(path[1]),fixture.roster[path[1]].code)
	for key: String in keys:
		_fields.append({"path":path,"key":key,"label":key if label=="" else label+"."+key,
			"low":low,"high":high,"scale":scale})

func _choice(prefix: String,key: String,choices: Array) -> void:
	_group(prefix,[key],0,choices.size()-1)
	_fields.back().choices = choices

func _parent(root: Dictionary,field: Dictionary) -> Dictionary:
	var node: Variant = root
	for part: Variant in field.path:
		if node is Dictionary and node.has(part):
			node = node[part]
		elif node is Array and part is int and part<node.size():
			node = node[part]
		else:
			return {}
	return node if node is Dictionary else {}

func valid(candidate: PackedInt32Array) -> bool:
	if candidate.size()!=_fields.size():
		return false
	for i in candidate.size():
		if candidate[i]<_fields[i].low or candidate[i]>_fields[i].high:
			return false
	for i: int in _ranges.values():
		if candidate[i]>candidate[i+1]:
			return false
	# A missile and its close-defense rifles never fire together.
	return candidate[_ranges["atgm.rifles"]+1]<candidate[_ranges["atgm.missile"]]

func resolve(candidate: PackedInt32Array) -> Dictionary:
	if not valid(candidate):
		return {}
	var copy := fixture.duplicate(true)
	for i in candidate.size():
		var field := _fields[i]
		var parent := _parent(copy,field)
		parent[field.key] = field.choices[candidate[i]] if field.has("choices") else float(candidate[i])/field.scale
	return copy

func _display(field: Dictionary,value: int) -> String:
	return str(field.choices[value]) if field.has("choices") else String.num(float(value)/field.scale)

func differences(blue: PackedInt32Array,red: PackedInt32Array) -> Array[Array]:
	var rows: Array[Array] = []
	for i in _fields.size():
		if blue[i]!=red[i]:
			var field := _fields[i]
			rows.append([field.label,_display(field,blue[i]),_display(field,red[i])])
	return rows
