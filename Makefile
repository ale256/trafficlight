# Thin wrapper around install.sh and test/run.sh — both work on their own.
.PHONY: all build install uninstall test clean

all: build

build:
	@mkdir -p build
	clang -fobjc-arc -O2 -framework Foundation -framework CoreImage \
	      -framework CoreGraphics -lsqlite3 \
	      -o build/tl src/tl.m src/serve.m src/session.m src/strings.m
	clang -fobjc-arc -O2 -framework AppKit -framework Foundation -framework IOKit -framework Carbon \
	      -framework UniformTypeIdentifiers \
	      -o build/trafficlight src/trafficlight.m src/hud.m src/approval.m src/ring.m src/pad.m src/deck.m src/hive.m src/keyboards.m src/session.m src/strings.m

install:
	./install.sh

uninstall:
	./install.sh --uninstall

test:
	./test/run.sh

clean:
	rm -rf build
