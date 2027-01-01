extends RefCounted

## TEST results have variable armies and arbitrary starting HP. Use sparse
## numeric records, never native Variants. Only the already filtered guest
## projection reaches this encoder. Normal games keep their compact codec.
const Rules := preload("res://simulation/match.gd")
const Tags := ["step","turned","spotted","lost","hidden","turn","hit","purchased","board","unload","exit",
	"shell","control","swapped","turn_started"]
const PUBLIC_BOARD := 41
const TEST_VIEW := 42
const CHUNK := 250

static func encode(snapshot: Dictionary) -> PackedInt32Array:
	var econ: Dictionary = snapshot.economy
	var words := [snapshot.revision,snapshot.last_request,snapshot.rules,snapshot.team,snapshot.turn,snapshot.active,
		int(snapshot.get("paused",false)),econ.credits&0xffffffff,econ.credits>>32,econ.phases.size()]
	words.append_array(econ.phases)
	words.append_array(econ.control)
	for id in snapshot.units.size():
		var u: Dictionary = snapshot.units[id]
		if u.has("last"):
			words.append_array([id,1,u.last.x,u.last.y,u.age])
		elif u.has("aboard"):
			words.append_array([id,2,u.aboard,u.hp,u.get("primary_ready",0),u.get("primary_ready",0)>>32])
		elif u.has("pos"):
			words.append_array([id,3,u.pos.x,u.pos.y,u.facing,u.hp,u.get("left",-1),u.get("primary_ready",0),u.get("primary_ready",0)>>32])
		elif u.has("hp"):
			words.append_array([id,0])
	words.append(-1)
	for event: Dictionary in snapshot.events:
		words.append(Tags.find(event.kind))
		if event.kind=="shell":
			words.append_array([event.turn,event.pos.x,event.pos.y,event.hits.size(),event.trail.size(),int(event.has("sky"))])
			for hit: Dictionary in event.hits:
				words.append_array([hit.id,hit.pos.x,hit.pos.y,hit.before,hit.remaining])
			for i in event.trail.size():
				words.append_array([event.trail[i].x,event.trail[i].y])
				if event.has("sky"):
					words.append(event.sky[i])
		elif event.has("changes"):
			words.append(event.changes.size())
			for change: Dictionary in event.changes:
				words.append_array([change.id,change.pos.x,change.pos.y,change.facing,change.get("left",-1)])
		elif event.has("id"):
			words.append_array([event.id,event.pos.x,event.pos.y])
			if event.kind=="hit":
				words.append_array([event.turn,event.before,event.remaining])
	return PackedInt32Array(words)

var _at := 0
var _data: PackedInt32Array
var _valid := true

func _read() -> int:
	if _at>=_data.size():
		_valid = false
		return 0
	_at += 1
	return _data[_at-1]

func _point() -> Vector2i:
	return Vector2i(_read(),_read())

func _shell() -> Dictionary:
	var shot := {"kind":"shell","turn":_read(),"pos":_point(),"hits":[],"trail":[]}
	var count := _read()
	var length := _read()
	var sky := _read()
	if count<0 or count>19 or length<0 or length>preload("res://simulation/howitzer.gd").MAX_TRAIL or sky not in [0,1]:
		return {}
	for i in count:
		shot.hits.append({"id":_read(),"pos":_point(),"before":_read(),"remaining":_read()})
	if sky:
		shot.sky = []
	for i in length:
		shot.trail.append(_point())
		if sky:
			shot.sky.append(_read())
	return shot

func _event(fog: bool,frame: Dictionary,count: int) -> Dictionary:
	var tag := _read()
	if tag<0 or tag>=Tags.size():
		return {}
	var kind: String = Tags[tag]
	if kind=="shell":
		return _shell()
	var e := {"kind":kind}
	if not fog:
		e.merge({"revision":frame.revision,"rules":frame.rules,"team":frame.team,"turn":frame.turn})
		if kind=="hit" or kind in Rules.TRANSPORT:
			e.team = 1-frame.team if kind!="exit" else frame.team
			e.turn = frame.turn-int(kind!="exit")
		elif kind in ["step","turned","swapped","turn_started","purchased"]:
			var n := _read()
			if n<0 or n>count or n*5>_data.size()-_at:
				return {}
			e.changes = []
			for i in n:
				var c := {"id":_read(),"pos":_point(),"facing":_read()}
				var left := _read()
				if left!=-1:
					c.left = left
				e.changes.append(c)
			return e
		else:
			return {}
	elif kind in ["hidden","turn","control"]:
		return e
	e.id = _read()
	e.pos = _point()
	if e.id<0 or e.id>=count:
		return {}
	if kind=="hit":
		e.turn = _read()
		e.before = _read()
		e.remaining = _read()
	return e

func decode(words: PackedInt32Array,view: Rules,fog: bool) -> Dictionary:
	_data = words
	_at = 0
	_valid = true
	var packet := {"revision":_read(),"last_request":_read(),"rules":_read(),"team":_read(),
		"turn":_read(),"active":_read(),"winner":-1,"timing":[-1 if fog else 0,0],"units":[],"events":[]}
	var paused := _read()
	if paused not in [0,1] or (not fog and paused!=0) or packet.team not in [0,1] or packet.turn not in [view.turn,view.turn+1]:
		return {}
	if fog:
		packet.paused = bool(paused)
	var credits := _read()&0xffffffff
	credits |= _read()<<32
	var phases := _read()
	var grow: bool = packet.turn!=view.turn
	if phases!=view.reserves.commands[1].size()+int(grow and packet.team==1) or credits<0:
		return {}
	packet.economy = {"credits":credits,"phases":[],"control":[]}
	for i in phases:
		packet.economy.phases.append(_read())
	for i in view.terrain.income.size():
		packet.economy.control.append(_read())
	var previous := view.units.size()
	var count: int = previous+(view.config.roster.size() if grow else 0)
	for id in count:
		if fog:
			packet.units.append({})
		else:
			var side: int = view.reserves.sides[id] if id<previous else packet.team
			var index: int = view.reserves.types[id] if id<previous else id-previous
			packet.units.append({"team":side,"id":id,"code":view.config.roster[index].code})
	var last := -1
	while _valid:
		var id := _read()
		if id==-1:
			break
		if id<=last or id>=count:
			return {}
		last = id
		var unit: Dictionary = packet.units[id]
		var clock := 0
		match _read():
			0: unit.hp = 0
			1:
				unit.last = _point()
				unit.age = _read()
			2:
				unit.aboard = _read()
				unit.hp = _read()
				clock = (_read()&0xffffffff)|(_read()<<32)
			3:
				unit.pos = _point()
				unit.facing = _read()
				unit.hp = _read()
				var left := _read()
				if left!=-1:
					unit.left = left
				clock = (_read()&0xffffffff)|(_read()<<32)
			_: return {}
		if clock!=0:
			unit.primary_ready = clock
	while _valid and _at<words.size():
		var event := _event(fog,packet,count)
		if event.is_empty():
			return {}
		packet.events.append(event)
	return packet if _valid else {}
