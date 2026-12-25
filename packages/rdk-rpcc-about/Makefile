CROSS_CC ?= aarch64-linux-gnu-gcc
SYSROOT ?=
OUT ?= librpcc_about.so
SRC := src/rdk-rpcc-about.c

LIBDIR := $(SYSROOT)/usr/lib/aarch64-linux-gnu
LIBS := $(LIBDIR)/libgtk-3.so.0 $(LIBDIR)/libgobject-2.0.so.0 $(LIBDIR)/libglib-2.0.so.0

.PHONY: all clean

all: $(OUT)

$(OUT): $(SRC)
	@test -n "$(SYSROOT)" || { echo "SYSROOT is required" >&2; exit 1; }
	@for lib in $(LIBS); do \
		[ -e "$$lib" ] || { echo "missing $$lib" >&2; exit 1; }; \
	done
	$(CROSS_CC) -shared -fPIC -O2 -Wall -Wextra -Werror \
		-Wl,--no-as-needed -Wl,--allow-shlib-undefined \
		-o "$@" "$<" $(LIBS)
	@if readelf -d "$@" | grep -Fq "$(SYSROOT)"; then \
		rm -f "$@"; \
		echo "$@ embeds SYSROOT path in dynamic section" >&2; \
		exit 1; \
	fi

clean:
	rm -f "$(OUT)"
