# Oscillody
# Copyright (C) 2025-present Akosmo

# movie_writer_utilities.gd is part of Oscillody.
# Unless specified otherwise, it is under the license below:

# Oscillody is free software: you can redistribute it and/or modify it
# under the terms of the GNU General Public License as published by the Free Software Foundation,
# either version 3 of the License, or any later version.

# Oscillody is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
# without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
# See the GNU General Public License for more details.

# You should have received a copy of the GNU General Public License along with Oscillody.
# If not, see <https://www.gnu.org/licenses/>.

extends Node

signal export_finished(p_path: String)

enum ExitCode {
	SUCCESS,
	FAILED_INITIALIZATION,
	CANCELED
}

var _empty_frames: int
var _total_frames: int

var _temp_path: String
var _save_path: String

var _pipe_stdio: FileAccess
var _pipe_stderr: FileAccess
var _movie_writer_pid: int
var _movie_writer_ffmpeg_pid: int
var _powershell_pid: int
var _ffmpeg_pid: int

var _stdio_line: String
var _stderr_line: String

var _total_progress_value: float

var _export_canceled: bool

func _init() -> void:
	if OS.has_feature("movie"):
		# Both FileManager and CustomLogger need to be initialized before MovieWriter.
		# A better design would be to just load the resolution here, without using an autoload.
		if FileManager.load_settings():
			CustomLogger.log_error("Could not load settings. Using default resolution.")
	else:
		_init_values()

func _process(_p_delta: float) -> void:
	if OS.has_feature("movie"):
		# This will be read by the main process.
		print("progress_value=" + str((Engine.get_frames_drawn() - _empty_frames) / float(_total_frames)))
		return
	
	if _movie_writer_pid >= 0:
		_check_movie_writer_progress()
	elif _movie_writer_ffmpeg_pid >= 0 and _powershell_pid >= 0:
		_check_movie_writer_ffmpeg_progress()
	elif _ffmpeg_pid >= 0:
		_check_ffmpeg_progress()

func initialize_export(p_path: String) -> void:
	CustomLogger.log_normal("Exporting video to " + p_path)
	
	if _run_pre_export_checks(p_path):
		return
	
	if FileManager.save_settings():
		return
	
	if FileManager.save_audio_files():
		return
	
	if FileManager.save_preset(FileManager.EXPORT_PRESET_NAME, true):
		return
	
	AudioManager.request_stop()
	
	_init_values() # Making sure values are reset.
	
	_save_path = p_path
	if _save_path.get_extension() != "mp4":
		if _save_path.get_extension() == "":
			_save_path = p_path + ".mp4"
		else:
			_save_path = p_path.get_basename() + ".mp4"
	
	_temp_path = FileManager.get_directory(FileManager.AppDirectory.TEMP).path_join(p_path.get_file())
	
	_launch_movie_writer_process()

func initialize_nodes() -> Error:
	if not OS.has_feature("movie"):
		return Error.FAILED
	
	if FileManager.load_audio_files():
		CustomLogger.log_error("Could not load audio files to export video. Aborting.")
		return Error.FAILED
	if FileManager.load_preset(FileManager.EXPORT_PRESET_NAME):
		CustomLogger.log_error("Could not load export preset. Aborting.")
		return Error.FAILED
	# Letting some things (such as any present waveforms) load. This will be trimmed for the video later.
	# The time should be long enough for a waveform at max sample history length to load (or anything that
	# may take longer).
	await get_tree().create_timer(1.0).timeout
	AudioManager.request_play_pause()
	
	_empty_frames = Engine.get_frames_drawn()
	_total_frames = roundi(AudioManager.get_master_duration()) * 60
	CustomLogger.log_normal("Empty frame count: " + str(_empty_frames))
	
	return Error.OK

func get_active_process_id() -> int:
	return maxi(_movie_writer_pid, _ffmpeg_pid)

func get_progress_value() -> float:
	return _total_progress_value

func cancel_export() -> void:
	var active_pid: int = get_active_process_id()
	if active_pid >= 0 and OS.is_process_running(active_pid) and OS.kill(active_pid):
		CustomLogger.log_error("Could not cancel export. PID: " + str(active_pid))
		return
	if _movie_writer_ffmpeg_pid >= 0: # Using `OS.is_process_running()` is not possible here.
		if OS.kill(_movie_writer_ffmpeg_pid):
			CustomLogger.log_warning("Could not kill MovieWriter FFmpeg process.")
	if OS.is_process_running(_powershell_pid):
		if OS.kill(_powershell_pid):
			CustomLogger.log_warning("Could not kill PowerShell process.")
	
	_export_canceled = true
	
	export_finished.emit("")

