extends RefCounted

## Map thumbnails come exclusively from public terrain. Cache the raster
## and line work once so cursor changes only redraw the three cards.
const Hud := preload("res://view/hud.gd")
const Field := Hud.Field
const Rules := Hud.Rules
const Terrain := Rules.Terrain
const BASE := Color("091719")
const TILE := Color("182e32")

class Preview:
	const EDGE := [Vector2(4,-2),Vector2(4,2),Vector2(0,5),Vector2(-4,2),Vector2(-4,-2),Vector2(0,-5)]
	var name: String
	var description: String
	var texture: ImageTexture
	var dimensions: Vector2
	var roads := PackedVector2Array()
	var borders := PackedVector2Array()
	var spawns := PackedVector2Array()
	var starts: Array[String] = []

	func _init(settings: Dictionary) -> void:
		var width := int(settings.columns)
		var height := int(settings.rows)
		var map := Terrain.new(settings.terrain,width,height)
		name = settings.terrain.name
		description = "%d × %d hexes     /     %d sectors" % [width,height,map.income.size()]
		var raster := Image.create_empty(8*(width+1),7*height+3,false,Image.FORMAT_RGBA8)
		dimensions = raster.get_size()
		var origin := Vector2i((width>>1)*8+8,(height>>1)*7+5)
		for p: Vector2i in map.cells:
			var cell := map.cells[p]
			var at := origin+Vector2i(p.x*8+p.y*4,p.y*7)
			var color: Color = Field.COLORS[cell.level]
			match cell.ground:
				"forest": color = Color("234e3d") if cell.dense else Color("4a7547")
				"buildings": color = Color("e1c290")
				"rock": color = Color("b49776")
				"river","bridge","ford": color = Color("318da7")
			if cell.zone!="":
				var seat := map.homes.find(cell.zone)
				color = color.lerp(Field.NEUTRAL if seat<0 else Field.TEAMS[seat],0.2 if seat<0 else 0.5)
				for i in 6:
					var other: Vector2i = p+Rules.DIR[i]
					if not map.cells.has(other) or map.cells[other].zone!=cell.zone:
						borders.append(Vector2(at)+EDGE[i])
						borders.append(Vector2(at)+EDGE[(i+1)%6])
			raster.fill_rect(Rect2i(at.x-4,at.y-3,8,7),color)
			if cell.tower:
				raster.fill_rect(Rect2i(at.x-2,at.y-2,4,4),Hud.PAPER)
		for edge: Vector4i in map.edges:
			if map.edges[edge]&Terrain.ROAD:
				roads.append(Vector2(origin)+Vector2(8*edge.x+4*edge.y,7*edge.y))
				roads.append(Vector2(origin)+Vector2(8*edge.z+4*edge.w,7*edge.w))
		for side in 2:
			var p := map.spawns[side]
			spawns.append(Vector2(origin)+Vector2(8*p.x+4*p.y,7*p.y))
			var direction := "East" if map.inward(side)==3 else "West"
			starts.append(direction if map.homes[side]==direction else map.homes[side]+" · "+direction)
		raster.generate_mipmaps()
		texture = ImageTexture.create_from_image(raster)

	func draw(ui: Hud,box: Rect2) -> void:
		var scale := minf(box.size.x/dimensions.x,box.size.y/dimensions.y)
		var offset := box.get_center()-dimensions*scale/2
		ui.draw_texture_rect(texture,Rect2(offset,dimensions*scale),false)
		ui.draw_set_transform(offset,0,Vector2.ONE*scale)
		if not roads.is_empty():
			ui.draw_multiline(roads,Color("3b362a"),2.4/scale,true)
			ui.draw_multiline(roads,Color("e5cf9f"),1.1/scale,true)
		ui.draw_multiline(borders,Color("ffe597"),1.4/scale,true)
		ui.draw_set_transform(Vector2.ZERO)
		for side in 2:
			var at := offset+spawns[side]*scale
			ui.draw_circle(at,10,Hud.INK)
			ui.draw_circle(at,7,Field.TEAMS[side])

const Lobby := Hud.Session.MapLobby
const Change := Lobby.Vote.Change
var lobby: Lobby
var options: Array[int] = []
var previews: Dictionary[int,Preview] = {}
var keys: Array[String] = []

func _init(state: Lobby) -> void:
	lobby = state
	refresh()

func refresh() -> void:
	for i in lobby.maps.size():
		if lobby.included(i) and not previews.has(i):
			options.append(i)
			previews[i] = Preview.new(lobby.maps[i].fixture)
			keys.append(previews[i].name)

