@echo off
rem Double-click to install VenVid, or to update it.
title VenVid Setup
powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol = 'Tls12'; irm https://raw.githubusercontent.com/CaiCheng-Li/venVid/main/install.ps1 | iex"
echo.
pause
