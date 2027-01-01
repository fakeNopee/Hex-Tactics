extends RefCounted

const Hud := preload("res://view/hud.gd")
const Store := preload("res://map_store.gd")
const Layout := Store.Layout
const Brush := preload("res://simulation/map_brush.gd")
const Canvas := preload("res://view/map_canvas.gd")
const LEFT := 348
const TOP := 84
const FOOT := 92
const TABS := ["Terrain","Sectors","Style"]
const STARTS := ["Blue area","Red area","Blue spawn","Red spawn"]
var canvas := Canvas.new()
var store := Store.new()
var brush: Brush
var map: Layout
var tab := "Terrain"
var zone := 0
var hover := -1
var notice := ""
var issue := -1
var dirty := false
var dialog := ""
var input := ""
var replace_text := false
var load_files := PackedStringArray()
var entries: Array = []
var page := 0
var pending: Layout
var dragging := false
var editing_zone := -1
var tool := "Forest"

func _init(h: Hud,board: Hud.Rules) -> void:
	canvas.show_behind_parent = true
	h.add_child(canvas)
	_open(Store.copy_board(board),h.size)

func _open(draft: Layout,size: Vector2) -> void:
	map = draft
	brush = Brush.new(map)
	canvas.map = map
	canvas.fit(size,LEFT)
	zone = 0
	tab = "Terrain"
	tool = "Forest"
	dialog = ""
	notice = ""
	issue = -1
	hover = -1
	pending = null
	dirty = false
	_refresh()

func _refresh() -> void:
	zone = clampi(zone,0,maxi(0,map.zones.size()-1))
	if brush.layer==Layout.ZONE:
		brush.value = zone
	canvas.heights = brush.layer==Layout.HEIGHT
	canvas.focus_zone = zone if tab=="Sectors" else -1
	canvas.queue_redraw()

func _select(name: String,layer: int,value: int) -> void:
	tool = name
	brush.layer = layer
	brush.value = value
	if layer in [Layout.ROAD,Layout.CLIFF,Brush.SPAWN]:
		brush.mode = "Brush"
	_refresh()

func _modal(name: String,text: String = "") -> void:
	dialog = name
	input = text
	replace_text = true
	notice = ""
	brush.cancel()
	dragging = false

func _list() -> void:
	entries.clear()
	for i in range(page,mini(page+6,load_files.size())):
		entries.append(store.read(load_files[i]))

func _replace(draft: Layout,size: Vector2) -> void:
	if dirty:
		pending = draft
		_modal("Discard changes")
	else:
		_open(draft,size)

func _confirm(host: Node) -> void:
	var text := input.strip_edges()
	match dialog:
		"New":
			var parts := text.to_lower().replace(" ","").split("x")
			if parts.size()!=2 or not parts[0].is_valid_int() or not parts[1].is_valid_int() \
					or parts[0].length()>3 or parts[1].length()>2 or int(parts[0])<15 or int(parts[0])>150 or int(parts[1])<11 or int(parts[1])>90:
				notice = "Use 15–150 columns and 11–90 rows."
				return
			var draft := Layout.new()
			draft.blank(int(parts[0]),int(parts[1]))
			if draft.height%2 and draft.width<150:
				draft.base = "Three Crossings"
			_replace(draft,host.hud.size)
			return
		"Save as":
			if not Layout.valid_name(text,24):
				notice = "Choose a name up to 24 characters."
				return
			var old := map.title
			map.title = text
			if store.save(map)=="":
				map.title = old
				notice = "Could not save this map."
				return
			notice = "Saved a new copy in user://maps."
			dirty = false
		"Add zone","Rename":
			var amount: int = 10 if editing_zone==map.zones.size() else map.zones[editing_zone][1]
			if not brush.sector(editing_zone,text,amount):
				notice = "Choose a unique name up to 14 characters. Maximum 15 zones."
				return
			zone = editing_zone
			_select("Paint zone",Layout.ZONE,zone)
			dirty = true
		"Income":
			if not text.is_valid_int() or text.length()>3 or not brush.sector(zone,map.zones[zone][0],int(text)):
				notice = "Enter 0–999 credits."
				return
			dirty = true
		"Delete zone":
			brush.delete_sector(zone)
			dirty = true
		"Discard changes":
			if pending:
				_open(pending,host.hud.size)
			else:
				host.close_workshop()
			return
		"Clear terrain":
			var before := map.snapshot()
			for i in map.width*map.height:
				for field in [Layout.KIND,Layout.HEIGHT,Layout.ROAD,Layout.CLIFF,Layout.STYLE]:
					map.tiles[i*Layout.STRIDE+field] = 1 if field==Layout.HEIGHT else 0
			brush._commit(before)
			dirty = true
		_: return
	dialog = ""
	issue = -1
	_refresh()

