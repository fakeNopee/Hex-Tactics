extends RefCounted

## Map files describe geography only. The flat array is row-major, with three
## outgoing edges (east, southeast, southwest) stored once at each cell.
const FORMAT := "Hex Tactics map 1"
const EXTENSION := ".hexmap.json"
const DIR := [Vector2i(1,0),Vector2i(0,1),Vector2i(-1,1),Vector2i(-1,0),Vector2i(0,-1),Vector2i(1,-1)]
const GROUND := ["open","forest","forest","rock","buildings","buildings","river","bridge","ford"]
const NAMES := ["Open ground","Forest","Dense forest","Rock","Buildings","Tower","River","Bridge","Ford"]
enum { KIND, HEIGHT, ZONE, DEPLOY, ROAD, CLIFF, STYLE, STRIDE }
enum { OPEN, FOREST, DENSE, ROCK, BUILDING, TOWER, RIVER, BRIDGE, FORD }
const NO_HEX := Vector2i(-9999,-9999)
var title := "Untitled"
var base := "Mud Valley"
var width: int
var height: int
var tiles := PackedInt32Array()
var zones: Array = []
var spawns: Array = [-1,-1]

func shift(r: int) -> int:
	return ceili(r/2.0) if r>0 and base=="Three Crossings" else floori(r/2.0)

func point(i: int) -> Vector2i:
	if i<0 or i>=width*height:
		return NO_HEX
	var r := floori(float(i)/width)-(height>>1)
	return Vector2i(i%width-(width>>1)-shift(r),r)

func index(p: Vector2i) -> int:
	var x := p.x+shift(p.y)+(width>>1)
	var y := p.y+(height>>1)
	return y*width+x if x>=0 and x<width and y>=0 and y<height else -1

func label(i: int) -> String:
	if i<0:
		return "—"
	var col := i%width+1
	var letters := ""
	while col>0:
		letters = String.chr(65+(col-1)%26)+letters
		col = floori((col-1)/26.0)
	return letters+str(1+floori(float(i)/width))

func read(i: int,layer: int) -> int:
	return tiles[i*STRIDE+layer]

func blank(w: int,h: int) -> void:
	width = w
	height = h
	tiles.resize(w*h*STRIDE)
	tiles.fill(0)
	for i in w*h:
		tiles[i*STRIDE+HEIGHT] = 1
		tiles[i*STRIDE+ZONE] = -1
		tiles[i*STRIDE+DEPLOY] = -1
	zones = [["West",2],["East",2]]
	spawns = [-1,-1]

func snapshot() -> Dictionary:
	return {"tiles":tiles.duplicate(),"zones":zones.duplicate(true),"spawns":spawns.duplicate()}

func restore(state: Dictionary) -> void:
	tiles = state.tiles.duplicate()
	zones = state.zones.duplicate(true)
	spawns = state.spawns.duplicate()

func document() -> Dictionary:
	return {"format":FORMAT,"title":title,"base":base,"width":width,"height":height,
		"tiles":Array(tiles),"zones":zones.duplicate(true),"spawns":spawns.duplicate()}

static func valid_name(value: Variant,maximum: int) -> bool:
	if not value is String or value=="" or value!=value.strip_edges() or value.length()>maximum:
		return false
	for i in value.length():
		var code: int = value.unicode_at(i)
		if code<32 or (code>=127 and code<=159) or (code>=0x2028 and code<=0x202e) or (code>=0x2066 and code<=0x2069):
			return false
	return true

static func integer(value: Variant,low: int,high: int) -> bool:
	return (value is int or value is float) and value>=low and value<=high and floorf(value)==value

## Decode into a fresh object. Incomplete layouts are legal drafts, but bad
## types, unrecognized fields and edges leaving the map are never legal.
func decode(data: Variant) -> bool:
	if not data is Dictionary or data.size()!=8 or not data.get("format") is String or data.format!=FORMAT \
			or not data.get("base") is String \
			or not valid_name(data.get("title"),24) or data.get("base") not in ["Three Crossings","Mud Valley","Mud Valley XL"] \
			or not integer(data.get("width"),15,150) or not integer(data.get("height"),11,90) \
			or not data.get("zones") is Array or not data.get("spawns") is Array or not data.get("tiles") is Array:
		return false
	width = int(data.width)
	height = int(data.height)
	base = data.base
	title = data.title
	if data.spawns.size()!=2 or data.zones.size()>15 or (base=="Three Crossings" and width==150) or data.tiles.size()!=STRIDE*width*height:
		return false
	zones = []
	var names := {}
	for row: Variant in data.zones:
		if not row is Array or row.size()!=2 or not valid_name(row[0],14) or names.has(row[0].to_lower()) \
				or not integer(row[1],0,999):
			return false
		names[row[0].to_lower()] = true
		zones.append([row[0],int(row[1])])
	for side in 2:
		if not integer(data.spawns[side],-1,width*height-1):
			return false
		spawns[side] = int(data.spawns[side])
	var low := [0,0,-1,-1,0,0,0]
	var high := [GROUND.size()-1,4,zones.size()-1,1,7,7,3]
	tiles.resize(data.tiles.size())
	for j in tiles.size():
		if not integer(data.tiles[j],low[j%STRIDE],high[j%STRIDE]):
			return false
		tiles[j] = int(data.tiles[j])
	for i in width*height:
		var mask := read(i,ROAD)|read(i,CLIFF)
		for d in 3:
			if mask&(1<<d) and index(point(i)+DIR[d])<0:
				return false
	return true
