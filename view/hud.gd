extends Control
## Screen-space tactical markers. Map and camera state live in the controller.
const Session := preload("res://network/drill_session.gd")
const Flight := preload("res://view/shell_flight.gd")
const Field := preload("res://view/field.gd")
const Rules := preload("res://simulation/match.gd")
const Gun := preload("res://simulation/tank_aim.gd")
const Volley := Gun.Volley
const COMPASS := ["E","SE","SW","W","NW","NE"]
const VOLLEY_HEIGHT := 108
const Terrain := Rules.Terrain
const Territory := Rules.Territory
const Plan := preload("res://simulation/deployment.gd")
const RulesView := preload("res://simulation/seat_view.gd")
const CONTESTED := Color("ff9bd0")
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
var inspector_rect := Rect2()
var clock_rect := Rect2()
var sectors_rect := Rect2()
var font := ThemeDB.fallback_font
var _flight_board := 0
var _flight_turn := -1
var _flight_start := -5000

func _process(_delta: float) -> void:
	if Time.get_ticks_msec()-_flight_start<3500:
		queue_redraw()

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
	var bottom := size.y-108-(VOLLEY_HEIGHT if host.pinned_volley() else 0)
	return p.y<76 or p.y>bottom or log_rect.has_point(p) or clock_rect.has_point(p) or sectors_rect.has_point(p) or hit(p)!=""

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

func draw_handoff(team: Color,turn: int) -> void:
	var x := size.x/2
	var y := size.y/2
	panel(0,0,size.x,size.y,INK)
	panel(x-39,y-128,78,4,team)
	var heading := ("LOCAL FOG" if host.fog else "LOCAL")+"    /    TURN  %02d" % turn
	if host.game is Plan:
		heading = "PRIVATE DEPLOYMENT"
	elif host.record and host.record.test:
		heading = "TEST    /    TURN  %02d" % turn
	elif turn==1 and host.crossings:
		heading = "COIN TOSS    /    FIRST TURN"
	label(x,y-78,heading,16,MUTE,true)
	label(x,y-15,"Pass to Blue" if host.game.team == 0 else "Pass to Red",40,team,true)
	label(x,y+30,"Reveal the board when the next player is ready.",18,PAPER,true)
	button(x-102,y+76,204,"Ready",true,"    Enter")

func contact_age(age: int) -> String:
	if age == 0:
		return "this turn"
	return "1 turn ago" if age == 1 else "%d turns ago" % age

# At XL overview zoom a fixed-size arrow can cover the next hex.
func _overview_dot(at: Vector2,px: float,tint: Color) -> void:
	var radius := maxf(1.5,px*0.52)
	draw_circle(at,radius+1,INK)
	draw_circle(at,radius,tint)

func draw_memory(mark: Dictionary,px: float) -> void:
	var at := screen(mark.pos)
	if px<9:
		draw_circle(at,px*0.48,AMBER,false,1.3,true)
		return
	var radius := clampf(px*0.43,8,26)
	draw_circle(at,radius,INK)
	for i in range(8):
		draw_arc(at,radius,i*PI/4,(i+0.65)*PI/4,8,AMBER,2,true)
	label(at.x,at.y+6,"?",18,AMBER,true)
	if px >= 22:
		var title := "%s   %s" % [mark.code,contact_age(mark.age)]
		var width := font.get_string_size(title,HORIZONTAL_ALIGNMENT_LEFT,-1,14).x+18
		panel(at.x-width/2,at.y-radius-25,width,21,INK)
		label(at.x,at.y-radius-9,title,14,AMBER,true)

func _owner(game: Rules,zone: String) -> int:
	if game.economy.is_empty():
		return Territory.Owner.NEUTRAL
	return game.economy.control[game.terrain.income.keys().find(zone)]

func _zone_color(game: Rules,zone: String) -> Color:
	var owner := _owner(game,zone)
	match owner:
		Territory.Owner.CONTESTED: return CONTESTED
		Territory.Owner.NEUTRAL: return Field.NEUTRAL
	return Field.TEAMS[game.color_id(owner)]

## Keep labels clear of visible unit markers, using only this seat's pieces.
func _zone_label(game: Rules,at: Vector2,width: float,px: float) -> Vector2:
	for offset: int in [0,-1,1]:
		var center := at+Vector2(0,offset*26)
		var box := Rect2(center-Vector2(width/2,10),Vector2(width,20))
		var clear := true
		for unit in game.units:
			if not unit.has("pos"):
				continue
			var pos := screen(unit.pos)
			if box.grow(10).has_point(pos) or (px>=22 and box.intersects(Rect2(pos-Vector2(22,px*0.53+20),Vector2(44,23)))):
				clear = false
				break
		if clear:
			return center
	return Vector2.INF

func _draw_landmarks(game: Rules,px: float) -> void:
	if host.sight_mode or host.rotate_mode:
		return
	var field: Field = host.field
	for zone: String in field.borders:
		var line := PackedVector2Array()
		for v: Vector3 in field.borders[zone]:
			line.append(host.cam.unproject_position(field.landscape.transform*v))
		draw_multiline(line,Color(INK,0.72),4.0,true)
		draw_multiline(line,_zone_color(game,zone),2.1,true)
	if Input.is_key_pressed(KEY_I):
		return
	for pair: Array in game.terrain.preset.get("labels",[]):
		var p := Vector2i(int(pair[0]),int(pair[1]))
		var cell := game.terrain.cells[p]
		if host.hover==p or game.occupied.has(p) or p in host.route:
			continue
		var at := screen(p)
		var tint := _zone_color(game,cell.zone)
		if cell.spawn>=0:
			if px<9:
				draw_rect(Rect2(at-Vector2.ONE*3,Vector2.ONE*6),tint,false,1.5)
				continue
			draw_circle(at,12,INK)
			draw_circle(at,11,tint,false,2,true)
			label(at.x,at.y+5,"S",14,tint,true)
		elif px<=32 and at.y>90 and at.y<size.y-125:
			var text := cell.zone.to_upper()
			match _owner(game,cell.zone):
				Territory.Owner.CONTESTED: text += "  TIE"
				_: text += "  %d" % game.terrain.income[cell.zone]
			var width := font.get_string_size(text,HORIZONTAL_ALIGNMENT_LEFT,-1,13).x+16
			at = _zone_label(game,at,width,px)
			if not at.is_finite():
				continue
			panel(at.x-width/2,at.y-10,width,20,Color(INK,0.91))
			label(at.x,at.y+5,text,13,tint,true)

## Keep off-screen sectors readable when zoomed into a single front.
func _draw_control(game: Rules) -> void:
	var zones := game.terrain.income.keys()
	var cols := mini(7,zones.size())
	var width := minf(82.0,(size.x/2-160)/cols)
	sectors_rect = Rect2(20,82,width*cols,54*ceili(float(zones.size())/cols))
	draw_rect(sectors_rect,INK)
	for i in zones.size():
		var zone: String = zones[i]
		var owner := _owner(game,zone)
		var color := _zone_color(game,zone)
		var x := 20+width*(i%cols)
		var dy := 54*floori(float(i)/cols)
		var text: String = ["Neutral",game.side_name(0),game.side_name(1),"Tie"][owner+1]
		panel(x+2,82+dy,width-4,3,color)
		var caption := zone
		while caption.length()>1 and font.get_string_size(caption,HORIZONTAL_ALIGNMENT_LEFT,-1,14).x>width-6:
			caption = caption.left(-1)
		label(x+width/2,104+dy,caption,14,PAPER,true)
		label(x+width/2,125+dy,text,13,color,true)

func _draw_funds(game: Rules) -> void:
	var seat: int = game.seat if game is RulesView else game.team
	var current := Territory.income(game.terrain,game.economy.control,seat)
	var possible := 0
	var waiting := {}
	var commands: Array = game.reserves.commands[seat]
	for i in commands.size():
		if game.economy.phases[i]!=Territory.Phase.WAITING:
			continue
		var zone := game.terrain.cells[game.units[commands[i]].pos].zone
		waiting[zone] = waiting.get(zone,0)+1
	for zone: String in waiting:
		var owner := _owner(game,zone)
		if owner==1-seat and waiting[zone]>1:
			possible += game.terrain.income[zone]
		elif owner in [Territory.Owner.NEUTRAL,Territory.Owner.CONTESTED]:
			current += game.terrain.income[zone]
	var projection := "+%d / turn" % current if waiting.is_empty() else "+%d est." % current
	if possible>0:
		projection = "+%d–%d est." % [current,current+possible]
	if host.input_enabled() and not host.sight_mode and not host.help:
		var box := Rect2(15,8,222,58)
		buttons["Reinforcements"] = box
		draw_rect(box,Color("30494c") if box.has_point(get_local_mouse_position()) else Color("203639"))
		label(25,29,"REINFORCEMENTS     B",15,CYAN)
	else:
		label(25,27,"HEX TACTICS",16,MUTE)
	panel(25,38,4,22,Field.TEAMS[game.color_id(seat)])
	var balance := "%d cr" % game.economy.credits
	var pt := 20
	while pt>12 and font.get_string_size(balance,HORIZONTAL_ALIGNMENT_LEFT,-1,pt).x>100:
		pt -= 1
	label(39,56,balance,pt,PAPER)
	label(151,55,projection,15,LIME)

func _draw_station(game: Rules,selected: int,y: float) -> void:
	if game.economy.is_empty() or selected<0:
		return
	var id: int = selected
	if game.units[id].code!="CMD":
		id = host.swapping
	if id<0 or game.units[id].code!="CMD":
		return
	var zone := game.terrain.cells[game.units[id].pos].zone
	var note := "Outside territory"
	var index: int = game.reserves.commands[game.units[id].team].find(id)
	var phase: int = game.economy.phases[index]
	match phase:
		Territory.Phase.MOVED: note = "Hold next turn"
		Territory.Phase.WAITING: note = "Hold to turn end"
		Territory.Phase.STATIONED:
			note = "Contested" if _owner(game,zone)==Territory.Owner.CONTESTED else "Stationed"
	var moving: bool = (host.swapping>=0 or not host.route.is_empty()) and host.review.get("error","")==""
	if moving and phase==Territory.Phase.STATIONED:
		note = "Will leave station"
	label(760,y+30,"COMMAND   /   "+zone.to_upper() if zone!="" else "COMMAND",13,MUTE)
	label(760,y+52,note,16,AMBER if moving else PAPER)

