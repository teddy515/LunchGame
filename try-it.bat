@echo off
rem Opens the test version of the game. Close the server window to stop it.
cd /d "%~dp0"
start "Lunch test server" /min python -m http.server 8124 --bind 127.0.0.1
timeout /t 2 /nobreak >nul
start "" http://localhost:8124/test/play.html
