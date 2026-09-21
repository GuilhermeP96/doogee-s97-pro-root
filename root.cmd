@echo off
setlocal
title Doogee S97 Pro - Root (ADB/Fastboot)
cd /d "%~dp0"

rem -- Auto-eleva para Administrador (instalar driver .inf / pnputil exigem admin) --
net session >nul 2>&1
if %errorlevel% NEQ 0 (
    echo Solicitando privilegios de administrador...
    if "%*"=="" (
        powershell -NoProfile -Command "Start-Process -Verb RunAs -FilePath '%~f0'"
    ) else (
        powershell -NoProfile -Command "Start-Process -Verb RunAs -FilePath '%~f0' -ArgumentList '%*'"
    )
    exit /b
)

cd /d "%~dp0"

rem -- Fase: 1o argumento. Padrao: all (=deps -> factory -> verify) --
rem    all|deps|factory|factory-stock|verify|restore|patch|unlock|flash
set "PHASE=%~1"
if "%PHASE%"=="" set "PHASE=all"

echo.
echo ============================================================
echo  Doogee S97 Pro - Rom de fabrica + Root (mtkclient/BROM)
echo  Fase: %PHASE%
echo  (caminho fastboot legado: phases 'unlock' e 'flash')
echo ============================================================
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0root.ps1" -Phase %PHASE% %2 %3 %4 %5 %6
set "RC=%errorlevel%"

echo.
if "%RC%"=="0" (echo [CONCLUIDO] sem erros.) else (echo [FALHOU] codigo %RC% - veja o log em work\)
echo.
pause
endlocal
exit /b %RC%