func _draw() -> void:
	if not host:
		return
	buttons.clear()
	var game: RefCounted = host.game
	markers.clear()
	log_rect = Rect2()
	inspector_rect = Rect2()
	clock_rect = Rect2()
	sectors_rect = Rect2()
	if not host.local_flight.is_empty():
		Flight.draw(self,host.cam,host.local_flight,(Time.get_ticks_msec()-host.local_launch)/1000.0,true)
		return
	if host.session and host.session.review!=Session.Review.NONE:
		_draw_balance(host.session)
		return
	if host.workshop:
		host.workshop.draw(self)
		return
	if host.map_panel:
		host.map_panel.draw(self)
		return
	if host.sandbox_panel:
		host.sandbox_panel.draw(self)
		return
	if host.edit_review:
		host.SandboxPanel.review(self)
		return
	if host.checkpoint_panel:
		host.checkpoint_panel.draw(self)
		_menu_clock()
		return
	if host.report_panel:
		host.report_panel.draw(self,host.displayed_report())
		_menu_clock()
		return
	if host.deck_panel:
		host.deck_panel.draw(self)
		return
	var w := size.x
	var h := size.y
	var selected: int = host.selected
	var px: float = h/host.cam.size
	var team: Color = Field.TEAMS[game.color_id(game.team)]
	if host.passing:
		draw_handoff(team,game.turn)
		return
	if game is Plan:
		_draw_deployment(game,team,px)
		if host.help:
			_draw_help(game)
		return
	if host.showing_fog() and host.finished():
		_victory(game)
		return
	var accent := CYAN if host.reverse else LIME
	_draw_landmarks(game,px)
	if host.transfer in ["unload","exit"] and selected>=0:
		for delta: Vector2i in Rules.DIR:
			var dest: Vector2i = game.units[selected].pos+delta
			var option: Dictionary = game.transport_preview(host.transfer,selected,dest)
			if option.error=="":
				hex(dest,Color(CYAN,0.28),CYAN,2)
				if host.transfer=="exit":
					var center := screen(dest)
					draw_circle(center,14,INK)
					label(center.x,center.y+5,str(option.left),15,CYAN,true)
		if game.cells.has(host.transfer_dest):
			var outline := LIME if host.review.error=="" else BAD
			hex(host.transfer_dest,Color(outline,0.2),outline,4)
	elif not host.sight_mode and not host.rotate_mode:
		for p: Vector2i in host.reachable:
			if not game.occupied.has(p):
				hex(p,Color(0.53,0.94,1,0.16),Color("b1d6cc"))
	if not host.sight_mode and not host.rotate_mode and host.hover!=Rules.NONE:
		hex(host.hover,Color(1,1,1,0.1),PAPER,2)
	if selected>=0 and not host.sight_mode:
		hex(game.units[selected].pos,Color(0.9,1,0.4,0.15),accent,3)
	if host.swapping>=0 and not host.sight_mode:
		hex(game.units[host.swapping].pos,Color(0.8,1,0.7,0.13),LIME,3)
	if host.showing_fog() and (not host.sight_mode or host.aim):
		for mark: Dictionary in game.last_seen:
			draw_memory(mark,px)
	for i in range(game.units.size()):
		if host.sight_mode or (host.rotate_mode and i == selected) or not game.units[i].has("pos"):
			continue
		var u: Dictionary = game.units[i]
		var at := screen(u.pos)
		var col: Color = Field.TEAMS[game.color_id(u.team)]
		if px<9:
			_overview_dot(at,px,col)
			continue
		var dir := heading(u.pos,u.facing)
		var base := at+dir*px*0.68
		draw_colored_polygon(PackedVector2Array([base+dir*11,base-dir.orthogonal()*6,base+dir.orthogonal()*6]),col)
		if px<22:
			draw_circle(at,6,col)
			continue
		var several := px>42
		var text: String = u.code+("+" if game.passenger(i)>=0 else "")+("  "+str(int(u.hp)) if several else "")
		var bw := (78 if several else 44)+int(u.code in ["ATGM","IFV"])*12
		var top := at.y-px*0.53-20
		markers[i] = Rect2(at.x-bw/2.0,top,bw,23)
		panel(at.x-bw/2.0,top,bw,23,INK)
		panel(at.x-bw/2.0,top,4,23,col)
		label(at.x+2,top+17,text,14,col,true)
		if u.team==(game.seat if game is RulesView else game.team) and game.recovery.jobs.has(i):
			var x := at.x+bw/2.0+1
			panel(x,top,21,23,INK)
			if game.recovery.jobs[i].paused:
				label(x+10,top+17,"Ⅱ",15,AMBER,true)
			else:
				panel(x+4,top+10,13,3,LIME)
				panel(x+9,top+5,3,13,LIME)
	if host.sight_mode:
		draw_sight_map()
		if host.inspector and host.fire_order.is_empty():
			host.inspector.draw_marks(self)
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
	if not host.sight_mode and host.combat_enabled() and not host.finished():
		var recent: Dictionary = game.impact if game is RulesView else host.battle().last_attack
		if recent.get("kind")=="shell" and recent.turn+1==game.turn:
			_draw_flight(game,recent)
	panel(0,0,w,76,INK)
	panel(0,74,w,2,team)
	if not game.economy.is_empty() and not host.finished():
		_draw_funds(game)
		if not host.aim and not host.sight_mode:
			_draw_control(game)
	else:
		for j in range(3):
			var a := Vector2(26+j*10,49)
			draw_line(a,a+Vector2(12,-24),LIME,6,true)
		label(80,46,"HEX TACTICS",23)
	if host.finished():
		_victory(game)
		return
	if host.session and host.session.live:
		label(265,45,"YOU   /   "+game.side_name(host.session.seat).to_upper()+(" HOST" if host.session.seat==0 else " GUEST"),15,LIME)
		if host.session.encrypted:
			label(438,45,"ONLINE  /  DTLS" if host.session.online else "DTLS",14,CYAN)
		draw_log(game)
	elif host.fog:
		label(265,45,"LOCAL FOG",15,CYAN)
		label(377,45,"%d spotted   /   %d last seen" % [game.spotted,game.last_seen.size()],15,PAPER)
	else:
		label(252,45,game.terrain.preset.name.to_upper(),14,MUTE)
		if not host.sight_mode and not host.session and host.crossings and not game.sandbox:
			button(414,17,84,"Decks")
	if game.sandbox:
		var waiting: bool = host.session!=null and host.session.room.wants.has(true)
		button(w/2-149,17,125,"Edit TEST",waiting,"    F6")
	elif host.record and host.record.test:
		label(w/2-77,45,"TEST  T%02d" % game.turn,17,AMBER,true)
	else:
		label(w/2-77,45,"TURN  %02d" % game.turn,17,PAPER,true)
	panel(w/2-14,18,162,39,team)
	label(w/2+67,44,game.side_name(game.team).to_upper()+"  /  ACTIVE",16,INK,true)
	if host.can_aim():
		button(w-538,17,110,"Aim",host.aim!=null,"   G")
	button(w-414,17,122,"Sight",host.sight_mode and not host.aim,"   L")
	button(w-278,17,100,"Home")
	if host.session and host.session.proposal>=0:
		button(w-165,17,141,"Checkpoints",true,"  F5")
	else:
		button(w-165,17,141,"Controls",false,"   F1")
	_draw_clock(game)
	var y := h-108
	panel(0,y,w,108,INK)
	if host.sight_mode and host.fire_order.is_empty() and host.combat_enabled():
		if host.inspector:
			host.inspector.draw(self)
		else:
			button(18,90,135,"Inspect",false,"   F2")
	if host.aim:
		draw_aim_panel(game,y)
		if not host.fire_order.is_empty():
			_confirm_shot(game)
		return
	if host.sight_mode:
		draw_sight_panel(game,y)
		return
	if not host.session and host.combat_enabled() and not host.diagnostics and not host.help:
		_attack_report(game)
	panel(24,y+18,5,72,team)
	var status: String = host.message
	if selected>=0:
		var u: Dictionary = game.units[selected]
		var placement := ""
		if game.cells[u.pos].tower:
			placement = "   /   Street" if u.vehicle else "   /   Roof +%d" % game.terrain.preset.sight.tower_levels
		label(44,y+36,"%s   /   %s   /   %d HP%s" % [game.label(u.pos),u.code,u.hp,placement],15,team)
		var rider: int = game.passenger(selected)
		var title: String = u.name if rider<0 else "IFV   /   "+game.units[rider].code+" aboard"
		label(44,y+73,title,21)
		if rider>=0 and host.input_enabled():
			button(747,y+15,133,"Unload",host.transfer=="unload","   P")
			if game.active<0 and (not host.has_pending_move() or host.transfer in ["unload","exit"]) and not host.rotate_mode:
				button(892,y+15,204,"Exit squad",host.transfer=="exit","   Shift+P")
		elif host.can_board():
			button(747,y+15,143,"Swap" if host.transfer=="board" else "Board",false,"   P")
		label(336,y+36,"MOVEMENT",14,MUTE)
		label(336,y+73,"%d / %d MP" % [u.left,u.mp],22,accent)
		if host.transfer in ["unload","exit"]:
			button(496,y+15,108,"Cancel")
		else:
			if u.vehicle:
				button(496,y+15,118,"Reverse",host.reverse,"   V")
			button(627,y+15,108,"Facing",host.rotate_mode,"   F")
		if status=="" and host.combat_enabled() and Gun.armed(u.code):
			if int(u.get("primary_ready",0))>game.turn:
				var detail := "Missile ready turn %d   /   G to aim rifles" if u.code=="ATGM" else "Cannon ready turn %d   /   G to aim MG"
				if u.code=="SPG":
					detail = "Howitzer reloading   /   Ready turn %d"
				status = detail % u.primary_ready
				accent = AMBER
			else:
				status = "Right-click to move   /   G to aim   /   X to fire"
		elif status=="":
			status = "Right-click a hex or drag a route from your unit"
	elif not host.input_enabled():
		label(44,y+44,"Opponent’s turn",22)
		label(44,y+73,"Waiting for " + game.side_name(game.team),16,MUTE)
	else:
		label(44,y+44,"Select a friendly unit",22)
		label(44,y+73,"Left-click a team marker",16,MUTE)
	if host.transfer!="":
		if host.transfer_dest==Rules.NONE:
			status = "Exit squad   /   Numbers show MP left" if host.transfer=="exit" else "Unload   /   Choose a hex to end the turn"
		elif host.review.error!="":
			status = host.review.error
			accent = BAD
		elif host.transfer=="exit":
			status = "Exit at %s   /   %d MP cost   /   %d MP left" % [game.label(host.transfer_dest),host.review.cost,host.review.left]
		elif host.transfer=="board":
			status = "Board at %s   /   %d MP   /   Ends turn" % [game.label(host.transfer_dest),host.review.cost]
		else:
			status = "%s at %s   /   Ends turn" % [host.transfer.capitalize(),game.label(host.transfer_dest)]
	elif host.swapping>=0:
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
	if host.input_enabled() and selected>=0 and not game.economy.is_empty():
		var job: Dictionary = game.recovery.jobs.get(selected,{})
		if not job.is_empty():
			if not host.route.is_empty() or host.swapping>=0 or host.transfer=="board":
				if host.review.get("error","")=="":
					status += "   /   Stops recovery"
					accent = AMBER
			elif not host.has_pending_move() and not host.rotate_mode:
				var next: Dictionary = game.recovery_quote(selected)
				var state := "Paused for funds" if job.paused else "Recovering"
				status = "%s   /   Next +%d HP for %d cr   /   Moving or firing stops recovery" % [state,next.remaining-next.before,next.cost]
				accent = AMBER if job.paused else LIME
		elif not host.has_pending_move() and not host.rotate_mode and game.recovery_error(selected)=="":
			button(w-340,y+32,135,"Repair" if game.units[selected].vehicle else "Replenish",false,"   R")
		if game.recovery.jobs.has(host.swapping) and job.is_empty() and host.transfer=="" and host.review.get("error","")=="":
			status += "   /   Stops recovery"
			accent = AMBER
	label(496,y+86,status,16,accent)
	_draw_station(game,selected,y)
	var preview: bool = host.has_pending_move()
	if preview or host.rotate_mode:
		var dismount: bool = host.transfer in ["unload","exit"]
		if not dismount:
			button(w-482,y+32,100,"Cancel")
		var facing_ok: bool = host.facing < 0 or (game.turn_price(selected,host.facing)>0 and game.turn_price(selected,host.facing)<=game.units[selected].left)
		if preview and facing_ok and (host.review.is_empty() or host.review.error==""):
			if dismount:
				button(612,y+15,126,"Confirm",true,"  Enter")
			else:
				button(w-370,y+32,151,"Confirm",true,"   Enter")
	if host.input_enabled():
		button(w-195,y+32,171,"End turn",not preview,"   Space")
	draw_terrain(game,y,selected)
	if host.recovery_review:
		_confirm_recovery(game,selected)
		return
	if host.diagnostics and not host.session and not host.fog:
		panel(20,94,384,146,INK)
		label(36,121,"DEVELOPER   /   LOCAL    •    F3",16,LIME)
		label(36,149,"Orders %d   /   Active ID %d   /   FPS %d" % [game.orders.size(),game.active,Engine.get_frames_per_second()],16)
		label(36,177,"Hexes %d   /   Units %d   /   %s" % [game.cells.size(),game.occupied.size(),str(host.hover) if host.hover!=Rules.NONE else "—"],16)
		label(36,205,"Last order   /   "+("—" if game.orders.is_empty() else str(game.orders.back().kind)),16)
	if host.recruiting:
		_draw_recruitment(game)
		return
	if host.help:
		_draw_help(game)

