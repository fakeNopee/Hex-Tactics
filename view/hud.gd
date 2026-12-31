extends Control
## Screen-space tactical markers. Map and camera state live in the controller.
const Field := preload("res://view/field.gd")
const Rules := preload("res://simulation/match.gd")
const Terrain := Rules.Terrain
const INK := Color("102024")
const PAPER := Color("eef4ef")
const MUTE := Color("acc0bf")
const LIME := Color("caf681")
const BAD := Color("ff9381")
const AMBER := Color("ffd181")
const CYAN := Color("91ebee")
const LINE := Color("465859")
var host: Node3D
var buttons: Dictionary = {}
var markers: Dictionary = {}
var log_rect := Rect2()
var font := ThemeDB.fallback_font

func label(x: float,y: float,caption: String,pt: int=17,tint: Color=PAPER,centered: bool=false) -> void:
	if centered:
		x -= font.get_string_size(caption,HORIZONTAL_ALIGNMENT_LEFT,-1,pt).x/2
	draw_string(font,Vector2(x,y),caption,HORIZONTAL_ALIGNMENT_LEFT,-1,pt,tint)

func panel(x: float,y: float,w: float,h: float,col: Color) -> void:
	draw_rect(Rect2(x,y,w,h),col)

func button(x: float,y: float,w: float,title: String,on: bool=false,suffix: String="") -> void:
	var rect := Rect2(x,y,w,42)
	buttons[title] = rect
	var hovered := rect.has_point(get_local_mouse_position())
	draw_rect(rect,LIME if on else Color("36494c") if hovered else Color("213336"))
	draw_rect(rect,PAPER if hovered else LIME if on else LINE,false,1)
	label(x+w/2,y+27,title+suffix,16,INK if on else PAPER,true)

func hit(p: Vector2) -> String:
	for key: String in buttons:
		if buttons[key].has_point(p):
			return key
	return ""

func unit_hit(p: Vector2, fallback: int) -> int:
	for id: int in markers:
		if markers[id].has_point(p):
			return id
	return fallback

func blocked(p: Vector2) -> bool:
	return p.y<76 or p.y>size.y-108 or log_rect.has_point(p) or hit(p)!=""

func screen(p: Vector2i) -> Vector2:
	return host.cam.unproject_position(host.field.anchor(p))

func heading(p: Vector2i,side: int) -> Vector2:
	# Facing is horizontal even when a neighboring pad is on another level.
	var target: Vector3 = host.field.anchor(p)+Field.point(Rules.DIR[side])
	return (host.cam.unproject_position(target)-screen(p)).normalized()

func hex(p: Vector2i,fill: Color,stroke: Color,width: float=1.5) -> void:
	var pts := PackedVector2Array()
	for i in range(6):
		pts.append(host.cam.unproject_position(host.field.anchor(p)+Field.corner(i,Field.PAD)))
	draw_colored_polygon(pts,fill)
	pts.append(pts[0])
	draw_polyline(pts,stroke,width,true)

func facing_line(side: int) -> PackedVector2Array:
	var p: Vector2i = host.game.units[host.selected].pos
	var center := screen(p)
	var axis := heading(p,side)
	var radius := maxf(76,size.y/host.cam.size*Field.SQ*0.92)
	return PackedVector2Array([center+axis*radius*0.43,center+axis*radius])

func facing_hit(pixel: Vector2) -> int:
	var best := 14.0
	var side := -1
	for i in range(6):
		var ray := facing_line(i)
		var d := pixel.distance_to(Geometry2D.get_closest_point_to_segment(pixel,ray[0],ray[1]))
		if d < best:
			best = d
			side = i
	return side

func draw_facing() -> void:
	var hovered := facing_hit(get_local_mouse_position())
	for i in range(6):
		var ray := facing_line(i)
		var dir := ray[0].direction_to(ray[1])
		var tail := ray[1]-dir*13
		var fin := dir.orthogonal()*9
		var tip := PackedVector2Array([tail+fin,ray[1],tail-fin])
		var col := CYAN if i == host.game.units[host.selected].facing else PAPER
		if i == host.facing or i == hovered:
			col = LIME
		var width := 7.0 if i == hovered or i == host.facing else 4.0
		for outline in [true,false]:
			var stroke := INK if outline else col
			var weight := width+5 if outline else width
			draw_polyline(ray,stroke,weight,true)
			draw_polyline(tip,stroke,weight,true)

