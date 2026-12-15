#!/bin/bash
# Run the RTL testbenches with Vivado xsim.   hw/sim/run_sim.sh [spi|system|all]
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
XV=${XILINX_ROOT:-/c/Xilinx}/Vivado/2024.2/bin   # Git Bash; build.bat sim does the same from cmd
WORK=$ROOT/build/sim
mkdir -p "$WORK" && cd "$WORK"
SPI_RTL="$ROOT/ip_repo/axis_spi_master/hdl/axis_spi_master.v"
DMA_RTL="$ROOT/ip_repo/axi_stripe_dma/hdl/sdma_fifo.v $ROOT/ip_repo/axi_stripe_dma/hdl/axi_stripe_dma_core.v $ROOT/ip_repo/axi_stripe_dma/hdl/axi_stripe_dma.v"
what=${1:-all}
rc=0
run() {  # name top files... ; extra generics via GEN
    local name=$1 top=$2; shift 2
    echo "=== $name"
    "$XV/xvlog.bat" -sv "$@" > "xvlog_$name.log" 2>&1 || { cat "xvlog_$name.log"; return 1; }
    echo "$GEN" > "xelab_$name.opt"      # cmd.exe would split NAME=VALUE on the command line
    "$XV/xelab.bat" -debug off -relax -f "xelab_$name.opt" -s "snap_$name" "$top" > "xelab_$name.log" 2>&1 || { cat "xelab_$name.log"; return 1; }
    "$XV/xsim.bat" "snap_$name" -R > "xsim_$name.log" 2>&1 || true
    grep -E "^(ok|FAIL)|PASS|FAIL|ERROR|Fatal" "xsim_$name.log" | grep -v "^ok" | head -50
    grep -c "^ok" "xsim_$name.log" | sed 's/^/  cases ok: /'
    grep -q "PASS" "xsim_$name.log"
}
if [ "$what" = spi ] || [ "$what" = all ]; then
    GEN="" run spi tb_spi $SPI_RTL "$HERE/sim_models.sv" "$HERE/tb_spi.sv" || rc=1
fi
if [ "$what" = system ] || [ "$what" = all ]; then
    for n in 4 3 8; do
        GEN="-generic_top NCH=$n" run system_n$n tb_system $SPI_RTL $DMA_RTL "$HERE/sim_models.sv" "$HERE/tb_system.sv" || rc=1
    done
fi
exit $rc