func _browse(host: Node,exporting: bool) -> void:
	var picker := FileDialog.new()
	picker.access = FileDialog.ACCESS_FILESYSTEM
	picker.file_mode = FileDialog.FILE_MODE_SAVE_FILE if exporting else FileDialog.FILE_MODE_OPEN_FILE
	picker.title = "Export a new map" if exporting else "Import a map"
	picker.add_filter("*.hexmap.json","Hex Tactics map")
	if exporting:
		picker.current_file = "Map.hexmap.json"
	host.add_child(picker)
	dialog = "Files"
	picker.canceled.connect(func() -> void:
		picker.queue_free()
		dialog = ""
		host.hud.queue_redraw())
	picker.file_selected.connect(func(path: String) -> void:
		picker.queue_free()
		dialog = ""
		if exporting:
			if not path.ends_with(Layout.EXTENSION):
				path += Layout.EXTENSION
			if Store.write_new(path,Store.encode(map)):
				dirty = false
				notice = "Map exported."
			else:
				notice = "Could not export. Choose a new file name."
		else:
			var draft := Store.import_file(path)
			if draft:
				_replace(draft,host.hud.size)
			else:
				notice = "Invalid or oversized .hexmap.json file."
		host.hud.queue_redraw())
	picker.popup_centered_ratio(0.7)

func _dialog_action(host: Node,key: String) -> void:
	match key:
		"Cancel":
			pending = null
			dialog = ""
			notice = ""
		"Import": _browse(host,false)
		"Export":
			var title := input.strip_edges()
			if Layout.valid_name(title,24):
				dirty = dirty or map.title!=title
				map.title = title
				_browse(host,true)
			else:
				notice = "Choose a name up to 24 characters."
		"Confirm": _confirm(host)
		"Previous","Next":
			page = maxi(0,page+(-6 if key=="Previous" else 6))
			_list()
		_:
			if key.begins_with("Load "):
				var i := int(key.trim_prefix("Load "))-1
				if i>=0 and i<entries.size() and entries[i]:
					_replace(entries[i],host.hud.size)

func _check(host: Node,key: String) -> void:
	var result := Store.validate(map)
	issue = result.index
	if result.error!="":
		notice = result.error
		if issue>=0:
			canvas.scale = Vector2.ONE*1.35
			canvas.position = Vector2((host.hud.size.x+LEFT)/2,host.hud.size.y/2)-Canvas.center(map.point(issue))*canvas.scale
		return
	if key=="Check":
		var warning := Store.route_warning(result.settings)
		if not warning.is_empty():
			notice = warning.warning
			issue = map.index(warning.point)
			return
		notice = "Playable   /   "+str(map.zones.size())+" zones   /   "+str(Store.encode(map).size())+" bytes"
		return
	var balance := Store.Balance.new(result.settings)
	if balance.error!="":
		notice = balance.error
		return
	host.close_workshop(balance.fixture,key=="Test")

func action(host: Node,key: String) -> void:
	host.hud.buttons.clear()
	host.hud.queue_redraw()
	if dialog!="":
		_dialog_action(host,key)
		return
	brush.cancel()
	dragging = false
	notice = ""
	if key in TABS:
		tab = key
		if tab=="Sectors":
			_select("Paint zone",Layout.ZONE,zone)
		elif tab=="Style":
			_select("Default",Layout.STYLE,0)
		else:
			_select("Forest",Layout.KIND,Layout.FOREST)
	elif key in Layout.NAMES:
		_select(key,Layout.KIND,Layout.NAMES.find(key))
	elif key in STARTS:
		var id := STARTS.find(key)
		_select(key,Layout.DEPLOY if id<2 else Brush.SPAWN,id%2)
	elif key in Brush.MODES:
		brush.mode = key
	elif key.begins_with("Level "):
		_select(key,Layout.HEIGHT,int(key.right(1)))
	elif key.begins_with("Style "):
		_select(key,Layout.STYLE,int(key.right(1)))
	elif key.begins_with("Pool "):
		var id := int(key.right(1))
		if id in brush.random_styles:
			brush.random_styles.erase(id)
		else:
			brush.random_styles.append(id)
	else:
		match key:
			"Road","Cliff": _select(key,Layout.ROAD if key=="Road" else Layout.CLIFF,1)
			"Default","Random": _select(key,Layout.STYLE,0 if key=="Default" else -1)
			"Zone -","Zone +":
				if not map.zones.is_empty():
					zone = posmod(zone+(-1 if key=="Zone -" else 1),map.zones.size())
					_select("Paint zone",Layout.ZONE,zone)
			"Paint zone": _select(key,Layout.ZONE,zone)
			"Mirror zone": brush.mirror_zone = (brush.mirror_zone+2)%(map.zones.size()+1)-1
			"Add zone","Rename":
				editing_zone = map.zones.size() if key=="Add zone" else zone
				_modal(key,"" if key=="Add zone" else map.zones[zone][0])
			"Income": _modal(key,str(map.zones[zone][1]))
			"Delete zone","Clear terrain": _modal(key)
			"Smaller","Larger": brush.radius = clampi(brush.radius+(-1 if key=="Smaller" else 1),0,maxi(map.width,map.height))
			"Symmetry": brush.symmetry = (brush.symmetry+1)%Brush.SYMMETRY.size()
			"Fit": canvas.fit(host.hud.size,LEFT)
			"Undo","Redo":
				var prior := brush.revision
				brush.history(key=="Redo")
				dirty = dirty or brush.revision!=prior
				issue = -1
				_refresh()
			"Save as": _modal(key,map.title)
			"New": _modal(key,"%dx%d" % [map.width,map.height])
			"Open":
				_modal(key)
				load_files = store.files()
				page = 0
				_list()
			"Check","Test","Use map": _check(host,key)
			"Exit":
				if dirty:
					_modal("Discard changes")
				else:
					host.close_workshop()

