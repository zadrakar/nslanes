# SPDX-License-Identifier: MIT
#
#   make check                      all checks that need no root and no VM, several at once: shellcheck, syntax, the
#                                   options in all their lists, the manual page, the units, the tests in tests/unit,
#                                   tests/menu, tests/completions, tests/watch and tests/ovpn; one alone:
#                                   make check-lint … (see CHECKS)
#   sudo make install               install to /usr/local, create the group nslanes, reload systemd
#   sudo make uninstall             remove the installed files (keeps /etc/nslanes, proxy ports, enablement)
#   make check-installed            exit 1 when an installed file differs from this tree
#   make DESTDIR=… install-files    copy only (packaging)
#   make release-check VERSION=X.Y.Z   is everything ready for the tag vX.Y.Z (README, Releasing)

PREFIX     ?= /usr/local
BINDIR     ?= $(PREFIX)/bin
LIBEXECDIR ?= $(PREFIX)/libexec
DATADIR    ?= $(PREFIX)/share
MANDIR     ?= $(DATADIR)/man
ifeq ($(PREFIX),/usr)
SYSTEMDUNITDIR ?= /usr/lib/systemd/system
SYSUSERSDIR    ?= /usr/lib/sysusers.d
TMPFILESDIR    ?= /usr/lib/tmpfiles.d
else
SYSTEMDUNITDIR ?= /etc/systemd/system
SYSUSERSDIR    ?= /etc/sysusers.d
TMPFILESDIR    ?= /etc/tmpfiles.d
endif
SUDOERSDIR := /etc/sudoers.d
ZSHCOMPDIR  := $(DATADIR)/zsh/site-functions
BASHCOMPDIR := $(DATADIR)/bash-completion/completions

VERSION ?= $(shell git describe --tags --dirty 2>/dev/null | sed 's/^v//' || true)
ifeq ($(strip $(VERSION)),)
VERSION := $(shell h=$$(git rev-parse --short HEAD 2>/dev/null) && echo 0.0.0-g$$h)
endif

HELPER := $(LIBEXECDIR)/nslanes-helper
SHELLCHECK ?= shellcheck
SUBST   = sed -e 's|@VERSION@|$(VERSION)|g' -e 's|@LIBEXECDIR@|$(LIBEXECDIR)|g' -e 's|@HELPER@|$(HELPER)|g'

# put SOURCE FILE MODE – install a file with the substitutions, always as a new file: a running bash script reads
# its file as it goes and must keep the old one (install does the same for the others)
put = $(SUBST) $(1) >$(DESTDIR)$(2).tmp && chmod $(3) $(DESTDIR)$(2).tmp && mv -f $(DESTDIR)$(2).tmp $(DESTDIR)$(2)

# Installed files (without DESTDIR), for uninstall and check-installed
FILES = $(BINDIR)/nslanes $(HELPER) \
	$(SYSTEMDUNITDIR)/nslanes@.service $(SYSTEMDUNITDIR)/nslanes-proxy@.socket \
	$(SYSTEMDUNITDIR)/nslanes-proxy@.service $(SUDOERSDIR)/50-nslanes \
	$(SYSUSERSDIR)/nslanes.conf $(TMPFILESDIR)/nslanes.conf \
	$(MANDIR)/man1/nslanes.1 $(ZSHCOMPDIR)/_nslanes $(BASHCOMPDIR)/nslanes

