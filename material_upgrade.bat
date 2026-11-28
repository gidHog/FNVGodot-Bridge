@echo off
rem FNV Material Upgrade (GUI): AI-upscaled colour maps (SeedVR2), upscaled normal maps, and
rem generated roughness + height maps for the Godot renderer. Output goes to godot\overrides\textures
rem (the game files stay untouched; "Remove upgrade" in the window undoes everything).
rem First start: creates the tool's Python environment (PyTorch for CUDA 12.8 + SeedVR2's packages,
rem several GB) in tools\venv. Models are read from the SEEDVR2 folder next to this file.
setlocal
set ROOT=%~dp0
set PY=%ROOT%tools\venv\Scripts\python.exe
if not exist "%PY%" (
  echo Setting up the tool's Python environment - this downloads several GB, once.
  python -m venv "%ROOT%tools\venv" || goto :fail
  "%PY%" -m pip install --upgrade pip || goto :fail
  "%PY%" -m pip install torch torchvision --index-url https://download.pytorch.org/whl/cu128 || goto :fail
  "%PY%" -m pip install -r "%ROOT%seedvr2_videoupscaler\requirements.txt" pillow || goto :fail
)
start "" "%ROOT%tools\venv\Scripts\pythonw.exe" "%ROOT%tools\material_upgrade\material_upgrade.py"
exit /b 0
:fail
echo Setup failed - see the messages above.
pause
exit /b 1
