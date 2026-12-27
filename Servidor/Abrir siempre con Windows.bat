@echo off
chcp 65001 >nul
powershell -NoProfile -Command "$s=(New-Object -ComObject WScript.Shell).CreateShortcut([Environment]::GetFolderPath('Startup')+'\Scribo.lnk'); $s.TargetPath='%~dp0Iniciar IA de Scribo.bat'; $s.WorkingDirectory='%~dp0'; $s.WindowStyle=7; $s.Save()" || goto error
echo Hecho. La ventana de Scribo se abrirá minimizada al encender el PC.
echo Para quitarlo: pulsa Windows+R, escribe shell:startup y borra «Scribo».
pause
exit /b
:error
echo No se ha podido crear el acceso directo.
pause