func _key(host: Node,e: InputEventKey) -> void:
	if dialog!="":
		if e.keycode==KEY_ESCAPE:
			action(host,"Cancel")
		elif e.keycode in [KEY_ENTER,KEY_KP_ENTER] and not e.echo and dialog in ["New","Save as","Rename","Income","Add zone"]:
			action(host,"Confirm")
		elif e.keycode==KEY_BACKSPACE:
			input = "" if replace_text else input.left(-1)
			replace_text = false
		elif e.unicode>=32 and e.unicode!=127 and not e.ctrl_pressed:
			input = ("" if replace_text else input)+String.chr(e.unicode)
			replace_text = false
		return
	if e.keycode==KEY_ESCAPE:
		if dragging:
			dragging = false
			brush.cancel()
		else:
			action(host,"Exit")
	elif e.keycode==KEY_HOME:
		action(host,"Fit")
	elif e.ctrl_pressed and not e.echo:
		match e.keycode:
			KEY_Z: action(host,"Redo" if e.shift_pressed else "Undo")
			KEY_Y: action(host,"Redo")
			KEY_S: action(host,"Save as")
			KEY_C: action(host,"Copy")
			KEY_V: action(host,"Paste")

func handle(host: Node,e: InputEvent) -> void:
	if dialog=="Files":
		return
	var h: Hud = host.hud
	h.queue_redraw()
	if e is InputEventKey and e.pressed:
		_key(host,e)
		return
	if not e is InputEventMouse:
		return
	var at: Vector2 = e.position
	var active := dialog=="" and at.x>=LEFT and at.y>=TOP and at.y<h.size.y-FOOT
	hover = canvas.pick(at) if active else -1
	if e is InputEventMouseMotion:
		if dragging:
			brush.extend(hover)
		elif active and e.button_mask&MOUSE_BUTTON_MASK_MIDDLE:
			canvas.position += e.relative
			hover = canvas.pick(at)
		return
	if not e is InputEventMouseButton:
		return
	if not e.pressed:
		if dragging and e.button_index==(MOUSE_BUTTON_RIGHT if brush.erasing else MOUSE_BUTTON_LEFT):
			dragging = false
			brush.extend(hover)
			var before := brush.revision
			notice = brush.finish()
			if brush.revision!=before:
				issue = -1
				dirty = true
				_refresh()
		return
	if dragging:
		return
	if e.button_index==MOUSE_BUTTON_LEFT and h.hit(at)!="":
		action(host,h.hit(at))
	elif active and e.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN]:
		canvas.zoom_at(at,1.18 if e.button_index==MOUSE_BUTTON_WHEEL_UP else 1.0/1.18)
		hover = canvas.pick(at)
	elif hover>=0 and e.button_index in [MOUSE_BUTTON_LEFT,MOUSE_BUTTON_RIGHT]:
		notice = ""
		dragging = true
		brush.begin(hover,e.button_index==MOUSE_BUTTON_RIGHT)

