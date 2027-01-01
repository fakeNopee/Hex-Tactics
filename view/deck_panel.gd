extends SubViewport

## A private selector for one player. Only the inspected catalogue model
## is drawn in this viewport. The HUD supplies the surrounding controls.
const Hud := preload("res://view/hud.gd")
const Field := Hud.Field
const Deck := Hud.Rules.Deck
const BASE := Color("091719")
const TILE := Color("1b3135")
const ROLES := {
	"SPG":"Indirect fire", "IFV":"Troop transport", "MBT":"Armor", "REC":"Mobile recon", "INF":"Line infantry", "CMD":"Zone control",
	"ATGM":"Anti-armor", "HAT":"Heavy anti-armor", "SCT":"Foot recon"
}
var _settings: Dictionary
var seat: int
var side_id: int
var network: bool
var fog: bool
var locked := false
var other_ready := false
var handoff := false
var roster: Array
var cards: Array
var focus := 0
var budget: int
var _model: Node3D
var _camera := Camera3D.new()

func _init(settings: Dictionary,side: int,connected: bool,with_fog: bool) -> void:
	seat = side
	side_id = 1-side if settings.terrain.get("swap_starts",false) else side
	network = connected
	fog = with_fog
	_settings = settings
	roster = settings.roster
	budget = int(settings.terrain.budget)
	cards = Deck.starter(roster)
	size = Vector2i(900,360)
	own_world_3d = true
	transparent_bg = true
	msaa_3d = Viewport.MSAA_4X
	render_target_update_mode = SubViewport.UPDATE_ONCE

func _ready() -> void:
	add_child(_camera)
	_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	var env := Environment.new()
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color.WHITE
	env.ambient_light_energy = 0.62
	_camera.environment = env
	var light := DirectionalLight3D.new()
	add_child(light)
	light.rotation_degrees = Vector3(-48,-34,0)
	light.light_energy = 1.15
	_inspect(0)

func _inspect(index: int) -> void:
	focus = index
	if _model:
		_model.queue_free()
	_model = Node3D.new()
	add_child(_model)
	var code: String = roster[index].code
	var at := Vector3(0,0.42 if code=="CMD" else 0.31,0)
	_camera.size = 1.85 if code=="SPG" else 1.48 if code in ["MBT","CMD","IFV"] else 1.28
	_camera.look_at_from_position(Vector3(3,3.8,5)+at,at)
	var field: Field = get_parent().field
	field.make_model(_model,code,Field.TEAMS[side_id])
	render_target_update_mode = SubViewport.UPDATE_ONCE

func can_add() -> bool:
	return cards.size()<Deck.LIMIT

func edit(key: String) -> void:
	if locked or handoff:
		return
	match key:
		"Add card":
			if can_add():
				cards.append(roster[focus].code)
		"Starter": cards = Deck.starter(roster)
		"Clear": cards.clear()
		"Local fog":
			if not network and seat==0:
				fog = not fog
		_:
			for i in roster.size():
				if key==roster[i].code:
					_inspect(i)
					return
			for i in cards.size():
				if key=="Remove "+str(i):
					_inspect(Deck.catalogue(roster).find(cards[i]))
					cards.remove_at(i)
					return

func can_unlock() -> bool:
	return (handoff and seat==1) or (network and locked and not other_ready)

func shortcut(key: Key) -> String:
	match key:
		KEY_ENTER,KEY_KP_ENTER: return "Ready" if handoff else "Lock deck"
		KEY_ESCAPE: return "Leave" if network else "Cancel"
		KEY_U: return "Unlock deck" if can_unlock() else ""
		KEY_SPACE: return "Add card"
		KEY_BACKSPACE: return "Remove "+str(cards.size()-1)
	if key>=KEY_1 and key<KEY_1+roster.size():
		return roster[key-KEY_1].code
	return ""

