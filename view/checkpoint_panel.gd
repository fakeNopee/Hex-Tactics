extends RefCounted

const Hud := preload("res://view/hud.gd")
const Store := preload("res://checkpoint_store.gd")
const Session := Hud.Session
const PAGE := 5
var entries: Array[Dictionary] = []
var page := 0
var naming := false
var title := ""
var chosen: Dictionary = {}
var current := false
var notice := ""

func refresh(store: Store,link: Session) -> void:
	chosen = {}
	naming = false
	current = false
	page = 0
	entries.clear()
	if not link:
		entries = store.list()
		return
	for id: int in link.checkpoints:
		var point := link.checkpoints[id]
		entries.push_front({"id":id,"label":"#%d    /    %s    /    Turn %d    /    %s" % [
			id,link.view.terrain.preset.name,point.turn,link.view.side_name(point.side)]})

func type_name(event: InputEventKey) -> void:
	if event.keycode==KEY_BACKSPACE:
		title = title.left(-1)
	elif event.unicode>=32 and event.unicode!=127 and not event.ctrl_pressed and title.length()<28:
		title += String.chr(event.unicode)

func action(key: String) -> void:
	notice = ""
	match key:
		"New save":
			naming = true
			title = ""
		"Back":
			naming = false
			chosen = {}
		"Saved values","Current JSON":
			current = key=="Current JSON"
		"Newer":
			page = maxi(0,page-1)
		"Older":
			if (page+1)*PAGE<entries.size():
				page += 1
		_:
			if key.begins_with("Load "):
				var i := key.trim_prefix("Load ").to_int()-1
				if i>=0 and i<entries.size():
					chosen = entries[i]
					current = false

func draw(h: Hud) -> void:
	var link: Session = h.host.session
	var x := h.size.x/2-435
	var y := h.size.y/2-255
	h.panel(0,0,h.size.x,h.size.y,Color("091618"))
	h.panel(x,y,870,510,Hud.INK)
	h.panel(x,y,870,4,Hud.LIME)
	h.label(x+36,y+54,"SCENARIO CHECKPOINTS",24,Hud.LIME)
	h.button(x+696,y+24,138,"Close",false,"   Esc")
	x += 36
	var note := "Private files contain both armies, including units hidden by fog."
	if link:
		note = "Both players decide. Saves clear on rematch or disconnect."
	h.label(x,y+94,note,17,Hud.MUTE)
	h.label(x,y+475,notice if notice!="" else "Active clocks keep running while you decide.",16,Hud.AMBER)
	if link and link.proposal>=0:
		var target := link.proposal
		var text := "Save this position at acceptance?"
		if target>0:
			text = "Restore #%d from turn %d?" % [target,link.checkpoints[target].turn]
		h.label(x,y+165,text,25)
		h.label(x,y+207,"An accepted order cancels the request.",18)
		if target>0:
			h.label(x,y+250,"Both clocks rewind. Each player starts a new TEST report.",18,Hud.AMBER)
		if link.seat==0:
			h.label(x,y+312,"Waiting for your opponent…",18,Hud.CYAN)
			h.button(x,y+362,180,"Withdraw")
		elif link.answering or link.pending!=0 or link.surrender_pending:
			h.label(x,y+312,"Waiting for the host…",18,Hud.CYAN)
		else:
			h.button(x,y+362,180,"Decline")
			h.button(x+560,y+362,238,"Accept",true,"   /   "+("Save" if target==0 else "Restore"))
		return
	if naming:
		h.label(x,y+160,"Name this position",22)
		h.label(x+638,y+160,"%d / 28" % title.length(),16,Hud.MUTE)
		h.panel(x,y+182,710,54,Color("081517"))
		h.label(x+15,y+217,title+"▏",21,Hud.CYAN)
		h.label(x,y+278,"Saves include committed orders only. Each save creates a new file.",17)
		h.button(x,y+362,180,"Back")
		if not title.strip_edges().is_empty():
			h.button(x+560,y+362,238,"Save",true)
		return
	if not chosen.is_empty():
		h.label(x,y+155,"Replace the current position?",24)
		h.label(x,y+196,chosen.label,17,Hud.CYAN)
		h.label(x,y+236,"Restore the saved clocks and begin a separate TEST report.",18,Hud.AMBER)
		if not link:
			h.button(x,y+274,170,"Saved values",not current)
			h.button(x+182,y+274,170,"Current JSON",current)
			h.label(x,y+345,"Current JSON applies compatible changes to future actions.",16,Hud.MUTE)
		h.button(x,y+375,180,"Back")
		h.button(x+560,y+375,238,"Request restore" if link else "Confirm restore",true)
		return
	var host := not link or link.seat==0
	if not host:
		h.label(x,y+146,"The host can propose a save or restore.",17,Hud.CYAN)
	elif h.host.can_save_checkpoint():
		h.button(x,y+117,185,"Request save" if link else "New save",true)
	if page>0:
		h.button(x+558,y+117,114,"Newer")
	if (page+1)*PAGE<entries.size():
		h.button(x+684,y+117,114,"Older")
	if entries.is_empty():
		h.label(x,y+227,"No checkpoints yet.",19,Hud.MUTE)
	for i in range(page*PAGE,mini(entries.size(),(page+1)*PAGE)):
		var row := y+183+53*(i%PAGE)
		h.draw_string(h.font,Vector2(x,row+27),entries[i].label,HORIZONTAL_ALIGNMENT_LEFT,666,16,Hud.PAPER)
		if host:
			h.button(x+684,row,114,"Load %d" % (i+1))
