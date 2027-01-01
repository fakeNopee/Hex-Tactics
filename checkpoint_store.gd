extends RefCounted

## Private local saves only. The title is display text, never a path.
const Scenario := preload("res://simulation/scenario.gd")
const Maps := preload("res://map_store.gd")
const DIRECTORY := "user://checkpoints"
const FORMAT := "Hex Tactics scenario 1"
var directory: String

func _init(folder: String = DIRECTORY) -> void:
	directory = folder

func list() -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	if not DirAccess.dir_exists_absolute(directory):
		return entries
	var names := DirAccess.get_files_at(directory)
	names.sort()
	names.reverse()
	for name in names:
		if name.get_extension()!="hts":
			continue
		var file := FileAccess.open(directory.path_join(name),FileAccess.READ)
		if not file or file.get_line()!=FORMAT:
			continue
		var label := file.get_line()
		if not label.is_empty():
			entries.append({"file":name,"label":label})
	return entries

static func _digest(label: String,data: PackedByteArray) -> PackedByteArray:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(label.to_utf8_buffer())
	context.update(data)
	return context.finish()

func save(title: String,data: Dictionary) -> bool:
	title = title.strip_edges()
	if title.is_empty() or title.contains("\n") or title.contains("\r") or data.is_empty() \
			or DirAccess.make_dir_recursive_absolute(directory)!=OK:
		return false
	var stamp := Time.get_datetime_string_from_system().replace(":","-")
	var name := "%s-%016d-%s.hts" % [stamp,Time.get_ticks_usec(),Crypto.new().generate_random_bytes(5).hex_encode()]
	var path := directory.path_join(name)
	var file := FileAccess.open(path+".tmp",FileAccess.WRITE)
	if not file:
		return false
	var label := "%s   /   %s   /   T%d   /   %s" % [title,data.map,data.turn,stamp.replace("T"," ")]
	var bytes := var_to_bytes(data)
	file.store_line(FORMAT)
	file.store_line(label)
	file.store_buffer(_digest(label,bytes))
	file.store_buffer(bytes)
	file.flush()
	var ok := file.get_error()==OK
	file.close()
	return ok and DirAccess.rename_absolute(path+".tmp",path)==OK

func restore(entry: Dictionary,use_current: bool) -> Dictionary:
	var name: String = entry.file
	if name.get_file()!=name or name.get_extension()!="hts":
		return {}
	var file := FileAccess.open(directory.path_join(name),FileAccess.READ)
	if not file or file.get_line()!=FORMAT or file.get_line()!=entry.label:
		return {}
	var digest := file.get_buffer(32)
	var size := file.get_length()-file.get_position()
	if size<=0:
		return {}
	var bytes := file.get_buffer(size)
	if bytes.size()!=size or _digest(entry.label,bytes)!=digest:
		return {}
	# Data-only decoding. No objects, resources or scripts are deserialized.
	var data: Variant = bytes_to_var(bytes)
	if not data is Dictionary or not data.get("map") is String:
		return {}
	var settings: Dictionary
	if data.has("workshop"):
		var layout := Maps.Layout.new()
		if not layout.decode(data.workshop):
			return {}
		var checked := Maps.validate(layout)
		if checked.error!="":
			return {}
		settings = checked.settings
	else:
		settings = Scenario.Plan.map_fixture(data.map)
	var current := Scenario.Balance.new(settings)
	var result := Scenario.rebuild(data,current,use_current)
	if not result.is_empty():
		result.preset = current.fixture
	return result
