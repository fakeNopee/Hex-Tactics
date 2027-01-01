extends RefCounted

## Import and network reception share the same data-only decoder. A draft can
## have missing starts. Only checked layouts become playable settings.
const Rules := preload("res://simulation/match.gd")
const Layout := Rules.Terrain.Layout
const Balance := preload("res://simulation/balance.gd")
const Plan := preload("res://simulation/deployment.gd")
const MAX_BYTES := 256*1024
var directory: String

func _init(folder: String = "user://maps") -> void:
	directory = folder

static func copy_board(board: Rules) -> Layout:
	var draft := Layout.new()
	if board.terrain.preset.has("workshop"):
		return draft if draft.decode(board.terrain.preset.workshop) else null
	draft.blank(board.width,board.height)
	draft.base = board.terrain.preset.name
	draft.title = draft.base+" copy"
	draft.zones.clear()
	var names := board.terrain.income.keys()
	for name: String in names:
		draft.zones.append([name,board.terrain.income[name]])
	for p: Vector2i in board.cells:
		var cell := board.terrain.cells[p]
		var i := draft.index(p)
		var start := i*Layout.STRIDE
		draft.tiles[start+Layout.KIND] = Layout.DENSE if cell.dense else Layout.TOWER if cell.tower else Layout.GROUND.find(cell.ground)
		draft.tiles[start+Layout.HEIGHT] = cell.level
		draft.tiles[start+Layout.ZONE] = names.find(cell.zone)
		draft.tiles[start+Layout.DEPLOY] = cell.deployment
		if cell.spawn>=0:
			draft.spawns[cell.spawn] = i
		for d in 3:
			var flags := board.terrain.flags(p,p+Rules.DIR[d])
			if flags&Rules.Terrain.ROAD:
				draft.tiles[start+Layout.ROAD] |= 1<<d
			if flags&Rules.Terrain.CLIFF:
				draft.tiles[start+Layout.CLIFF] |= 1<<d
	return draft

static func encode(layout: Layout) -> PackedByteArray:
	return JSON.stringify(layout.document()).to_utf8_buffer()

static func parse(bytes: PackedByteArray) -> Layout:
	if bytes.is_empty() or bytes.size()>MAX_BYTES:
		return null
	var text := bytes.get_string_from_utf8()
	# Only the map, flat tiles and zone records can nest. Skip quoted text.
	var depth := 0
	var quoted := false
	var escaped := false
	for i in text.length():
		var c := text.unicode_at(i)
		if escaped:
			escaped = false
		elif quoted and c==92:
			escaped = true
		elif c==34:
			quoted = not quoted
		elif not quoted:
			if c==91 or c==123:
				depth += 1
				if depth>3:
					return null
			elif c==93 or c==125:
				depth -= 1
	var parser := JSON.new()
	if depth!=0 or quoted or parser.parse(text)!=OK:
		return null
	var layout := Layout.new()
	if not layout.decode(parser.data):
		return null
	# One canonical representation also excludes duplicate fields, trailing
	# bytes and numbers whose spelling would be silently rounded on import.
	return layout if encode(layout)==bytes else null

func save(layout: Layout) -> String:
	var bytes := encode(layout)
	if bytes.size()>MAX_BYTES or not Layout.valid_name(layout.title,24) or DirAccess.make_dir_recursive_absolute(directory)!=OK:
		return ""
	var stamp := Time.get_datetime_string_from_system().replace(":","-")
	var name := stamp+"-"+Crypto.new().generate_random_bytes(6).hex_encode()+Layout.EXTENSION
	return name if write_new(directory.path_join(name),bytes) else ""

static func write_new(path: String,bytes: PackedByteArray) -> bool:
	if not path.ends_with(Layout.EXTENSION) or bytes.size()>MAX_BYTES or FileAccess.file_exists(path):
		return false
	var temp := path+"."+Crypto.new().generate_random_bytes(6).hex_encode()+".tmp"
	var file := FileAccess.open(temp,FileAccess.WRITE)
	if not file:
		return false
	file.store_buffer(bytes)
	file.flush()
	var ok := file.get_error()==OK
	file.close()
	if ok and not FileAccess.file_exists(path) and DirAccess.rename_absolute(temp,path)==OK:
		return true
	DirAccess.remove_absolute(temp)
	return false

func read(name: String) -> Layout:
	if name.get_file()!=name or not name.ends_with(Layout.EXTENSION):
		return null
	return import_file(directory.path_join(name))

static func import_file(path: String) -> Layout:
	if not path.ends_with(Layout.EXTENSION):
		return null
	var file := FileAccess.open(path,FileAccess.READ)
	if not file or file.get_length()>MAX_BYTES:
		return null
	return parse(file.get_buffer(file.get_length()))

func files() -> PackedStringArray:
	var names := PackedStringArray()
	if DirAccess.dir_exists_absolute(directory):
		for name in DirAccess.get_files_at(directory):
			if name.ends_with(Layout.EXTENSION):
				names.append(name)
	names.sort()
	names.reverse()
	return names

