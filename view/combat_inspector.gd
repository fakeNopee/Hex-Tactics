extends RefCounted

## Read only the board used for planning. Retain display rows, never a
## reference to a match, seat, order, weapon selection or fog authority.
const Hud := preload("res://view/hud.gd")
const Rules := Hud.Rules
const Terrain := Rules.Terrain
const Gun := Hud.Gun
const Volley := Gun.Volley
const Shell := Gun.Shell
const WIDTH := 428
const ROW := 26
var pages: Dictionary[String,Array] = {}
var tab := ""
var heading := ""
var offset := 0
var capacity := 1
var _rows: Array
var _key: Array = []
var _visible: Array[Vector2i] = []
var _previous: Array[Vector2i] = []

func _section(name: String) -> void:
	_rows = []
	pages[name] = _rows

func _line(left: String,right: String = "",tint: Color = Hud.PAPER) -> void:
	_rows.append([left,right,tint])

func _title(left: String,right: String = "",tint: Color = Hud.CYAN) -> void:
	_rows.append([left,right,tint,true])

func _hint(text: String) -> void:
	_line(text,"",Hud.MUTE)

static func _num(n: float) -> String:
	return str(int(n)) if n==int(n) else String.num(n,6)

static func _ground(game: Rules,p: Vector2i) -> String:
	var tile: Terrain.Cell = game.cells[p]
	var name: String = "Tower" if tile.tower else "Dense forest" if tile.dense else Terrain.GROUND[tile.ground]
	return name+(" + road" if tile.road else "")

static func _block(game: Rules,span: Terrain.Span) -> String:
	if span.obstacle==Terrain.Obstacle.DENSE:
		return game.label(span.forest_hex)+"  ·  "+_ground(game,span.forest_hex)
	var names := PackedStringArray()
	for p in span.hexes:
		if game.cells[p].level>=span.level:
			names.append(game.label(p))
	return " + ".join(names)+"  ·  level "+str(span.level)

func _terrain(game: Rules,p: Vector2i) -> void:
	var map := game.terrain
	_title(_ground(game,p),"Level %d" % game.cells[p].level)
	_line("Infantry / vehicle cover","%d%%  /  %d%%" % [map.cover(p,false),map.cover(p,true)])
	_line("Concealment","%d" % map.concealment(p,game.config.detection))
	if game.cells[p].tower:
		_line("Infantry rooftop","Level %d" % map.elevation(p,true))

func _detection(game: Rules,origin: Vector2i,p: Vector2i,profile: int,target: Dictionary) -> void:
	_section("Detection")
	var terrain := game.terrain
	var ground := profile<0
	var spec: Dictionary = {} if ground else game.config.roster[profile]
	var foot: bool = not ground and not spec.vehicle
	var target_foot: bool = not target.is_empty() and not target.vehicle
	var trace := terrain.sightline(origin,p,-1 if ground else int(spec.vision),foot,target_foot)
	var distance := Rules.distance(origin,p)
	_title("GROUND ONLY" if ground else spec.code+"   /   OBSERVER",game.label(origin))
	_line("Observer / target level","%d  →  %d" % [terrain.elevation(origin,foot),terrain.elevation(p,target_foot)])
	if ground:
		_hint("Height only. Tab selects a unit profile.")
	else:
		_line("Vision + height","%d + %d = %d" % [spec.vision,trace.budget-int(spec.vision),trace.budget])
		_line("Distance + light forest","%d + %d = %d" % [distance,trace.light_extra,trace.cost])
		_line("Dense screens / block at","%d  /  %d" % [trace.dense_count,terrain.preset.sight.dense_depth])
	if trace.first_block:
		_line("First obstruction",_block(game,trace.first_block),Hud.BAD)
	elif not trace.visible():
		_line("Sight cost exceeds vision","%d > %d" % [trace.cost,trace.budget],Hud.BAD)
	else:
		_line("Sightline","Clear",Hud.LIME)
		if trace.over_canopy:
			_line("Screens cleared from above",str(trace.over_canopy))
	_terrain(game,p)
	if ground:
		return
	if target.is_empty():
		_no_contact(game,p)
		return
	var tuning: Dictionary = game.config.detection
	var hide := terrain.concealment(p,tuning)
	var quiet := terrain.detection_limit(p,tuning,spec.optics,target.stealth)
	_title("QUIET TARGET",target.code+"  ·  "+game.label(p))
	_line("Base + optics","%d + %d" % [tuning.base,spec.optics])
	_line("Stealth + concealment","−%d − %d" % [target.stealth,hide])
	_line("Detection limit / sight cost","%d  /  %d" % [quiet,trace.cost])
	if distance<=1:
		_line("Adjacent","Always detected",Hud.LIME)
	elif not trace.visible():
		_line("Firing signature","Cannot restore sight",Hud.AMBER)
	elif quiet>=trace.cost:
		_line("This observer","Detects while quiet",Hud.LIME)
	else:
		_line("Signature needed","+%d" % (trace.cost-quiet),Hud.AMBER)
		_hint("Another observer may supply contact.")
	_hint("Profile test only. No firing bonus assumed.")