func _draw() -> void:
	if not host:
		return
	buttons.clear()
	var game: RefCounted = host.game
	markers.clear()
	log_rect = Rect2()
	var w := size.x
	var h := size.y
	var selected: int = host.selected
	var px: float = h/host.cam.size
	var team: Color = Field.TEAMS[game.team]
	var accent := CYAN if host.reverse else LIME
	if not host.sight_mode and not host.rotate_mode:
		for p: Vector2i in host.reachable:
			if not game.occupied.has(p):
				hex(p,Color(0.53,0.94,1,0.16),Color("b1d6cc"))
	if not host.sight_mode and not host.rotate_mode and host.hover!=Rules.NONE:
		hex(host.hover,Color(1,1,1,0.1),PAPER,2)
	if selected>=0 and not host.sight_mode:
		hex(game.units[selected].pos,Color(0.9,1,0.4,0.15),accent,3)
	if host.swapping>=0 and not host.sight_mode:
		hex(game.units[host.swapping].pos,Color(0.8,1,0.7,0.13),LIME,3)
	for i in range(game.units.size()):
		if host.sight_mode or (host.rotate_mode and i == selected):
			continue
		var u: Dictionary = game.units[i]
		var at := screen(u.pos)
		var col: Color = Field.TEAMS[u.team]
		var dir := heading(u.pos,u.facing)
		var base := at+dir*px*0.68
		draw_colored_polygon(PackedVector2Array([base+dir*11,base-dir.orthogonal()*6,base+dir.orthogonal()*6]),col)
		if px<22:
			draw_circle(at,6,col)
			continue
		var several := px>42
		var text: String = u.code+("  "+str(int(u.hp)) if several else "")
		var bw := 78 if several else 44
		var top := at.y-px*0.53-20
		markers[i] = Rect2(at.x-bw/2.0,top,bw,23)
		panel(at.x-bw/2.0,top,bw,23,INK)
		panel(at.x-bw/2.0,top,4,23,col)
		label(at.x+2,top+17,text,14,col,true)
	if host.sight_mode:
		draw_sight_map()
	elif not host.route.is_empty():
		var a := screen(game.units[selected].pos)
		if host.review.error=="":
			var last: Vector2i = host.route.back()
			var end := screen(last)
			var direction := heading(last,host.review.facing)
			var arrow := end+direction*maxf(21,px*0.52)
			draw_colored_polygon(PackedVector2Array([arrow+direction*10,arrow-direction.orthogonal()*6,arrow+direction.orthogonal()*6]),accent)
		var check: Dictionary = host.review
		for i in range(host.route.size()):
			var b := screen(host.route[i])
			var col := BAD if check.bad>=0 and i>=check.bad else accent
			var v := (b-a).normalized()
			draw_line(a+v*px*0.28,b,INK,7,true)
			draw_line(a+v*px*0.28,b,col,3,true)
			var tip := a.lerp(b,0.42+fmod(Time.get_ticks_msec()/1700.0,0.25))
			draw_polyline(PackedVector2Array([tip-v*8+v.orthogonal()*6,tip,tip-v*8-v.orthogonal()*6]),col,3,true)
			var count := str(check.balances[i]) if i < check.balances.size() else "×"
			draw_circle(b,14,INK)
			label(b.x,b.y+5,count,15,col,true)
			a=b
	if host.rotate_mode and not host.sight_mode:
		draw_facing()
	panel(0,0,w,76,INK)
	panel(0,74,w,2,team)
	for j in range(3):
		var a := Vector2(26+j*10,49)
		draw_line(a,a+Vector2(12,-24),LIME,6,true)
	label(80,46,"HEX TACTICS",23)
	if host.session and host.session.live:
		label(265,45,"YOU   /   BLUE HOST" if host.session.seat == 0 else "YOU   /   RED GUEST",15,LIME)
		if host.session.encrypted:
			label(438,45,"ONLINE  /  DTLS" if host.session.online else "DTLS",14,CYAN)
		draw_log(game)
	else:
		label(265,45,game.terrain.preset.name.to_upper(),15,MUTE)
	label(w/2-77,45,"TURN  %02d" % game.turn,17,PAPER,true)
	panel(w/2-14,18,162,39,team)
	label(w/2+67,44,"BLUE  /  ACTIVE" if game.team==0 else "RED  /  ACTIVE",16,INK,true)
	button(w-414,17,122,"Sight",host.sight_mode,"   L")
	button(w-278,17,100,"Home")
	button(w-165,17,141,"Controls",false,"   F1")
	var y := h-108
	panel(0,y,w,108,INK)
	if host.sight_mode:
		draw_sight_panel(game,y)
		return
	panel(24,y+18,5,72,team)
	var status: String = host.message
	if selected>=0:
		var u: Dictionary = game.units[selected]
		label(44,y+36,game.label(u.pos)+"    /    "+u.code+"    /    "+str(int(u.hp))+" HP",15,team)
		label(44,y+73,u.name,22)
		label(336,y+36,"MOVEMENT",14,MUTE)
		label(336,y+73,"%d / %d MP" % [u.left,u.mp],22,accent)
		if u.vehicle:
			button(496,y+15,118,"Reverse",host.reverse,"   V")
		button(627,y+15,108,"Facing",host.rotate_mode,"   F")
		if status=="":
			status = "Right-click a hex or drag a route from your unit"
	elif not host.input_enabled():
		label(44,y+44,"Opponent’s turn",22)
		label(44,y+73,"Waiting for " + ("Blue" if game.team == 0 else "Red"),16,MUTE)
	else:
		label(44,y+44,"Select a friendly unit",22)
		label(44,y+73,"Left-click a team marker",16,MUTE)
	if host.swapping>=0:
		status = "Swap   %s %d MP  /  %s %d MP   •   %d MP left" % [game.units[selected].code,host.review.first,game.units[host.swapping].code,host.review.second,game.units[selected].left-host.review.first]
		if host.review.error != "":
			status = host.review.error
			accent = BAD
	elif not host.route.is_empty():
		if host.review.error!="":
			status = host.review.error
			accent = BAD
		else:
			status = ("Reverse" if host.reverse else "Move")+" to "+game.label(host.route.back())+"    /    "+str(host.review.balances.back())+" MP left"
	elif host.facing>=0:
		status = "%d MP   /   Enter or click again to confirm" % game.turn_price(selected,host.facing)
		if game.turn_price(selected,host.facing)>game.units[selected].left:
			status = "Not enough MP for this facing"
			accent = BAD
	elif host.rotate_mode:
		status = "Click a line   /   %d MP   •   Cyan is current" % int(game.config.turn_cost)
	label(496,y+86,status,16,accent)
	var preview: bool = not host.route.is_empty() or host.swapping>=0 or host.facing>=0
	if preview or host.rotate_mode:
		button(w-482,y+32,100,"Cancel")
		var facing_ok: bool = host.facing < 0 or (game.turn_price(selected,host.facing)>0 and game.turn_price(selected,host.facing)<=game.units[selected].left)
		if preview and facing_ok and (host.review.is_empty() or host.review.error==""):
			button(w-370,y+32,151,"Confirm",true,"   Enter")
	if host.input_enabled():
		button(w-195,y+32,171,"End turn",not preview,"   Space")
	draw_terrain(game,y,selected)
	if host.diagnostics and not host.session:
		panel(20,94,384,146,INK)
		label(36,121,"DEVELOPER   /   LOCAL    •    F3",16,LIME)
		label(36,149,"Orders %d   /   Active ID %d   /   FPS %d" % [game.orders.size(),game.active,Engine.get_frames_per_second()],16)
		label(36,177,"Hexes %d   /   Units %d   /   %s" % [game.cells.size(),game.units.size(),str(host.hover) if host.hover!=Rules.NONE else "—"],16)
		label(36,205,"Last order   /   "+("—" if game.orders.is_empty() else str(game.orders.back().kind)),16)
	if host.help:
		buttons.clear()
		panel(0,0,w,h,Color(0.02,0.06,0.07,0.78))
		if host.online_seat >= 0:
			draw_online()
			return
		if host.entering_code or (host.session and not host.session.live):
			draw_connection()
			return
		var x := w/2-354
		y = h/2-288
		panel(x,y,708,576,INK)
		label(x+32,y+51,"FIELD MANUAL    /    MOVEMENT & SIGHT",24,LIME)
		var rows := ["Left click|Select a friendly unit or clear selection","Right click|Preview a route or an adjacent friendly swap","Right drag|Trace from your unit. Drag back to undo a step.","Enter  /  repeat click|Confirm the current order","Esc  /  Backspace|Cancel the preview","V  /  Reverse|Reverse with a vehicle. Costs 1 extra MP per hex.","F  /  Facing|Click a line, then Enter or click again. Costs 1 MP.","Space|End turn or pass. Only one unit acts per turn.","WASD  /  middle drag|Pan the camera","Wheel  /  Q E|Zoom to cursor or rotate by 60 degrees","Alt + middle drag|Orbit and tilt. Home resets the view.","Hold I|Inspect elevation and compare terrain costs."]
		rows.append("L  /  Tab|Inspect vision. Tab changes observer. Esc exits.")
		if host.session:
			rows.append("Online|One-hour test. Leave ends the session." if host.session.online else "Localhost|Only your seat can act. Leave returns to local play.")
		for i in range(rows.size()):
			var pair: PackedStringArray = rows[i].split("|")
			label(x+32,y+90+i*27,pair[0],16,CYAN)
			label(x+237,y+90+i*27,pair[1],16)
		if host.session:
			button(x+32,y+503,140,"Leave")
			if host.session.online and host.session.seat == 0:
				label(x+32,y+468,"After leaving, disable the UDP tunnel in playit.",16,CYAN)
		else:
			button(x+32,y+448,206,"Host Online",true)
			button(x+250,y+448,228,"Join Online",true)
			label(x+509,y+475,"PLAYIT   /   DTLS",15,CYAN)
			button(x+32,y+503,106,"Restart")
			button(x+150,y+503,88,"Host")
			button(x+250,y+503,124,"Host DTLS")
			button(x+386,y+503,92,"Join")
		button(x+510,y+503,166,"Resume",true,"   Esc")