func draw(ui: Hud) -> void:
	var x := (ui.size.x-1320)/2
	var y := (ui.size.y-810)/2
	var color: Color = Field.TEAMS[side_id]
	var player: String = Hud.Rules.SIDE_NAMES[side_id]
	ui.panel(0,0,ui.size.x,ui.size.y,BASE)
	if handoff:
		ui.label(x+660,y+341,_settings.terrain.name.to_upper()+"    /    DECK SELECTION",17,Hud.MUTE,true)
		ui.label(x+660,y+407,"Pass to "+player,44,color,true)
		ui.label(x+660,y+453,"Only "+player+" should see the next screen.",19,Hud.PAPER,true)
		ui.button(x+540,y+498,240,"Ready",true,"    Enter")
		if can_unlock():
			ui.button(x+540,y+566,240,"Unlock deck",false,"    U")
			ui.label(x+660,y+637,"Return to Blue to edit their picks.",16,Hud.MUTE,true)
		return
	ui.panel(x,y+5,6,65,color)
	ui.label(x+22,y+23,_settings.terrain.name.to_upper()+"     /     "+("NETWORK" if network else "LOCAL")+"     /     "+("FOG OF WAR" if fog else "FULL VISIBILITY"),15,Hud.MUTE)
	ui.label(x+20,y+65,player+" deck",35,Hud.PAPER)
	if network:
		var link: Hud.Session = ui.host.session
		if link.room.allowed(link):
			ui.button(x+258,y+33,207,"Sandbox",link.room.wants.has(true),
				"   /   Withdraw" if link.room.wants[seat] else "   /   Join" if link.room.wants[1-seat] else "")
		if ui.host.session.match_number>1:
			var first: String = ui.host.session.view.side_name(ui.host.session.view.first_side)
			var summary := "Match %d    /    %s moves first" % [ui.host.session.match_number,first]
			ui.label(x+490,y+60,summary,17,Hud.CYAN)
			if not locked:
				ui.button(x+756,y+24,176,"Report",false,"    F4")
		ui.label(x+965,y+48,"Opponent locked" if other_ready else "Opponent choosing",17,Hud.LIME if other_ready else Hud.MUTE)
	elif seat==0:
		ui.button(x+996,y+20,156,"Local fog",fog,"   ON" if fog else "   OFF")
	ui.button(x+1170,y+20,150,"Leave" if network else "Cancel",false,"    Esc")
	_catalogue(ui,x,y+100,color)
	_details(ui,x+388,y+100,color)
	_selection(ui,x+910,y+100,color)
	ui.panel(x,y+717,1320,1,Hud.LINE)
	var status := Deck.error(roster,cards)
	var note := Deck.warning(cards) if status=="" else status
	if locked:
		ui.label(x,y+770,"Deck locked. "+("Starting deployment…" if other_ready else "Waiting for your opponent…"),22,Hud.LIME)
		if can_unlock():
			ui.button(x+764,y+748,254,"Unlock deck",false,"    U")
		return
	ui.label(x,y+758,note if note!="" else "Ready to deploy",20,Hud.AMBER if note!="" else Hud.LIME)
	if network and ui.host.session.room.allowed(ui.host.session):
		ui.label(x,y+791,"Sandbox opens an empty, shared editor when both opt in. Your cards stay private.",16,Hud.MUTE)
	else:
		ui.label(x,y+791,"Repeat any card to add its stock. Keep at least one command.",16,Hud.MUTE)
	ui.button(x+764,y+748,110,"Clear")
	ui.button(x+888,y+748,130,"Starter")
	if network and ui.host.session.room.wants[seat]:
		ui.label(x+1176,y+776,"Waiting for shared setup…",16,Hud.CYAN,true)
	elif status.is_empty():
		ui.button(x+1032,y+748,288,"Lock deck",true,"    Enter")
	else:
		ui.panel(x+1032,y+748,288,42,TILE)
		ui.label(x+1176,y+776,"Lock deck",16,Hud.MUTE,true)

func _catalogue(ui: Hud,x: float,y: float,color: Color) -> void:
	ui.label(x,y+25,"Available units",23)
	ui.label(x+305,y+23,"1 – %d" % roster.size(),16,Hud.MUTE)
	for i in roster.size():
		var spec: Dictionary = roster[i]
		var rect := Rect2(x,y+40+59*i,362,55)
		var at := rect.position.y
		var active := focus==i
		if not locked:
			ui.buttons[spec.code] = rect
		ui.draw_rect(rect,Color("28434a") if active or rect.has_point(ui.get_local_mouse_position()) else Hud.INK)
		if active:
			ui.panel(x,at,4,55,color)
			ui.draw_rect(rect,color,false)
		ui.label(x+18,at+26,spec.name,18)
		ui.label(x+18,at+50,"%s    /    %d per card" % [spec.code,spec.copies],15,Hud.MUTE)
		ui.label(x+311,at+26,"%d cr" % spec.price,17,Hud.PAPER,true)
		if spec.code in cards:
			ui.label(x+311,at+50,"×%d" % cards.count(spec.code),16,Hud.LIME,true)
	ui.label(x,y+590,"Select a unit to inspect its card.",16,Hud.MUTE)

func _reach(profile: Dictionary) -> String:
	return "%d–%d" % [profile.min_range,profile.max_range]

