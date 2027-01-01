extends RefCounted

## Drafts never enter the setup command stream until the player proposes.
const Hud := preload("res://view/hud.gd")
const Editor := Hud.Session.Room.Editor
const Edit := Editor.Edit
const Store := preload("res://preset_store.gd")
const ROWS := 10
const GROUPS := ["All","Units","Weapons","Terrain","Rules"]
var store := Store.new()
var board: Editor
var tune: Editor.Tuning
var fields: Array[Dictionary]
var opened := false
var tab := "Values"
var group := "All"
var query := ""
var typing := ""
var input := ""
var notice := ""
var start := 0
var selected := -1
var draft: PackedInt32Array
var undo: Array[PackedInt32Array] = []
var entries: Array[Dictionary] = []
var changes: Array[Dictionary] = []
var version := 0
var offer := -1
var reviewing := false

func _init(state: Editor) -> void:
	board = state
	tune = state.tuning
	fields = tune.fields()
	_reset()

func _reset() -> void:
	draft = tune.current.duplicate()
	version = tune.revision
	undo.clear()
	reviewing = false
	typing = ""

func sync(message: String) -> void:
	if version!=tune.revision:
		_reset()
		notice = "Balance revision %d applied. Return to setup to run the TEST." % version
		start = 0
	if offer!=tune.offer_id:
		offer = tune.offer_id
		tab = "Values"
		reviewing = false
		typing = ""
		start = 0
		notice = ""
		if offer<0 and not board.history.is_empty():
			notice = board.history.back()
	if message!="":
		notice = message

func _tab(name: String) -> void:
	tab = name
	start = 0
	typing = ""
	reviewing = false
	notice = ""
	if tab=="Presets":
		entries = store.list(tune)
	if tab=="History":
		changes.clear()
		for n in range(tune.history.size()-1,-1,-1):
			var entry := tune.history[n]
			var diff := tune.differences(entry.before,entry.after)
			if diff.is_empty():
				diff.append(["Same values","",""])
			for row: Array in diff:
				changes.append({"entry":entry,"row":row})

func _group(field: Dictionary) -> String:
	if field.path.has("roster"):
		return "Units"
	if (field.path.has("terrain") and not field.path.has("recovery")) or field.path.has("detection") or field.label=="road_cost":
		return "Terrain"
	return "Rules" if field.path.is_empty() or field.path.has("damage") or field.path.has("recovery") else "Weapons"

func _indices() -> Array[int]:
	var result: Array[int] = []
	var terms := query.to_lower().split(" ",false)
	for i in fields.size():
		if not tune.editable(i):
			continue
		if offer>=0 or reviewing:
			if (tune.offered[i] if offer>=0 else draft[i])!=tune.current[i]:
				result.append(i)
			continue
		var field := fields[i]
		if group!="All" and _group(field)!=group:
			continue
		var text: String = (field.label+" "+tune.describe(i)).to_lower()
		var matches := true
		for term in terms:
			if not text.contains(term):
				matches = false
				break
		if matches:
			result.append(i)
	return result

func _count() -> int:
	if tab=="History":
		return changes.size()
	if tab=="Presets":
		return entries.size()
	return _indices().size()

func _page(direction: int) -> void:
	if direction<0:
		start = maxi(0,start-ROWS)
	elif start+ROWS<_count():
		start += ROWS

func _stage(values: PackedInt32Array) -> void:
	if draft!=values:
		undo.append(draft)
		draft = values.duplicate()
	typing = ""
	reviewing = false
	notice = ""

func _value(number: int) -> void:
	var field := fields[selected]
	if number<field.low or number>field.high:
		notice = "Outside the allowed range"
		return
	var candidate := draft.duplicate()
	candidate[selected] = number
	_stage(candidate)

func _finish_input() -> void:
	match typing:
		"Search":
			typing = ""
		"Name":
			if store.save(input,tune,draft):
				_tab("Presets")
				notice = "Saved locally in user://presets"
			else:
				notice = "Check the name and balance values."
		"Value":
			notice = stage_text(selected,input)

## The console and the value box share the same private undo history.
func stage_text(id: int,text: String) -> String:
	if tune.author>=0:
		return "Review or close the balance offer first."
	if id<0 or id>=fields.size() or not tune.editable(id):
		return "Choose an editable F7 setting."
	var field := fields[id]
	var number := -1
	if field.has("choices"):
		for i in field.choices.size():
			if str(field.choices[i]).nocasecmp_to(text)==0:
				number = i
				break
		if number<0:
			return "Choose one of "+str(field.choices)
	else:
		if not text.is_valid_float() or text.to_lower().contains("e"):
			return "Enter a decimal number."
		var scaled := text.to_float()*float(field.scale)
		if not is_finite(scaled) or scaled<field.low or scaled>field.high or absf(scaled-roundf(scaled))>0.000001:
			return "%s accepts %s to %s in steps of %s." % [field.label,tune.display(id,field.low),
				tune.display(id,field.high),tune.display(id,1)]
		number = roundi(scaled)
	selected = id
	_value(number)
	return ""