func _sight_ray(a: Vector2,b: Vector2,trace: Terrain.Trace,width: float) -> void:
	var hit := a.lerp(b,trace.hit_fraction)
	draw_line(a,hit,INK,width+4,true)
	draw_line(a,hit,LIME if trace.first_block or trace.visible() else AMBER,width,true)
	if trace.first_block:
		draw_line(hit,b,INK,width+3,true)
		draw_dashed_line(hit,b,BAD,width,10)
		for dy in [-1,1]:
			var arm := Vector2(6,6*dy)
			draw_line(hit-arm,hit+arm,INK,7,true)
			draw_line(hit-arm,hit+arm,BAD,3,true)
	for endpoint: Vector2 in [a,b]:
		draw_circle(endpoint,7,INK)
		draw_circle(endpoint,4,CYAN if endpoint==a else PAPER)

func _hex_tag(p: Vector2i,side: int,col: Color) -> void:
	var at := screen(p)
	var x := at.x+side*clampf(size.y/host.cam.size*0.84,33,78)
	panel(x-26,at.y-12,52,24,INK)
	label(x,at.y+5,host.game.label(p),15,col,true)

func draw_sight_map() -> void:
	var trace: Terrain.Trace = host.sight
	for p: Vector2i in host.vision:
		hex(p,Color(LIME,0.12),Color(LIME,0.74),1.5)
	if host.hover != Rules.NONE and host.hover != host.sight_from and (not trace or host.hover != trace.finish):
		hex(host.hover,Color(PAPER,0.10),PAPER,2)
		_hex_tag(host.hover,1,PAPER)
	if not trace:
		if host.sight_from != Rules.NONE:
			hex(host.sight_from,Color(CYAN,0.18),CYAN,3)
			_hex_tag(host.sight_from,-1,CYAN)
		return
	for part in trace.spans:
		var color := BAD if part.blocked else CYAN
		if not part.blocked and part.obstacle in [Terrain.Obstacle.LIGHT,Terrain.Obstacle.DENSE]:
			color = AMBER
		for p in part.hexes:
			if p == trace.start or p == trace.finish:
				continue
			hex(p,Color(color,0.28 if part.blocked else 0.10),color,2 if part.blocked else 1)
	hex(trace.start,Color(CYAN,0.14),CYAN,3)
	var end_color := PAPER if trace.visible() else BAD if trace.first_block else AMBER
	hex(trace.finish,Color(end_color,0.12),end_color,3)
	var a: Vector2 = host.cam.unproject_position(host.field.anchor(trace.start,trace.eye))
	var b: Vector2 = host.cam.unproject_position(host.field.anchor(trace.finish,trace.eye))
	draw_line(screen(trace.start),a,CYAN,2)
	draw_line(screen(trace.finish),b,PAPER,2)
	_sight_ray(a,b,trace,3)
	var side := 1 if b.x >= a.x else -1
	_hex_tag(trace.start,-side,CYAN)
	_hex_tag(trace.finish,side,PAPER)

