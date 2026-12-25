@echo off
rem Copyright (c) 2026 Shazron Abdullah (shaztechio)
rem SPDX-License-Identifier: MIT
setlocal DisableDelayedExpansion

"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" -Interactive %*
set "EXIT_CODE=%ERRORLEVEL%"

if not "%CLAUDE_FIX_NO_PAUSE%"=="1" (
    echo.
    pause
)

exit /b %EXIT_CODE%