func pick(key: String) -> int:
	if lobby.stage==Lobby.Stage.SIDE:
		return Rules.SIDE_NAMES.find(key)
	var index := keys.find(key)
	return options[index] if index>=0 else -1

func hover(key: String) -> void:
	var index := pick(key)
	if lobby.choosing() and lobby.vote.hovered[lobby.seat]!=index:
		lobby.change(Change.HOVER,index,Time.get_ticks_msec())

func action(key: String) -> void:
	if not lobby.choosing():
		return
	if key==("Lock map" if lobby.stage==Lobby.Stage.MAP else "Lock side"):
		lobby.change(Change.LOCK,lobby.vote.selected[lobby.seat],Time.get_ticks_msec())
	elif pick(key)>=0:
		lobby.change(Change.SELECT,pick(key),Time.get_ticks_msec())

func shortcut(code: Key) -> String:
	if code==KEY_ESCAPE:
		return "Leave"
	if code in [KEY_ENTER,KEY_KP_ENTER]:
		match lobby.stage:
			Lobby.Stage.MAP: return "Lock map"
			Lobby.Stage.SIDE: return "Lock side"
			Lobby.Stage.ASSIGNED: return "Choose deck"
	var choices: Array = keys if lobby.stage==Lobby.Stage.MAP else Rules.SIDE_NAMES
	if code>=KEY_1 and code<KEY_1+choices.size():
		return choices[code-KEY_1]
	return ""

func _who(seat: int) -> String:
	return ("Host" if seat==0 else "Guest")+("  ·  You" if seat==lobby.seat else "")

func _option(ui: Hud,box: Rect2,index: int,key: String) -> void:
	var vote := lobby.vote
	if not vote.locked[lobby.seat]:
		ui.buttons[key] = box
	var active := vote.selected[lobby.seat]==index
	var over := vote.hovered[lobby.seat]==index
	ui.draw_rect(box,Color("263f41") if active or over else TILE)
	ui.draw_rect(box,Hud.LIME if active else Hud.PAPER if over else Hud.LINE,false,2 if active else 1)
	for side in 2:
		var y := box.end.y-66+side*35
		var text := ""
		var tint := Hud.LIME if side==lobby.seat else Hud.CYAN
		if vote.selected[side]==index:
			text = "Locked" if vote.locked[side] else "Selected"
		if vote.hovered[side]==index:
			text = "Hovering" if text=="" else "Selected   ·   Hovering"
		if text!="":
			ui.panel(box.position.x+14,y-7,box.size.x-28,31,Color(tint,0.10))
			ui.panel(box.position.x+14,y-7,3,31,tint)
		ui.label(box.position.x+28,y+14,_who(side),15,tint if text!="" else Hud.MUTE)
		ui.label(box.position.x+box.size.x*0.49,y+14,text if text!="" else "—",16,tint if text!="" else Hud.LINE)

func _maps(ui: Hud,x: float,y: float) -> void:
	var width := 315 if options.size()==4 else 422
	var left := x+(1320-options.size()*(width+20)+20)/2
	for ordinal in options.size():
		var index := options[ordinal]
		var preview := previews[index]
		_option(ui,Rect2(left,y,width,465),index,preview.name)
		var pt := 25
		while pt>12 and ui.font.get_string_size(preview.name,HORIZONTAL_ALIGNMENT_LEFT,-1,pt).x>width-61:
			pt -= 1
		ui.label(left+15,y+41,preview.name,pt)
		ui.label(left+20,y+72,preview.description,16,Hud.MUTE)
		ui.label(left+width-32,y+39,str(ordinal+1),17,Hud.MUTE)
		ui.panel(left+16,y+90,width-32,226,BASE)
		preview.draw(ui,Rect2(left+22,y+96,width-44,214))
		for side in 2:
			ui.label(left+22,y+339+side*22,Rules.SIDE_NAMES[side]+"  /  "+preview.starts[side],15,Field.TEAMS[side])
		ui.panel(left+15,y+375,width-30,1,Hud.LINE)
		left += width+20

