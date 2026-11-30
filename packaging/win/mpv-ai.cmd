@echo off
setlocal
set "HERE=%~dp0"
set "CONF=%HERE%portable_config\ai.conf"
if not exist "%CONF%" set "CONF=%APPDATA%\mpv\ai.conf"
if exist "%HERE%vsr-player\NVCVImage.dll" (
    if not defined NV_VIDEO_EFFECTS_PATH set "NV_VIDEO_EFFECTS_PATH=%HERE%vsr-player"
)
rem Windows gpu-next defaults to d3d11, which has no CUDA-interop backend in mpv;
rem Vulkan provides zero-copy CUDA <-> libplacebo interop for hwup/vsr/truehdr/vfg.
"%HERE%mpv.exe" --vo=gpu-next --gpu-api=vulkan --include="%CONF%" --profile=ai %*
