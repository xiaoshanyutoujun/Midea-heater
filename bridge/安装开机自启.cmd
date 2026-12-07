@echo off
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v MideaHeaterWatch /t REG_SZ /d "wscript.exe //nologo \"%~dp0launch.vbs\"" /f
echo 已设置开机自启（无窗口，插件启用后才会启动桥接）
pause