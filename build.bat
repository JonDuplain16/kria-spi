@echo off
rem ===========================================================================
rem  kria-net-spi (KR260) build driver (Windows cmd, needs only Vivado + Vitis 2024.2)
rem
rem    build.bat all              hw + sw + boot  (about 20-30 min)
rem    build.bat hw               FPGA from scripts: fresh project, block design, implementation, sign-off
rem    build.bat gui              open the Vivado project / block design (after hw)
rem    build.bat impl             FPGA from the project as edited in the GUI (keeps your changes)
rem    build.bat sw               PMU firmware + FSBL + BSP (lwIP) + application
rem    build.bat app              application only (after editing sw\app\src)
rem    build.bat boot             BOOT.BIN in build\out
rem    build.bat run              load build\out on the board over JTAG and run it
rem    build.bat run-prebuilt     same with the verified binaries in prebuilt\ (no build needed)
rem    build.bat flash            how to put build\out\BOOT.BIN into the QSPI flash (A/B slots)
rem    build.bat ip               repackage the custom IPs (after editing their Verilog)
rem    build.bat sim              RTL regression (xsim): SPI core, DMA + lockstep system
rem    build.bat simbd            whole block design in xsim (PS = AMD verification IP), after hw
rem    build.bat fwsim            firmware regression on this PC (no board): host\fwsim
rem  Several steps can be given at once:  build.bat hw sw boot run
rem
rem  Xilinx tools are searched in C:\Xilinx and C:\AMD; set XILINX_ROOT to override.
rem  Keep this folder at a short path without spaces (e.g. C:\kria-net-spi):
rem  Vivado on Windows fails on paths longer than 260 characters.
rem ===========================================================================
setlocal EnableExtensions EnableDelayedExpansion
set "ROOT=%~dp0"
set "ROOT=%ROOT:~0,-1%"
set "VER=2024.2"
if not defined XILINX_ROOT (
    for %%D in (C:\Xilinx C:\AMD D:\Xilinx D:\AMD) do (
        if not defined XILINX_ROOT if exist "%%D\Vivado\%VER%\bin\vivado.bat" set "XILINX_ROOT=%%D"
    )
)
set "VIVADO=%XILINX_ROOT%\Vivado\%VER%\bin"
set "VITIS=%XILINX_ROOT%\Vitis\%VER%"
set "OUT=%ROOT%\build\out"
set "SWB=%ROOT%\build\sw"

if "%~1"=="" goto :usage
if not exist "%VIVADO%\vivado.bat" (
    echo ERROR: Vivado %VER% not found. Set XILINX_ROOT, e.g.  set XILINX_ROOT=C:\Xilinx
    exit /b 1
)
echo %ROOT%| findstr /c:" " >nul && (
    echo ERROR: the folder path contains a space: "%ROOT%". Move it, e.g. to C:\kria-net-spi
    exit /b 1
)
if not exist "%ROOT%\build" mkdir "%ROOT%\build"

for %%S in (%*) do (
    echo.
    echo ==== %%S ====
    call :step_%%S
    if errorlevel 1 (
        echo.
        echo **** step "%%S" FAILED ****
        exit /b 1
    )
)
echo.
echo ==== done ====
exit /b 0

:usage
findstr /b /c:"rem   " "%~f0"
exit /b 1

rem ---------------------------------------------------------------------------
:need_vitis
if not exist "%VITIS%\bin\xsct.bat" (
    echo ERROR: Vitis %VER% not found at %VITIS% ^(needed for the software, JTAG and flash steps^)
    exit /b 1
)
exit /b 0

:step_all
call :step_hw || exit /b 1
call :step_sw || exit /b 1
call :step_boot || exit /b 1
exit /b 0