func _menu_clock() -> void:
	var timer: Session.MatchClock = host.match_timer()
	if not timer or not timer.timed() or host.finished() or host.passing:
		return
	var seat: int = host.session.seat if host.session else host.game.team
	if timer.side==seat:
		panel(8,8,152,36,INK)
		label(84,32,"Time    "+timer.display(seat,Time.get_ticks_msec()),17,AMBER,true)

func _draw_clock(game: Rules) -> void:
	if game.sandbox:
		var waiting: bool = host.session!=null and host.session.room.wants.has(true)
		var text := "TEST    /    TURN %02d" % game.turn
		if waiting:
			var sent: bool = host.session.room.wants[host.session.seat]
			text = "Edit requested    /    F6 to withdraw" if sent else "Opponent requests shared editing    /    F6 to review"
		var half := 226 if waiting else 94
		clock_rect = Rect2(size.x/2-half,82,2*half,38)
		draw_rect(clock_rect,INK)
		label(size.x/2,107,text,16,AMBER,true)
		return
	var timer: Session.MatchClock = host.match_timer()
	if not timer:
		return
	var seat: int = host.session.seat if host.session else game.team
	var count := 1 if host.showing_fog() or not timer.timed() else 2
	var width := count*128+6
	var x := (size.x-width)/2.0
	clock_rect = Rect2(x,82,width,54)
	draw_rect(clock_rect,INK)
	var now := Time.get_ticks_msec()
	for i in count:
		var player := i if count==2 else seat
		var left := x+6+i*128
		var tint: Color = Field.TEAMS[game.color_id(player)]
		var active := game.team==player
		if active:
			panel(left,88,122,42,Color("263b40"))
			panel(left,88,3,42,tint)
		var time := timer.display(player,now)
		if timer.timed():
			label(left+12,114,game.side_name(player).left(3).to_upper(),14,tint)
			var low := active and timer.remaining(player,now)<=30000
			label(left+82,116,time,17 if time.length()>5 else 21,AMBER if low else PAPER if active else MUTE,true)
		else:
			label(left+61,115,time,16,MUTE,true)

func _deployment_info_height() -> int:
	return 345 if host.session else 271

func deployment_blocked(p: Vector2) -> bool:
	var y := (size.y-602)/2-12
	return p.y<88 or p.y>=size.y-105 or Rect2(24,y,310,602).has_point(p) \
		or Rect2(size.x-320,y,296,_deployment_info_height()+194).has_point(p)

func _draw_deployment(plan: Plan,accent: Color,px: float) -> void:
	var w := size.x
	var h := size.y
	var side := plan.side_name(plan.team)
	var mode := "NETWORK" if host.session else "LOCAL"
	var fog: bool = host.session.fog if host.session else host.deploy_fog
	var working: bool = host.session!=null and host.session.editing
	var active: bool = not plan.ready and not working
	var card: int = host.deploy_card
	var selected: int = host.deploy_unit
	var zone := plan.terrain.homes[plan.team]
	var spawn := plan.terrain.spawns[plan.team]
	# Dim the board outside the deployment area and keep terrain visible.
	panel(0,0,w,h,Color("06141455"))
	if px<=32:
		_draw_landmarks(plan,px)
	for p: Vector2i in plan.cells:
		if plan.cells[p].deployment!=plan.team:
			continue
		var mark: bool = p==host.hover and active
		var placed: int = plan.occupied.get(p,-1)
		var focus := placed>=0 and placed==selected
		var tint := LIME if mark or focus else (AMBER if p==spawn else accent)
		hex(p,Color(tint,0.28 if mark or focus else 0.10),tint,3 if focus or mark else 1.7)
		var at := screen(p)
		if placed<0:
			if p==spawn and px>=9:
				draw_circle(at,15,INK)
				label(at.x,at.y+6,"S",16,AMBER,true)
			elif mark:
				label(at.x,at.y+5,plan.label(p),15,INK,true)
			continue
		if px<9:
			_overview_dot(at,px,tint)
			continue
		var unit := plan.units[placed]
		var dir := heading(p,unit.facing)
		var tip := at+dir*px*0.62
		draw_colored_polygon(PackedVector2Array([tip+dir*10,tip-dir*4+dir.orthogonal()*7,tip-dir*4-dir.orthogonal()*7]),tint)
		if px<22:
			draw_circle(at,5,accent)
			continue
		var tag := Rect2(at.x-26,at.y-px*0.51-17,52,21)
		markers[placed] = tag
		draw_rect(tag,INK)
		label(at.x,tag.position.y+16,unit.code+("+" if plan.passenger(placed)>=0 else ""),14,tint,true)
	panel(0,0,w,88,INK)
	panel(0,86,w,2,accent)
	panel(28,21,5,45,accent)
	var map_title: String = plan.terrain.preset.name.to_upper()
	if not host.session and plan.team==0 and plan.occupied.is_empty():
		label(48,36,map_title.left(23),14,MUTE)
	else:
		label(48,36,map_title+"    /    "+mode+"    /    "+("FOG OF WAR" if fog else "FULL VISIBILITY"),14,MUTE)
	label(47,67,side+" deployment",25,PAPER)
	if host.session:
		var timer: int = host.session.deployment_seconds
		var info := "Opponent ready" if host.session.other_ready else "Opponent deploying"
		label(w/2,52,info,19,LIME if host.session.other_ready else MUTE,true)
		if timer>=0:
			label(w-285,54,"%d s left" % timer,23,AMBER if timer<=10 else PAPER,true)
		button(w-163,22,138,"Leave")
	else:
		if plan.team==0:
			if plan.occupied.is_empty():
				button(w-1150,22,134,"Map editor")
				var map_x := w-868
				var step := 129 if plan.terrain.preset.has("workshop") else 194
				for title: String in Rules.MAPS:
					if title!=host.map_name:
						button(map_x,22,step-7,title)
						map_x += step
				button(w-1004,22,122,"Sandbox")
				button(w-480,22,100,"Decks")
				button(w-366,22,168,"Local fog",fog,"    ON" if fog else "    OFF")
			button(w-184,22,160,"Controls",false,"    F1")
		else:
			button(w-195,22,171,"Restart")
	var y := (h-602)/2-12
	panel(24,y,310,602,INK)
	panel(24,y,310,4,accent)
	label(46,y+42,"Buy units",23)
	label(261,y+41,"%d cr" % plan.credits,20,LIME,true)
	label(46,y+72,"Choose a card, then click a hex.",15,MUTE)
	var row := 0
	for i in plan.config.roster.size():
		var spec: Dictionary = plan.config.roster[i]
		if spec.code not in plan.reserves.decks[plan.team]:
			continue
		var rect := Rect2(39,y+94+row*75,280,66)
		var top := rect.position.y
		var left := plan.stock(i)
		var chosen: bool = card==i
		var cost := int(spec.price)
		var reserved := plan.command_cost() if not plan.has_command() and i!=plan.command else 0
		var available := left>0 and cost+reserved<=plan.credits
		if active:
			buttons[spec.code] = rect
		draw_rect(rect,Color("28434a") if chosen or rect.has_point(get_local_mouse_position()) else Color("1b3135"))
		if chosen:
			draw_rect(rect,LIME,false,2)
		label(52,top+27,"%d    %s" % [i+1,"Howitzer" if spec.code=="SPG" else spec.name],16,PAPER if available else MUTE)
		label(52,top+51,"%s    /    %d left" % [spec.code,left],14,MUTE)
		label(277,top+41,"%d cr" % cost,16,LIME if available else AMBER,true)
		row += 1
	label(46,y+578,"%d placed    /    %d cr unspent" % [plan.formation.size(),plan.credits],16,PAPER)
	var x := w-320
	var info_height := _deployment_info_height()
	panel(x,y,296,info_height,INK)
	panel(x,y,296,4,accent)
	label(x+20,y+38,zone.to_upper()+"    /    HOME ZONE",16,accent)
	label(x+20,y+79,"Home command",19)
	if plan.has_command():
		label(x+20,y+107,"Stationed at deployment lock",16,LIME)
	else:
		label(x+20,y+107,"%d cr reserved until placed" % plan.command_cost(),16,AMBER)
	panel(x+20,y+129,256,1,LINE)
	label(x+20,y+160,"S    /    Spawn "+plan.label(spawn),16,AMBER)
	label(x+20,y+187,"Keep clear for reinforcements.",15,MUTE)
	label(x+20,y+224,"Unspent credits carry over.",15,PAPER)
	var opening := "A coin toss decides who starts."
	if host.session and host.session.match_number>1:
		opening = plan.side_name(host.session.view.first_side)+" moves first this match."
	label(x+20,y+247,opening,15,PAPER)
	if host.session:
		panel(x+20,y+267,256,1,LINE)
		label(x+20,y+297,"Clock visible when one is ready.",15,MUTE)
		label(x+20,y+321,"Timeout adds a missing CMD.",15,AMBER)
	var camera_y := y+info_height+15
	panel(x,camera_y,296,91,INK)
	label(x+18,camera_y+25,"WASD / Middle drag    Pan",15,PAPER)
	label(x+18,camera_y+51,"Wheel    Zoom",15,MUTE)
	label(x+18,camera_y+75,"Q / E    Rotate",15,MUTE)
	button(x+183,camera_y+35,95,"Home")
	var inspect := camera_y+106
	panel(x,inspect,296,73,INK)
	if host.hover!=Rules.NONE and plan.cells.has(host.hover):
		label(x+20,inspect+29,plan.label(host.hover)+"    /    "+plan.cells[host.hover].ground.capitalize(),17,PAPER)
		label(x+20,inspect+56,"Elevation %d" % plan.cells[host.hover].level,15,MUTE)
	else:
		label(x+20,inspect+42,"Hover over a hex to inspect it.",15,MUTE)
	var bottom := h-105
	panel(0,bottom,w,105,INK)
	panel(0,bottom,w,2,accent)
	var note := "Choose a unit card or select a placed unit"
	var detail := "Place units on highlighted hexes. Only you can see your army."
	if card>=0:
		note = "Place "+plan.config.roster[card].name.to_lower()
		if not plan.config.roster[card].vehicle and "IFV" in plan.reserves.decks[plan.team]:
			detail = "Click a free hex or an empty IFV to board."
	elif selected>=0:
		var u := plan.units[selected]
		if u.has("aboard"):
			note = u.name+" aboard IFV    /    "+plan.label(plan.units[u.aboard].pos)
			detail = "Click a free hex or another empty IFV. Delete refunds the squad."
		else:
			note = u.name+"    /    "+plan.label(u.pos)+"    /    "+COMPASS[u.facing]
			detail = "Click an empty hex to move. Rotation and refunds are free."
			var rider := plan.passenger(selected)
			if rider>=0:
				detail = plan.units[rider].name+" aboard. Delete refunds both."
			elif u.code=="IFV":
				detail = "Select infantry, then click this IFV to load."
	if plan.ready:
		note = "Ready    /    Waiting for opponent"
		detail = "Unready to edit before deployment locks."
	elif working:
		note = "Waiting for host"
	label(28,bottom+43,note,20,PAPER)
	label(28,bottom+74,host.message if host.message!="" else detail,16,AMBER if host.message!="" else MUTE)
	if active:
		if selected>=0:
			if plan.passenger(selected)>=0:
				button(w-968,bottom+32,155,"Passenger",false,"   P")
			if plan.units[selected].has("pos"):
				button(w-799,bottom+32,143,"Rotate",false,"   F")
			button(w-642,bottom+32,155,"Refund",false,"   Del")
		if plan.can_undo():
			button(w-473,bottom+32,143,"Undo",false,"   Z")
	if not working and plan.has_command():
		button(w-316,bottom+32,292,"Unready" if plan.ready else "Ready",not plan.ready,"    Enter")
	else:
		panel(w-316,bottom+32,292,42,Color("233639"))
		label(w-170,bottom+59,"Sending…" if working else "Place a command to ready",16,MUTE,true)