func _sides(ui: Hud,x: float,y: float,done: bool) -> void:
	var preview := previews[lobby.map_vote.winner]
	ui.panel(x,y,756,465,TILE)
	ui.label(x+23,y+42,preview.name,17 if preview.name.length()>22 else 24)
	ui.label(x+571,y+38,preview.description,16,Hud.MUTE,true)
	preview.draw(ui,Rect2(x+20,y+66,716,379))
	for side in 2:
		var left := x+784
		var top := y+side*243
		var box := Rect2(left,top,536,222)
		var tint: Color = Field.TEAMS[side]
		var name: String = Rules.SIDE_NAMES[side]
		if done:
			ui.draw_rect(box,TILE)
			var owner := 0 if side==lobby.side_vote.winner else 1
			ui.label(left+28,top+166,_who(owner),24,Hud.LIME if owner==lobby.seat else Hud.PAPER)
		else:
			_option(ui,box,side,name)
			ui.label(left+495,top+42,str(side+1),17,Hud.MUTE)
		ui.panel(left,top,5,222,tint)
		ui.label(left+28,top+52,name,31,tint)
		ui.label(left+28,top+95,preview.starts[side],23)

func draw(ui: Hud) -> void:
	var x := (ui.size.x-1320)/2
	var y := (ui.size.y-726)/2
	var done := lobby.stage==Lobby.Stage.ASSIGNED
	var maps := not done and lobby.stage!=Lobby.Stage.SIDE
	var seat := lobby.seat
	ui.panel(0,0,ui.size.x,ui.size.y,BASE)
	ui.panel(x,y+4,5,66,Hud.LIME)
	ui.label(x+22,y+22,"MATCH SETUP     /     "+_who(seat).to_upper()+"     /     "+("FOG OF WAR" if ui.host.session.fog else "FULL VISIBILITY"),15,Hud.MUTE)
	ui.label(x+20,y+67,"Vote for a map" if maps else "Starting sides" if done else "Choose your side",35)
	ui.button(x+1168,y+18,152,"Leave",false,"    Esc")
	if not lobby.choosing() and not done:
		var message := "Checking the map pool with your opponent…"
		if lobby.stage==Lobby.Stage.OFFERED:
			ui.label(x+660,y+254,"Custom map     /     %d × %d     /     %d bytes" % [lobby.dimensions.x,lobby.dimensions.y,lobby.size],27,Hud.CYAN,true)
			message = "Receive this map in memory for the vote and any rematches. Leave to decline."
			ui.button(x+516,y+415,288,"Accept map",true)
		elif lobby.stage in [Lobby.Stage.SENDING,Lobby.Stage.RECEIVING]:
			message = "Sharing custom map    /    %d of %d bytes" % [lobby.offset,lobby.size]
		elif lobby.size>0 and lobby.offset==0:
			message = "Waiting for your opponent to accept the custom map…"
		ui.label(x+660,y+350,message,21,Hud.MUTE,true)
		return
	var prompt := "Different votes trigger a coin toss between the two selected maps."
	if maps:
		_maps(ui,x,y+139)
	else:
		var map_note := "Map coin toss" if lobby.map_vote.needs_coin() else "Both voted"
		prompt = map_note+"  ·  "+previews[lobby.map_vote.winner].name+"      /      "
		if done:
			if lobby.side_vote.needs_coin():
				var contested := lobby.side_vote.selected[0]
				var winner := "Host" if contested==lobby.side_vote.winner else "Guest"
				prompt += winner+" won the side toss and plays "+Rules.SIDE_NAMES[contested]+"."
			else:
				prompt += "Both players got their chosen side."
		else:
			prompt += "If you choose the same side, a coin toss decides who gets it."
		_sides(ui,x,y+139,done)
	ui.label(x,y+111,prompt,19,Hud.CYAN)
	ui.panel(x,y+640,1320,1,Hud.LINE)
	if done:
		var own := lobby.side_vote.winner if seat==0 else 1-lobby.side_vote.winner
		ui.label(x,y+688,"You play "+Rules.SIDE_NAMES[own]+"   /   "+previews[lobby.map_vote.winner].starts[own],24,Field.TEAMS[own])
		if ui.host.session.selecting:
			ui.button(x+1032,y+662,288,"Choose deck",true,"    Enter")
		else:
			ui.label(x+1140,y+688,"Checking settings…",17,Hud.MUTE,true)
		return
	var vote := lobby.vote
	if vote.locked[seat]:
		ui.label(x,y+692,"Locked. Waiting for your opponent…",21,Hud.LIME)
		return
	var picked := vote.selected[seat]
	ui.label(x,y+683,"Click a card or press its number. Your opponent sees your hover and selection.",18)
	ui.label(x,y+716,"You can change your pick until you lock it.",16,Hud.MUTE)
	var title := "Lock map" if maps else "Lock side"
	if picked>=0:
		ui.button(x+1032,y+665,288,title,true,"    Enter")
	else:
		ui.panel(x+1032,y+665,288,42,TILE)
		ui.label(x+1176,y+692,title,16,Hud.MUTE,true)
