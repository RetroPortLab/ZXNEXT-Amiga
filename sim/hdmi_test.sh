#!/bin/bash
# Unit test of the 576p HDMI output (next/hdmi_576p.v) with its real clock ratio.
set -e
cd "$(dirname "$0")"
ROOT=..
VR=$(python3 -c "import verilator,os;print(os.path.dirname(verilator.__file__))" 2>/dev/null || true)
VERILATOR=${VERILATOR:-$( [ -n "$VR" ] && echo "$VR/bin/verilator" || echo verilator )}
[ -n "$VR" ] && export VERILATOR_ROOT=$VR
H=$ROOT/next/hdmi
HDMI_TAG=$(echo "$HDMI_DEFS" | tr -dc "A-Za-z_")
$VERILATOR --binary --timing $HDMI_DEFS -DHDMI_MUTE_SHORT -j 8 -O3 --top-module hdmi_tb -Mdir build/obj_hdmi${HDMI_TAG} \
  -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-TIMESCALEMOD -Wno-MULTIDRIVEN \
  hdmi_tb.sv hdmi_dpi.cpp $ROOT/next/hdmi_576p.v $ROOT/next/hdmi_mode.v $H/packet_assembler.sv $H/packet_picker.sv \
  $H/audio_clock_regeneration_packet.sv $H/audio_sample_packet.sv $H/audio_info_frame.sv \
  $H/auxiliary_video_information_info_frame.sv $H/source_product_description_info_frame.sv \
  $H/tmds_channel.sv $H/hdmi_tx.sv $HDMI_EXTRA -CFLAGS "-std=c++20 -fcoroutines" > build/verilator_hdmi.log 2>&1 || { tail -30 build/verilator_hdmi.log; exit 1; }
./build/obj_hdmi${HDMI_TAG}/Vhdmi_tb