func _draw_help(game: Rules) -> void:
	var w := size.x
	var h := size.y
	buttons.clear()
	panel(0,0,w,h,Color(0.02,0.06,0.07,0.78))
	_menu_clock()
	if host.surrender_review:
		var seat: int = host.session.seat if host.session else game.team
		var left := w/2-250
		var top := h/2-108
		panel(left,top,500,216,INK)
		panel(left,top,500,4,BAD)
		label(left+32,top+54,"Surrender as "+game.side_name(seat)+"?",26,PAPER)
		label(left+32,top+99,"This ends the match. "+game.side_name(1-seat)+" wins immediately.",18)
		button(left+32,top+142,172,"Cancel",true,"   Esc")
		button(left+256,top+142,212,"Confirm surrender")
		return
	if host.online_seat >= 0:
		draw_online()
		return
	if host.entering_code or (host.session and not host.session.live):
		draw_connection()
		return
	var x := w/2-354
	var offline: bool = host.crossings and not host.session and not host.fog
	var extra := 94 if offline else 0
	var y := h/2-288-extra/2.0
	panel(x,y,708,576+extra,INK)
	if host.record:
		label(x+32,y+51,"FIELD MANUAL",24,LIME)
		if host.can_surrender():
			button(x+222,y+22,126,"Surrender")
		elif host.session and host.session.surrender_pending:
			label(x+285,y+49,"Waiting…",16,AMBER,true)
		button(x+362,y+22,150,"Report",false,"   F4")
	else:
		label(x+32,y+51,"FIELD MANUAL    /    DEPLOYMENT",24,LIME)
	if host.can_open_checkpoints():
		button(x+524,y+22,152,"Checkpoints",false,"  F5")
	var rows := ["Left click|Select a friendly unit or clear selection","Right click|Preview a route or an adjacent friendly swap","Right drag|Trace from your unit. Drag back to undo a step.","Enter  /  repeat click|Confirm the current order","Esc  /  Backspace|Cancel the preview","V  /  Reverse|Reverse with a vehicle. Costs %d extra MP per hex." % game.config.reverse_extra,"F  /  Facing|Click a line, then Enter or click again. Costs %d MP." % game.config.turn_cost,"Space|End turn or pass. Only one unit acts per turn.","WASD  /  middle drag|Pan the camera","Wheel  /  Q E|Zoom to cursor or rotate by 60 degrees","Alt + middle drag|Orbit and tilt. Home resets the view.","Hold I|Inspect elevation and compare terrain costs."]
	if not game.economy.is_empty():
		rows[7] = "Space  /  B  /  R|End turn   /   Recruit   /   Repair or replenish."
		if "IFV" in game.reserves.decks[game.seat if game is RulesView else game.team]:
			rows[1] = "Right click   /   P|Board an empty IFV. P swaps. Shift+P exits."
	rows.append("L  /  Tab  /  F2|Sight. Tab changes observer. F2 opens inspector.")
	rows.append("G  /  Tab|Aim and cycle targets. 1–3 select weapons. 0 resets.")
	if host.session:
		rows.append("X  /  Enter|Review a shot at a live target, then confirm.")
	elif host.fog:
		rows.append("X  /  Enter|Review a shot, then fire and pass the screen.")
	else:
		rows.append("X  /  Enter|Review a shot, then confirm. Esc goes back.")
	if game is Plan:
		rows = ["Click a card  /  1–%d|Choose a unit from your deck." % game.config.roster.size(),
			"Click an empty hex|Buy or move within the highlighted area.",
			"Click a unit|Select it to move, rotate or refund.",
			"F|Rotate one step at no cost.",
			"Delete  /  Backspace|Refund the selected unit and restore stock.",
			"Z|Undo the last change.",
			"Right click|Clear selection.",
			"Enter|Ready with a command vehicle at home.",
			"Local play|Hand over the covered screen. No time limit.",
			"Network play|Lock decks first. Both players deploy privately.",
			"Unready|Resume editing before both players are ready.",
			"Shared timer|Visible when a player is ready. Up to 90 seconds.",
			"Timeout|A missing command deploys automatically.",
			"IFV   /   P|Place infantry on an IFV. P selects the passenger.",
			"Camera|WASD pans. Alt + middle drag tilts. Home resets."]
	for i in range(rows.size()):
		var pair: PackedStringArray = rows[i].split("|")
		label(x+32,y+90+i*25,pair[0],16,CYAN)
		label(x+237,y+90+i*25,pair[1],16)
	if host.session:
		button(x+32,y+503,140,"Leave")
		if host.session.online and host.session.seat == 0:
			label(x+32,y+468,"After leaving, disable the UDP tunnel in playit.",16,CYAN)
	elif host.fog:
		label(x+32,y+465,"Only howitzers can fire blind. Amber marks the last sighting.",16,AMBER)
		label(x+32,y+488,"Firing makes your unit easier to spot until your next turn.",16,MUTE)
		button(x+32,y+503,132,"Restart")
		button(x+180,y+503,150,"Leave fog")
	else:
		if offline:
			_pool_checklist(x+32,y+448)
			y += extra
		button(x+32,y+448,206,"Host Online",true)
		button(x+250,y+448,228,"Join Online",true)
		fog_toggle(x+496,y+448)
		button(x+32,y+503,106,"Restart")
		button(x+150,y+503,88,"Host")
		button(x+250,y+503,124,"Host DTLS")
		button(x+386,y+503,92,"Join")
	button(x+510,y+503,166,"Resume",true,"   Esc")

func _attack_report(game: Rules) -> void:
	var shot: Dictionary
	var target: Dictionary
	var heading := ""
	if host.fog:
		shot = game.impact
		if shot.is_empty():
			return
		if shot.kind=="shell":
			_shell_report(game,shot)
			return
		target = shot
		heading = "TURN %02d    /    INCOMING FIRE" % shot.turn
	else:
		shot = host.battle().last_attack
		if shot.is_empty() or shot.turn+1!=game.turn:
			return
		if shot.kind=="shell":
			_shell_report(game,shot)
			return
		target = shot.changes[1]
		var weapons := _weapons(shot,true,game.units[shot.changes[0].id].code)
		var side := game.side_name(shot.team).to_upper()
		heading = "TURN %02d    /    %s FIRED    /    %s" % [shot.turn,side,weapons]
	var outcome := "%d → %d HP" % [shot.before,shot.remaining] if shot.remaining else "Destroyed"
	var color: Color = Field.TEAMS[game.color_id(1-game.team)]
	log_rect = Rect2(20,94,372 if shot.has("rifles") or shot.has("suppressed") else 310,78)
	draw_rect(log_rect,INK)
	panel(20,94,4,78,color)
	label(39,122,heading,15,color)
	label(39,153,"%s at %s    /    %s" % [game.units[target.id].code,game.label(target.pos),outcome],18)

func _draw_recruitment(game: Rules) -> void:
	buttons.clear()
	var width := 181.0
	var cards: Array = game.reserves.decks[game.team]
	var indices: Array[int] = []
	for i in game.config.roster.size():
		if game.config.roster[i].code in cards:
			indices.append(i)
	width = minf(width,(size.x-64)/maxi(4,indices.size()))
	var panel_width := width*maxi(4,indices.size())+40
	var x := (size.x-panel_width)/2
	var can_load: bool = host.recruit_index>=0 and game.config.roster[host.recruit_index].code=="IFV"
	var cargo: int = host.recruit_cargo
	var extra := 58 if can_load else 0
	var y := (size.y-446-extra)/2
	var spawn: int = host.recruit_spawn
	var index: int = host.recruit_index
	var credits: int = game.economy.credits
	var team: Color = Field.TEAMS[game.color_id(game.team)]
	panel(0,0,size.x,size.y,Color(0.02,0.06,0.07,0.55))
	panel(x,y,panel_width,446+extra,INK)
	panel(x,y,panel_width,4,team)
	label(x+26,y+48,"Reinforcements",27)
	label(x+panel_width-134,y+45,"%d credits" % credits,20,LIME,true)
	label(x+26,y+79,"Recruiting uses this turn’s activation. The unit can move and fire if armed.",17,MUTE)
	for column in indices.size():
		var i := indices[column]
		var spec: Dictionary = game.config.roster[i]
		var stock := game.reserves.available(game.units,game.team,i).size()
		var rect := Rect2(x+26+column*width,y+104,width-12,128)
		buttons[spec.code] = rect
		var at := rect.position.x+14
		var selected: bool = i==index
		draw_rect(rect,Color("30494c") if selected or rect.has_point(get_local_mouse_position()) else Color("1d3033"))
		draw_rect(rect,LIME if selected else LINE,false,2 if selected else 1)
		label(at,y+131,"%d    %s" % [i+1,spec.code],15,CYAN)
		label(at,y+159,"Howitzer" if spec.code=="SPG" else "IFV" if spec.code=="IFV" else spec.name,14 if game.sandbox else 16,PAPER)
		if game.sandbox:
			label(at,y+190,"Free",20,LIME)
			label(at,y+216,"Unlimited   /   %d MP" % spec.mp,14,MUTE)
			continue
		label(at,y+190,"%d cr" % spec.price,20,LIME if credits>=spec.price and stock>0 else AMBER)
		label(at,y+216,"%d left    /    %d MP" % [stock,spec.mp],15,MUTE if stock>0 else AMBER)
	for side in 2:
		var p := game.terrain.spawns[side]
		var zone := game.terrain.homes[side]
		var status := "Open"
		if _owner(game,zone)!=game.team:
			status = "No control"
		elif game.occupied.has(p):
			status = "Occupied"
		button(x+26+side*(panel_width-40)/2,y+255,(panel_width-64)/2,zone,side==spawn,"    /    "+game.label(p)+"    /    "+status)
	var note := "Choose a unit above and a controlled spawn."
	if can_load:
		var loadout := "Empty"
		if cargo>=0:
			loadout = game.config.roster[cargo].name if game.sandbox else "%s   +%d cr" % [game.config.roster[cargo].name,game.config.roster[cargo].price]
		button(x+26,y+310,panel_width-52,"Passenger",cargo>=0,"    [P]    /    "+loadout+"     •     Click to cycle")
		y += extra
	var error := game.purchase_error(index,spawn,cargo)
	if game.active!=-1:
		note = "A unit has already acted this turn."
	elif index>=0:
		var price := int(game.config.roster[index].price)
		if cargo>=0:
			price += int(game.config.roster[cargo].price)
		note = error
		if error=="Insufficient credits":
			note = "Short by %d credits." % (price-credits)
		elif error=="":
			var facing := "east" if game.terrain.inward(spawn)==0 else "west"
			if game.sandbox:
				price = 0
			note = "%s at %s facing %s    /    %d credits left" % [("IFV bundle %d cr" % price) if cargo>=0 else game.config.roster[index].name,
				game.label(game.terrain.spawns[spawn]),facing,credits-price]
	label(x+26,y+351,note,18,AMBER if error!="" and (index>=0 or game.active!=-1) else PAPER)
	var seen: Array = []
	if game is RulesView:
		seen = game.observed.keys()
	else:
		for unit: Dictionary in game.units:
			if unit.team!=game.team and unit.has("hp") and unit.code not in seen:
				seen.append(unit.code)
	seen.sort()
	label(x+26,y+322,"Enemy types seen    /    "+("None" if seen.is_empty() else "    ".join(seen)),15,CYAN)
	button(x+26,y+376,260,"Cancel",false,"    Esc")
	if error=="":
		button(x+panel_width-376,y+376,350,"Recruit",true,"    Enter")
	else:
		panel(x+panel_width-376,y+376,350,42,Color("203234"))
		label(x+panel_width-201,y+403,"Recruit",16,MUTE,true)

