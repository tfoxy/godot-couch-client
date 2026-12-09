extends RefCounted
## Replace a file with a complete temporary file in the same directory.


static func replace(temporary: String, destination: String) -> Error:
	if OS.get_name() != "Windows":
		return DirAccess.rename_absolute(temporary, destination)
	# Godot 4.5's Windows rename deletes the destination first. Use Windows'
	# same-volume replacement and move operations to keep the rename atomic.
	var source: String = Marshalls.utf8_to_base64(ProjectSettings.globalize_path(temporary))
	var target: String = Marshalls.utf8_to_base64(ProjectSettings.globalize_path(destination))
	var script: String = (
		"$ErrorActionPreference='Stop';"
		+ "$source=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('%s'));"
		+ "$target=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('%s'));"
		+ "if ([IO.File]::Exists($target)) {[IO.File]::Replace($source,$target,[NullString]::Value)}"
		+ "else {[IO.File]::Move($source,$target)}"
	) % [source, target]
	var powershell: String = OS.get_environment("SystemRoot").path_join(
		"System32/WindowsPowerShell/v1.0/powershell.exe")
	var encoded: String = Marshalls.raw_to_base64(script.to_utf16_buffer())
	var status: int = OS.execute(powershell, ["-NoProfile", "-NonInteractive", "-EncodedCommand", encoded])
	return OK if status == 0 else ERR_FILE_CANT_WRITE