func _init_values() -> void:
	_empty_frames = 0
	_total_frames = 0
	
	_temp_path = ""
	_save_path = ""
	
	if _pipe_stdio != null:
		if _pipe_stdio.is_open():
			_pipe_stdio.close()
		_pipe_stdio = null
	
	if _pipe_stderr != null:
		if _pipe_stderr.is_open():
			_pipe_stderr.close()
		_pipe_stderr = null
	
	_movie_writer_pid = -1
	_movie_writer_ffmpeg_pid = -1
	_powershell_pid = -1
	_ffmpeg_pid = -1
	
	_stdio_line = ""
	_stderr_line = ""
	
	_total_progress_value = 0.0
	
	_export_canceled = false

func _run_pre_export_checks(p_path: String) -> Error:
	if p_path.is_empty():
		CustomLogger.log_error("Empty export path.")
		return Error.FAILED
	
	if FileManager.check_directory(p_path.get_base_dir()):
		return Error.FAILED
	
	if SettingsManager.get_ffmpeg_path().is_empty():
		CustomLogger.log_error("Cannot export video without a valid FFmpeg path. Check the Settings tab.")
		return Error.FAILED
	
	if not FileAccess.file_exists(SettingsManager.get_ffmpeg_path()):
		CustomLogger.log_error("FFmpeg path is no longer valid. Reselect it in the Settings tab.")
		return Error.FAILED
	
	if AudioManager.get_stream_names().is_empty():
		CustomLogger.log_error("Cannot export video without any imported audio.")
		return Error.FAILED
	
	if ElementManager.get_element_count() <= 0:
		CustomLogger.log_error("Cannot export video without any visualizer Elements.")
		return Error.FAILED
	
	if FileManager.check_directory(FileManager.get_directory(FileManager.AppDirectory.TEMP)):
		return Error.FAILED
	
	return Error.OK

func _launch_movie_writer_process() -> void:
	var mix_rate: String = \
	"44100" if SettingsManager.get_export_sample_rate() == SettingsManager.EXPORT_SAMPLE_RATES[0] else "48000"
	var process_arguments: PackedStringArray = [
		"--scene", "uid://bo8typ4f1m1v4", # visualizer.tscn
		"--write-movie", _temp_path,
		"--disable-vsync",
		"--fixed-fps", "60",
		"--resolution", "1152x648",
		"--",
		"--override-mix-rate=" + mix_rate,
		"--ffmpeg-path=" + SettingsManager.get_ffmpeg_path(),
		"--ffmpeg-preset=" + SettingsManager.get_export_encoding_speed().replace(" ", "").to_lower(),
		"--ffmpeg-crf=" + str(SettingsManager.get_export_quality_target() + 15) # 15-30 range.
	]
	CustomLogger.log_normal("Launching MovieWriter with the arguments: " + str(process_arguments))
	PopupManager.request_popup(PopupManager.PopupType.PROGRESS)
	
	var pipe_dict: Dictionary = OS.execute_with_pipe(OS.get_executable_path(), process_arguments, false)
	if pipe_dict.is_empty():
		CustomLogger.log_error("Failed to start video export.")
		_abort_and_close_progress()
		return
	
	_pipe_stdio = pipe_dict.get("stdio")
	_pipe_stderr = pipe_dict.get("stderr")
	_movie_writer_pid = pipe_dict.get("pid")
	
	if _pipe_stdio == null or _pipe_stderr == null:
		CustomLogger.log_warning("Could not launch MovieWriter process due to null pipes.")
		_abort_and_close_progress()
		return
	
	if not _pipe_stdio.is_open():
		CustomLogger.log_warning("Could not launch MovieWriter process due to a closed pipe.")
		_abort_and_close_progress()
		return
	if not _pipe_stderr.is_open():
		CustomLogger.log_warning("Could not launch MovieWriter process due to a closed pipe.")
		_abort_and_close_progress()
		return
	
	if _movie_writer_pid < 0 or not OS.is_process_running(_movie_writer_pid):
		CustomLogger.log_error(
			"Unsuccessful launch of MovieWriter instance. Error (if any): " + _pipe_stderr.get_as_text() + \
			" - PID (if any): " + str(_movie_writer_pid) + \
			" - Process running: " + str(OS.is_process_running(_movie_writer_pid))
		)
		_abort_and_close_progress()
		return
	
	_total_frames = roundi(AudioManager.get_master_duration()) * 60
	CustomLogger.log_normal("Total frames (master duration times frame rate): " + str(_total_frames))