func _confirm_recovery(game: Rules,id: int) -> void:
	buttons.clear()
	var unit := game.units[id]
	var spec: Dictionary = game.config.roster[game.reserves.types[id]]
	var quote := game.recovery_quote(id)
	var cost := Rules.Recovery.total(spec,game.terrain.preset.recovery,int(spec.hp)-int(unit.hp))
	var x := size.x/2-328
	var y := size.y/2-193
	var title := "Repair vehicle" if unit.vehicle else "Replenish squad"
	panel(0,0,size.x,size.y,Color(0.02,0.06,0.07,0.55))
	panel(x,y,656,386,INK)
	panel(x,y,656,4,LIME)
	label(x+28,y+39,"%s    /    %s    /    %s" % [unit.code,game.label(unit.pos),game.cells[unit.pos].zone.to_upper()],16,CYAN)
	label(x+28,y+84,"%s?     %d / %d HP" % [title,unit.hp,spec.hp],27)
	label(x+28,y+125,"First payment at the end of turn %d, after income" % (game.turn+2),19)
	label(x+28,y+158,"+%d HP for %d cr     /     %d cr total to reach full health" % [quote.remaining-quote.before,quote.cost,cost],19,LIME)
	label(x+28,y+201,"Starting ends your turn. Other units can act while this one recovers.",16)
	label(x+28,y+231,"Older orders are paid first. Insufficient funds pause a payment.",16,MUTE)
	label(x+28,y+261,"Moving, firing, taking damage or losing control stops recovery.",16,AMBER)
	button(x+28,y+309,242,"Cancel",false,"    Esc")
	button(x+288,y+309,340,"Start recovery",true,"    Enter")

func _confirm_shot(game: Rules) -> void:
	buttons.clear()
	var x := size.x/2-300
	var y := (size.y-108-VOLLEY_HEIGHT)/2-95
	var hit: Volley = host.pinned_volley()
	var order: Dictionary = host.fire_order
	if order.kind=="shell":
		_confirm_shell(game,order)
		return
	var target := game.units[order.target]
	var side := game.side_name(order.team)
	panel(0,0,size.x,size.y,Color(0.02,0.06,0.07,0.48))
	panel(x,y,600,246,INK)
	panel(x,y,600,4,Field.TEAMS[game.color_id(order.team)])
	label(x+26,y+38,"%s    /    %s → %s" % [side.to_upper(),game.label(host.aim.origin),game.label(target.pos)],16,CYAN)
	label(x+26,y+82,"Fire at %s?" % target.name.to_lower(),26)
	var result := "%d → %d HP" % [hit.hp,hit.remaining] if hit.remaining>0 else "Lethal hit"
	label(x+26,y+116,"%s    /    %s" % [_aim_description(game,host.aim_check),result],18,LIME)
	var note := "Ends %s’s turn." % side
	if host.showing_fog():
		note = "Ends turn. Easier to spot until turn %d." % (game.turn+2)
	if hit.remaining==0 and target.code=="CMD":
		if host.showing_fog() and not game.economy.is_empty():
			note = "Destroy this command. Victory requires eliminating all commands."
		else:
			var survivors := false
			for id: int in game.reserves.commands[target.team]:
				if id!=order.target and game.units[id].has("pos"):
					survivors = true
			if not survivors:
				note = "Last enemy command vehicle. %s wins this battle." % side
	elif order.get("ammo","") in ["AP","HE"]:
		note += " Cannon ready on turn %d." % Gun.next_primary_turn(game,"MBT")
	elif order.get("missile",false):
		note += " Missile ready on turn %d." % Gun.next_primary_turn(game,"ATGM")
	label(x+26,y+149,note,16,MUTE)
	button(x+26,y+177,245,"Cancel shot",false,"    Esc")
	button(x+289,y+177,285,"Confirm shot",true,"    Enter")

func _victory(game: Rules) -> void:
	buttons.clear()
	var side := game.side_name(game.winner) if game.winner in [0,1] else ""
	var x := size.x/2-285
	var show_decks := not game.sandbox and not game.economy.is_empty()
	var h := 350 if show_decks else 268
	var extra := 56 if host.can_open_checkpoints() else 0
	h += extra
	if host.session:
		h += 79
	var y := (size.y-h)/2
	var draw_game: bool = game.winner==Rules.Deck.DRAW
	var accent: Color = CYAN if draw_game else Field.TEAMS[game.color_id(game.winner)]
	if host.showing_fog():
		panel(0,0,size.x,size.y,Color("091618"))
	else:
		panel(0,76,size.x,size.y-76,Color(0.02,0.06,0.07,0.54))
	panel(x,y,570,h,INK)
	panel(x,y,570,5,accent)
	var prefix := "TEST    /    " if host.record and host.record.test else ""
	label(x+285,y+47,prefix+"%s    /    TURN %02d" % [game.terrain.preset.name.to_upper(),game.turn],16,MUTE,true)
	label(x+285,y+107,"Draw" if draw_game else side+" wins",42,accent,true)
	var reason := "Both decks contain only command vehicles."
	var shot: Dictionary = game.impact if game is RulesView else host.battle().last_attack
	if game.end_reason!=Rules.End.NONE:
		reason = game.end_text()
		if game.end_reason==Rules.End.TIME:
			reason = game.side_name(game.team)+" ran out of time."
	elif shot.get("kind")=="shell":
		reason = "Both sides lost their last command." if draw_game else "Last command destroyed by artillery."
	elif not draw_game:
		var target: Vector2i = game.impact.pos if game is RulesView else host.battle().last_attack.changes[1].pos
		reason = "Last enemy command vehicle destroyed at "+game.label(target)
	label(x+285,y+149,reason,18,PAPER,true)
	if show_decks:
		for i in 2:
			label(x+40,y+195+34*i,game.side_name(i),17,Field.TEAMS[game.color_id(i)])
			label(x+120,y+195+34*i,"   /   ".join(game.reserves.decks[i]),16)
	var row := y+h-78-extra
	if extra>0:
		var request: bool = host.session!=null and host.session.proposal>=0
		button(x+36,row+54,498,"Checkpoints",request,"   /   Pending request   F5" if request else "   F5")
	if host.session:
		var link: Session = host.session
		var prompt := "Both players must choose Rematch."
		if not link.live:
			prompt = "Disconnected. The result is final."
		elif link.rematch_ready:
			prompt = "Starting rematch…" if link.opponent_rematch else "Waiting for your opponent…"
		elif link.opponent_rematch:
			prompt = "Your opponent wants a rematch."
		label(x+285,row-53,prompt,19,CYAN if link.opponent_rematch else PAPER,true)
		var next := game.side_name(1-link.view.first_side)
		var note := "Same settings    /    "+next+" moves first" if link.live else "Save your reports before leaving."
		label(x+285,row-26,note,16,MUTE,true)
		button(x+36,row,144,"Report",false,"   F4")
		if link.live and not link.rematch_ready:
			button(x+192,row,187,"Rematch",true,"    R")
		button(x+391,row,143,"Leave",false,"    Esc")
		return
	if host.record:
		button(x+165,row,120,"Report",false,"   F4")
	if host.fog:
		button(x+35,row,118,"Leave fog")
		button(x+297,row,238,"Restart",true,"    R")
	else:
		button(x+297,row,238,"Restart",true,"    R")

func _sight_ray(a: Vector2,b: Vector2,trace: Terrain.Trace,width: float) -> void:
	var hit := a.lerp(b,trace.hit_fraction)
	var col := LIME if trace.first_block or trace.visible() else AMBER
	if host.aim_check and not trace.first_block:
		col = _aim_color(host.aim_check)
	draw_line(a,hit,INK,width+4,true)
	draw_line(a,hit,col,width,true)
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
	if host.aim:
		_draw_gun_range(host.aim)
		if host.aim.shooter=="SPG":
			_draw_blast(host.game)
			return
	for p: Vector2i in host.vision:
		hex(p,Color(LIME,0.12),Color(LIME,0.74),1.5)
	if host.hover != Rules.NONE and host.hover != host.sight_from and (not trace or host.hover != trace.finish):
		hex(host.hover,Color(PAPER,0.10),PAPER,2)
		if not host.pinned_volley():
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
	if host.aim_check:
		end_color = _aim_color(host.aim_check)
	hex(trace.finish,Color(end_color,0.12),end_color,3)
	var a: Vector2 = host.cam.unproject_position(host.field.anchor(trace.start,trace.eye))
	var b: Vector2 = host.cam.unproject_position(host.field.anchor(trace.finish,trace.target_eye))
	draw_line(screen(trace.start),a,CYAN,2)
	draw_line(screen(trace.finish),b,PAPER,2)
	_sight_ray(a,b,trace,3)
	var side := 1 if b.x >= a.x else -1
	_hex_tag(trace.start,-side,CYAN)
	_hex_tag(trace.finish,side,end_color if host.aim else PAPER)
	if host.aim_check and host.aim_check.volley:
		var volley: Volley = host.aim_check.volley
		_aim_arrow(trace.start,volley.fire_facing,CYAN)
		_aim_arrow(trace.finish,volley.defender_facing,PAPER)

func _aim_arrow(p: Vector2i,facing: int,tint: Color) -> void:
	var dir := heading(p,facing)
	var center := screen(p)+dir*clampf(size.y/host.cam.size*0.36,12,35)
	var tip := PackedVector2Array([center-dir*5-dir.orthogonal()*6,center+dir*6,center-dir*5+dir.orthogonal()*6])
	draw_polyline(tip,INK,7,true)
	draw_polyline(tip,tint,3,true)

func _aim_color(shot: Gun.Check) -> Color:
	if shot.status==Gun.Status.BLOCKED:
		return BAD
	if shot.status!=Gun.Status.CLEAR:
		return AMBER
	return LIME if shot.can_target() else CYAN

