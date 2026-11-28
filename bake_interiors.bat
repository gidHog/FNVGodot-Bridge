@echo off
setlocal
rem Pre-computes VoxelGI bounced lighting & reflections for interiors (resumable; requires cache_scene.bat first).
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
"%FNV_DIR%\Godot_v4.7.2-stable_win64_console.exe" --windowed --resolution 320x180 --path "%~dp0godot" -s res://tools/interior_gi_bake.gd -- %*
pause
