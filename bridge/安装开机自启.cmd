@echo off
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v MideaHeaterWatch /t REG_SZ /d "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"%~dp0MideaHeaterWatch.ps1\"" /f
echo 已设置开机自启（仅看护，插件启用后才会启动桥接）
pause