func _no_contact(game: Rules,p: Vector2i) -> void:
	if game is Hud.RulesView:
		for marker: Dictionary in game.last_seen:
			if marker.pos==p:
				_line("Last sighting only","Current unit unknown",Hud.AMBER)
				return
	_hint("No live contact here. Unit details unavailable.")

func _weapon(name: String,r: Volley.Round,hit: Volley) -> void:
	if not r:
		return
	var reach := "%d–%d" % [r.min_range,r.max_range]
	var state := "Selected" if r.selected else "Off"
	if not r.in_range:
		state = "Outside range"
	elif r.reloading:
		state = "Reloading"
	elif not r.selected and r.points==0:
		state = "No damage"
	elif (r==hit.ap and hit.he.selected) or (r==hit.he and hit.ap.selected):
		state = "Other round selected"
	var tint := Hud.LIME if r.selected else Hud.MUTE
	_title(name+"   ·   "+reach+" hexes",state,tint)
	if not r.available():
		return
	if hit.sector!="":
		var bonus := r.penetration-r.nominal
		var pen := "%d + %d = %d" % [r.nominal,bonus,r.penetration] if bonus else str(r.penetration)
		if r.penetration<hit.armor:
			_line("Penetration  "+pen,"Stopped by %d armor" % hit.armor,Hud.AMBER)
			return
		_line("Penetration  "+pen,"2 + %d − %d   ·   cap %d" % [r.penetration,hit.armor,r.cap])
	var loss := _num(hit.cover*r.cover_percent/100.0)
	var amount := _num(float(r.points)/Volley.SCALE)
	if r.selected and hit.per_weapon:
		amount += " → "+str(hit.contribution(r))
	_line("%d base  ×  (1 − %s%%)" % [r.base,loss],amount+" HP",tint)

func _direct(game: Rules,aim: Gun,shot: Gun.Check,p: Vector2i,target: Dictionary) -> void:
	_section("Damage")
	_title(aim.shooter+"   /   "+("PLANNED" if aim.planned else "DIRECT FIRE"),"%d hexes" % shot.distance)
	_line("Weapon reach","%d–%d hexes" % [aim.min_range,aim.max_range])
	if shot.trace.first_block:
		_line("First obstruction",_block(game,shot.trace.first_block),Hud.BAD)
	else:
		_line("Firing line","Clear   ·   %+.1f°" % shot.angle,Hud.LIME)
	if shot.status!=Gun.Status.CLEAR:
		var reason: String = ["","Too close","Beyond range","Blocked","Too high","Too low","Reloading","Infantry only"][shot.status]
		_line("Shot unavailable",reason,Hud.BAD)
		if shot.status in [Gun.Status.TOO_HIGH,Gun.Status.TOO_LOW]:
			_line("Gun pitch limits","−%d%%  /  +%d%%" % [aim.gun.depression_percent,aim.gun.elevation_percent])
	if not shot.volley:
		_terrain(game,p)
		if target.is_empty():
			_no_contact(game,p)
		elif target.team==game.team:
			_line("Friendly unit","No direct fire",Hud.AMBER)
		else:
			_line(target.code,"No legal volley",Hud.AMBER)
		return
	var hit := shot.volley
	var defense := "Infantry" if hit.sector=="" else hit.sector.capitalize()+" armor "+str(hit.armor)
	_line(target.code+"   ·   "+defense,"%d%% cover" % hit.cover)
	_title("%d DAMAGE" % hit.damage,"%d → %d HP" % [hit.hp,hit.remaining],Hud.LIME if hit.damage>0 else Hud.AMBER)
	var method := "each weapon" if hit.per_weapon else "summed volley"
	_line("Round "+method,game.config.damage.rounding)
	_line("Selected total","%s → %d HP" % [_num(float(hit.subtotal)/Volley.SCALE),hit.damage])
	_line("Selected firing signature","+%d" % hit.signature)
	_weapon("AP",hit.ap,hit)
	_weapon("HE",hit.he,hit)
	_weapon("Autocannon",hit.autocannon,hit)
	_weapon("Missile",hit.missile,hit)
	_weapon("Suppressed rifles" if aim.shooter=="SCT" else "Rifles",hit.rifles,hit)
	_weapon("Heavy AT" if aim.shooter=="HAT" else "Light AT",hit.light_at,hit)
	_weapon("MG",hit.mg,hit)
	if hit.ap:
		_hint("AP and HE share one gun. Auto favors AP on ties.")