func focus_field(id: int) -> void:
	_tab("Values")
	group = "All"
	query = fields[id].label
	selected = id

func _request(host: Node,command: Array) -> void:
	var link: Hud.Session = host.session
	var error := link.room.change(link,command)
	if error!="":
		notice = error

func action(host: Node,key: String) -> void:
	var link: Hud.Session = host.session
	if key=="Balance" or key=="Back to map":
		opened = not opened
		typing = ""
		if opened and offer>=0:
			_tab("Values")
		return
	if key=="Next" or key=="Previous":
		_page(1 if key=="Next" else -1)
		return
	if link and (link.room.waiting or not link.room.pending.is_empty()):
		return
	if offer>=0:
		if key in ["Approve","Decline","Withdraw"] and offer==tune.offer_id:
			var kind: int = {"Approve":Edit.APPROVE,"Decline":Edit.DECLINE,"Withdraw":Edit.WITHDRAW}[key]
			_request(host,[kind,offer])
		return
	if key in ["Values","History","Presets"]:
		_tab(key)
		return
	if tab=="History":
		return
	if tab=="Presets":
		if key=="Save preset":
			if tune.allowed(draft):
				typing = "Name"
				input = ""
				notice = ""
			else:
				notice = "Correct the draft before saving."
		elif key=="Save" and typing=="Name":
			_finish_input()
		elif key.begins_with("Load "):
			var id := key.trim_prefix("Load ").to_int()-1
			if id>=0 and id<entries.size() and tune.allowed(entries[id].values):
				_stage(entries[id].values)
				_tab("Values")
				reviewing = draft!=tune.current
				notice = "Loaded into your draft" if reviewing else "Already using these values"
		return
	if reviewing:
		if key=="Back to draft":
			reviewing = false
			start = 0
		elif key=="Propose" and link:
			_request(host,[Edit.PROPOSE,version]+Array(draft))
		elif key=="Apply" and not link:
			host._sandbox_changed(board.apply_local(draft))
		return
	if key in GROUPS:
		group = key
		start = 0
		selected = -1
		typing = ""
	elif key.begins_with("Field "):
		var id := key.trim_prefix("Field ").to_int()
		if id in _indices():
			selected = id
			typing = "" if fields[id].has("choices") else "Value"
			input = ""
			notice = ""
	else:
		match key:
			"Search":
				typing = "Search"
				notice = ""
			"Clear search":
				query = ""
				typing = ""
				start = 0
				selected = -1
			"Set value":
				if typing=="Value":
					_finish_input()
			"Edit value":
				typing = "Value"
				input = ""
			"−","+":
				if selected>=0:
					_value(draft[selected]+(1 if key=="+" else -1))
			"Undo":
				if not undo.is_empty():
					draft = undo.pop_back()
					typing = ""
					notice = ""
			"Undo batch":
				var prior := tune.previous()
				if not prior.is_empty():
					_stage(prior)
			"Baseline": _stage(tune.values)
			"Discard": _stage(tune.current)
			"Review":
				if typing=="Value" and input!="":
					_finish_input()
					if typing!="":
						return
				if not tune.allowed(draft):
					notice = "Check minimum and maximum ranges. ATGM rifles must stop before missiles begin."
				elif draft==tune.current:
					notice = "No changes yet."
				else:
					start = 0
					typing = ""
					reviewing = true
					notice = ""

func handle(host: Node,e: InputEvent) -> void:
	if e is InputEventKey and e.pressed:
		if e.keycode==KEY_ESCAPE:
			if typing!="":
				typing = ""
			elif reviewing:
				action(host,"Back to draft")
			else:
				action(host,"Back to map")
		elif e.keycode==KEY_F7 and not e.echo:
			action(host,"Back to map")
		elif e.keycode in [KEY_PAGEUP,KEY_PAGEDOWN]:
			_page(-1 if e.keycode==KEY_PAGEUP else 1)
		elif e.ctrl_pressed and e.keycode==KEY_F:
			action(host,"Search")
		elif e.ctrl_pressed and e.keycode==KEY_Z:
			action(host,"Undo")
		elif typing!="" and not e.ctrl_pressed:
			if e.keycode in [KEY_ENTER,KEY_KP_ENTER]:
				_finish_input()
			elif e.keycode==KEY_BACKSPACE:
				if typing=="Search":
					query = query.left(-1)
				else:
					input = input.left(-1)
			elif e.unicode>=32 and e.unicode!=127:
				var c := String.chr(e.unicode)
				if typing=="Search":
					query += c
				elif typing=="Name" or c in "0123456789.":
					input += c
			if typing=="Search":
				start = 0
				selected = -1
	elif e is InputEventMouseButton and e.pressed:
		if e.button_index==MOUSE_BUTTON_LEFT and not e.double_click:
			action(host,host.hud.hit(e.position))
		elif e.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN]:
			_page(-1 if e.button_index==MOUSE_BUTTON_WHEEL_UP else 1)
	if not e is InputEventMouseMotion:
		host.hud.buttons.clear()
	host.hud.queue_redraw()

