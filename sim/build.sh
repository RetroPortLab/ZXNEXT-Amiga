#!/bin/bash
# Build and run the AmigaNext Verilator simulation.
#   sim/build.sh          build + run (boots firmware, test ROM, floppy read)
#   AGA=1 sim/build.sh    the same for the AGA build (TG68K 68020, AGA, 2 MB chip, fast RAM)
# Needs: verilator (pip install verilator), clang/ld.lld (firmware + test ROM), g++.
set -e
cd "$(dirname "$0")"
ROOT=..
VR=$(python3 -c "import verilator,os;print(os.path.dirname(verilator.__file__))" 2>/dev/null || true)
VERILATOR=${VERILATOR:-$( [ -n "$VR" ] && echo "$VR/bin/verilator" || echo verilator )}
[ -n "$VR" ] && export VERILATOR_ROOT=$VR
make -s -C $ROOT/fw B=build_sim EXTRA=-DSIM   # simulation firmware: short startup screen
mkdir -p build
# test ROM + SD image
clang --target=m68k-unknown-elf -mcpu=68000 -c testrom.S -o build/testrom.o
llvm-objcopy -O binary build/testrom.o build/testrom.bin
python3 -c "d=open('build/testrom.bin','rb').read(); open('build/kick.rom','wb').write(d+bytes(512*1024-len(d)))"
python3 - <<'PY'
import struct
d=bytearray()
for t in range(160):
  for s in range(11):
    b=bytearray(512)
    for i in range(0,512,4): struct.pack_into('>I',b,i,(t<<24)|(s<<16)|i)
    d+=b
open('build/test.adf','wb').write(d)
PY
python3 - <<'PY'
import struct
sec=8192                      # 4 MB: 128 cylinders x 2 heads x 32 sectors
d=bytearray()
for s in range(sec):
    b=bytearray(512)
    for i in range(0,512,4): struct.pack_into('>I',b,i,0xD0000000|(s<<12)|i)
    d+=b
r=bytearray(512); r[0:4]=b'RDSK'
struct.pack_into('>I',r,4,0x40); struct.pack_into('>III',r,64,128,32,2)   # cylinders, sectors, heads
d[0:512]=r
open('build/test.hdf','wb').write(d)
PY
# SIM_CFG: more lines for the config file, e.g. SIM_CFG='cpu=3' (68020 turbo)
printf 'df0=/amiga/test.adf\nhd0=/amiga/test.hdf\nkeymap=FFFFFFFFFF40FFFFFFFFFF\n%s\n' "$SIM_CFG" > build/amiganext.cfg
if [ ! -x build/mkimg ]; then
  mkdir -p build/hostfat
  cp $ROOT/fw/fatfs/{ff.c,ff.h,diskio.h,ffunicode.c,ffconf.h} build/hostfat/
  sed -i 's/^#define FF_USE_MKFS\t\t0/#define FF_USE_MKFS\t\t1/; s/^#define FF_FS_TINY\t\t1/#define FF_FS_TINY\t\t0/' build/hostfat/ffconf.h
  gcc -O1 -Ibuild/hostfat -o build/mkimg mkimg.c build/hostfat/ff.c build/hostfat/ffunicode.c
fi
NEXTF=""; if [ -n "$NEXTCFG" ]; then printf '%s\r\n' "$NEXTCFG" > build/next_config.ini; NEXTF="/machines/next/config.ini=build/next_config.ini"; fi
if [ -n "$NEXTCFG_FILE" ]; then cp "$NEXTCFG_FILE" build/next_config.ini; NEXTF="/machines/next/CONFIG.INI=build/next_config.ini"; fi
./build/mkimg build/sd.img 64 /amiga/kick.rom=build/kick.rom /amiga/test.adf=build/test.adf /amiga/test.hdf=build/test.hdf /amiga/amiganext.cfg=build/amiganext.cfg /amiga/amiganext_aga.cfg=build/amiganext.cfg $NEXTF >/dev/null
cp $ROOT/fw/build_sim/fw.hex build/fw.hex
cp $ROOT/rtl/fx68k/*.mem build/
# Verilator cannot mix blocking/non-blocking writes to fields of unpacked
# structs; packing fx68k's structs changes nothing functionally.
sed 's/^typedef struct {/typedef struct packed {/' $ROOT/rtl/fx68k/fx68k.sv > build/fx68k.sv
CPU="$ROOT/next/cpu68k.v build/fx68k.sv $ROOT/rtl/fx68k/fx68kAlu.sv $ROOT/rtl/fx68k/uaddrPla.sv"
RUNARG=""
if [ -n "$AGA" ]; then
  # A1200 build: TG68K (converted from VHDL with GHDL) instead of fx68k
  if [ ! -f build/tg68k.v ] || [ -n "$(find $ROOT/rtl/tg68k $ROOT/tools/tg68k_verilog.sh -newer build/tg68k.v)" ]; then $ROOT/tools/tg68k_verilog.sh build/tg68k.v; fi
  CPU="$ROOT/next/cpu_tg68k.v build/tg68k.v $ROOT/next/cd32.v $ROOT/next/cache_ram.v $(ls $ROOT/rtl/cd32/*.v)"
  SIMDEFS="$SIMDEFS -DAMIGA_AGA -DTG68K_FIXED_GENERICS"
  RUNARG=aga
fi
OBJ=build/obj${AGA:+_aga}
NEXT="$ROOT/next/amiganext_core.v $ROOT/next/sram_ctrl.v $ROOT/next/linedoubler.v $ROOT/next/audio_filter.v $ROOT/next/drive_click.v \
      $ROOT/next/next_io.v $ROOT/next/host_soc.v $ROOT/next/picorv32.v $ROOT/next/osd.v \
      $ROOT/next/stubs.v $ROOT/next/denise_colortable_ram_mf.v $ROOT/next/host_ide.v \
      $ROOT/next/hdmi/packet_assembler.sv $ROOT/next/hdmi/packet_picker.sv $ROOT/next/hdmi/audio_clock_regeneration_packet.sv \
      $ROOT/next/hdmi/audio_sample_packet.sv $ROOT/next/hdmi/audio_info_frame.sv \
      $ROOT/next/hdmi/auxiliary_video_information_info_frame.sv $ROOT/next/hdmi/source_product_description_info_frame.sv \
      $ROOT/next/hdmi/tmds_channel.sv $ROOT/next/hdmi/hdmi_tx.sv $ROOT/next/pi_bridge.v"
$VERILATOR --cc --exe --build -j 8 -O3 --top-module tb -Mdir $OBJ \
  -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN -Wno-UNOPTFLAT -Wno-TIMESCALEMOD \
  -Wno-INITIALDLY -Wno-CASEINCOMPLETE -Wno-SYMRSVDWORD -Wno-PINMISSING -Wno-IMPLICIT \
  --no-timing --no-assert $SIMDEFS --x-assign unique --x-initial unique \
  -I$ROOT/rtl/minimig -I$ROOT/rtl/fx68k \
  tb.sv $NEXT $CPU $ROOT/next/dpram.v \
  $(ls $ROOT/rtl/minimig/*.v) main.cpp $(realpath $ROOT/pi/piram.c) -CFLAGS "-O2 -DHOSTTEST $PI_CFLAGS" -LDFLAGS -pthread -MAKEFLAGS CFG_CXXFLAGS_PCH_I=-include > build/verilator.log 2>&1 || { tail -30 build/verilator.log; exit 1; }
cd build && ./${OBJ#build/}/Vtb sd.img ${1:-7000} $RUNARG
