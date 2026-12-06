.PHONY: project build install test package run clean

project:
	xcodegen generate

build:
	./scripts/build.sh

install: build

test:
	./scripts/test.sh

package:
	./scripts/package.sh

run:
	FLOWRR_NO_RELAUNCH=1 ./scripts/build.sh
	open /Applications/Flowrr.app

clean:
	rm -rf build .build DerivedData