func _blast(game: Rules,aim: Gun,shot: Gun.Check,p: Vector2i) -> void:
	_section("Blast")
	var he: Dictionary = game.config.howitzer
	_title("INDIRECT HE","%d hexes  ·  range %d–%d" % [shot.distance,aim.min_range,aim.max_range])
	_line("Center / ring 1 / ring 2","%d%%  /  %d%%  /  %d%%" % [he.center,he.inner,he.outer])
	_line("Penetration / vehicle cap","%d  /  %d" % [he.penetration,he.cap])
	_line("Cover applied / rounding","%d%%  /  %s" % [he.cover_percent,game.config.damage.rounding])
	_line("Firing signature","+%d" % he.signature)
	if shot.status!=Gun.Status.CLEAR:
		_line("Shot unavailable","Reloading" if aim.reloading else "Outside range",Hud.BAD)
		pages["Arc"] = _rows
		return
	_hint("Known units only. Blind hits stay unconfirmed.")
	var cells: Array = game.occupied.keys().filter(func(q: Vector2i) -> bool:
		return Rules.distance(p,q)<=Shell.MAX_RADIUS)
	cells.sort_custom(func(a: Vector2i,b: Vector2i) -> bool:
		var diff := Rules.distance(p,a)-Rules.distance(p,b)
		return diff<0 if diff else a<b)
	if cells.is_empty():
		_line("Blast area","No known units",Hud.AMBER)
	for q: Vector2i in cells:
		var unit := game.units[game.occupied[q]]
		var radius := Rules.distance(p,q)
		var info := Shell.Breakdown.new()
		var damage := Shell.damage(game,unit,radius,info)
		var friendly: bool = unit.team==game.team
		var text: String = ("Friendly " if friendly else "")+unit.code+"   ·   "+game.label(q)
		_title(text,"%d → %d HP" % [unit.hp,maxi(0,unit.hp-damage)],Hud.BAD if friendly else Hud.CYAN)
		var armor := "Top armor %d" % unit.armor.top if unit.vehicle else "Infantry"
		_line(armor+"   ·   ring %d" % radius,"%d%% cover" % info.cover)
		var loss := _num(info.cover*int(he.cover_percent)/100.0)
		_line("%d × %d%% × (1 − %s%%)" % [info.base,info.percent,loss],"%s → %d HP" % [_num(info.raw),damage])
	_section("Arc")
	_title("FLIGHT PREVIEW","Planned" if aim.planned else "Current")
	_line("Launch / landing",game.label(aim.origin)+"  →  "+game.label(p))
	_line("Rise above midpoint","%.1f levels" % Shell.rise(shot.distance,0.5))
	_hint("The firing player sees the full arc.")
	var sky: Array[int] = []
	_visible = Shell.path(game,aim.origin,p,game.team,true,sky)
	_title("CURRENT FRIENDLY SIGHT","%d hexes" % _visible.size())
	_hint("Cyan dots show sight from current positions.")
	_hint("Enemy observation remains private.")
	_line("Landing hex","In sight" if _visible.has(p) else "Blind",Hud.LIME if _visible.has(p) else Hud.AMBER)
	_spans(game,_visible,sky)

func _spans(game: Rules,trail: Array,sky: Array) -> void:
	var start := 0
	for i in trail.size():
		if i+1<trail.size() and (sky.is_empty() or not (sky[i+1]&Shell.BREAK)):
			continue
		var ends := game.label(trail[start])
		if start!=i:
			ends += "  →  "+game.label(trail[i])
		_line("Visible stretch",ends,Hud.CYAN)
		start = i+1

func _last(game: Rules,report: Dictionary) -> void:
	_section("Last HE")
	_title("OBSERVED FLIGHT","Turn %d" % report.turn)
	_line("Impact",game.label(report.pos) if report.pos!=Rules.NONE else "Unobserved")
	_line("Flight hexes",str(report.trail.size()))
	_previous.assign(report.trail)
	_spans(game,_previous,report.get("sky",[]))
	_hint("Cyan dots mark observed hexes only.")
	_hint("A trail alone cannot spot a gun.")
	_title("CONFIRMED HITS",str(report.hits.size()))
	for hit: Dictionary in report.hits:
		_line(game.label(hit.pos),"%d → %d HP" % [hit.before,hit.remaining],Hud.AMBER)