# The two programs are installed as one file each, put together from their parts in the order of the names
CLIENT_SRC = $(sort $(wildcard src/client/*.sh))
HELPER_SRC = $(sort $(wildcard src/helper/*.sh))
SCRIPTS = completions/nslanes.bash $(wildcard tools/*)
TESTS = $(wildcard tests/vm/*.sh tests/unit/*.sh tests/menu/*.sh tests/completions/*.sh tests/watch/*.sh tests/ovpn/*.sh)

lint_parts = { echo '\#!/bin/bash'; for f in $(1); do echo ". $$f"; done; } | $(SHELLCHECK) -x -a -

# The parts of make check; the longest first, so that it does not run alone at the end
CHECKS = check-monkey check-watch check-menu check-completions check-ovpn check-commands check-tunnels check-tools check-helper check-client check-units check-lint check-lint-client \
	check-lint-helper check-syntax check-options check-man

.PHONY: all version install-files install uninstall check-installed check $(CHECKS) release-check

all:
	@echo "nothing to build: make check, sudo make install, sudo make uninstall, make check-installed"

version:
	@[ -n "$(VERSION)" ] || { echo "no version: run in a git clone or give VERSION=…" >&2; exit 1; }
	@echo "$(VERSION)"

install-files: version
	install -d -m 0755 $(DESTDIR)$(BINDIR) $(DESTDIR)$(LIBEXECDIR) $(DESTDIR)$(SYSTEMDUNITDIR) \
		$(DESTDIR)$(SYSUSERSDIR) $(DESTDIR)$(TMPFILESDIR) $(DESTDIR)$(ZSHCOMPDIR) $(DESTDIR)$(BASHCOMPDIR) \
		$(DESTDIR)$(MANDIR)/man1
	@# an existing sudoers.d keeps its permissions
	[ -d $(DESTDIR)$(SUDOERSDIR) ] || install -d -m 0750 $(DESTDIR)$(SUDOERSDIR)
	install -d -m 0755 $(DESTDIR)/etc/nslanes
	install -d -m 0700 $(DESTDIR)/etc/nslanes/tunnels
	$(call put,$(CLIENT_SRC),$(BINDIR)/nslanes,0755)
	$(call put,$(HELPER_SRC),$(HELPER),0755)
	$(call put,units/nslanes@.service.in,$(SYSTEMDUNITDIR)/nslanes@.service,0644)
	$(call put,units/nslanes-proxy@.service.in,$(SYSTEMDUNITDIR)/nslanes-proxy@.service,0644)
	install -m 0644 units/nslanes-proxy@.socket $(DESTDIR)$(SYSTEMDUNITDIR)/
	install -m 0644 nslanes.sysusers $(DESTDIR)$(SYSUSERSDIR)/nslanes.conf
	install -m 0644 nslanes.tmpfiles $(DESTDIR)$(TMPFILESDIR)/nslanes.conf
	install -m 0644 completions/_nslanes $(DESTDIR)$(ZSHCOMPDIR)/_nslanes
	install -m 0644 completions/nslanes.bash $(DESTDIR)$(BASHCOMPDIR)/nslanes
	VERSION=$(VERSION) tools/mkman >$(DESTDIR)$(MANDIR)/man1/nslanes.1.tmp
	chmod 0644 $(DESTDIR)$(MANDIR)/man1/nslanes.1.tmp
	mv -f $(DESTDIR)$(MANDIR)/man1/nslanes.1.tmp $(DESTDIR)$(MANDIR)/man1/nslanes.1
	@# the sudoers file is checked before it takes effect: a broken one would lock sudo
	$(SUBST) nslanes.sudoers.in >$(DESTDIR)$(SUDOERSDIR)/.50-nslanes.tmp
	chmod 0440 $(DESTDIR)$(SUDOERSDIR)/.50-nslanes.tmp
	visudo -cqf $(DESTDIR)$(SUDOERSDIR)/.50-nslanes.tmp || { rm -f $(DESTDIR)$(SUDOERSDIR)/.50-nslanes.tmp; exit 1; }
	mv -f $(DESTDIR)$(SUDOERSDIR)/.50-nslanes.tmp $(DESTDIR)$(SUDOERSDIR)/50-nslanes
	@# settings: an example the first time, never overwritten
	[ -e $(DESTDIR)/etc/nslanes/nslanes.conf ] || install -m 0644 nslanes.conf.example $(DESTDIR)/etc/nslanes/nslanes.conf

install:
	@if command -v pacman >/dev/null && pacman -Qq nslanes >/dev/null 2>&1; then \
		echo "the package nslanes is installed – remove it first (never both on one machine)" >&2; exit 1; fi
	@[ "$$(id -u)" = 0 ] || { echo "run it as root: sudo make install" >&2; exit 1; }
	@# sudo lets the group run the helper as root: every directory up to it must be root's and writable by root only
	@d=$(LIBEXECDIR); while :; do \
		if [ -e "$$d" ] && { [ "$$(stat -c %u "$$d")" != 0 ] || [ -n "$$(find "$$d" -maxdepth 0 -perm /022)" ]; }; then \
			echo "$$d is not owned by root or is writable by others – the helper cannot live under it" >&2; exit 1; fi; \
		[ "$$d" = / ] && break; d=$$(dirname "$$d"); done
	@command -v visudo >/dev/null || { echo "visudo is missing (package sudo) – the sudoers file cannot be checked" >&2; exit 1; }
	$(MAKE) --no-print-directory install-files
	systemd-sysusers $(SYSUSERSDIR)/nslanes.conf
	systemd-tmpfiles --create $(TMPFILESDIR)/nslanes.conf
	systemctl daemon-reload
	@echo "installed nslanes $(VERSION); users need the group nslanes: usermod -aG nslanes USER, then log in again"

uninstall:
	@[ "$$(id -u)" = 0 ] || { echo "run it as root: sudo make uninstall" >&2; exit 1; }
	@# without the unit files and the helper nobody could take them down properly
	@up=$$(systemctl list-units --plain --no-legend --state=active,activating 'nslanes@*.service' 'nslanes-proxy@*' | cut -d' ' -f1 | xargs); \
		[ -z "$$up" ] || { echo "still running: $$up" >&2; \
		echo "first nslanes --proxy TUNNEL off, nslanes --permanent TUNNEL off and nslanes --stop TUNNEL" >&2; exit 1; }
	rm -f $(FILES)
	systemctl daemon-reload
	@echo "kept: /etc/nslanes (tunnels, settings), proxy ports in /etc/systemd/system/nslanes-proxy@*.socket.d, the group nslanes"

check-installed:
	@tmp=$$(mktemp -d) && trap 'rm -rf "$$tmp"' EXIT && \
	$(MAKE) --no-print-directory -s DESTDIR=$$tmp install-files >/dev/null && rc=0 && \
	for f in $(FILES); do \
		if [ ! -e "$$f" ] && [ -r "$$(dirname "$$f")" ]; then echo "missing: $$f"; rc=1; \
		elif [ ! -r "$$f" ]; then echo "not readable, not checked: $$f" >&2; \
		elif ! cmp -s "$$tmp$$f" "$$f"; then echo "differs: $$f"; rc=1; fi; \
	done; exit $$rc

# the manual page: mandoc's linter, or groff's warnings (groff exits with 0 even after them)
check-man: version
	@tmp=$$(mktemp -d) && trap 'rm -rf "$$tmp"' EXIT && \
	VERSION=$(VERSION) tools/mkman >$$tmp/nslanes.1 && \
	if command -v mandoc >/dev/null; then mandoc -T lint -W warning $$tmp/nslanes.1; \
	else out=$$(groff -man -ww -z $$tmp/nslanes.1 2>&1); [ -z "$$out" ] || { echo "$$out" >&2; exit 1; }; fi && \
	echo "manual page ok"

release-check: version
	@[ -z "$$(git status --porcelain)" ] || { echo "the working tree is not clean" >&2; exit 1; }
	@! git rev-parse -q --verify "refs/tags/v$(VERSION)" >/dev/null || { echo "the tag v$(VERSION) exists already" >&2; exit 1; }
	@tools/changelog-section "$(VERSION)" >/dev/null
	$(MAKE) --no-print-directory check
	@echo "ready: push this commit, run the VM tests and the hardware on it, then tag it v$(VERSION)"

# All of them at once, each one's output in one piece, and the others go on after a failure. With a -j of your own
# (make -j2 check) that one counts.
check:
	@$(MAKE) --no-print-directory -k $(if $(filter -j%,$(MAKEFLAGS)),,-j$(shell nproc)) --output-sync=target $(CHECKS)
	@echo "all checks passed"

check-options:
	@tools/check-options && echo "options ok"

check-lint:
	@$(SHELLCHECK) -x $(SCRIPTS) $(TESTS) && echo "shellcheck ok: scripts and tests"
# the parts share variables: checked together, reported with their own names and lines
check-lint-client:
	@$(call lint_parts,$(CLIENT_SRC)) && echo "shellcheck ok: nslanes"
check-lint-helper:
	@$(call lint_parts,$(HELPER_SRC)) && echo "shellcheck ok: nslanes-helper"

check-syntax:
	@for f in $(SCRIPTS) $(TESTS) $(CLIENT_SRC) $(HELPER_SRC); do bash -n $$f || exit 1; done
	@zsh -n completions/_nslanes
	@echo "syntax ok"

check-client:
	@tests/unit/client.sh
check-helper:
	@tests/unit/helper.sh
check-tunnels:
	@tests/unit/tunnels.sh
check-commands:
	@tests/unit/commands.sh
check-tools:
	@tests/unit/tools.sh
check-menu:
	@tests/menu/render.sh
# random keys against the whole menu in tmux; more of them, or a seed again: tests/menu/monkey.sh STEPS SEED…
check-monkey:
	@tests/menu/monkey.sh
check-completions:
	@tests/completions/tab.sh
check-watch:
	@tests/watch/sim.sh
check-ovpn:
	@tests/ovpn/sanitise.sh

# the units as they are installed, with the helper where they expect it; and the two programs put together
check-units:
	@tmp=$$(mktemp -d) && trap 'rm -rf "$$tmp"' EXIT && \
	$(MAKE) --no-print-directory -s DESTDIR=$$tmp PREFIX=/usr LIBEXECDIR=/usr/lib/nslanes install-files >/dev/null && \
	bash -n $$tmp/usr/bin/nslanes && bash -n $$tmp/usr/lib/nslanes/nslanes-helper && \
	mkdir $$tmp/units && cd $$tmp/units && \
	for u in nslanes@ nslanes-proxy@; do \
		sed "s|/usr/lib/nslanes/|$$tmp/usr/lib/nslanes/|" $$tmp/usr/lib/systemd/system/$$u.service >$$u.service; done && \
	cp $$tmp/usr/lib/systemd/system/nslanes-proxy@.socket . && \
	printf '[Socket]\nListenStream=127.0.0.1:1\n' >>nslanes-proxy@.socket && \
	SYSTEMD_LOG_LEVEL=warning systemd-analyze verify --man=no \
		nslanes@test.service nslanes-proxy@test.service nslanes-proxy@test.socket && echo "units ok"