func _profile(trace: Terrain.Trace,x: float,y: float,w: float) -> void:
	var base := y+85
	var ceiling := 4+trace.eye
	for part in trace.spans:
		ceiling = maxf(ceiling,part.canopy)
	var scale_y := 63.0/ceiling
	for level: int in [0,2,4]:
		var row := base-scale_y*level
		label(x-23,row+5,str(level),13,MUTE)
		draw_line(Vector2(x,row),Vector2(x+w,row),LINE)
	for part in trace.spans:
		var left := x+w*part.enter/trace.ticks
		var right := x+w*part.leave/trace.ticks
		var top := base-scale_y*part.level
		var tint: Color = BAD if part.blocked else Field.COLORS[part.level]
		panel(left,top,maxf(1,right-left-1),base-top+5,Color(tint,0.62))
		draw_line(Vector2(left,top),Vector2(right,top),tint,2)
		if part.canopy>0:
			var crown := base-scale_y*part.canopy
			var dense: bool = host.game.cells[part.forest_hex].dense
			var trees := Color("288167") if dense else Color("81aa4e")
			if part.blocked:
				trees = BAD
			panel(left,crown,maxf(1,right-left-1),top-crown,Color(trees,0.36))
			var count := floori((right-left)/(11 if dense else 18))
			for i in range(count):
				var cx := left+(i+0.5)*(right-left)/count
				var points := PackedVector2Array([Vector2(cx-6,top),Vector2(cx,crown+2),Vector2(cx+6,top)])
				draw_colored_polygon(points,trees)
			draw_line(Vector2(left,crown),Vector2(right,crown),trees.lightened(0.35),2)
		if part.hexes.size() == 2:
			# The lower of two edge heights determines clearance by default.
			# Show the taller neighbor as a translucent outline.
			for p in part.hexes:
				var level: int = host.game.cells[p].level
				if level > part.level:
					var upper := base-scale_y*level
					panel(left,upper,right-left,top-upper,Color(CYAN,0.12))
					draw_dashed_line(Vector2(left,upper),Vector2(right,upper),CYAN,1.5,6)
	var a := Vector2(x,base-scale_y*(trace.spans.front().level+trace.eye))
	var b := Vector2(x+w,base-scale_y*(trace.spans.back().level+trace.eye))
	_sight_ray(a,b,trace,2)

