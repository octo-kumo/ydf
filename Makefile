YCC ?= ../compiler/ynew
PREFIX ?= $(HOME)/.local

.PHONY: all test install
all:
	$(YCC) build --no-raw

test: all
	$(YCC) run --no-raw --gc=auto tests.y
	build/ydf --help >/dev/null
	build/ydf --mounts --ascii --no-color >/dev/null
	@build/ydf --invalid >/dev/null 2>&1; test $$? -eq 2

install: all
	install -Dm755 build/ydf "$(DESTDIR)$(PREFIX)/bin/ydf"