func _draw_gun_range(aim: Gun) -> void:
	# A howitzer may cover the whole XL map. Paint its two range limits
	# instead of submitting 13,500 hex polygons on every mouse move.
	if aim.shooter=="SPG":
		for p in aim.range_edges:
			hex(p,Color(CYAN,0.15),Color(CYAN,0.85),1.7)
	else:
		for p: Vector2i in aim.coverage:
			hex(p,Color(CYAN,0.07),Color(CYAN,0.53),1.2)
	var radius := clampf(size.y/host.cam.size*0.52,10,46)
	for p: Vector2i in aim.contacts:
		var at := screen(p)
		var clear := aim.can_target_contact(p)
		var col := LIME if clear else AMBER
		for i in range(4):
			var start := (i+0.12)*PI/2
			var end := (i+0.88)*PI/2
			draw_arc(at,radius,start,end,12,INK,5,true)
			draw_arc(at,radius,start,end,12,col,2.5,true)
			if clear:
				var dir := Vector2.RIGHT.rotated(i*PI/2)
				draw_line(at+dir*(radius-5),at+dir*(radius+5),col,3,true)

func _weapons(selection: Dictionary,compact: bool = false,shooter: String = "") -> String:
	var names := PackedStringArray()
	if selection.get("ammo","")!="":
		names.append("Autocannon" if selection.ammo=="AC" else selection.ammo+("" if compact else " cannon"))
	if selection.get("rifles",false):
		names.append("Rifles")
	if selection.get("suppressed",false):
		names.append("Suppressed rifles")
	if selection.get("missile",false):
		names.append("Missile")
	if selection.get("mg",false):
		names.append("MG" if compact or selection.has("rifles") else "Machine gun")
	if selection.get("light_at",false):
		names.append("AT gun" if shooter=="HAT" else "Light AT")
	return " + ".join(names) if not names.is_empty() else "No weapons selected"

func _aim_description(game: Rules,shot: Gun.Check) -> String:
	match shot.status:
		Gun.Status.TOO_HIGH: return "Target too high"
		Gun.Status.TOO_LOW: return "Target too low"
		Gun.Status.TOO_CLOSE:
			return "Inside missile minimum" if host.aim.shooter=="ATGM" else "Inside minimum range"
		Gun.Status.TOO_FAR: return "Beyond weapon range"
		Gun.Status.INFANTRY_ONLY: return "Infantry targets only"
		Gun.Status.RELOADING:
			return "Missile reloading" if host.aim.shooter=="ATGM" else "Reloading   /   MG out of range"
		Gun.Status.BLOCKED:
			var block := shot.trace.first_block
			if block.obstacle==Terrain.Obstacle.DENSE:
				return ("Buildings at " if game.cells[block.forest_hex].ground=="buildings" else "Dense forest at ")+game.label(block.forest_hex)
			for p in block.hexes:
				if game.cells[p].level>=block.level:
					return "Terrain blocks at "+game.label(p)
	if shot.volley:
		var hit := shot.volley
		if host.sight_pin!=Rules.NONE:
			return _weapons(hit.selection(),false,hit.shooter)
		var zone := "Infantry" if hit.sector.is_empty() else hit.sector.capitalize()+" "+str(hit.armor)
		return "%s   /   %d damage" % [zone,hit.damage]
	return "Clear arc   /   No contact"

## Defender-relative compass. Nose up, incoming bearing at the white tick.
func _armor_dial(hit: Volley,center: Vector2) -> void:
	var delta := Vector2(hit.bearing.x+hit.bearing.y*0.5,hit.bearing.y*sqrt(3.0)*0.5)
	var incoming := Vector2.UP.rotated(delta.angle()-hit.defender_facing*PI/3)
	var spans := [[-60,60,"front"],[60,150,"side"],[150,210,"rear"],[210,300,"side"]]
	for span: Array in spans:
		var active: bool = span[2]==hit.sector
		var tint := CYAN if hit.sector.is_empty() else AMBER if active else LINE
		draw_arc(center,30,deg_to_rad(span[0]-88),deg_to_rad(span[1]-92),32,tint,6,true)
	draw_colored_polygon(PackedVector2Array([center+Vector2(0,-17),center+Vector2(10,9),
		center+Vector2(0,4),center+Vector2(-10,9)]),MUTE)
	draw_line(center+incoming*22,center+incoming*40,INK,7,true)
	draw_line(center+incoming*22,center+incoming*40,PAPER,3,true)

func _weapon(x: float,y: float,key: String,shortcut: int,round_info: Volley.Round,vehicle: bool) -> void:
	var suffix := "  [%d]" % shortcut
	if round_info.available():
		if vehicle and key not in ["Rifles","Autocannon"]:
			suffix += ("  PEN " if key in ["Light AT","Missile"] else "   /   PEN ")+str(round_info.penetration)
		button(x,y+17,164,key,round_info.selected,suffix)
	else:
		panel(x,y+17,164,42,INK)
		label(x+82,y+44,key,16,MUTE,true)
	var info := "Reloading" if round_info.reloading else "Out of range"
	if round_info.available():
		if round_info.base==0 and vehicle:
			info = "Armor stops hit"
		elif round_info.points==round_info.base*Volley.SCALE:
			info = "%d HP" % round_info.base
		else:
			info = "%d → %s HP" % [round_info.base,String.num(round_info.points/float(Volley.SCALE),4)]
	label(x+82,y+85,info,15,LIME if round_info.selected else MUTE,true)

func _volley_bar(hit: Volley,y: float) -> void:
	panel(0,y,size.x,VOLLEY_HEIGHT,Color("192e32"))
	panel(0,y,size.x,2,LINE)
	_armor_dial(hit,Vector2(66,y+54))
	var vehicle := not hit.sector.is_empty()
	var zone := "%s ARMOR   %d" % [hit.sector.to_upper(),hit.armor] if vehicle else "INFANTRY"
	label(124,y+32,zone,17,AMBER if vehicle else CYAN)
	label(124,y+58,"Cover   %d%%" % hit.cover,16)
	label(124,y+84,"Target faces %s    /    Fire %s" % [COMPASS[hit.defender_facing],COMPASS[hit.fire_facing]],15,MUTE)
	var x := size.x/2-338
	var auto_x := x+528
	if hit.shooter=="ATGM":
		_weapon(x+80,y,"Missile",1,hit.missile,vehicle)
		_weapon(x+256,y,"Rifles",2,hit.rifles,vehicle)
		auto_x = x+432
	elif hit.shooter=="IFV":
		_weapon(x+80,y,"Autocannon",1,hit.autocannon,vehicle)
		_weapon(x+256,y,"MG",2,hit.mg,vehicle)
		auto_x = x+432
	elif hit.shooter in ["REC","SCT"]:
		if hit.shooter=="SCT":
			_weapon(x+166,y,"Rifles",1,hit.rifles,vehicle)
		else:
			_weapon(x+166,y,"MG",1,hit.mg,vehicle)
		auto_x = x+342
	elif hit.shooter in ["INF","HAT"]:
		_weapon(x,y,"Rifles",1,hit.rifles,vehicle)
		_weapon(x+176,y,"MG",2,hit.mg,vehicle)
		_weapon(x+352,y,"AT gun" if hit.shooter=="HAT" else "Light AT",3,hit.light_at,vehicle)
	else:
		_weapon(x,y,"AP",1,hit.ap,vehicle)
		_weapon(x+176,y,"HE",2,hit.he,vehicle)
		_weapon(x+352,y,"MG",3,hit.mg,vehicle)
	button(auto_x,y+17,122,"Auto",false,"  [0]")
	label(auto_x+61,y+85,"Best volley",15,MUTE,true)
	x = size.x-328
	var color := BAD if hit.remaining==0 else LIME if hit.damage>0 else AMBER
	label(x,y+32,"PREDICTED HP",14,MUTE)
	label(x+264,y+33,"%d → %d" % [hit.hp,hit.remaining],21,color,true)
	for i in range(hit.hp):
		var step := 304.0/hit.hp
		panel(x+step*i,y+45,step-3,11,CYAN if i<hit.remaining else BAD)
	var status := "%d damage" % hit.damage if hit.damage>0 else "No damage"
	if hit.remaining==0:
		status += "   /   Lethal"
	label(x,y+85,status,18,color)

func _pitch_gauge(aim: Gun,shot: Gun.Check,x: float,y: float) -> void:
	var up := rad_to_deg(atan(aim.gun.elevation_percent/100.0))
	var down := rad_to_deg(atan(aim.gun.depression_percent/100.0))
	var scale_x := 112.0/maxf(45.0,maxf(up,down))
	label(x,y+26,"GUN PITCH",14,MUTE,true)
	panel(x-112,y+48,224,6,LINE)
	panel(x-down*scale_x,y+48,(up+down)*scale_x,6,LIME)
	draw_line(Vector2(x,y+42),Vector2(x,y+60),PAPER,1)
	if shot:
		var at := x+clampf(shot.angle*scale_x,-112,112)
		var col := AMBER if shot.status in [Gun.Status.TOO_HIGH,Gun.Status.TOO_LOW] else PAPER
		draw_circle(Vector2(at,y+51),7,INK)
		draw_circle(Vector2(at,y+51),4.5,col)
	label(x,y+85,"−%.1f°    to    +%.1f°" % [down,up],16,PAPER,true)

