@echo off
setlocal enabledelayedexpansion
rem AmigaNext (KS3): builds every core in this folder, one fresh Vivado each, then
rem copies the bitstreams to any Next SD card it finds (a drive with TBBLUE.FW),
rem into that core's folder in \machines when the card has one.
rem Made by Claude for Mike's Retro Port Lab builds.
cd /d "%~dp0vivado"

rem ---- find Vivado (PATH first, then the usual install folders)
set VIV=
where vivado.bat >nul 2>&1 && set VIV=vivado
if not defined VIV for /d %%D in (D:\AMDDesignTools\* C:\AMDDesignTools\* E:\AMDDesignTools\* C:\Xilinx\Vivado\* D:\Xilinx\Vivado\* C:\Xilinx\* D:\Xilinx\*) do (
	if exist "%%D\Vivado\bin\vivado.bat" set "VIV=%%D\Vivado\bin\vivado.bat"
	if exist "%%D\bin\vivado.bat" set "VIV=%%D\bin\vivado.bat"
)
if not defined VIV (
	echo Vivado not found. Run this from a Vivado command prompt, or add its bin folder to PATH.
	pause & exit /b 1
)
echo Vivado: !VIV!
set FAILED=

rem ---- the core's version, from fw\main.c (#define VERSION "NEXTAmiga x.y.z"),
rem ---- goes into the name of a copy of each bitstream: amiganext_x.y.z.bit
set VER=
for /f "tokens=4" %%V in ('findstr /c:"#define VERSION" "..\fw\main.c"') do set "VER=%%V"
if defined VER set "VER=!VER:"=!"
set REL=
if defined VER set "REL=ZXNEXT-Amiga v!VER!"
if defined REL ( echo Release: !REL! ) else echo Version not found in fw\main.c: no versioned copies or release folder will be made.

echo.
echo ===== A500 / ECS =====
if exist "build\amiganext.bit" del "build\amiganext.bit"
call "!VIV!" -mode batch -nojournal -nolog -source build.tcl 
if not exist "build\amiganext.bit" ( echo *** A500 / ECS FAILED *** & set "FAILED=!FAILED! A500 / ECS" )
if defined VER if exist "build\amiganext.bit" ( copy /y "build\amiganext.bit" "build\amiganext_!VER!.bit" >nul && echo   build\amiganext_!VER!.bit )

echo.
echo ===== A1200 / AGA =====
if exist "build_aga\amiganext_aga.bit" del "build_aga\amiganext_aga.bit"
call "!VIV!" -mode batch -nojournal -nolog -source build.tcl -tclargs aga
if not exist "build_aga\amiganext_aga.bit" ( echo *** A1200 / AGA FAILED *** & set "FAILED=!FAILED! A1200 / AGA" )
if defined VER if exist "build_aga\amiganext_aga.bit" ( copy /y "build_aga\amiganext_aga.bit" "build_aga\amiganext_aga_!VER!.bit" >nul && echo   build_aga\amiganext_aga_!VER!.bit )

echo.
echo ===== copying to SD cards =====
set FOUND=
for %%L in (D E F G H I J K L M N O P Q R S T U V W X Y Z) do if exist "%%L:\TBBLUE.FW" (
	set FOUND=1
	echo SD card on %%L:
	if exist "build\amiganext.bit" if exist "%%L:\machines\amiga\" (
		copy /y "build\amiganext.bit" "%%L:\machines\amiga\core3.bit" >nul && echo   machines\amiga\core3.bit
		copy /y "..\sdcard\machines\amiga\core.cfg" "%%L:\machines\amiga\" >nul
		if not exist "%%L:\machines\amiga\core.nxi" copy /y "..\sdcard\machines\amiga\core.nxi" "%%L:\machines\amiga\" >nul
	)
	if exist "build_aga\amiganext_aga.bit" if exist "%%L:\machines\amigaaga\" (
		copy /y "build_aga\amiganext_aga.bit" "%%L:\machines\amigaaga\core3.bit" >nul && echo   machines\amigaaga\core3.bit
		copy /y "..\sdcard\machines\amigaaga\core.cfg" "%%L:\machines\amigaaga\" >nul
		if not exist "%%L:\machines\amigaaga\core.nxi" copy /y "..\sdcard\machines\amigaaga\core.nxi" "%%L:\machines\amigaaga\" >nul
	)
)
if not defined FOUND echo No Next SD card found: copy the .bit files by hand.
echo.
rem ---- after a good build: release\<name>_<version>\ laid out as on the SD card,
rem ---- with the README, and the same as a zip beside it
if defined FAILED goto :done
if not defined REL goto :done
set "RD=..\release\!REL!"
if exist "!RD!" rmdir /s /q "!RD!"
if exist "!RD!.zip" del "!RD!.zip"
mkdir "!RD!\machines\amiga"
copy /y "build\amiganext.bit" "!RD!\machines\amiga\core3.bit" >nul
copy /y "..\sdcard\machines\amiga\core.cfg" "!RD!\machines\amiga\" >nul
copy /y "..\sdcard\machines\amiga\core.nxi" "!RD!\machines\amiga\" >nul
mkdir "!RD!\machines\amigaaga"
copy /y "build_aga\amiganext_aga.bit" "!RD!\machines\amigaaga\core3.bit" >nul
copy /y "..\sdcard\machines\amigaaga\core.cfg" "!RD!\machines\amigaaga\" >nul
copy /y "..\sdcard\machines\amigaaga\core.nxi" "!RD!\machines\amigaaga\" >nul
mkdir "!RD!\amiga"
(
	echo AmigaNext: copy the machines folder and this amiga folder to the root of the
	echo Next SD card.  Put your files in this folder:
	echo.
	echo   kick.rom             a Kickstart: see the README for one per machine
	echo   cd32.rom             the CD32 Kickstart with its extended ROM, AGA core only
	echo   *.adf  *.hdf         floppy and hard disk images, subfolders are fine
	echo   game.cue + .bin      CD32 discs, each .cue next to its .bin files: convert .chd with tools\chd2cue.bat
	echo.
	echo The README beside the machines folder is the user guide.
) > "!RD!\amiga\readme.txt"
copy /y "..\README.md" "!RD!\" >nul
rem tar writes the folders with / in their names (PowerShell's zip wrote \, which other systems unpack as odd file names)
tar -a -c -f "!RD!.zip" -C "!RD!" README.md amiga machines 2>nul
if not exist "!RD!.zip" powershell -NoProfile -Command "Compress-Archive -Path '!RD!\*' -DestinationPath '!RD!.zip' -Force"
echo.
echo ===== release =====
echo   release\!REL!\
if exist "!RD!.zip" ( echo   release\!REL!.zip ) else echo   *** the zip was not made ***
:done
echo.
if defined FAILED ( echo FAILED:!FAILED!  -- tell Claude, and send vivado\build*\ reports if asked ) else if defined REL ( echo Build OK: !REL! ) else echo All builds OK.
pause
