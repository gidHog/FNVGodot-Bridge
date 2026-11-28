@echo off
setlocal
rem Starts Fallout: New Vegas via xNVSE. GodotBridge.dll launches the Godot 4.7.2 Vulkan Forward+ renderer automatically.
rem Override your game path with: set "FNV_DIR=D:\Games\Fallout New Vegas"
if "%FNV_DIR%"=="" set "FNV_DIR=C:\Program Files (x86)\Steam\steamapps\common\Fallout New Vegas"
if not exist "%~dp0godot\.godot\global_script_class_cache.cfg" (
  echo Indexing Godot project classes for first run...
  "%FNV_DIR%\Godot_v4.7.2-stable_win64_console.exe" --headless --import --path "%~dp0godot"
)
if not exist "%FNV_DIR%\nvse_loader.exe" (
  echo Could not find nvse_loader.exe in "%FNV_DIR%".
  echo Set FNV_DIR to your Fallout New Vegas folder or edit play.bat.
  pause
  exit /b 1
)
tasklist /FI "IMAGENAME eq FalloutNV.exe" | find /I "FalloutNV.exe" >nul || start "" /D "%FNV_DIR%" "%FNV_DIR%\nvse_loader.exe"
