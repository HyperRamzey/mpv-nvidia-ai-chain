@echo off
setlocal
set "HERE=%~dp0"
set "CONF=%HERE%portable_config\ai.conf"
if not exist "%CONF%" set "CONF=%APPDATA%\mpv\ai.conf"
if not exist "%CONF%" (
    echo mpv-ai: ai.conf not found in "%HERE%portable_config" or "%APPDATA%\mpv" >&2
    exit /b 1
)
if exist "%HERE%vsr-player\NVVideoEffects.dll" if exist "%HERE%vsr-player\NVCVImage.dll" (
    if not defined NV_VIDEO_EFFECTS_PATH set "NV_VIDEO_EFFECTS_PATH=%HERE%vsr-player"
)
set "MPV_BIN=%HERE%mpv.com"
if not exist "%MPV_BIN%" set "MPV_BIN=%HERE%mpv.exe"
rem Windows gpu-next defaults to d3d11, which has no CUDA-interop backend in mpv;
rem Vulkan provides zero-copy CUDA <-> libplacebo interop for hwup/vsr/truehdr/vfg.
"%MPV_BIN%" --vo=gpu-next --gpu-api=vulkan --include="%CONF%" --profile=ai %*