func update(game: Rules,origin: Vector2i,p: Vector2i,profile: int,aim: Gun,shot: Gun.Check,report: Dictionary) -> void:
	# Pointer motion within one hex must not rescan a long shell path.
	var selection := shot.volley.selection() if shot and shot.volley else {}
	var key := [game.get_instance_id(),game.revision,origin,p,profile,aim.get_instance_id() if aim else 0,selection]
	if key==_key:
		return
	_key = key
	pages.clear()
	_visible.clear()
	_previous.clear()
	var previous := heading
	heading = game.label(origin)+"   →   "+game.label(p)
	if game.cells.has(origin) and game.cells.has(p) and p!=origin:
		var target: Dictionary = game.units[game.occupied[p]] if game.occupied.has(p) else {}
		if aim and shot:
			if aim.shooter=="SPG":
				_blast(game,aim,shot,p)
			else:
				_direct(game,aim,shot,p,target)
		_detection(game,origin,p,profile,target)
	else:
		_section("Blast" if aim and aim.shooter=="SPG" else "Damage" if aim else "Detection")
		_title("CHOOSE A LINE")
		if origin==Rules.NONE:
			_hint("Click a starting hex to place the observer.")
		else:
			_hint("Hover over a different hex to inspect it.")
		_hint("Click a target to pin it." if aim else "Right-click the destination to pin it.")
		_hint("Tab cycles contacts." if aim else "Tab changes the observer profile.")
		if aim:
			if aim.shooter=="SPG":
				pages["Arc"] = _rows
			pages["Detection"] = _rows
	if report.get("kind")=="shell" and report.turn+1==game.turn:
		_last(game,report)
	if not pages.has(tab):
		tab = pages.keys()[0]
	if heading!=previous and tab!="Last HE":
		offset = 0

func scroll(count: int) -> void:
	offset = clampi(offset+count,0,maxi(0,pages[tab].size()-capacity))

func action(key: String) -> bool:
	if pages.has(key):
		tab = key
		offset = 0
	elif key=="More":
		scroll(capacity)
	elif key=="Previous":
		scroll(-capacity)
	else:
		return false
	return true

func draw_marks(h: Hud) -> void:
	if tab not in ["Arc","Last HE"]:
		return
	var radius := clampf(h.size.y/h.host.cam.size*0.18,2,6)
	for p in (_visible if tab=="Arc" else _previous):
		var at := h.screen(p)
		h.draw_circle(at,radius+1.5,Hud.INK,true,-1,true)
		h.draw_circle(at,radius,Hud.CYAN,true,-1,true)

func draw(h: Hud) -> void:
	var x := 18.0
	var y := 90.0 if h.clock_rect==Rect2() or h.clock_rect.position.x>x+WIDTH else 146.0
	var bottom := h.size.y-120-(Hud.VOLLEY_HEIGHT if h.host.pinned_volley() else 0)
	var rows: Array = pages[tab]
	capacity = maxi(1,floori((bottom-y-118)/ROW))
	var paged := rows.size()>capacity
	if paged:
		capacity = maxi(1,capacity-2)
	scroll(0)
	var count := mini(capacity,rows.size())
	var height := 118+count*ROW+(52 if paged else 0)
	h.inspector_rect = Rect2(x,y,WIDTH,height)
	h.draw_rect(h.inspector_rect,Hud.INK)
	h.draw_rect(h.inspector_rect,Hud.LINE,false,1)
	h.panel(x,y,WIDTH,3,Hud.CYAN)
	h.label(x+15,y+36,"AIM" if h.host.aim else "SIGHT",15,Hud.CYAN)
	h.label(x+102,y+36,"Artillery" if tab=="Last HE" else heading,17)
	h.button(x+WIDTH-135,y+9,122,"Inspect",true,"   F2")
	var width := (WIDTH-24.0)/pages.size()
	var col := x+14
	for title: String in pages:
		h.button(col,y+59,width-5,title,title==tab)
		col += width
	var line := y+110
	for i in range(offset,offset+count):
		var row: Array = rows[i]
		var header := row.size()==4
		var pt := 15 if header else 16
		var ink: Color = row[2]
		if header:
			h.panel(x+8,line,WIDTH-16,ROW,Color("22383c"))
			h.panel(x+8,line,3,ROW,ink)
		while pt>12 and h.font.get_string_size(row[0]+row[1],HORIZONTAL_ALIGNMENT_LEFT,-1,pt).x>WIDTH-48:
			pt -= 1
		h.label(x+17,line+18,row[0],pt,ink if header or row[1]=="" else Hud.MUTE)
		var length := h.font.get_string_size(row[1],HORIZONTAL_ALIGNMENT_LEFT,-1,pt).x
		h.label(x+WIDTH-17-length,line+18,row[1],pt,ink)
		line += ROW
	if paged:
		h.label(x+17,line+32,"%d–%d of %d" % [offset+1,offset+count,rows.size()],15,Hud.MUTE)
		if offset>0:
			h.button(x+178,line+5,118,"Previous")
		if offset+count<rows.size():
			h.button(x+304,line+5,110,"More")