:step_ip
if not exist "%ROOT%\build\pkg" mkdir "%ROOT%\build\pkg"
pushd "%ROOT%\build\pkg"
call "%VIVADO%\vivado.bat" -mode batch -nojournal -log package.log -source "%ROOT%\hw\scripts\package_ips.tcl" > package.out 2>&1
set RC=!errorlevel!
popd
findstr /b /c:"PACKAGED" "%ROOT%\build\pkg\package.out"
if not "!RC!"=="0" ( echo see build\pkg\package.log & exit /b 1 )
exit /b 0

:step_hw
pushd "%ROOT%\build"
echo Vivado build running, log: build\hw_build.log
if exist "%ROOT%\build\hw\SIGNOFF.txt" del "%ROOT%\build\hw\SIGNOFF.txt"
call "%VIVADO%\vivado.bat" -mode batch -nojournal -log hw_build.log -source "%ROOT%\hw\scripts\build_hw.tcl" > hw_build.out 2>&1
set RC=!errorlevel!
popd
if exist "%ROOT%\build\hw\SIGNOFF.txt" type "%ROOT%\build\hw\SIGNOFF.txt"
if not "!RC!"=="0" ( echo. & echo ---- Vivado stopped with an error. Last lines of build\hw_build.out: & powershell -NoProfile -Command "Get-Content -Tail 12 '%ROOT%\build\hw_build.out'" & echo ---- full log: build\hw_build.log & exit /b 1 )
if not exist "%OUT%" mkdir "%OUT%"
copy /y "%ROOT%\build\hw\system.bit"   "%OUT%\" >nul
copy /y "%ROOT%\build\hw\system.xsa"   "%OUT%\" >nul
copy /y "%ROOT%\build\hw\psu_init.tcl" "%OUT%\" >nul
exit /b 0

:step_impl
if not exist "%ROOT%\build\hw\kria_net_spi.xpr" ( echo ERROR: run "build.bat hw" first & exit /b 1 )
pushd "%ROOT%\build"
echo Vivado build of the existing project running ^(close the Vivado GUI first^), log: build\impl_build.log
if exist "%ROOT%\build\hw\SIGNOFF.txt" del "%ROOT%\build\hw\SIGNOFF.txt"
call "%VIVADO%\vivado.bat" -mode batch -nojournal -log impl_build.log -source "%ROOT%\hw\scripts\impl_hw.tcl" > impl_build.out 2>&1
set RC=!errorlevel!
popd
if exist "%ROOT%\build\hw\SIGNOFF.txt" type "%ROOT%\build\hw\SIGNOFF.txt"
if not "!RC!"=="0" ( echo. & echo ---- Vivado stopped with an error. Last lines of build\impl_build.out: & powershell -NoProfile -Command "Get-Content -Tail 12 '%ROOT%\build\impl_build.out'" & echo ---- full log: build\impl_build.log & exit /b 1 )
if not exist "%OUT%" mkdir "%OUT%"
copy /y "%ROOT%\build\hw\system.bit"   "%OUT%\" >nul
copy /y "%ROOT%\build\hw\system.xsa"   "%OUT%\" >nul
copy /y "%ROOT%\build\hw\psu_init.tcl" "%OUT%\" >nul
exit /b 0

:step_sw
call :need_vitis || exit /b 1
if not exist "%ROOT%\build\hw\system.xsa" ( echo ERROR: run "build.bat hw" first & exit /b 1 )
if not exist "%SWB%" mkdir "%SWB%"
if exist "%SWB%\bsp_steps.txt" del "%SWB%\bsp_steps.txt"
rem one xsct process per step (xsct exits after generate_app -compile); each step gets a 2nd try
call :xsct_step pmufw PMUFW || exit /b 1
call :xsct_step fsbl FSBL || exit /b 1
call :xsct_step bsp BSP || exit /b 1
call :xsct_step lscript LSCRIPT || exit /b 1
if not exist "%OUT%" mkdir "%OUT%"
copy /y "%SWB%\pmufw\executable.elf" "%OUT%\pmufw.elf" >nul
copy /y "%SWB%\fsbl\executable.elf" "%OUT%\fsbl.elf" >nul
call :step_app || exit /b 1
exit /b 0

