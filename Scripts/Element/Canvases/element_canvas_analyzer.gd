# Oscillody
# Copyright (C) 2025-present Akosmo

# element_canvas_analyzer.gd is part of Oscillody.
# Unless specified otherwise, it is under the license below:

# Oscillody is free software: you can redistribute it and/or modify it
# under the terms of the GNU General Public License as published by the Free Software Foundation,
# either version 3 of the License, or any later version.

# Oscillody is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
# without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
# See the GNU General Public License for more details.

# You should have received a copy of the GNU General Public License along with Oscillody.
# If not, see <https://www.gnu.org/licenses/>.

class_name ElementCanvasAnalyzer
extends ElementCanvas

var element: ElementAnalyzer
var _element_ui_configurations: ElementAnalyzerUIConfigurations

var _node_2d: Node2D

var _capture_effect: AudioEffectCapture
var _bus_index: int
var _effect_index: int

func _ready() -> void:
	_element_ui_configurations = ElementManager.get_configurations_for_element(element)
	
	_node_2d = Node2D.new()
	_node_2d.set_script(preload("uid://cponhhfeulyxf"))
	_node_2d.element = element
	add_child(_node_2d)
	#_on_stream_list_updated()
	
	_bus_index = -1
	_effect_index = -1
	
	for property_key: StringName in element.get_properties().keys():
		_on_element_property_changed(property_key)
	
	_connect_signals()

func _process(_p_delta: float) -> void:
	_node_2d.queue_redraw()

func _exit_tree() -> void:
	if _bus_index > 0:
		_on_stream_list_updated() # Updating the effect index to make sure it's deleted.
		AudioServer.remove_bus_effect(_bus_index, _effect_index)
		AudioManager.notify_bus_changes()

func get_element() -> Element:
	return element

func _get_effect_index() -> int:
	var ret: int = -1
	if _capture_effect == null:
		return ret
	
	for idx: int in AudioServer.get_bus_effect_count(_bus_index):
		if idx == 0:
			continue
		if AudioServer.get_bus_effect(_bus_index, idx) == _capture_effect:
			ret = idx
	
	return ret

func _connect_signals() -> void:
	element.property_changed.connect(_on_element_property_changed)
	
	AudioManager.stream_list_updated.connect(_on_stream_list_updated)
	WindowUtilities.get_subviewport().size_changed.connect(_on_subviewport_size_changed)

func _on_element_property_changed(p_property: StringName) -> void:
	match p_property:
		ElementAnalyzer.SN_ELEMENT_NAME:
			set_name(element.get_element_name() + "_" + str(element.get_element_unique_id()))
		ElementAnalyzer.SN_ELEMENT_TYPE:
			if element.get_element_type() != Element.ElementType.ANALYZER:
				queue_free()
		ElementAnalyzer.SN_ELEMENT_LAYER:
			set_layer(element.get_element_layer())
		ElementAnalyzer.SN_ELEMENT_VISIBILITY:
			set_visible(element.get_element_visibility())
			set_process(element.get_element_visibility())
		ElementAnalyzer.SN_AUDIO_SOURCE:
			_on_stream_list_updated()
		ElementAnalyzer.SN_ANALYZER_TYPE:
			_node_2d.set_analyzer_type(element.get_analyzer_type())
		ElementAnalyzer.SN_ANALYZER_BEGIN_X_POSITION, ElementAnalyzer.SN_ANALYZER_BEGIN_Y_POSITION:
			_node_2d.set_analyzer_begin_position(
				Vector2(element.get_analyzer_begin_x_position(), element.get_analyzer_begin_y_position())
			)
		ElementAnalyzer.SN_ANALYZER_END_X_POSITION, ElementAnalyzer.SN_ANALYZER_END_Y_POSITION:
			_node_2d.set_analyzer_end_position(
				Vector2(element.get_analyzer_end_x_position(), element.get_analyzer_end_y_position())
			)
		ElementAnalyzer.SN_ANALYZER_HEIGHT:
			_node_2d.set_analyzer_height(element.get_analyzer_height())
		ElementAnalyzer.SN_WAVEFORM_SAMPLE_HISTORY_LENGTH:
			_node_2d.set_sample_history_length(element.get_waveform_sample_history_length())
		ElementAnalyzer.SN_WAVEFORM_THICKNESS:
			_node_2d.set_waveform_thickness(element.get_waveform_thickness())
		ElementAnalyzer.SN_WAVEFORM_COLOR:
			_node_2d.set_waveform_color(element.get_waveform_color())
		ElementAnalyzer.SN_WAVEFORM_ANTIALIASING:
			_node_2d.set_waveform_antialiasing(element.get_waveform_antialiasing())

func _on_stream_list_updated() -> void:
	if _bus_index != AudioServer.get_bus_index(element.get_audio_source()):
		if _bus_index > 0 and _effect_index > 0:
			AudioServer.remove_bus_effect(_bus_index, _effect_index)
			AudioManager.notify_bus_changes()
		_bus_index = AudioServer.get_bus_index(element.get_audio_source())
		_effect_index = -1
	if _bus_index > 0:
		if _effect_index < 1: # SpectrumAnalyzer effect is always on the first index.
			_capture_effect = AudioEffectCapture.new()
			AudioServer.add_bus_effect(_bus_index, _capture_effect)
			_effect_index = _get_effect_index()
			_node_2d.set_capture_effect(_capture_effect)
			AudioManager.notify_bus_changes()
		else:
			_effect_index = _get_effect_index()
	else:
		_node_2d.set_capture_effect(null)

func _on_subviewport_size_changed() -> void:
	_node_2d.set_analyzer_begin_position(
		Vector2(element.get_analyzer_begin_x_position(), element.get_analyzer_begin_y_position())
	)
	_node_2d.set_analyzer_end_position(
		Vector2(element.get_analyzer_end_x_position(), element.get_analyzer_end_y_position())
	)
	_node_2d.set_analyzer_height(element.get_analyzer_height())
