@echo off
setlocal
rem Pre-converts FNV NIF models & BC-compressed GPU textures into Godot's model cache (resumable).
rem Runs in a small 320x180 window so Vulkan Forward+ GPU compression is active (~25x faster than headless).
if "%FNV_DIR%"=="" set "FNV_DIR=C:\Program Files (x86)\Steam\steamapps\common\Fallout New Vegas"
if not exist "%~dp0godot\.godot\global_script_class_cache.cfg" (
  echo Indexing Godot project classes for first run...
  "%FNV_DIR%\Godot_v4.7.2-stable_win64_console.exe" --headless --import --path "%~dp0godot"
)
tasklist /FI "IMAGENAME eq FalloutNV.exe" | find /I "FalloutNV.exe" >nul && (
  echo Fallout New Vegas is running - close it first.
  pause
  exit /b 1
)
"%FNV_DIR%\Godot_v4.7.2-stable_win64_console.exe" --windowed --resolution 320x180 --path "%~dp0godot" -s res://tools/scene_cache.gd -- %*
pause