:xsct_step
for /l %%A in (1,1,2) do (
    findstr /x /c:"%2 OK" "%SWB%\bsp_steps.txt" >nul 2>&1 || (
        echo xsct: %1 ^(attempt %%A^)
        call "%VITIS%\bin\xsct.bat" "%ROOT%\sw\scripts\build_bsp.tcl" "%ROOT%\build\hw\system.xsa" "%SWB%" %1 < nul > "%SWB%\bsp_%1.log" 2>&1
    )
)
findstr /x /c:"%2 OK" "%SWB%\bsp_steps.txt" >nul 2>&1 || ( echo ERROR: %1 failed, see build\sw\bsp_%1.log & exit /b 1 )
echo %2 OK
exit /b 0

:step_app
call :need_vitis || exit /b 1
if not exist "%SWB%\bsp\psu_cortexa53_0\lib\libxil.a" ( echo ERROR: run "build.bat sw" first & exit /b 1 )
if not exist "%SWB%\obj" mkdir "%SWB%\obj"
pushd "%ROOT%\sw\app"
"%VITIS%\gnuwin\bin\make.exe" -j8 "XIL=%VITIS:\=/%"
set RC=!errorlevel!
popd
if not "!RC!"=="0" exit /b 1
if not exist "%OUT%" mkdir "%OUT%"
copy /y "%SWB%\app.elf" "%OUT%\" >nul
exit /b 0

:step_boot
call :need_vitis || exit /b 1
for %%F in (fsbl.elf pmufw.elf system.bit app.elf) do if not exist "%OUT%\%%F" ( echo ERROR: build\out\%%F missing, run "build.bat all" & exit /b 1 )
pushd "%OUT%"
call "%VITIS%\bin\bootgen.bat" -arch zynqmp -image "%ROOT%\boot\boot.bif" -w on -o BOOT.BIN > bootgen.log 2>&1
set RC=!errorlevel!
popd
if not "!RC!"=="0" ( type "%OUT%\bootgen.log" & exit /b 1 )
echo build\out\BOOT.BIN written
exit /b 0

:step_run
call :jtag "%OUT%"
exit /b !errorlevel!
:step_run-prebuilt
call :jtag "%ROOT%\prebuilt"
exit /b !errorlevel!
:jtag
call :need_vitis || exit /b 1
call "%VITIS%\bin\xsct.bat" "%ROOT%\tools\jtag_run.tcl" "%~1" < nul > "%ROOT%\build\jtag.log" 2>&1
findstr /c:"RUNNING" /c:"ERROR" "%ROOT%\build\jtag.log"
findstr /c:"RUNNING" "%ROOT%\build\jtag.log" >nul || ( echo JTAG load failed, see build\jtag.log & exit /b 1 )
echo The board now runs the firmware (UART 115200 baud; IP from sw\app\src\app_config.h; Ethernet jack J10C).
exit /b 0

:step_flash
echo The KR260 boots from QSPI through AMD's A/B image selector. The supported way to install a
echo custom BOOT.BIN is the board's built-in Image Recovery tool (nothing is flashed from here):
echo   1. hold the FWUEN button, press and release RESET (or power on), release FWUEN
echo   2. PC Ethernet on jack J10C, static IP 192.168.0.x, browse to http://192.168.0.111
echo   3. upload build\out\BOOT.BIN (or prebuilt\BOOT.BIN) to image A or B, mark it bootable
echo      and select it as the requested boot image, then reset
echo Keep the factory Linux boot firmware in the other slot. See QUICKSTART.md.
exit /b 0

:step_gui
if not exist "%ROOT%\build\hw\kria_net_spi.xpr" ( echo ERROR: run "build.bat hw" first & exit /b 1 )
start "" "%VIVADO%\vivado.bat" "%ROOT%\build\hw\kria_net_spi.xpr"
exit /b 0