func _weapons(code: String) -> String:
	var mg := "MG "+_reach(_settings.tank_gun.mg)
	match code:
		"MBT": return "AP and HE "+_reach(_settings.tank_gun)+"    /    "+mg
		"SPG": return "HE "+_reach(_settings.howitzer)+"   /   Blast radius 2   /   Blind fire"
		"IFV": return "Autocannon "+_reach(_settings.autocannon)+"   /   "+mg+"   /   1 squad"
		"REC": return "Spots for allies    /    "+mg
		"INF","HAT":
			var gear: Dictionary = _settings.heavy_squad if code=="HAT" else _settings.squad
			var gun := "AT gun" if code=="HAT" else "Light AT"
			return "Rifles %s   /   %s   /   %s %s" % [_reach(gear.rifles),mg,gun,_reach(gear.light_at)]
		"ATGM": return "Missiles "+_reach(_settings.atgm.missile)+"    /    Rifles "+_reach(_settings.atgm.rifles)
		"SCT": return "Suppressed rifles "+_reach(_settings.suppressed_rifles)+"    /    Infantry only"
	return "Unarmed. Keep at least one command alive."

func _details(ui: Hud,x: float,y: float,color: Color) -> void:
	var spec: Dictionary = roster[focus]
	var role: String = ROLES[spec.code]
	ui.panel(x,y,496,598,Hud.INK)
	ui.label(x+24,y+36,role.to_upper()+"     /     "+spec.code,15,color)
	ui.label(x+23,y+78,spec.name,28)
	ui.label(x+425,y+76,"%d cr" % spec.price,22,Hud.LIME,true)
	var art := Rect2(x+23,y+102,450,180)
	ui.draw_rect(art,Color("213a3f"))
	for i in range(-4,5):
		ui.draw_line(art.position+Vector2(225+45*i,0),art.position+Vector2(225+45*i,180),Color("2b4649"))
	for i in range(1,4):
		ui.panel(x+23,y+102+45*i,450,1,Color("2b4649"))
	ui.draw_texture_rect(get_texture(),art,false)
	var stats := [spec.hp,spec.mp,spec.vision,spec.optics,spec.stealth]
	for i in stats.size():
		var at := x+68+90*i
		ui.label(at,y+320,str(int(stats[i])),23,Hud.PAPER,true)
		ui.label(at,y+346,["HP","MP","Vision","Optics","Stealth"][i],15,Hud.MUTE,true)
	ui.panel(x+24,y+368,448,1,Hud.LINE)
	ui.label(x+24,y+401,_weapons(spec.code),16)
	var armor := "Foot movement    /    Can cross fords"
	if spec.vehicle:
		armor = "Armor    /    %d front    %d side    %d rear" % [spec.armor.front,spec.armor.side,spec.armor.rear]
	ui.label(x+24,y+432,armor,16,Hud.MUTE)
	ui.label(x+24,y+481,"Buy during deployment or play",18,Hud.CYAN)
	ui.label(x+24,y+509,"%d units per card    /    %d credits per unit" % [spec.copies,spec.price],16,Hud.MUTE)
	if can_add() and not locked:
		ui.button(x+24,y+535,448,"Add card",true,"    Space")
	else:
		var reason := "Remove a card to free a slot"
		ui.panel(x+24,y+535,448,42,TILE)
		ui.label(x+248,y+562,"Deck locked" if locked else reason,16,Hud.MUTE,true)

func _selection(ui: Hud,x: float,y: float,color: Color) -> void:
	ui.label(x,y+25,"Selected cards",23)
	ui.label(x+348,y+24,"%d / %d" % [cards.size(),Deck.LIMIT],18,color)
	var count := 0
	var value := 0
	var codes := Deck.catalogue(roster)
	for i in Deck.LIMIT:
		var rect := Rect2(x,y+50+61*i,410,53)
		var at := rect.position.y
		ui.draw_rect(rect,Hud.INK)
		ui.label(x+16,at+33,"%02d" % (i+1),15,Hud.MUTE)
		if i>=cards.size():
			ui.label(x+60,at+34,"Open slot",17,Hud.LINE.lightened(0.25))
			continue
		var spec: Dictionary = roster[codes.find(cards[i])]
		count += int(spec.copies)
		value += int(spec.copies)*int(spec.price)
		ui.label(x+60,at+34,spec.name,17)
		ui.label(x+286,at+34,"×%d" % spec.copies,17,Hud.MUTE)
		if not locked:
			var remove := Rect2(x+354,at+5,50,43)
			ui.buttons["Remove "+str(i)] = remove
			var hover := remove.has_point(ui.get_local_mouse_position())
			ui.draw_rect(remove,Color("513433") if hover else TILE)
			ui.label(x+379,at+34,"×",24,Hud.BAD if hover else Hud.PAPER,true)
	ui.label(x,y+449,"%d units in stock    /    %d cr total value" % [count,value],17,Hud.MUTE)
	ui.panel(x,y+473,410,125,TILE)
	ui.label(x+20,y+505,"Deployment budget",17)
	ui.label(x+339,y+505,"%d cr" % budget,18,Hud.PAPER,true)
	ui.panel(x+20,y+523,370,3,color)
	ui.label(x+20,y+571,"Starting units",19)
	ui.label(x+339,y+571,"0",25,Hud.LIME,true)