func draw_sight_panel(game: Rules,y: float) -> void:
	var trace: Terrain.Trace = host.sight
	var pinned: bool = host.sight_pin != Rules.NONE
	var origin: Vector2i = host.sight_from
	var base: int = host.base_vision()
	panel(24,y+18,5,72,CYAN)
	var caption := ("GROUND ONLY" if base<0 else "VISION")+"    /    "+("PINNED" if pinned else "LIVE")
	if base>=0 and origin!=Rules.NONE:
		caption += "    /    %d IN VIEW" % host.vision.size()
	if trace and trace.spans.any(func(part: Terrain.Span) -> bool: return part.hexes.size()==2):
		caption += "    /    EDGE"
	label(45,y+32,caption,14,CYAN)
	if trace:
		var count := Rules.distance(trace.start,trace.finish)
		var ends := "%s  →  %s    /    %d %s" % [game.label(trace.start),game.label(trace.finish),count,"hex" if count==1 else "hexes"]
		if trace.light_extra and not trace.first_block:
			ends += "  +  %d forest" % trace.light_extra
		label(45,y+59,ends,17)
		if trace.first_block and trace.first_block.obstacle==Terrain.Obstacle.DENSE:
			label(45,y+87,"Dense forest at "+game.label(trace.first_block.forest_hex),21,BAD)
		elif trace.first_block:
			var names := PackedStringArray()
			for p in trace.first_block.hexes:
				if game.cells[p].level >= trace.first_block.level:
					names.append(game.label(p))
			label(45,y+87,"Blocked by "+" + ".join(names),21,BAD)
		elif not trace.visible():
			label(45,y+87,"Out of range    %d / %d" % [trace.cost,trace.budget],21,AMBER)
		elif base < 0:
			label(45,y+87,"Clear over terrain",21,LIME)
		else:
			var result := "In view"
			if trace.over_canopy and not trace.light_extra and not trace.dense_count:
				result = "Above canopy"
			elif trace.dense_count:
				result = "Through dense forest"
			label(45,y+87,"%s    %d / %d" % [result,trace.cost,trace.budget],21,LIME)
		_profile(trace,433,y,size.x-860)
	else:
		label(45,y+68,"Click a starting hex" if origin==Rules.NONE else "From "+game.label(origin),22)
		label(411,y+48,"Hover over a second hex to see the terrain profile.",18)
		label(411,y+77,"Ground height only. Range and trees are ignored." if base<0 else "Green outlines show visible ground. Detection is separate.",16,MUTE)
	var x := size.x-380
	button(x,y+10,150,"Observer",false,"   Tab")
	var role: String = game.config.roster[host.observer].name if base>=0 else "Ground only"
	label(x+167,y+25,role,16,CYAN)
	var stats := "Unlimited range" if base<0 else "%d vision" % base
	if base>=0 and origin!=Rules.NONE:
		var bonus := game.terrain.vision_range(origin,base)-base
		if bonus:
			stats += " + %d height" % bonus
	label(x+167,y+47,stats,15,MUTE)
	label(x,y+76,"Left   Set start     /     Right   "+("Unpin target" if pinned else "Pin target"),16)
	label(x,y+98,"L or Esc   Return to play",15,MUTE)