func draw_aim_panel(game: Rules,y: float) -> void:
	var aim: Gun = host.aim
	if aim.shooter=="SPG":
		_shell_panel(game,aim,y)
		return
	var shot: Gun.Check = host.aim_check
	var col := _aim_color(shot) if shot else CYAN
	panel(24,y+18,5,72,col)
	var source := "PLANNED" if aim.planned else "CURRENT"
	if aim.shooter=="ATGM":
		var status := "MISSILE READY"
		if aim.reloading:
			status = "READY TURN %d" % game.units[host.selected].primary_ready
		label(45,y+30,"ATGM    /    %s    /    %s" % [source,status],14,AMBER if aim.reloading else CYAN)
	elif aim.reloading:
		label(45,y+30,"MG    /    %s    /    CANNON RELOADING" % source,14,AMBER)
	else:
		var title: String = {"IFV":"IFV","INF":"RIFLE SQUAD","REC":"RECON MG","MBT":"TANK GUN","SCT":"RECON INFANTRY","HAT":"HEAVY AT"}[aim.shooter]
		label(45,y+30,"%s    /    %s    /    %d–%d HEXES" % [title,source,aim.min_range,aim.max_range],14,CYAN)
	if shot:
		var target := game.label(shot.trace.finish)
		if not shot.contact.is_empty():
			target += "  "+shot.contact
		var text := "%s  →  %s    /    %d %s    /    %+.1f°" % [game.label(aim.origin),target,shot.distance,"hex" if shot.distance==1 else "hexes",shot.angle]
		label(45,y+57,text,16)
		var tint := AMBER if shot.volley and shot.volley.damage==0 else col
		label(45,y+86,_aim_description(game,shot),21,tint)
		_profile(shot.trace,431,y,size.x-1118)
		if shot.volley and host.sight_pin!=Rules.NONE:
			_volley_bar(shot.volley,y-VOLLEY_HEIGHT)
	else:
		label(45,y+59,"From "+game.label(aim.origin)+"    /    "+str(aim.contacts.size())+" contacts",18)
		label(45,y+86,"Hover over a hex to check aim",18)
		label(416,y+44,"Cyan hexes show ready weapons.",16,CYAN)
		label(416,y+74,"Green sights mark eligible targets.",16,LIME)
	if aim.shooter=="SCT":
		var profile: Dictionary = game.config.suppressed_rifles
		label(size.x-625,y+30,"SUPPRESSED RIFLES",14,MUTE)
		label(size.x-625,y+56,"Infantry only    /    %d HP" % profile.infantry,16,PAPER)
		label(size.x-625,y+82,"Firing signature  +%d" % profile.signature,16,CYAN)
	elif aim.shooter=="IFV":
		var ac: Dictionary = game.config.autocannon
		label(size.x-625,y+30,"Autocannon    %d–%d hexes" % [ac.min_range,ac.max_range],16,CYAN)
		label(size.x-625,y+55,"MG    %d–%d hexes" % [aim.gun.mg.min_range,aim.gun.mg.max_range],16,PAPER)
		label(size.x-625,y+80,"PEN %d    /    Cap %d HP" % [ac.penetration,ac.cap],15,MUTE)
	elif aim.shooter=="REC":
		var mg: Dictionary = aim.gun.mg
		label(size.x-625,y+30,"MACHINE GUN",14,MUTE)
		label(size.x-625,y+56,"PEN %d    /    Vehicle cap %d HP" % [mg.penetration,mg.cap],16,PAPER)
		label(size.x-625,y+82,"Firing signature  +%d" % mg.signature,16,CYAN)
	elif aim.shooter=="ATGM":
		var missile: Dictionary = game.config.atgm.missile
		var rifles: Dictionary = game.config.atgm.rifles
		label(size.x-625,y+30,"Missile    %d–%d hexes" % [missile.min_range,missile.max_range],16,MUTE if aim.reloading else CYAN)
		label(size.x-625,y+55,"Rifles       %d–%d   /   Infantry" % [rifles.min_range,rifles.max_range],16,PAPER)
		label(size.x-625,y+80,"PEN %d    /    Cap %d HP" % [missile.penetration,missile.cap],15,MUTE)
	elif aim.shooter in ["INF","HAT"]:
		var squad: Dictionary = game.config.heavy_squad if aim.shooter=="HAT" else game.config.squad
		var profiles: Array[Dictionary] = [squad.rifles,aim.gun.mg,squad.light_at]
		for i in range(profiles.size()):
			var profile := profiles[i]
			var in_range: bool = not shot or (shot.distance>=profile.min_range and shot.distance<=profile.max_range)
			var row := y+30+i*25
			label(size.x-625,row,["Rifles","Machine gun","AT gun" if aim.shooter=="HAT" else "Light AT"][i],16,PAPER if in_range else MUTE)
			label(size.x-497,row,"%d–%d hexes" % [profile.min_range,profile.max_range],16,CYAN if in_range else MUTE)
	else:
		_pitch_gauge(aim,shot,size.x-529,y)
	var x := size.x-362
	if not aim.contacts.is_empty():
		button(x,y+12,193,"Next target",false,"   Tab")
	else:
		label(x,y+40,"No spotted targets",17,MUTE)
	if host.fire_available():
		button(x+205,y+12,132,"Fire",true,"   X")
	elif not host.combat_enabled() or aim.planned:
		label(x+212,y+39,"PREVIEW ONLY",14,AMBER)
	elif host.pinned_volley():
		label(x+212,y+39,"NO SHOT",14,AMBER)
	if host.pinned_volley():
		button(x,y+59,110,"Unpin")
		var hint := "G or Esc to exit"
		if host.combat_enabled() and host.has_pending_move():
			hint = "Esc to resolve order first"
		label(x+126,y+86,hint,15)
	else:
		var hint := "Click to pin" if host.sight_pin==Rules.NONE else "Click to unpin"
		if shot and shot.volley:
			hint = "Click for weapons"
		label(x,y+84,hint+"    /    G or Esc to exit",16)

func _profile(trace: Terrain.Trace,x: float,y: float,w: float) -> void:
	var base := y+85
	var ceiling := 4+maxf(trace.eye,trace.target_eye)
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
			var urban: bool = host.game.cells[part.forest_hex].ground=="buildings"
			var trees := Color("daa561") if urban else Color("288167") if dense else Color("81aa4e")
			if part.blocked:
				trees = BAD
			panel(left,crown,maxf(1,right-left-1),top-crown,Color(trees,0.36))
			var count := floori((right-left)/(11 if dense else 18))
			for i in range(count):
				var cx := left+(i+0.5)*(right-left)/count
				var points := PackedVector2Array([Vector2(cx-6,top),Vector2(cx,crown+2),Vector2(cx+6,top)])
				if urban:
					panel(cx-5,crown+3,10,maxf(0,top-crown-3),trees)
				else:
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
	var b := Vector2(x+w,base-scale_y*(trace.spans.back().level+trace.target_eye))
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
			label(45,y+87,("Buildings at " if game.cells[trace.first_block.forest_hex].ground=="buildings" else "Dense forest at ")+game.label(trace.first_block.forest_hex),21,BAD)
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
				result = "Through dense cover"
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
		var bonus := game.terrain.vision_range(origin,base,host.foot_observer())-base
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
		var zone := game.terrain.cells[p].zone
		if zone!="" and not game.economy.is_empty():
			var names := ["Neutral",game.side_name(0),game.side_name(1),"Contested"]
			location += "   /   %s   ·   %d cr" % [names[_owner(game,zone)+1],game.terrain.income[zone]]
		if game.occupied.has(p):
			var unit := game.units[game.occupied[p]]
			location += "   /   "+unit.name
			if host.showing_fog():
				location += "   /   %d HP    %d base MP    %d vision    %d optics    %d stealth" % [unit.hp,unit.mp,unit.vision,unit.optics,unit.stealth]
		elif selected >= 0:
			var a: Vector2i = game.units[selected].pos
			if Rules.distance(a,p)==1:
				var step := game.cost(selected,a,p,host.reverse)
				if step == Rules.BLOCKED:
					location += "   /   "+game.terrain.crossing_error(a,p,game.units[selected].mobility)
				elif game.terrain.flags(a,p) & Rules.Terrain.ROAD:
					location += "   /   Road step %d MP" % step
				else:
					location += "   /   Off-road step %d MP" % step
		if host.showing_fog():
			for mark: Dictionary in host.game.last_seen:
				if mark.pos == p:
					location += "   /   %s last seen %s" % [mark.code,contact_age(mark.age)]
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
			panel(20,y-219,364,168,INK)
			label(35,y-193,"Cover   %d%% foot   /   %d%% vehicle" % [
				game.terrain.cover(p,false),game.terrain.cover(p,true)],15,PAPER)
			label(35,y-173,"Concealment   +%d" % game.terrain.concealment(p,game.config.detection),15,MUTE)
			label(35,y-156,"ROAD ONLY" if ground=="bridge" else "OFF-ROAD",14,CYAN)
			label(164,y-156,"ENTRY",14,MUTE)
			label(247,y-156,"PER LEVEL ↑",14,MUTE)
			var i := 0
			for mode: String in ["tracks","wheels","foot"]:
				var ink := LIME if selected >= 0 and game.units[selected].mobility==mode else PAPER
				var row := y-128+28*i
				label(35,row,["Tracked","Wheeled","Infantry"][i],16,ink)
				var blocked_here := game.terrain.entry_error(p,mode)!=""
				var entry := int(game.config.road_cost) if ground=="bridge" else int(table[mode].get(ground,0))
				label(164,row,"Blocked" if blocked_here else "%d MP" % entry,16,BAD if blocked_here else ink)
				label(247,row,"—" if blocked_here or ground=="bridge" else "+%d MP" % table[mode].uphill,16,ink)
				i += 1
	else:
		location += "   /   Hold I"
	panel(20,y-49,font.get_string_size(location,HORIZONTAL_ALIGNMENT_LEFT,-1,16).x+30,34,INK)
	label(35,y-26,location,16)

func _pool_checklist(x: float,y: float) -> void:
	panel(x,y,644,1,LINE)
	label(x,y+24,"HOST MAP POOL",15,LIME)
	var hint: String = "Keep at least one map checked for the vote." if host.custom_map.is_empty() else "Custom    /    "+host.custom_map.title
	label(x+157,y+24,hint,15,MUTE)
	var i := 0
	var titles := Rules.MAPS.keys()
	if not host.custom_map.is_empty():
		titles.append("Custom")
	var step := 163 if titles.size()==4 else 218
	for title: String in titles:
		var at := Vector2(x+i*step,y+36)
		var rect := Rect2(at,Vector2(step-8,42))
		var on: bool = (host.map_pool&(1<<i))!=0
		buttons["Pool "+title] = rect
		draw_rect(rect,Color("304649") if rect.has_point(get_local_mouse_position()) else Color("203336"))
		var box := Rect2(at+Vector2(12,12),Vector2(18,18))
		draw_rect(box,LIME if on else LINE,on,-1.0 if on else 1.5)
		if on:
			draw_polyline(PackedVector2Array([at+Vector2(15,21),at+Vector2(20,26),at+Vector2(27,16)]),INK,2.4,true)
		label(at.x+38,at.y+27,title,14 if step==163 else 16,PAPER if on else MUTE)
		i += 1

func fog_toggle(x: float,y: float) -> void:
	button(x,y,180,"Network fog",host.network_fog,"   ON" if host.network_fog else "   OFF")

func draw_online() -> void:
	var x := size.x/2-350
	var y := size.y/2-167
	var hosting: bool = host.online_seat == 0
	panel(x,y,700,334,INK)
	label(x+32,y+48,"HOST ONLINE" if hosting else "JOIN ONLINE",22,LIME)
	fog_toggle(x+301,y+20)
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
		label(x+32,y+233,"Match both fog settings. Disable the tunnel after the test.",16,MUTE)
	else:
		label(x+32,y+233,"Match the host’s fog setting. Leaving ends the test for both players.",16,MUTE)
	button(x+32,y+261,130,"Back",false,"   Esc")
	button(x+176,y+261,235,"Paste address" if hosting else "Paste invitation")
	if not address.is_empty():
		button(x+425,y+261,243,"Start host" if hosting else "Join game",true)

func _draw_balance(link: Session) -> void:
	panel(0,0,size.x,size.y,INK)
	var x := size.x/2-385
	var y := size.y/2-270
	var start: int = host.balance_page*host.BALANCE_ROWS
	var total := link.differences.size()
	var stop := mini(start+host.BALANCE_ROWS,total)
	label(x,y+33,"MATCH BALANCE",24,LIME)
	label(x+581,y+33,"%d–%d of %d changes" % [start+1,stop,total],16,MUTE)
	var prompt := "Waiting for the host to choose a complete set."
	match link.review:
		Session.Review.HOST: prompt = "Choose one complete set for both players."
		Session.Review.WAIT: prompt = "Waiting for the guest to confirm."
		Session.Review.CONFIRM: prompt = "Host declined your values. Use host values for this match and rematches?"
	label(x,y+69,prompt,19,PAPER)
	label(x,y+97,"The choice expires when you leave. Neither file will be changed.",16,MUTE)
	label(x+12,y+143,"Setting",16,MUTE)
	label(x+550,y+143,link.view.side_name(0)+"  /  host",16,Field.TEAMS[link.view.color_id(0)],true)
	label(x+696,y+143,link.view.side_name(1)+"  /  guest",16,Field.TEAMS[link.view.color_id(1)],true)
	for i in range(start,stop):
		var row := link.differences[i]
		var line := y+171+29*(i-start)
		if i%2==0:
			panel(x,line-20,770,28,Color("1a2e33"))
		label(x+12,line,row[0],17)
		label(x+550,line,row[1],17,Field.TEAMS[link.view.color_id(0)],true)
		label(x+696,line,row[2],17,Field.TEAMS[link.view.color_id(1)],true)
	if start>0:
		button(x,y+478,104,"Previous")
	if stop<total:
		button(x+114,y+478,88,"Next")
	button(x+282,y+478,128,"Leave",false,"   Esc")
	if link.review==Session.Review.HOST:
		button(x+442,y+478,156,"Use host")
		button(x+614,y+478,156,"Use guest")
	elif link.review==Session.Review.CONFIRM:
		button(x+570,y+478,200,"Accept host",true)