func _terrain(h: Hud) -> void:
	for i in Layout.NAMES.size():
		var x := 20+(i%2)*159
		var y := 164+(i>>1)*49
		var key: String = Layout.NAMES[i]
		h.button(x,y,150,key,key==tool)
		h.panel(x+7,y+6,5,30,Canvas.GROUND[i])
	h.button(179,360,150,"Clear terrain")
	h.button(20,411,150,"Road",tool=="Road")
	h.button(179,411,150,"Cliff",tool=="Cliff")
	h.label(20,484,"ELEVATION    /    0 VALLEY TO 4 PEAK",14,Hud.MUTE)
	for i in 5:
		var rect := Rect2(20+i*63,496,56,40)
		var key := "Level "+str(i)
		h.buttons[key] = rect
		h.draw_rect(rect,Hud.Field.COLORS[i])
		h.draw_rect(rect,Hud.LIME if key==tool else Hud.LINE,false,3 if key==tool else 1)
		h.label(rect.get_center().x,523,str(i),18,Hud.INK,true)

func _sectors(h: Hud) -> void:
	h.label(20,179,"CAPTURE ZONE    /    %d OF 15" % map.zones.size(),14,Hud.MUTE)
	h.button(20,194,101,"Zone -")
	h.button(125,194,101,"Zone +")
	h.button(230,194,99,"Add zone")
	if not map.zones.is_empty():
		h.button(20,244,309,"Paint zone",tool=="Paint zone","     "+map.zones[zone][0])
		h.panel(26,249,6,32,Canvas.sector_color(zone))
		h.button(20,294,103,"Rename")
		h.button(127,294,100,"Income",false," "+str(map.zones[zone][1]))
		h.button(231,294,98,"Delete zone")
		h.button(20,344,309,"Mirror zone",false,"    "+("Same" if brush.mirror_zone<0 else map.zones[brush.mirror_zone][0]))
	h.label(20,418,"DEPLOYMENT    /    ONE SPAWN PER SIDE",14,Hud.MUTE)
	for i in 4:
		var x := 20+(i%2)*159
		var y := 431+(i>>1)*50
		h.button(x,y,150,STARTS[i],STARTS[i]==tool)
		h.panel(x+7,y+6,5,30,Hud.Field.TEAMS[i%2])

func _styles(h: Hud) -> void:
	h.label(20,181,"DECORATION    /    CURRENT HEXES",14,Hud.MUTE)
	h.button(20,202,150,"Default",tool=="Default")
	h.button(179,202,150,"Random",tool=="Random")
	h.label(20,282,"Select a style or build a random pool.",15)
	for i in range(1,4):
		var y := 309+(i-1)*59
		var key := "Style "+str(i)
		h.button(20,y,150,key,tool==key)
		h.button(179,y,150,"Pool "+str(i),i in brush.random_styles)
	h.label(20,510,"Style affects decoration only.",15,Hud.CYAN)

func _dialog(h: Hud) -> void:
	var x := h.size.x/2-350
	var y := h.size.y/2-(270 if dialog=="Open" else 150)
	var height := 540 if dialog=="Open" else 300
	h.buttons.clear()
	h.panel(0,0,h.size.x,h.size.y,Color("031214dc"))
	h.panel(x,y,700,height,Hud.INK)
	h.panel(x,y,700,4,Hud.LIME)
	h.label(x+30,y+49,dialog,25)
	h.button(x+30,y+height-70,140,"Cancel")
	if dialog=="Open":
		h.button(x+186,y+height-70,140,"Import")
		h.label(x+30,y+84,"Saved maps    /    user://maps    /    .hexmap.json",16,Hud.CYAN)
		if entries.is_empty():
			h.label(x+30,y+150,"Save a draft or copy a map into this folder to open it.",17,Hud.MUTE)
		for index in entries.size():
			var draft: Layout = entries[index]
			var row := y+116+index*55
			if not draft:
				h.label(x+30,row+28,"Invalid map    /    "+load_files[page+index].left(46),16,Hud.BAD)
				continue
			h.label(x+30,row+17,draft.title,17)
			h.label(x+30,row+39,"%d × %d     /     %s" % [draft.width,draft.height,load_files[page+index].left(19)],14,Hud.MUTE)
			h.button(x+516,row,154,"Load "+str(index+1))
		if page>0:
			h.button(x+340,y+height-70,150,"Previous")
		if page+6<load_files.size():
			h.button(x+516,y+height-70,154,"Next")
		return
	var prompt: String = {"New":"Columns × rows    /    Enter a size such as 75x45",
		"Save as":"A new local copy will be saved. Existing files are kept.",
		"Rename":"Zone name","Add zone":"New zone name    /    Change the payout with Income.",
		"Income":"Credits per friendly turn","Delete zone":"Erase this zone on every hex? Undo restores it.",
		"Clear terrain":"Reset terrain, height and edges? Zones and starts will stay.",
		"Discard changes":"Leave this draft and discard unsaved changes?"}[dialog]
	h.label(x+30,y+93,prompt,17,Hud.MUTE)
	if dialog in ["New","Save as","Rename","Income","Add zone"]:
		h.panel(x+30,y+114,640,48,Hud.LINE if replace_text else Color("203538"))
		h.label(x+45,y+145,input.right(31)+"_",20,Hud.PAPER)
	h.label(x+30,y+199,notice,16,Hud.BAD)
	if dialog=="Save as":
		h.button(x+336,y+height-70,154,"Export")
	h.button(x+510,y+height-70,160,"Confirm",true)

