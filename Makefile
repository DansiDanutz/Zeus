.PHONY: build test app install notarize package demo doctor bench clean

build:
	swift build -c release

test:
	swift test --enable-swift-testing --disable-xctest

app:
	./scripts/build-app.sh --no-install

install:
	./scripts/build-app.sh

notarize:
	./scripts/build-app.sh --notarize

package:
	./scripts/package-release.sh

demo:
	swift run zeus demo

doctor:
	swift run zeus doctor

bench:
	swift run zeus bench

clean:
	rm -rf .build build
