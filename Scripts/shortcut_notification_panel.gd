# Oscillody
# Copyright (C) 2025-present Akosmo

# shortcut_notification_panel.gd is part of Oscillody.
# Unless specified otherwise, it is under the license below:

# Oscillody is free software: you can redistribute it and/or modify it
# under the terms of the GNU General Public License as published by the Free Software Foundation,
# either version 3 of the License, or any later version.

# Oscillody is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
# without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
# See the GNU General Public License for more details.

# You should have received a copy of the GNU General Public License along with Oscillody.
# If not, see <https://www.gnu.org/licenses/>.

extends PanelContainer

var _tween: Tween

@onready var _label: Label = $MarginContainer/Label
@onready var _timer: Timer = $Timer

func _ready() -> void:
	if is_visible():
		hide()
	
	_timer.timeout.connect(_on_timer_timeout)

func _unhandled_key_input(p_event: InputEvent) -> void:
	if AudioManager.get_master_name().is_empty() or WindowUtilities.get_ui_visible():
		return
	
	# The audio state is changed last.
	if p_event.is_action_pressed("play_pause"):
		var text: String = "Paused" if AudioManager.is_master_playing() else "Playing"
		_display_notification(text)
	elif p_event.is_action_pressed("seek_backward"):
		var time_position: float = AudioManager.get_master_position()
		var previous: String = AudioManager.get_time_formatted(time_position)
		var current: String = AudioManager.get_time_formatted(time_position - 5.0)
		_display_notification(
			"-5 seconds\n{previous} -> {current}".format({"previous": previous, "current": current})
		)
	elif p_event.is_action_pressed("seek_forward"):
		var time_position: float = AudioManager.get_master_position()
		var previous: String = AudioManager.get_time_formatted(time_position)
		var current: String = AudioManager.get_time_formatted(time_position + 5.0)
		_display_notification(
			"+5 seconds\n{previous} -> {current}".format({"previous": previous, "current": current})
		)
	elif p_event.is_action_pressed("volume_down"):
		var volume: float = AudioManager.get_master_volume()
		var previous: String = str(roundi(volume * 100.0))
		var current: String = str(clampi(roundi(volume * 100.0) - 5, 0, 100))
		_display_notification(
			"-5% volume\n{previous}% -> {current}%".format({"previous": previous, "current": current})
		)
	elif p_event.is_action_pressed("volume_up"):
		var volume: float = AudioManager.get_master_volume()
		var previous: String = str(roundi(volume * 100.0))
		var current: String = str(clampi(roundi(volume * 100.0) + 5, 0, 100))
		_display_notification(
			"+5% volume\n{previous}% -> {current}%".format({"previous": previous, "current": current})
		)

func _display_notification(p_text: String) -> void:
	if is_visible() and _tween != null:
		# TODO: If this works well, apply to other places if needed (they animation can be triggered
		# start while running).
		_tween.kill()
	
	_label.set_text(p_text)
	
	show()
	_tween = create_tween()
	_tween.set_ease(Tween.EaseType.EASE_OUT).set_trans(Tween.TransitionType.TRANS_CUBIC)
	_tween.tween_method(set_modulate, Color(1.0, 1.0, 1.0, 0.0), Color.WHITE, 0.25)
	_timer.start()

func _on_timer_timeout() -> void:
	_tween = create_tween()
	_tween.set_ease(Tween.EaseType.EASE_OUT).set_trans(Tween.TransitionType.TRANS_CUBIC)
	_tween.tween_method(set_modulate, Color.WHITE, Color(1.0, 1.0, 1.0, 0.0), 0.25)
	_tween.finished.connect(_on_tween_finished, CONNECT_ONE_SHOT)

func _on_tween_finished() -> void:
	_label.set_text("")
	hide()