func _preview(h: Hud) -> void:
	if dialog!="":
		return
	if issue>=0:
		h.draw_circle(canvas.screen(issue),Canvas.R*canvas.scale.x+4,Hud.BAD,false,4)
	if not dragging:
		if hover<0:
			return
		brush.begin(hover,false)
	var tint := Hud.BAD if brush.error!="" or brush.erasing else Hud.LIME
	for i: int in brush.targets:
		var at := canvas.screen(i)
		var shape := Canvas.hexagon(at,Canvas.R*canvas.scale.x)
		h.draw_colored_polygon(shape,Color(tint,0.27))
		shape.append(shape[0])
		h.draw_polyline(shape,tint,1.7)
	for pair: Vector2i in brush.edges:
		h.draw_line(canvas.screen(pair.x),canvas.screen(pair.y),tint,3)
	if not dragging:
		brush.cancel()

func draw(h: Hud) -> void:
	var w := h.size.x
	var bottom := h.size.y-FOOT
	_preview(h)
	h.panel(0,0,w,TOP,Hud.INK)
	h.panel(0,TOP,LEFT,bottom-TOP,Hud.INK)
	h.panel(0,bottom,w,FOOT,Hud.INK)
	h.panel(0,TOP-2,w,2,Hud.LINE)
	h.panel(LEFT-1,TOP,1,bottom-TOP,Hud.LINE)
	h.label(22,31,"WORKSHOP     /     MAP EDITOR",15,Hud.CYAN)
	h.label(22,61,map.title.left(22)+(" *" if dirty else ""),19)
	var x := w-1100
	for key: String in ["New","Open","Save as","Undo","Redo","Fit","Check","Test","Use map","Exit"]:
		h.button(x,21,100,key,key=="Use map")
		x += 109
	for i in TABS.size():
		h.button(20+i*105,103,99,TABS[i],tab==TABS[i])
	match tab:
		"Terrain": _terrain(h)
		"Sectors": _sectors(h)
		"Style": _styles(h)
	h.panel(20,557,309,1,Hud.LINE)
	h.label(20,588,"TOOLS    /    "+tool.to_upper(),15,Hud.CYAN)
	for i in Brush.MODES.size():
		var key: String = Brush.MODES[i]
		if key in ["Fill","Box"] and brush.layer in [Brush.SPAWN,Layout.ROAD,Layout.CLIFF]:
			continue
		var bx := 20+i*105 if i<3 else 20+(i-3)*159
		h.button(bx,605 if i<3 else 655,99 if i<3 else 150,key,brush.mode==key)
	h.button(20,705,99,"Smaller")
	h.label(175,733,"R  "+str(brush.radius),18,Hud.PAPER,true)
	h.button(230,705,99,"Larger")
	h.button(20,755,309,"Symmetry",brush.symmetry!=0,"    "+Brush.SYMMETRY[brush.symmetry])
	h.panel(0,bottom,w,1,Hud.LINE)
	var detail := "%d × %d     /     %s" % [map.width,map.height,map.label(hover)]
	if hover>=0:
		var z := map.read(hover,Layout.ZONE)
		detail += "     /     %s     /     Level %d" % [Layout.NAMES[map.read(hover,Layout.KIND)],map.read(hover,Layout.HEIGHT)]
		if z>=0:
			detail += "     /     %s  +%d" % map.zones[z]
	h.label(22,bottom+33,detail,17,Hud.CYAN)
	h.label(22,bottom+67,"Left drag to paint    /    Right drag to erase layer    /    Middle drag to pan    /    Wheel to zoom    /    Ctrl+Z to undo",16,Hud.MUTE)
	h.label(w-395,bottom+67,"Test opens Sandbox. Use map enables local play and F1.",13,Hud.MUTE)
	var status := brush.error if brush.error!="" else notice
	if status!="":
		h.label(w-732,bottom+33,status,16,Hud.AMBER)
	if dialog!="" and dialog!="Files":
		_dialog(h)
