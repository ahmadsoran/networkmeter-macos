.PHONY: build install uninstall probe clean

build:
	./scripts/build.sh

install:
	./install.sh

uninstall:
	./uninstall.sh

probe: build
	./build/NetworkMeter.app/Contents/MacOS/NetworkMeter --probe

clean:
	rm -rf build