func draw_terrain(game: Rules,y: float,selected: int) -> void:
	var p: Vector2i = host.hover
	var location := "%d × %d   /   %s" % [game.width,game.height,game.terrain.preset.name]
	var inspect: bool = Input.is_key_pressed(KEY_I) and not host.help
	if p != Rules.NONE:
		location = game.label(p)+"   /   "+game.terrain.describe(p)
		if game.occupied.has(p):
			location += "   /   "+game.units[game.occupied[p]].name
		elif selected >= 0:
			var a: Vector2i = game.units[selected].pos
			if Rules.distance(a,p)==1:
				var step := game.cost(selected,a,p,host.reverse)
				if step == Rules.BLOCKED:
					location += "   /   Cliff blocked"
				elif game.terrain.flags(a,p) & Rules.Terrain.ROAD:
					location += "   /   Road step %d MP" % step
				else:
					location += "   /   Off-road step %d MP" % step
	if inspect:
		for cell: Vector2i in game.cells:
			if game.occupied.has(cell) or cell in host.route:
				continue
			var at := screen(cell)
			if at.x < 14 or at.x > size.x-14 or at.y < 90 or at.y > y-14 or log_rect.has_point(at):
				continue
			var level := game.terrain.cells[cell].level
			if level == 1 and p != cell:
				continue
			draw_circle(at,10,INK)
			label(at.x,at.y+5,str(level),14,CYAN,true)
		if p != Rules.NONE:
			var ground := game.terrain.cells[p].ground
			var table: Dictionary = game.terrain.preset.costs
			panel(20,y-183,364,132,INK)
			label(35,y-156,"OFF-ROAD",14,CYAN)
			label(164,y-156,"ENTRY",14,MUTE)
			label(247,y-156,"PER LEVEL ↑",14,MUTE)
			var i := 0
			for mode: String in ["tracks","wheels","foot"]:
				var ink := LIME if selected >= 0 and game.units[selected].mobility==mode else PAPER
				var row := y-128+28*i
				label(35,row,["Tracked","Wheeled","Infantry"][i],16,ink)
				label(164,row,"%d MP" % table[mode][ground],16,ink)
				label(247,row,"+%d MP" % table[mode].uphill,16,ink)
				i += 1
	else:
		location += "   /   Hold I"
	panel(20,y-49,font.get_string_size(location,HORIZONTAL_ALIGNMENT_LEFT,-1,16).x+30,34,INK)
	label(35,y-26,location,16)

