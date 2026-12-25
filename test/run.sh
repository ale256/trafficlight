#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
# The app object is compiled with its main() renamed away, so the test can
# supply its own entry point and link against the real logic.
clang -fobjc-arc -c -Dmain=trafficlight_unused_main -o build/trafficlight_lib.o src/trafficlight.m
clang -fobjc-arc -c -o build/hud.o src/hud.m
clang -fobjc-arc -c -o build/approval.o src/approval.m
clang -fobjc-arc -c -o build/ring.o src/ring.m
clang -fobjc-arc -c -o build/pad.o src/pad.m
clang -fobjc-arc -c -o build/deck.o src/deck.m
clang -fobjc-arc -c -o build/hive.o src/hive.m
clang -fobjc-arc -c -o build/keyboards.o src/keyboards.m
clang -fobjc-arc -c -o build/session.o src/session.m
clang -fobjc-arc -c -o build/strings.o src/strings.m
clang -fobjc-arc -c -o build/title_test.o test/title_test.m
clang -fobjc-arc -framework AppKit -framework Foundation -framework IOKit -framework Carbon \
      -framework UniformTypeIdentifiers \
      -o build/title_test build/trafficlight_lib.o build/hud.o build/approval.o build/ring.o build/pad.o build/deck.o build/hive.o build/keyboards.o build/session.o \
         build/strings.o build/title_test.o
./build/title_test

echo
clang -fobjc-arc -O2 -framework Foundation -framework CoreImage \
      -framework CoreGraphics -lsqlite3 \
      -o build/tl src/tl.m src/serve.m src/session.m src/strings.m
./test/turn_test.sh
echo
exec ./test/serve_test.sh