# Layout in logical viewport pixels.
func _row(h: Hud,rect: Rect2,focus: bool = false) -> void:
	h.draw_rect(rect,Color("284545") if focus else Hud.LINE if rect.has_point(h.get_local_mouse_position()) else Color("182d30"))
	if focus:
		h.panel(rect.position.x,rect.position.y,4,rect.size.y,Hud.CYAN)

func _values(h: Hud,x: float,y: float,link: Hud.Session) -> void:
	var review := reviewing or offer>=0
	var candidate := tune.offered if offer>=0 else draft
	var ids := _indices()
	if review:
		var caption := "Review your draft before proposing it." if link else "Review the changes for this setup."
		if offer>=0:
			caption = board.side_name(tune.author)+" proposed a new preset.  Any setup edit cancels the offer."
		h.label(x,y+40,caption,18,Hud.AMBER)
	else:
		h.button(x,y+11,335,"Search",typing=="Search","    "+query.right(21)+("_" if typing=="Search" else ""))
		h.button(x+345,y+11,135,"Clear search")
		for i in GROUPS.size():
			var name: String = GROUPS[i]
			h.button(x+518+137*i,y+11,127,name,group==name)
	for column in 4:
		h.label(x+[14,470,610,750][column],y+91,["SETTING","BASELINE","CURRENT","PROPOSED"][column],15,Hud.MUTE)
	for row in mini(ROWS,ids.size()-start):
		var id := ids[start+row]
		var at := y+106+row*43
		var rect := Rect2(x,at,866,40)
		if not review:
			h.buttons["Field "+str(id)] = rect
		_row(h,rect,not review and id==selected)
		h.label(x+14,at+26,fields[id].label,16)
		h.label(x+470,at+26,tune.display(id,tune.values[id]),16,Hud.MUTE)
		h.label(x+610,at+26,tune.display(id,tune.current[id]),16,Hud.CYAN)
		h.label(x+750,at+26,tune.display(id,candidate[id]),16,Hud.LIME if candidate[id]!=tune.current[id] else Hud.PAPER)
	if ids.is_empty():
		h.label(x+14,y+152,"No settings found. Try a unit code or a different category.",17,Hud.MUTE)
	var rx := x+890
	h.panel(rx,y+69,304,465,Color("162b2e"))
	rx += 18
	var count := tune.differences(tune.current,candidate).size()
	h.label(rx,y+110,"%d change%s" % [count,"" if count==1 else "s"],23,Hud.LIME)
	if review:
		h.label(rx,y+155,"The whole set applies together.",16)
		h.label(rx,y+185,"Current HP and reloads stay.",16,Hud.MUTE)
		h.label(rx,y+215,"Movement resets on resume.",16,Hud.MUTE)
		h.label(rx,y+245,"Source JSON stays unchanged.",16,Hud.MUTE)
		if link:
			h.label(rx,y+293,"Both players must agree",16,Hud.CYAN)
			h.label(rx,y+315,"and ready again to play.",16,Hud.CYAN)
		if link and (link.room.waiting or not link.room.pending.is_empty()):
			h.label(rx,y+415,"Waiting for confirmation…",16,Hud.MUTE)
		elif offer>=0:
			if tune.author==link.seat:
				h.button(rx,y+462,268,"Withdraw")
			else:
				h.button(rx,y+407,268,"Decline")
				h.button(rx,y+462,268,"Approve",true)
		else:
			h.button(rx,y+407,268,"Back to draft")
			h.button(rx,y+462,268,"Propose" if link else "Apply",true)
		return
	if selected>=0:
		var field := fields[selected]
		h.label(rx,y+149,field.key.capitalize(),18)
		h.label(rx,y+175,tune.describe(selected),15,Hud.CYAN)
		var bounds := "%s – %s    /    Step %s" % [tune.display(selected,field.low),tune.display(selected,field.high),tune.display(selected,1)]
		h.label(rx,y+206,"Choose with − or +" if field.has("choices") else bounds,15,Hud.MUTE)
		h.button(rx,y+222,50,"−")
		h.button(rx+218,y+222,50,"+")
		var value := input.right(10)+"_" if typing=="Value" else tune.display(selected,draft[selected])
		h.label(rx+134,y+250,value,19,Hud.LIME,true)
		if not field.has("choices"):
			var entering := typing=="Value"
			h.button(rx,y+277,268,"Set value" if entering else "Edit value",entering,"    Enter" if entering else "")
	else:
		h.label(rx,y+159,"Select a row to edit its value.",16)
		h.label(rx,y+191,"Ctrl+F    Search    /    Ctrl+Z    Undo",15,Hud.MUTE)
		h.label(rx,y+228,"Clock and max HP stay fixed.",16,Hud.MUTE)
		h.label(rx,y+258,"Purchases stay free in TEST.",16,Hud.MUTE)
	h.button(rx,y+345,125,"Undo")
	h.button(rx+135,y+345,133,"Undo batch")
	h.button(rx,y+399,125,"Baseline")
	h.button(rx+135,y+399,133,"Discard")
	h.button(rx,y+462,268,"Review",count>0)

