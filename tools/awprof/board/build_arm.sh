#!/bin/bash
# Cross-compile the headless Flycast core and awrun for the DE10-Nano (Cortex-A9, hard float)
# and assemble the package to copy to the board. Run in WSL.
# usage: build_arm.sh <package_dir>
# env: AWPROF_HOME (default ~/awprof: patched flycast checkout), TC (toolchain prefix),
#      CMAKE (default: cmake on PATH)
set -e
PKG=${1:?usage: build_arm.sh <package_dir>}
HERE=$(cd "$(dirname "$0")" && pwd)
AWPROF_HOME=${AWPROF_HOME:-$HOME/awprof}
TCROOT=${TCROOT:-$HOME/tools/armgcc/gcc-arm-10.3-2021.07-x86_64-arm-none-linux-gnueabihf}
TC=$TCROOT/bin/arm-none-linux-gnueabihf
CMAKE=${CMAKE:-cmake}
# -marm: this toolchain defaults to Thumb, and Flycast's ARM32 recompilers branch to C functions with ARM-state bl.
FLAGS="-marm -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard"

cd "$AWPROF_HOME"
cat > arm-toolchain.cmake <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR arm)
set(CMAKE_C_COMPILER $TC-gcc)
set(CMAKE_CXX_COMPILER $TC-g++)
set(CMAKE_C_FLAGS_INIT "$FLAGS")
set(CMAKE_CXX_FLAGS_INIT "$FLAGS")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "-static-libstdc++ -static-libgcc")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
EOF
"$CMAKE" -S flycast -B build_arm -DCMAKE_TOOLCHAIN_FILE="$PWD/arm-toolchain.cmake" -DLIBRETRO=ON -DAWPROF=ON \
	-DCMAKE_BUILD_TYPE=Release -DUSE_OPENGL=OFF -DUSE_VULKAN=OFF -DUSE_HOST_LIBZIP=OFF -DUSE_LUA=OFF \
	-DUSE_BREAKPAD=OFF -DUSE_OPENMP=OFF
make -C build_arm -j"$(nproc)"

mkdir -p "$PKG/lib" "$PKG/roms"
$TC-gcc -O2 $FLAGS -o "$PKG/awrun" "$HERE/../frontend/awrun.c" -I flycast/core/deps/libretro-common/include -ldl -lm
cp build_arm/flycast_libretro.so "$PKG/"
$TC-strip "$PKG/awrun" "$PKG/flycast_libretro.so"
# The toolchain's C library (the core needs glibc 2.33; the board's may be older). Real files, not
# symlinks: the board's SD card is exFAT.
for l in ld-linux-armhf.so.3 libc.so.6 libm.so.6 libdl.so.2 libpthread.so.0 librt.so.1; do
	cp -L "$TCROOT/arm-none-linux-gnueabihf/libc/lib/$l" "$PKG/lib/"
done
cp "$HERE/run_board.sh" "$PKG/"
echo "package ready in $PKG"
