@echo off
setlocal
rem Prebakes distant terrain LOD textures, models, and merged HLOD meshes across exterior worldspaces.
if "%FNV_DIR%"=="" set "FNV_DIR=C:\Program Files (x86)\Steam\steamapps\common\Fallout New Vegas"
if not exist "%~dp0godot\.godot\global_script_class_cache.cfg" (
  echo Indexing Godot project classes for first run...
  "%FNV_DIR%\Godot_v4.7.2-stable_win64_console.exe" --headless --import --path "%~dp0godot"
)
set RES=%1
if "%RES%"=="" set RES=1024
"%FNV_DIR%\Godot_v4.7.2-stable_win64_console.exe" --windowed --resolution 320x180 --path "%~dp0godot" -s res://tools/lod_bake.gd -- --res %RES% %2 %3
pause