func _launch_powershell() -> void:
	var args: PackedStringArray = [
		"-Command",
		"Get-Process",
		"-id", str(_movie_writer_ffmpeg_pid)
	]
	
	var pipe_dict: Dictionary
	pipe_dict = OS.execute_with_pipe("powershell.exe", args, false)
	
	if pipe_dict.is_empty():
		CustomLogger.log_warning("Could not check for temporary files.")
		_abort_and_close_progress()
		return
	
	_pipe_stdio = pipe_dict.get("stdio")
	_pipe_stderr = pipe_dict.get("stderr")
	_powershell_pid = pipe_dict.get("pid")
	
	if _pipe_stdio == null or _pipe_stderr == null:
		CustomLogger.log_warning("Could not check for temporary files due to null pipes.")
		_abort_and_close_progress()
		return
	
	if not _pipe_stdio.is_open():
		CustomLogger.log_warning("Could not check for temporary files due to a closed pipe.")
		_abort_and_close_progress()
		return
	if not _pipe_stderr.is_open():
		CustomLogger.log_warning("Could not check for temporary files due to a closed pipe.")
		_abort_and_close_progress()
		return
	
	if _powershell_pid < 0 or not OS.is_process_running(_powershell_pid):
		CustomLogger.log_error(
			"Unsuccessful launch of PowerShell. Error (if any): " + _pipe_stderr.get_as_text() + \
			" - PID (if any): " + str(_powershell_pid) + \
			" - Process running: " + str(OS.is_process_running(_powershell_pid))
		)
		_abort_and_close_progress()
		return

func _launch_ffmpeg() -> void:
	# TEST: Make sure the 0.98 seconds value is correct. Try importing the video in a video editing software.
	var ffmpeg_arguments: PackedStringArray = [
		"-hide_banner",
		"-progress", "pipe:1",
		"-y",
		"-ss", "00:00:00.98", # This *should* be -1 frame (rounded up) based on init time.
		"-i", _temp_path,
		"-ss", "00:00:00.98",
		"-channel_layout:a", "stereo",
		"-i", _temp_path.get_basename() + ".wav",
		"-codec:v", "libx264",
		"-preset", SettingsManager.get_export_encoding_speed().replace(" ", "").to_lower(),
		"-crf", str(SettingsManager.get_export_quality_target() + 15), # 15-30 range.
		"-pix_fmt", "yuv420p",
		"-codec:a", "aac",
		"-b:a", "384k",
		"-movflags", "+faststart",
		_save_path
	]
	CustomLogger.log_normal("Launching FFmpeg with the arguments: " + str(ffmpeg_arguments))
	
	var pipe_dict: Dictionary = OS.execute_with_pipe(
		SettingsManager.get_ffmpeg_path(),
		ffmpeg_arguments,
		false
	)
	if pipe_dict.is_empty():
		CustomLogger.log_warning("Failed to create FFmpeg instance.")
		_abort_and_close_progress()
		return
	
	_pipe_stdio = pipe_dict.get("stdio")
	_pipe_stderr = pipe_dict.get("stderr")
	_ffmpeg_pid = pipe_dict.get("pid")
	
	if _pipe_stdio == null or _pipe_stderr == null:
		CustomLogger.log_warning("Could not launch FFmpeg due to null pipes.")
		_abort_and_close_progress()
		return
	
	if not _pipe_stdio.is_open():
		CustomLogger.log_warning("Could not launch FFmpeg due to a closed pipe.")
		_abort_and_close_progress()
		return
	if not _pipe_stderr.is_open():
		CustomLogger.log_warning("Could not launch FFmpeg due to a closed pipe.")
		_abort_and_close_progress()
		return
	
	if _ffmpeg_pid < 0 or not OS.is_process_running(_ffmpeg_pid):
		CustomLogger.log_warning(
			"PID (if any): " + str(_ffmpeg_pid) + \
			" - Process running: " + str(OS.is_process_running(_ffmpeg_pid))
		)
		CustomLogger.log_error("Could not merge temporary files.")
		_abort_and_close_progress()
		return

func _check_movie_writer_progress() -> void:
	if _pipe_stdio.get_length():
		_stdio_line = _pipe_stdio.get_line()
	else:
		_stdio_line = ""
	
	if _stdio_line.containsn("progress_value="):
		_total_progress_value = minf(float(_stdio_line.get_slice("=", 1)), 1.0) * 0.8
	elif _stdio_line.containsn(CustomLogger.MOVIE_WRITER_STRING):
		CustomLogger.log_normal(_stdio_line)
	elif _stdio_line.containsn("FFmpeg PID") and _movie_writer_ffmpeg_pid < 0:
		_movie_writer_ffmpeg_pid = _stdio_line.get_slice(": ", 1).to_int()
		print("DEBUG: PID for FFmpeg from MovieWriter: " + str(_movie_writer_ffmpeg_pid))
	elif _stdio_line.containsn("Starting FFmpeg") and _stdio_line.containsn("Arguments:"):
		print("DEBUG: " + _stdio_line)
	elif _stdio_line.containsn("Override"):
		print("DEBUG: " + _stdio_line)
	
	if not OS.is_process_running(_movie_writer_pid):
		var exit_code: int = OS.get_process_exit_code(_movie_writer_pid)
		if exit_code:
			var err_text: String = _pipe_stderr.get_as_text()
			if not err_text.is_empty():
				CustomLogger.log_warning(err_text)
			CustomLogger.log_error(
				"Oscillody process for video export closed unexpectedly. \
Error logged (if any). Exit code: " + str(exit_code)
			)
		_movie_writer_pid = -1
		if not _export_canceled and exit_code == 0:
			CustomLogger.log_normal(
				"MovieWriter finished, while its FFmpeg process might still be open. \
Launching PowerShell to monitor it."
			)
			_launch_powershell()
		else:
			_abort_and_close_progress()

