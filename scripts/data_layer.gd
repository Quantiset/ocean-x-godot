class_name DataLayer
extends Node3D
## Contract between a data visualisation (ADCP, CTD, ...) and the UI.
##
## The UI never touches a visualisation's internals. It finds every DataLayer
## through the "data_layers" group and talks to it only through this API:
##   - get_items()              the rows shown under the layer group ({id, name})
##   - set_layer_visible()      eye on the group row: hides all markers/tracks and columns
##   - set_item_visible()       eye on an item row: shows or hides that item's column
##   - get_variables() / set_variable() / get_legend()   colour bar section
##   - get_info_text()          info button on the group row
##   - get_focus() / get_metadata() / select_item()   map icon, row click
## and listens to signals: items_changed, item_state_changed, legend_changed,
## info_changed, selection_changed (see below).
## To add a data source: extend DataLayer, set layer_name, override the methods
## below, and the UI picks it up with no further wiring.

signal items_changed
## An item's on/off state changed from the 3D view (e.g. a marker click added its column).
signal item_state_changed(item_id: int)
## The variable, colour scale or legend changed.
signal legend_changed
## The text returned by get_info_text() changed.
signal info_changed
## metadata is the result of make_metadata(); item_id is -1 if no row applies.
signal selection_changed(layer: DataLayer, item_id: int, metadata: Dictionary)

## Metadata fields shown in the information panel; the same for every layer.
const META_FIELDS := ["Instrument", "Time", "Latitude", "Longitude", "Depth range"]

@export var layer_name := "Layer"

var layer_visible := true


func _enter_tree() -> void:
	add_to_group("data_layers")


## Rows for the layer's dropdown: [{"id": int, "name": String}, ...].
func get_items() -> Array:
	return []


func set_layer_visible(value: bool) -> void:
	layer_visible = value
	_apply_visibility()


func set_item_visible(_id: int, _value: bool) -> void:
	pass


func is_item_visible(_id: int) -> bool:
	return true


## Where the camera should go for an item (-1 = whole layer):
## {"point": Vector3 (global), "distance": float}, or {} if it has no location.
func get_focus(_id: int) -> Dictionary:
	return {}


## Metadata for an item (-1 = whole layer). Build it with make_metadata().
func get_metadata(_id: int) -> Dictionary:
	return make_metadata(layer_name)


## Select an item from the UI (e.g. clicking its row).
func select_item(id: int) -> void:
	selection_changed.emit(self, id, get_metadata(id))


## Names of the plottable variables (for the colour bar dropdown).
func get_variables() -> Array:
	return []


func get_variable() -> int:
	return 0


func set_variable(_index: int) -> void:
	pass


## Colour bar for the current variable:
## {"texture": Texture2D or null, "lo": String, "hi": String (with units)}.
func get_legend() -> Dictionary:
	return {}


## Help text shown by the info button in the layers panel.
func get_info_text() -> String:
	return ""


## Re-apply visibility to every 3D node. Called when the layer eye changes.
func _apply_visibility() -> void:
	pass


## Fields not in `values` stay blank.
static func make_metadata(title: String, values := {}) -> Dictionary:
	var fields := {}
	for key in META_FIELDS:
		fields[key] = str(values.get(key, ""))
	return {"title": title, "fields": fields}