func _presets(h: Hud,x: float,y: float) -> void:
	if typing=="Name":
		h.label(x,y+39,"Preset name    "+input.right(36)+"_",19,Hud.CYAN)
		h.button(x+960,y+8,236,"Save",true,"    Enter")
	else:
		h.label(x,y+39,"Save your draft locally. Load a preset to review its values before applying.",17)
		h.button(x+960,y+8,236,"Save preset")
	if entries.is_empty():
		h.label(x+20,y+122,"No saved presets yet.",18,Hud.MUTE)
	for row in mini(ROWS,entries.size()-start):
		var id := start+row
		var item := entries[id]
		var at := y+74+row*46
		_row(h,Rect2(x,at,1196,42))
		h.label(x+18,at+27,item.date,16,Hud.MUTE)
		h.label(x+177,at+27,item.name.left(47),18)
		if not item.values.is_empty():
			h.button(x+960,at,236,"Load "+str(id+1))
		else:
			h.label(x+970,at+27,"Incompatible preset",16,Hud.AMBER)

func _history(h: Hud,x: float,y: float) -> void:
	h.label(x,y+39,"Each change is shown in local receipt order. Restoring a checkpoint adds an entry.",17,Hud.MUTE)
	if changes.is_empty():
		h.label(x+20,y+122,"No changes in this sandbox yet.",18,Hud.MUTE)
	for row in mini(ROWS,changes.size()-start):
		var change := changes[start+row]
		var entry: Dictionary = change.entry
		var diff: Array = change.row
		var at := y+74+row*46
		_row(h,Rect2(x,at,1196,42))
		h.label(x+12,at+27,"R%d   T%d   %s UTC" % [entry.revision,entry.turn,entry.time.right(8)],15,Hud.MUTE)
		h.label(x+238,at+27,entry.actor+"   /   "+entry.action,16,Hud.CYAN)
		h.label(x+498,at+27,diff[0],16)
		h.label(x+952,at+27,diff[1]+"   →   "+diff[2] if diff[1]!="" else "",16,Hud.LIME)

func draw(h: Hud) -> void:
	var x := (h.size.x-1196)/2
	var y := (h.size.y-740)/2
	h.panel(0,0,h.size.x,h.size.y,Color("081517"))
	h.panel(x-25,y-14,1246,768,Hud.INK)
	h.panel(x-25,y-14,1246,4,Hud.LIME)
	h.label(x,y+36,"Sandbox balance",29)
	h.label(x,y+64,"REVISION %d    /    %s" % [version,board.terrain.preset.name.to_upper()],14,Hud.CYAN)
	if offer<0:
		for i in 3:
			var title: String = ["Values","Presets","History"][i]
			h.button(x+379+151*i,y+14,139,title,tab==title)
	else:
		h.label(x+380,y+42,"SHARED PROPOSAL",18,Hud.AMBER)
	h.button(x+972,y+14,224,"Back to map",false,"   F7")
	match tab:
		"Presets": _presets(h,x,y+80)
		"History": _history(h,x,y+80)
		_: _values(h,x,y+80,h.host.session)
	var count := _count()
	if start>0:
		h.button(x,y+628,122,"Previous")
	if start+ROWS<count:
		h.button(x+268,y+628,110,"Next")
	h.label(x+194,y+655,"%d–%d / %d" % [mini(count,start+1),mini(count,start+ROWS),count],16,Hud.MUTE,true)
	var tip := "F7 returns to setup. Draft edits stay on this computer until submitted."
	if h.host.session and board.ready[h.host.session.seat]:
		tip = "You are ready. Unready in setup to prevent play starting while you draft."
	h.label(x,y+709,notice.left(110) if notice!="" else tip,17,Hud.AMBER if notice!="" else Hud.MUTE)
