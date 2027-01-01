extends RefCounted

## Local input only. Return at most one existing editor action per submission.
const Hud := preload("res://view/hud.gd")
const Editor := Hud.Session.Room.Editor
const Edit := Editor.Edit
const TuningPanel := preload("res://view/tuning_panel.gd")
const TOP := 74
const FOOT := 214
const SETTINGS := {"hp":Edit.HEALTH,"face":Edit.FACE,"reload":Edit.RELOAD,"side":Edit.SIDE}
var board: Editor
var balance: TuningPanel
var opened := false
var line := ""
var caret := 0
var history: Array[String] = []
var index := 0
var unfinished := ""
var response := ""
var error := ""

func _init(panel: TuningPanel) -> void:
	balance = panel
	board = panel.board

func _reject(reason: String) -> Array:
	error = reason
	return []

func _point(token: String,cursor: Vector2i) -> Vector2i:
	if token=="@":
		return cursor if board.cells.has(cursor) else Editor.NONE
	return board.point_for_label(token)

func _seat(token: String) -> int:
	for i in Editor.SIDE_NAMES.size():
		if Editor.SIDE_NAMES[i].to_lower()==token:
			return board.color_id(i)
	return -1

func _number(token: String) -> int:
	if token.length()>10 or not token.is_valid_int():
		return -1
	var value := token.to_int()
	return value if value>=0 and value<=2147483647 else -1

func _setting(args: PackedStringArray) -> Array:
	for id in balance.fields.size():
		var key: String = balance.fields[id].label
		if key.to_lower()!=args[1]:
			continue
		if args[0]=="set":
			var reason := balance.stage_text(id,args[2])
			if reason!="":
				return _reject(reason)
			balance.focus_field(id)
		var tune := balance.tune
		response = "%s     /     Current  %s     /     Private draft  %s     /     F7 to review" % [
			key,tune.display(id,tune.current[id]),tune.display(id,balance.draft[id])]
		return []
	return _reject("Unknown setting. Use the full name shown in F7.")

func _spawn(args: PackedStringArray,cursor: Vector2i) -> Array:
	var side := _seat(args[1])
	if side<0:
		return _reject("Choose Blue or Red.")
	var codes := Editor.Deck.catalogue(board.config.roster)
	var card := codes.find(args[2].to_upper())
	if card<0:
		return _reject("Choose a unit code from the roster above.")
	var p := _point(args[3] if args.size()>3 else "@",cursor)
	if p==Editor.NONE:
		return _reject("Hover a hex and press Enter, or click a hex to insert its label.")
	var facing := Hud.COMPASS.find(args[4].to_upper()) if args.size()==5 else board.terrain.inward(side)
	if facing<0:
		return _reject("Choose E, SE, SW, W, NW or NE.")
	return [Edit.PLACE,side,card,p.x,p.y,facing,int(board.config.roster[card].hp),0]

func _unit(args: PackedStringArray,cursor: Vector2i) -> Array:
	var p := _point(args[1].trim_suffix("/p"),cursor)
	var id: int = board.occupied.get(p,-1)
	if id>=0 and args[1].ends_with("/p"):
		id = board.passenger(id)
	if id<0:
		return _reject("No such unit. Use a hex, @ for the cursor or /p for a passenger.")
	match args[0]:
		"remove": return [Edit.ERASE,id]
		"move":
			var dest := _point(args[2],cursor)
			if dest==Editor.NONE:
				return _reject("Choose a valid destination hex.")
			return [Edit.MOVE,id,dest.x,dest.y]
	var value: int
	match args[0]:
		"side": value = _seat(args[2])
		"face": value = Hud.COMPASS.find(args[2].to_upper())
		_: value = _number(args[2])
	if value<0:
		return _reject("Invalid value for "+args[0]+". Check the examples above.")
	return [SETTINGS[args[0]],id,value]

func submit(cursor: Vector2i) -> Array:
	response = ""
	error = ""
	var text := line.strip_edges()
	if line.contains("\n") or line.contains("\r"):
		return _reject("Enter one command per line.")
	if text.is_empty():
		return []
	if history.is_empty() or history.back()!=text:
		history.append(text)
	index = history.size()
	unfinished = ""
	line = ""
	caret = 0
	var args := text.to_lower().replace("\t"," ").split(" ",false)
	var verb := args[0]
	var n := args.size()
	if verb=="spawn" and n>=3 and n<=5:
		return _spawn(args,cursor)
	if (verb=="get" and n==2) or (verb=="set" and n==3):
		return _setting(args)
	if (verb=="remove" and n==2) or (n==3 and (verb=="move" or SETTINGS.has(verb))):
		return _unit(args,cursor)
	if (verb=="credits" and n==3) or (verb=="first" and n==2):
		var side := _seat(args[1])
		if side<0:
			return _reject("Choose Blue or Red.")
		if verb=="first":
			return [Edit.FIRST,side]
		var amount := _number(args[2])
		if amount<0:
			return _reject("Enter a whole number of credits from 0 to 2147483647.")
		return [Edit.FUNDS,side,amount]
	return _reject("Check the command and its arguments. Press Up to edit the last line.")

func _recall(direction: int) -> void:
	if index==history.size():
		unfinished = line
	index = clampi(index+direction,0,history.size())
	line = history[index] if index<history.size() else unfinished
	caret = line.length()