static func _settings(layout: Layout) -> Dictionary:
	var settings := Rules.map_fixture(layout.base)
	settings.columns = layout.width
	settings.rows = layout.height
	var terrain: Dictionary = settings.terrain
	for key in ["tiles","cliffs","patches","roads","zones","palette","deployment","spawn","labels","size"]:
		terrain.erase(key)
	if layout.base=="Three Crossings":
		terrain.north = []
	terrain.name = "Custom · "+layout.title
	terrain.width = layout.width
	terrain.height = layout.height
	terrain.starts = []
	terrain.mirror = false
	terrain.workshop = layout.document()
	terrain.labels = []
	var sums := {}
	var groups := {}
	for i in layout.width*layout.height:
		var sector := layout.read(i,Layout.ZONE)
		if sector<0 or i in layout.spawns:
			continue
		if not sums.has(sector):
			sums[sector] = Vector2.ZERO
			groups[sector] = []
		sums[sector] += Vector2(layout.point(i))
		groups[sector].append(layout.point(i))
	for key: int in sums:
		var center: Vector2 = sums[key]/groups[key].size()
		var best := INF
		var point := Vector2i.ZERO
		for p: Vector2i in groups[key]:
			var dist := center.distance_squared_to(p)
			if dist<best:
				best = dist
				point = p
		terrain.labels.append([point.x,point.y])
	for i: int in layout.spawns:
		var p := layout.point(i)
		terrain.labels.append([p.x,p.y])
	return settings

static func _issue(text: String,i: int = -1) -> Dictionary:
	return {"error":text,"index":i}

## Validate bridges by the same road directions used for traversal. Roads
## can bend on land, including between two different bridge crossings.
static func validate(layout: Layout) -> Dictionary:
	if -1 in layout.spawns or layout.spawns[0]==layout.spawns[1]:
		return _issue("Place one Blue and one Red spawn on different hexes.")
	var homes := []
	for side in 2:
		var s: int = layout.spawns[side]
		var home := layout.read(s,Layout.ZONE)
		if home<0 or home in homes:
			return _issue("Each spawn needs a different home zone.",s)
		homes.append(home)
		if layout.read(s,Layout.KIND) in [Layout.RIVER,Layout.FORD]:
			return _issue("Spawn must admit vehicles.",s)
		if layout.read(s,Layout.DEPLOY)==1-side:
			return _issue("Spawn lies in opposing deployment.",s)
	var used := {}
	for i in layout.width*layout.height:
		var z := layout.read(i,Layout.ZONE)
		if z>=0:
			used[z] = true
		if layout.read(i,Layout.ROAD)&layout.read(i,Layout.CLIFF):
			return _issue("A road and a cliff share an edge.",i)
		var ground := layout.read(i,Layout.KIND)
		if ground not in [Layout.RIVER,Layout.BRIDGE]:
			continue
		var exits := 0
		for d in 6:
			var n := i if d<3 else layout.index(layout.point(i)+Layout.DIR[d])
			if n>=0 and layout.read(n,Layout.ROAD)&(1<<(d%3)):
				exits |= 1<<d
		if ground==Layout.RIVER and exits!=0:
			return _issue("Replace the river road with a bridge or remove the road.",i)
		if ground==Layout.BRIDGE and exits not in [9,18,36]:
			return _issue("Connect the bridge to two opposite road edges.",i)
	for z in layout.zones.size():
		if not used.has(z):
			return _issue("Paint or delete the empty zone "+layout.zones[z][0]+".")
	var settings := _settings(layout)
	var roster: Array = settings.roster
	var starter := Rules.Deck.starter(roster)
	for side in 2:
		var plan := Plan.new(settings,side,starter)
		if plan.setup_error!="":
			return _issue("Paint a legal "+Rules.SIDE_NAMES[side]+" command position inside its home deployment.",layout.spawns[side])
		var pos := plan.terrain.spawns[side]
		var exit := false
		var command: int = plan.reserves.commands[side][0]
		plan.units[command].mobility = roster[plan.command].mobility
		for delta: Vector2i in Rules.DIR:
			var cost := plan.cost(command,pos,pos+delta,false)
			if cost>=0 and cost<=roster[plan.command].mp:
				exit = true
				break
		if not exit:
			return _issue("Spawn has no exit for command vehicles.",layout.spawns[side])
	return {"settings":settings,"error":"","index":-1}

## Find barriers using the actual entry, cliff, road and uphill rules. Each
## step may take a fresh activation. These are warnings, not a balance score.
static func route_warning(settings: Dictionary) -> Dictionary:
	var board := Rules.new(settings,false)
	for code in ["CMD","MBT","INF"]:
		var id: int = settings.roster.find_custom(func(spec: Dictionary) -> bool: return spec.code==code)
		var unit: Dictionary = settings.roster[id]
		board.units.assign([unit])
		for side in 2:
			var start := board.terrain.spawns[side]
			var other := board.terrain.spawns[1-side]
			var found := {}
			var seen := {start:true}
			var pending: Array[Vector2i] = [start]
			while not pending.is_empty():
				var p: Vector2i = pending.pop_back()
				found[board.cells[p].zone] = true
				for d: Vector2i in Rules.DIR:
					var dest := p+d
					if seen.has(dest):
						continue
					var cost := board.cost(0,p,dest,false)
					if cost<0 or cost>unit.mp:
						continue
					seen[dest] = true
					pending.append(dest)
			var prefix: String = "Warning   /   "+Rules.SIDE_NAMES[side]+" "+code+" cannot reach "
			if not seen.has(other):
				return {"warning":prefix+"the opposing spawn.","point":other}
			for zone: String in board.terrain.income:
				if not found.has(zone):
					for p: Vector2i in board.cells:
						if board.cells[p].zone==zone:
							return {"warning":prefix+zone+".","point":p}
	return {}
