# Run make install and make dmg with SIGN_IDENTITY set to a local certificate.
.PHONY: setup build test test-integration install dmg release

setup:
	xcodegen generate

build:
	./scripts/build.sh Release

test:
	./scripts/test.sh

test-integration:
	./scripts/test.sh --include-system-trash

install:
	./scripts/install.sh

dmg:
	./scripts/release.sh

release: test
	./scripts/release.sh