func _insert(text: String) -> void:
	if text.contains("\n") or text.contains("\r"):
		error = "Paste a single command."
		return
	line = line.insert(caret,text)
	caret += text.length()

func insert_hex(p: Vector2i) -> void:
	if not board.cells.has(p):
		return
	var token := board.label(p)
	var at := line.find("@")
	if at>=0:
		line = line.erase(at,1)
		caret = at
	elif caret>0 and line[caret-1]!=" ":
		token = " "+token
	_insert(token)

func type_key(e: InputEventKey) -> void:
	if (e.ctrl_pressed and not e.alt_pressed) or e.meta_pressed:
		if e.keycode==KEY_V and not e.echo:
			_insert(DisplayServer.clipboard_get())
		return
	match e.keycode:
		KEY_UP: _recall(-1)
		KEY_DOWN: _recall(1)
		KEY_LEFT: caret = maxi(0,caret-1)
		KEY_RIGHT: caret = mini(line.length(),caret+1)
		KEY_HOME: caret = 0
		KEY_END: caret = line.length()
		KEY_DELETE: line = line.erase(caret,1)
		KEY_BACKSPACE:
			if caret>0:
				caret -= 1
				line = line.erase(caret,1)
		_:
			if e.unicode>=32 and e.unicode<127:
				_insert(String.chr(e.unicode))

func _cursor_label(h: Hud) -> void:
	var p: Vector2i = h.host.hover
	if not board.cells.has(p):
		return
	var title := board.label(p)
	if board.occupied.has(p):
		var u := board.units[board.occupied[p]]
		title += "    %s %s    %d HP" % [board.side_name(u.team),u.code,u.hp]
	var width := h.font.get_string_size(title,HORIZONTAL_ALIGNMENT_LEFT,-1,15).x+24
	var at := h.screen(p)
	var left := clampf(at.x-width/2,4,h.size.x-width-4)
	var top := at.y+23 if at.y+55<h.size.y-FOOT else at.y-52
	h.panel(left,top,width,28,Hud.INK)
	h.label(left+width/2,top+20,title,15,Hud.CYAN,true)

func draw(h: Hud,notice: String) -> void:
	var w := h.size.x
	var y := h.size.y-FOOT
	var link: Hud.Session = h.host.session
	_cursor_label(h)
	h.panel(0,0,w,TOP,Hud.INK)
	h.label(26,32,"SANDBOX    /    CONSOLE",19,Hud.AMBER)
	h.label(26,56,board.terrain.preset.name,15,Hud.MUTE)
	h.label(335,44,"@    "+board.label(h.host.hover),21,Hud.CYAN)
	var offer := board.tuning.author>=0
	var tip := "Unit edits clear readiness. Balance drafts stay private."
	if offer:
		tip = "Unit edits cancel the pending balance offer."
	h.label(490,42,tip,16,Hud.AMBER if offer else Hud.MUTE)
	h.button(w-375,16,188,"Balance",offer,"    F7")
	h.button(w-172,16,146,"Close",false,"    Esc")
	h.panel(0,y,w,FOOT,Hud.INK)
	var codes := "   ".join(Editor.Deck.catalogue(board.config.roster))
	h.label(26,y+29,"PLACE    /    "+codes,15,Hud.CYAN)
	h.label(26,y+57,"spawn blue MBT P16 E     ·     spawn red INF @",16)
	h.label(26,y+82,"move P16 @     ·     remove P16     ·     first blue",16)
	h.label(26,y+107,"Hover and press Enter for @, or click to insert a hex.",15,Hud.MUTE)
	var x := w*0.35
	h.label(x,y+29,"EDIT    /    E   SE   SW   W   NW   NE",15,Hud.CYAN)
	h.label(x,y+57,"hp P16 7     ·     reload @ 1     ·     face P16 NE",16)
	h.label(x,y+82,"side @ red     ·     credits blue 300",16)
	h.label(x,y+107,"Use P16/p for an IFV passenger.",15,Hud.MUTE)
	x = w*0.67
	h.label(x,y+29,"PRIVATE DRAFT    /    REVIEW IN F7",15,Hud.CYAN)
	h.label(x,y+57,"set tank_gun.ap.penetration 18",16)
	h.label(x,y+82,"get MBT.mp",16)
	h.label(x,y+107,"Up / Down recalls local commands.",15,Hud.MUTE)
	var message := response
	if error!="" or notice!="":
		message = error if error!="" else notice
	elif link and not link.room.pending.is_empty():
		message = "Waiting for host confirmation…"
	elif message=="":
		message = board.history.back() if not board.history.is_empty() else "Enter a command below."
	h.label(26,y+140,message,16,Hud.BAD if error!="" or notice!="" else Hud.AMBER)
	h.panel(26,y+154,w-230,42,Color("213336"))
	h.label(39,y+181,">",18,Hud.LIME)
	# Keep the caret visible when editing or pasting a long line.
	var start := clampi(caret-54,0,maxi(0,line.length()-66))
	var visible := line.substr(start,66)
	var before := caret-start
	h.label(64,y+181,visible,17)
	var offset := h.font.get_string_size(visible.left(before),HORIZONTAL_ALIGNMENT_LEFT,-1,17).x
	h.panel(64+offset,y+164,2,22,Hud.CYAN)
	h.button(w-188,y+154,162,"Run",true,"    Enter")