func _check_movie_writer_ffmpeg_progress() -> void:
	_stdio_line = _pipe_stdio.get_line()
	_stderr_line = _pipe_stderr.get_line()
	
	if not _stderr_line.is_empty():
		CustomLogger.log_normal("MovieWriter FFmpeg finished.")
		if OS.is_process_running(_powershell_pid):
			if OS.kill(_powershell_pid):
				CustomLogger.log_warning("Could not kill PowerShell process.")
		if _check_for_temp_files():
			CustomLogger.log_error("Temporary files do not exist.")
			_abort_and_close_progress()
			return
		_movie_writer_ffmpeg_pid = -1
		_powershell_pid = -1
		if not _export_canceled:
			_launch_ffmpeg()
			return
	elif not _stdio_line.is_empty():
		if OS.is_process_running(_powershell_pid):
			if OS.kill(_powershell_pid):
				CustomLogger.log_warning("Could not kill PowerShell process.")
		if not _export_canceled:
			_launch_powershell()
			return
	
	if _export_canceled:
		if SettingsManager.get_delete_temporary_files():
			_delete_temp_files()
		_abort_and_close_progress()
		return

func _check_ffmpeg_progress() -> void:
	if _pipe_stdio.get_length():
		_stdio_line = _pipe_stdio.get_line()
	else:
		_stdio_line = ""
	
	if _stdio_line.containsn("frame="):
		_total_progress_value = \
		minf(float(_stdio_line.get_slice("=", 1)) / float(_total_frames), 1.0) * 0.2 + 0.8
	elif _stdio_line == "progress=end":
		if OS.kill(_ffmpeg_pid):
			CustomLogger.log_error("Could not terminate FFmpeg process.")
	
	if _pipe_stderr.get_length():
		_stderr_line = _pipe_stderr.get_line()
	else:
		_stderr_line = ""
	
	if not _stderr_line.is_empty():
		CustomLogger.log_ffmpeg(_stderr_line)
		# FFmpeg errors found during Oscillody's development.
		if (
			_stderr_line.contains("moov atom not found") or
			_stderr_line.contains("Error opening input") or
			_stderr_line.contains("Invalid data")
		):
			CustomLogger.log_error(
				"Could not open input file with FFmpeg, possibly due to temporary files not being completed."
			)
			_abort_and_close_progress()
			return
	
	if not OS.is_process_running(_ffmpeg_pid):
		_ffmpeg_pid = -1
		if not _export_canceled:
			CustomLogger.log_normal(
				"Finished merging temporary files into video at {path}".format({"path": _save_path})
			)
			if SettingsManager.get_delete_temporary_files():
				_delete_temp_files()
			export_finished.emit(_save_path.get_base_dir())
			_init_values()
		else:
			_abort_and_close_progress()

func _delete_temp_files() -> void:
	CustomLogger.log_normal("Deleting temporary files.")
	
	if _check_for_temp_files():
		CustomLogger.log_warning("Cannot delete temp files since they do not exist.")
		return
	
	for file: String in DirAccess.get_files_at(FileManager.get_directory(FileManager.AppDirectory.TEMP)):
		if DirAccess.remove_absolute(FileManager.get_directory(FileManager.AppDirectory.TEMP).path_join(file)):
			CustomLogger.log_warning("Could not delete temporary files. Attempting to trash them.")
			if OS.move_to_trash(FileManager.get_directory(FileManager.AppDirectory.TEMP).path_join(file)):
				CustomLogger.log_warning("Could not trash temporary files.")

func _abort_and_close_progress() -> void:
	CustomLogger.log_error("Video export aborted. Check log file for possible errors.")
	_init_values()
	export_finished.emit("")

func _check_for_temp_files() -> Error:
	if not FileAccess.file_exists(_temp_path) or not FileAccess.file_exists(_temp_path.get_basename() + ".wav"):
		return Error.ERR_FILE_NOT_FOUND
	
	return Error.OK