func draw_connection() -> void:
	var x := size.x/2-270
	var y := size.y/2-130
	panel(x,y,540,260,INK)
	var online: bool = host.session != null and host.session.online
	label(x+32,y+50,"ONLINE   /   DTLS" if online else "LOCALHOST",21,LIME)
	if host.entering_code:
		fog_toggle(x+328,y+21)
		label(x+32,y+95,"Enter six digits or paste a trusted DTLS invitation.",17)
		label(x+32,y+147,host.join_code.rpad(6,"_"),32,CYAN)
		button(x+32,y+186,116,"Back",false,"   Esc")
		button(x+160,y+186,146,"Paste invite")
		if host.join_code.length() == 6:
			button(x+320,y+186,188,"Connect",true,"   Enter")
		return
	var link: RefCounted = host.session
	label(x+315,y+49,"NETWORK FOG" if link.fog else "FULL VISIBILITY",16,CYAN)
	if not link.failure.is_empty():
		label(x+32,y+98,link.failure,21,BAD)
		var note := "Use matching map files." if link.failure=="Map files differ" else "Match fog settings and retry with a new invitation."
		label(x+32,y+139,note,16,MUTE)
		if host.report_count()>0:
			button(x+190,y+186,164,"Report",false,"   F4")
	elif link.seat == 0 and online:
		label(x+32,y+91,"Waiting for guest   /   %d:%02d left to join" % [host.invite_seconds/60,host.invite_seconds%60],18,CYAN)
		label(x+32,y+124,"Send the invitation privately. Your guest uses Join Online.",16)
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

func draw_log(game: Rules) -> void:
	var x := size.x-300
	var count := mini(game.events.size(),4)
	log_rect = Rect2(x,92,280,42+24*count)
	draw_rect(log_rect,INK)
	if host.session.fog:
		label(x+14,119,"FOG    /    %d spotted    /    %d last seen" % [game.spotted,game.last_seen.size()],14,CYAN)
	else:
		label(x+14,119,"FULL VISIBILITY    /    REV %d" % game.revision,14,MUTE)
	for i in range(count):
		var event: Dictionary = game.events[game.events.size()-count+i]
		if event.kind=="shell":
			label(x+14,144+24*i,"%02d   " % event.turn+_shell_summary(game,event),15,AMBER)
			continue
		if event.kind=="hit":
			var loss := "%d → %d HP" % [event.before,event.remaining] if event.remaining else "Destroyed"
			var report := "%02d   %s at %s   /   %s" % [event.turn,game.units[event.id].code,game.label(event.pos),loss]
			label(x+14,144+24*i,report,15,Field.TEAMS[game.color_id(event.team)])
			continue
		if host.session.fog or event.kind in Rules.TRANSPORT:
			var line := fog_report(game,event)
			label(x+14,144+24*i,"%02d   %s" % [event.turn,line],15,Field.TEAMS[game.color_id(event.team)])
			continue
		var piece: Dictionary = event.changes[0]
		var text: String = game.units[piece.id].code
		match event.kind:
			"purchased": text += " arrived at " + game.label(piece.pos)
			"step": text += " moved to " + game.label(piece.pos)
			"swapped": text += " swapped with " + game.units[event.changes[1].id].code
			"turned": text += " turned at " + game.label(piece.pos)
			"turn_started": text = game.side_name(event.team)+" turn"
		label(x+14,144+24*i,"%02d   %s" % [event.turn,text],15,Field.TEAMS[game.color_id(event.team)])

func fog_report(game: Rules,event: Dictionary) -> String:
	var side := game.side_name(event.team)
	if event.kind=="control":
		return "Zone control changed"
	if event.kind=="hidden":
		return side+" hidden action"
	if event.kind=="turn":
		return side+" turn"
	var verb: String = {"board":" boarded at ","unload":" unloaded at ","exit":" exited at ","purchased":" arrived at ","spotted":" spotted at ","lost":" lost at ","step":" moved to ","turned":" turned at "}[event.kind]
	return game.units[event.id].code+verb+game.label(event.pos)

func _draw_blast(game: Rules) -> void:
	var dest: Vector2i = host.hover if host.sight_pin==Rules.NONE else host.sight_pin
	hex(host.aim.origin,Color(CYAN,0.2),CYAN,3)
	if not host.aim_check:
		return
	if host.aim_check.status!=Gun.Status.CLEAR:
		hex(dest,Color(BAD,0.14),BAD,3)
		return
	var radius := Gun.Shell.MAX_RADIUS
	for q in range(-radius,radius+1):
		for r in range(maxi(-radius,-radius-q),mini(radius,radius-q)+1):
			var p := dest+Vector2i(q,r)
			if not game.cells.has(p):
				continue
			var distance := Rules.distance(p,dest)
			var tone := BAD if distance==0 else AMBER
			hex(p,Color(tone,0.38-0.12*distance),tone,3 if distance==0 else 1.5)
	for victim in Gun.Shell.hits(game,dest):
		var at := screen(victim.pos)
		var unit := game.units[victim.id]
		var friendly: bool = unit.team==game.team
		var text := "%s  −%d" % [unit.code,victim.before-victim.remaining]
		if victim.remaining==0:
			text = unit.code+"  KO"
		panel(at.x-36,at.y-11,72,22,INK)
		label(at.x,at.y+5,text,14,BAD if friendly else LIME,true)

func _shell_panel(game: Rules,aim: Gun,y: float) -> void:
	var shot: Gun.Check = host.aim_check
	var dest: Vector2i = host.hover if host.sight_pin==Rules.NONE else host.sight_pin
	var he: Dictionary = game.config.howitzer
	label(45,y+28,"HOWITZER    /    INDIRECT HE    /    %d–%d HEXES" % [aim.min_range,aim.max_range],15,CYAN)
	var hint := "Cyan marks range limits. Click a hex to pin."
	var detail := "Blind fire allowed. Friendly units take full damage."
	var warning := false
	if shot:
		hint = "%s → %s    /    %d hexes" % [game.label(aim.origin),game.label(dest),shot.distance]
		if shot.status!=Gun.Status.CLEAR:
			detail = "Inside minimum range" if shot.distance<aim.min_range else "Beyond maximum range"
			warning = true
		else:
			var hits := Gun.Shell.hits(game,dest)
			var allies := 0
			for victim in hits:
				allies += int(game.units[victim.id].team==game.team)
			warning = allies>0
			detail = "%d known targets   /   %d friendly at risk" % [hits.size(),allies]
	if aim.reloading:
		detail = "Reloading until turn %d" % game.units[host.selected].primary_ready
		warning = true
	elif aim.planned:
		detail = "Planned position   /   Confirm movement before firing"
	label(45,y+56,hint,18)
	label(45,y+86,detail,18,BAD if warning else PAPER)
	var x := size.x-362
	label(x-367,y+33,"BLAST    /    CENTER  ·  1 HEX  ·  2 HEXES",14,MUTE)
	label(x-367,y+62,"%d%%     /     %d%%     /     %d%%" % [he.center,he.inner,he.outer],20,AMBER)
	label(x-367,y+88,"Top armor   /   %d friendly turns to reload" % he.cooldown,15,MUTE)
	if not aim.contacts.is_empty():
		button(x,y+12,193,"Next target",false,"   Tab")
	if host.fire_available():
		button(x+205,y+12,132,"Fire",true,"   X")
	if host.sight_pin!=Rules.NONE:
		button(x,y+59,110,"Unpin")
	label(x+126,y+86,"G or Esc to exit",15,MUTE)

func _confirm_shell(game: Rules,order: Dictionary) -> void:
	var x := size.x/2-320
	var y := (size.y-108)/2-151
	var allies := 0
	var losses := 0
	var enemy := 0
	var command := false
	for hit_info in Gun.Shell.hits(game,order.dest):
		var unit := game.units[hit_info.id]
		if unit.team==game.team:
			allies += 1
			if hit_info.remaining==0:
				command = command or unit.code=="CMD"
				losses += 1+int(game.passenger(hit_info.id)>=0)
		else:
			enemy += 1
	panel(0,0,size.x,size.y,Color(0.02,0.06,0.07,0.48))
	panel(x,y,640,302,INK)
	panel(x,y,640,4,BAD if allies else AMBER)
	label(x+28,y+39,"HOWITZER    /    INDIRECT HE    /    ENDS TURN",15,AMBER)
	label(x+28,y+82,"Fire at "+game.label(order.dest)+"?",29)
	label(x+28,y+119,"%d visible enemies in blast   /   %d friendly at risk" % [enemy,allies],19)
	var warning := "Hidden enemies and blind hits stay unconfirmed." if host.showing_fog() else "No friendly units at risk."
	if allies:
		warning = "Friendly fire   /   %d destroyed" % losses
		if command:
			warning += "   /   Includes your command!"
	label(x+28,y+157,warning,19,BAD if allies else MUTE)
	label(x+28,y+197,"Gun ready on turn %d. Firing makes the gun easier to spot." % Gun.next_primary_turn(game,"SPG"),16,MUTE)
	button(x+28,y+231,252,"Cancel shot",false,"    Esc")
	button(x+298,y+231,314,"Confirm shot",true,"    Enter")

func _shell_summary(game: Rules,shot: Dictionary) -> String:
	var place := " at "+game.label(shot.pos) if shot.pos!=Rules.NONE else ""
	return "HE%s   /   %d known hits" % [place,shot.hits.size()]

func _shell_report(game: Rules,shot: Dictionary) -> void:
	log_rect = Rect2(20,94,310,78)
	draw_rect(log_rect,INK)
	panel(20,94,4,78,AMBER)
	label(39,122,"TURN %02d    /    ARTILLERY" % shot.turn,15,AMBER)
	label(39,153,_shell_summary(game,shot),18)

## Animation timing uses the recipient's trail alone. Never draw a line
## across a gap in observed airspace, or extrapolate back to a hidden gun.
func skip_previous_flight(game: Rules) -> void:
	_flight_board = game.get_instance_id()
	_flight_turn = game.turn-1
	_flight_start = -5000

func _draw_flight(game: Rules,shot: Dictionary) -> void:
	if _flight_board!=game.get_instance_id() or _flight_turn!=shot.turn:
		_flight_board = game.get_instance_id()
		_flight_turn = shot.turn
		_flight_start = Time.get_ticks_msec()
	var elapsed := (Time.get_ticks_msec()-_flight_start)/1000.0
	if elapsed>Flight.LIFETIME:
		return
	var alpha := minf(1.0,Flight.LIFETIME-elapsed)
	var paths := Flight.segments(host.field,game,shot)
	Flight.draw(self,host.cam,paths,elapsed,not shot.has("sky"))
	if elapsed>=Flight.DURATION:
		if shot.pos!=Rules.NONE:
			hex(shot.pos,Color(AMBER,0.32*alpha),Color(AMBER,alpha),3)
			Flight.impact(self,screen(shot.pos),elapsed-Flight.DURATION)
		for victim: Dictionary in shot.hits:
			var at := screen(victim.pos)
			var loss := "KO" if victim.remaining==0 else "−%d" % (victim.before-victim.remaining)
			draw_circle(at,15,Color(INK,alpha))
			label(at.x,at.y+5,loss,15,Color(BAD,alpha),true)
