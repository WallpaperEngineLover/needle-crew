@echo off
title NEEDLE CREW - based on NEEDLE PARTY by Luna and Lolfa
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0installer\install.ps1" %*
rem the installer waits by itself; without it (run from inside the zip) say why
if not exist "%~dp0installer\install.ps1" (echo Unpack the whole zip first, then run this file again.& pause)
