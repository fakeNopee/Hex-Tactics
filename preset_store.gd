extends RefCounted

## Local, portable values only. Names are display labels, never paths or packets.
const Tuning := preload("res://simulation/tuning.gd")
const FORMAT := "Hex Tactics balance 1"
var directory: String

func _init(path: String = "user://presets") -> void:
	directory = path

func save(title: String,tune: Tuning,candidate: PackedInt32Array) -> bool:
	title = title.strip_edges()
	if title.is_empty() or title.contains("\n") or title.contains("\r") or not tune.allowed(candidate) \
			or DirAccess.make_dir_recursive_absolute(directory)!=OK:
		return false
	var fields := tune.fields()
	var values := {}
	for i in fields.size():
		if tune.editable(i):
			var field := fields[i]
			values[field.label] = field.choices[candidate[i]] if field.has("choices") else float(candidate[i])/field.scale
	var stamp := Time.get_datetime_string_from_system().replace(":","-")
	var path := directory.path_join(stamp+"-"+Crypto.new().generate_random_bytes(8).hex_encode()+".json")
	var file := FileAccess.open(path+".tmp",FileAccess.WRITE)
	if not file:
		return false
	file.store_string(JSON.stringify({"format":FORMAT,"name":title,"values":values},"  ")+"\n")
	file.flush()
	var ok := file.get_error()==OK
	file.close()
	return ok and DirAccess.rename_absolute(path+".tmp",path)==OK

func parse(data: Variant,tune: Tuning) -> PackedInt32Array:
	var invalid := PackedInt32Array()
	if not data is Dictionary or data.get("format")!=FORMAT or not data.get("values") is Dictionary:
		return invalid
	var values: Dictionary = data.values
	var candidate := tune.values.duplicate()
	var fields := tune.fields()
	var count := 0
	for i in fields.size():
		if not tune.editable(i):
			continue
		var field := fields[i]
		var value: Variant = values.get(field.label)
		if field.has("choices"):
			var index: int = field.choices.find(value)
			if index<0:
				return invalid
			candidate[i] = index
		else:
			if not value is float and not value is int:
				return invalid
			var scaled := float(value)*float(field.scale)
			if not is_finite(scaled) or scaled<field.low or scaled>field.high or absf(scaled-roundf(scaled))>0.000001:
				return invalid
			candidate[i] = roundi(scaled)
		count += 1
	return candidate if count==values.size() and tune.allowed(candidate) else invalid

func list(tune: Tuning) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	if not DirAccess.dir_exists_absolute(directory):
		return entries
	var files := DirAccess.get_files_at(directory)
	files.sort()
	files.reverse()
	for filename in files:
		if filename.get_extension()!="json":
			continue
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(directory.path_join(filename)))
		if data is Dictionary and data.get("name") is String and data.get("format")==FORMAT:
			entries.append({"name":data.name,"date":filename.left(10),"values":parse(data,tune)})
	return entries
