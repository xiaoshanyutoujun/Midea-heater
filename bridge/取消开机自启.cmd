@echo off
reg delete "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v MideaHeaterWatch /f
echo 已移除开机自启
pause