func draw_online() -> void:
	var x := size.x/2-350
	var y := size.y/2-167
	var hosting: bool = host.online_seat == 0
	panel(x,y,700,334,INK)
	label(x+32,y+48,"HOST ONLINE   /   BLUE" if hosting else "JOIN ONLINE   /   RED",22,LIME)
	label(x+518,y+47,"PLAYIT   •   DTLS",15,CYAN)
	if hosting:
		label(x+32,y+88,"In playit, forward one custom UDP port to 127.0.0.1:38473.",17)
		label(x+32,y+117,"Paste the public hostname and port. Start when your friend is ready.",16,MUTE)
	else:
		label(x+32,y+88,"Paste a fresh invitation from someone you trust.",17)
		label(x+32,y+117,"Check the tunnel address with your host before joining.",16,MUTE)
	panel(x+32,y+141,636,57,Color("213336"))
	var address: String = host.online_address
	if address.is_empty():
		label(x+48,y+176,"Waiting for a playit address" if hosting else "Waiting for a private invitation",17,MUTE)
	else:
		var pt := 18
		while pt > 11 and font.get_string_size(address,HORIZONTAL_ALIGNMENT_LEFT,-1,pt).x > 604:
			pt -= 1
		label(x+48,y+176,address,pt,CYAN)
	if not host.online_error.is_empty():
		label(x+32,y+233,host.online_error,16,BAD)
	elif hosting:
		label(x+32,y+233,"Two minutes to join. Disable the tunnel after the test.",16,MUTE)
	else:
		label(x+32,y+233,"One-hour test. Leaving ends the match for both players.",16,MUTE)
	button(x+32,y+261,130,"Back",false,"   Esc")
	button(x+176,y+261,235,"Paste address" if hosting else "Paste invitation")
	if not address.is_empty():
		button(x+425,y+261,243,"Start host" if hosting else "Join game",true)

func draw_connection() -> void:
	var x := size.x/2-270
	var y := size.y/2-130
	panel(x,y,540,260,INK)
	var online: bool = host.session != null and host.session.online
	label(x+32,y+50,"ONLINE   /   PROTECTED SESSION" if online else "LOCALHOST   /   CONNECTION DRILL",21,LIME)
	if host.entering_code:
		label(x+32,y+95,"Enter six digits or paste a trusted DTLS invitation.",17)
		label(x+32,y+147,host.join_code.rpad(6,"_"),32,CYAN)
		button(x+32,y+186,116,"Back",false,"   Esc")
		button(x+160,y+186,146,"Paste invite")
		if host.join_code.length() == 6:
			button(x+320,y+186,188,"Connect",true,"   Enter")
		return
	var link: RefCounted = host.session
	if not link.failure.is_empty():
		label(x+32,y+98,link.failure,21,BAD)
		label(x+32,y+139,"Leave and use a new invitation." if online else "Return to the local drill and start a new session.",16,MUTE)
	elif link.seat == 0 and online:
		label(x+32,y+91,"Waiting for Red   /   %d:%02d left to join" % [host.invite_seconds/60,host.invite_seconds%60],18,CYAN)
		label(x+32,y+124,"Send the full invitation privately. Red uses Join Online.",16)
		label(x+32,y+153,"Clipboard history may retain a copy.",15,MUTE)
		button(x+316,y+186,192,"Copy invite",true,"   ✓" if host.copied_invite else "")
	elif link.seat == 0 and link.encrypted:
		label(x+32,y+91,"DTLS   /   Two minutes to join on this computer",17,CYAN)
		label(x+32,y+124,"In the other window use F1 → Join → Paste invite.",16)
		label(x+32,y+153,"Keep it private. Clipboard history may retain a copy.",15,MUTE)
		button(x+316,y+186,192,"Copy invite",true,"   ✓" if host.copied_invite else "")
	elif link.seat == 0 and link.invitation.length() == 6:
		label(x+32,y+95,"In a second window, open F1 and choose Join.",17)
		label(x+32,y+147,link.invitation,32,CYAN)
	elif link.seat == 0:
		label(x+32,y+112,"Waiting for the guest…",20)
	else:
		label(x+32,y+112,"Connecting to the host…",20)
	button(x+32,y+186,140,"Leave",false,"   Esc")

func draw_log(game: RefCounted) -> void:
	var x := size.x-300
	var count := mini(game.events.size(),4)
	log_rect = Rect2(x,92,280,42+24*count)
	draw_rect(log_rect,INK)
	label(x+14,119,"ACTION LOG    /    REV %d" % game.revision,14,MUTE)
	for i in range(count):
		var event: Dictionary = game.events[game.events.size()-count+i]
		var piece: Dictionary = event.changes[0]
		var text: String = game.units[piece.id].code
		match event.kind:
			"step": text += " moved to " + game.label(piece.pos)
			"swapped": text += " swapped with " + game.units[event.changes[1].id].code
			"turned": text += " turned at " + game.label(piece.pos)
			"turn_started": text = "Blue turn" if event.team == 0 else "Red turn"
		label(x+14,144+24*i,"%02d   %s" % [event.turn,text],15,Field.TEAMS[event.team])