:step_sim
if not exist "%ROOT%\build\sim" mkdir "%ROOT%\build\sim"
pushd "%ROOT%\build\sim"
set "SPI=%ROOT%\ip_repo\axis_spi_master\hdl\axis_spi_master.v"
set "DMA=%ROOT%\ip_repo\axi_stripe_dma\hdl\sdma_fifo.v %ROOT%\ip_repo\axi_stripe_dma\hdl\axi_stripe_dma_core.v"
set "M=%ROOT%\hw\sim\sim_models.sv"
set FAIL=0
call "%VIVADO%\xvlog.bat" -sv %SPI% "%M%" "%ROOT%\hw\sim\tb_spi.sv" > xvlog_spi.log 2>&1 || set FAIL=1
call "%VIVADO%\xelab.bat" -debug off -relax -s snap_spi tb_spi > xelab_spi.log 2>&1 || set FAIL=1
call "%VIVADO%\xsim.bat" snap_spi -R > xsim_spi.log 2>&1
findstr /c:"TB_SPI PASS" xsim_spi.log || ( echo tb_spi FAILED, see build\sim\xsim_spi.log & set FAIL=1 )
for %%N in (4 3 8) do (
    echo -generic_top NCH=%%N> xelab_n%%N.opt
    call "%VIVADO%\xvlog.bat" -sv %SPI% %DMA% "%M%" "%ROOT%\hw\sim\tb_system.sv" > xvlog_n%%N.log 2>&1 || set FAIL=1
    call "%VIVADO%\xelab.bat" -debug off -relax -f xelab_n%%N.opt -s snap_n%%N tb_system > xelab_n%%N.log 2>&1 || set FAIL=1
    call "%VIVADO%\xsim.bat" snap_n%%N -R > xsim_n%%N.log 2>&1
    findstr /c:"TB_SYSTEM PASS" xsim_n%%N.log || ( echo tb_system NCH=%%N FAILED & set FAIL=1 )
)
popd
exit /b %FAIL%

:step_simbd
if not exist "%ROOT%\build\hw\kria_net_spi.xpr" ( echo ERROR: run "build.bat hw" first & exit /b 1 )
pushd "%ROOT%\build"
call "%VIVADO%\vivado.bat" -mode batch -nojournal -log sim_bd.log -source "%ROOT%\hw\scripts\sim_bd.tcl" > sim_bd.out 2>&1
popd
set "XS=%ROOT%\build\hw\kria_net_spi.sim\sim_1\behav\xsim"
if not exist "%XS%\compile.bat" ( echo ERROR: simulation scripts not generated, see build\sim_bd.log & exit /b 1 )
set "PATH=%VIVADO%;%PATH%"
rem (the generated scripts end with "exit": run each in its own cmd)
cmd /c "cd /d "%XS%" && call .\compile.bat > compile.out 2>&1"
cmd /c "cd /d "%XS%" && call .\elaborate.bat > elaborate.out 2>&1"
cmd /c "cd /d "%XS%" && call xsim tb_bd_behav -R -log simulate.log > simulate.out 2>&1"
copy /y "%XS%\simulate.log" "%ROOT%\build\hw\reports\sim_bd.log" >nul
findstr /b /c:"ok " /c:"xfer" /c:"FAIL" /c:"TB_BD" "%XS%\simulate.log"
findstr /c:"TB_BD PASS" "%XS%\simulate.log" >nul || ( echo block-design simulation FAILED, see build\hw\reports\sim_bd.log & exit /b 1 )
exit /b 0

:step_fwsim
where bash >nul 2>&1 || ( echo ERROR: the firmware simulation needs Git Bash ^(bash.exe^) on the PATH & exit /b 1 )
bash "%ROOT:\=/%/host/fwsim/run.sh"
exit /b !errorlevel!
