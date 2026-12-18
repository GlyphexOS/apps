# GlyphexOS apps: build the native libraries, the packages and the App Store
# catalogue that devices read (index.ini, apps/, icons/).
#
#   make            native libraries (src/<app>/lib/*.so) and build/packages/*.gxa
#   make repo       regenerate the catalogue in this folder (index.ini, apps/, icons/)
#   make check      every native library only needs what the kernel exports
#   make clean
#
# Needs a GlyphexOS checkout next to this one (GLYPHEX=..., built with `make`
# there): its headers, mbedTLS, the kernel's export table and the SDK tools.

GLYPHEX ?= ../GlyphexOS
G       := $(GLYPHEX)
CROSS   ?= arm-none-eabi-
CC      := $(CROSS)gcc
CXX     := $(CROSS)g++
NM      := $(CROSS)nm
STRIP   := $(CROSS)strip
PYTHON  ?= python3
BUILD   := build

ifeq ($(wildcard $(G)/include/glyphex/kernel.h),)
$(error GlyphexOS not found at $(G): clone it next to this repository or pass GLYPHEX=/path)
endif

CPUFLAGS := -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard -mthumb -mno-unaligned-access
INCLUDES := -I$(G)/include -I$(G)/kernel/freertos/include -I$(G)/kernel/freertos/portable/GCC/ARM_CA9 \
            -I$(G)/build/gen -I$(G)/third_party/lua -I$(G)/third_party/stb -I$(G)/userspace/net/port \
            -I$(G)/third_party/lwip/include -I$(G)/third_party/mbedtls/include
NATIVE_CFLAGS  := $(CPUFLAGS) -std=gnu11 -O2 -fPIC -fvisibility=hidden -ffunction-sections -fdata-sections \
                  -fno-common -fno-strict-aliasing -Wall -Wextra -Wno-unused-parameter \
                  -Wno-missing-field-initializers -Wshadow=local $(INCLUDES) -MMD -MP
NATIVE_LDFLAGS := $(CPUFLAGS) -shared -nostdlib -Wl,--gc-sections -Wl,-z,max-page-size=4096 \
                  -Wl,--hash-style=sysv -Wl,-z,noexecstack

APP_CFLAGS := -Isrc/browser/native -Isrc/matrix/native -Isrc/downloads/native -Ithird_party/quickjs -Ithird_party/nanosvg \
              -Ithird_party/olm/include -DMBEDTLS_CONFIG_FILE='<mbedtls_config.h>'
MBEDTLS    := $(patsubst $(G)/%.c,$(BUILD)/native/glyphex/%.o,$(wildcard $(G)/third_party/mbedtls/library/*.c))

# Browser: the web engine + QuickJS + mbedTLS -> src/browser/lib/web.so
QJS_SRC    := $(addprefix third_party/quickjs/, quickjs.c libregexp.c libunicode.c cutils.c dtoa.c)
QJS_CFLAGS := -DGLYPHEX -DNDEBUG -D_GNU_SOURCE -Isrc/browser/native/qjsport -include malloc.h \
              -DCONFIG_VERSION=\"$(shell cat third_party/quickjs/VERSION)\" -Wno-error=incompatible-pointer-types
WEB_OBJS   := $(patsubst %.c,$(BUILD)/native/%.o,$(wildcard src/browser/native/*.c)) $(MBEDTLS) \
              $(patsubst %.c,$(BUILD)/native/%.o,$(QJS_SRC)) $(BUILD)/native/gen/js_prelude.o

# Matrix: the client's native part + libolm (C and C++) + mbedTLS -> src/matrix/lib/matrix.so
OLM_DEFS   := -DOLMLIB_VERSION_MAJOR=3 -DOLMLIB_VERSION_MINOR=2 -DOLMLIB_VERSION_PATCH=16
OLM_INC    := -Ithird_party/olm/include -Ithird_party/olm/lib
OLM_C      := $(wildcard third_party/olm/src/*.c) third_party/olm/lib/crypto-algorithms/aes.c \
              third_party/olm/lib/crypto-algorithms/sha256.c third_party/olm/lib/curve25519-donna/curve25519-donna.c
OLM_CPP    := $(wildcard third_party/olm/src/*.cpp)
MX_OBJS    := $(patsubst %.c,$(BUILD)/native/%.o,$(wildcard src/matrix/native/*.c)) \
              $(patsubst %.c,$(BUILD)/native/%.o,$(OLM_C)) $(patsubst %.cpp,$(BUILD)/native/%.o,$(OLM_CPP)) $(MBEDTLS)

# Downloads: HTTP, BitTorrent, DHT + mbedTLS -> src/downloads/lib/dl.so
DL_OBJS    := $(patsubst %.c,$(BUILD)/native/%.o,$(wildcard src/downloads/native/*.c)) $(MBEDTLS)

# Bible: reading, search and study data (+ the Downloads engine's HTTPS code) -> src/bible/lib/biblecore.so
BIBLE_OBJS := $(patsubst %.c,$(BUILD)/native/%.o,$(wildcard src/bible/native/*.c)) \
              $(BUILD)/native/src/downloads/native/dl_sys.o $(BUILD)/native/src/downloads/native/dl_bencode.o $(MBEDTLS)

# Chess: rules and the computer opponent -> src/chess/lib/chesscore.so
CHESS_OBJS := $(patsubst %.c,$(BUILD)/native/%.o,$(wildcard src/chess/native/*.c))

# Manga Downloads: converting comics for the reader -> src/mangadl/lib/comicconv.so
CONV_OBJS := $(patsubst %.c,$(BUILD)/native/%.o,$(wildcard src/mangadl/native/*.c))

# Reversi, Checkers, Go: rules and the computer opponents
REV_OBJS   := $(patsubst %.c,$(BUILD)/native/%.o,$(wildcard src/reversi/native/*.c))
CHECK_OBJS := $(patsubst %.c,$(BUILD)/native/%.o,$(wildcard src/checkers/native/*.c))
GO_OBJS    := $(patsubst %.c,$(BUILD)/native/%.o,$(wildcard src/go/native/*.c))

# KDE Connect: the protocol + its own mbedTLS (with a TLS server and certificate writing,
# kdec_mbedtls_config.h) -> src/kdeconnect/lib/kdec.so
KDEC_CFLAGS  := -Isrc/kdeconnect/native -DMBEDTLS_CONFIG_FILE='<kdec_mbedtls_config.h>'
KDEC_MBEDTLS := $(patsubst $(G)/%.c,$(BUILD)/native/kdec-mbedtls/%.o,$(wildcard $(G)/third_party/mbedtls/library/*.c))
KDEC_OBJS    := $(BUILD)/native/kdec/kdec.o $(KDEC_MBEDTLS)

LIBS := src/kdeconnect/lib/kdec.so src/browser/lib/web.so src/matrix/lib/matrix.so src/downloads/lib/dl.so src/bible/lib/biblecore.so src/chess/lib/chesscore.so src/mangadl/lib/comicconv.so \
        src/reversi/lib/revcore.so src/checkers/lib/checkcore.so src/go/lib/gocore.so

.PHONY: all repo check clean packages
.DEFAULT_GOAL := all
all: packages

$(BUILD)/native/glyphex/third_party/%.o: $(G)/third_party/%.c
	@mkdir -p $(dir $@)
	$(CC) $(NATIVE_CFLAGS) $(APP_CFLAGS) -w -c $< -o $@

$(BUILD)/native/kdec-mbedtls/third_party/%.o: $(G)/third_party/%.c
	@mkdir -p $(dir $@)
	$(CC) $(NATIVE_CFLAGS) $(KDEC_CFLAGS) -Isrc/browser/native -w -c $< -o $@

$(BUILD)/native/kdec/%.o: src/kdeconnect/native/%.c
	@mkdir -p $(dir $@)
	$(CC) $(NATIVE_CFLAGS) $(KDEC_CFLAGS) -Isrc/browser/native -c $< -o $@

$(BUILD)/native/third_party/quickjs/%.o: third_party/quickjs/%.c
	@mkdir -p $(dir $@)
	$(CC) $(NATIVE_CFLAGS) $(QJS_CFLAGS) -w -c $< -o $@

$(BUILD)/native/third_party/olm/%.o: third_party/olm/%.c
	@mkdir -p $(dir $@)
	$(CC) $(CPUFLAGS) -O2 -fPIC -fvisibility=hidden -ffunction-sections -fdata-sections -std=c99 $(OLM_INC) $(OLM_DEFS) -w -c $< -o $@

$(BUILD)/native/third_party/olm/%.o: third_party/olm/%.cpp
	@mkdir -p $(dir $@)
	$(CXX) $(CPUFLAGS) -O2 -fPIC -fvisibility=hidden -ffunction-sections -fdata-sections -std=c++11 -fno-exceptions -fno-rtti \
	    -fno-threadsafe-statics -fno-asynchronous-unwind-tables -fpermissive $(OLM_INC) $(OLM_DEFS) -w -c $< -o $@

$(BUILD)/native/src/%.o: src/%.c
	@mkdir -p $(dir $@)
	$(CC) $(NATIVE_CFLAGS) $(APP_CFLAGS) -c $< -o $@

$(BUILD)/gen/js_prelude.c: src/browser/native/js_prelude.js tools/js2c.py
	@mkdir -p $(dir $@)
	$(PYTHON) -I tools/js2c.py $< $@ g_js_prelude

$(BUILD)/native/gen/js_prelude.o: $(BUILD)/gen/js_prelude.c
	@mkdir -p $(dir $@)
	$(CC) $(NATIVE_CFLAGS) -c $< -o $@

define native_lib
$(1): $(2)
	@mkdir -p $$(dir $$@) $(BUILD)/lib
	$$(CC) $$(NATIVE_LDFLAGS) -Wl,-soname,$$(notdir $$@) $(2) -o $(BUILD)/lib/$$(notdir $$@).full
	$$(STRIP) --strip-unneeded $(BUILD)/lib/$$(notdir $$@).full -o $$@
	@echo "native library: $$@"
endef
$(eval $(call native_lib,src/browser/lib/web.so,$(WEB_OBJS)))
$(eval $(call native_lib,src/matrix/lib/matrix.so,$(MX_OBJS)))
$(eval $(call native_lib,src/downloads/lib/dl.so,$(DL_OBJS)))
$(eval $(call native_lib,src/bible/lib/biblecore.so,$(BIBLE_OBJS)))
$(eval $(call native_lib,src/chess/lib/chesscore.so,$(CHESS_OBJS)))
$(eval $(call native_lib,src/mangadl/lib/comicconv.so,$(CONV_OBJS)))
$(eval $(call native_lib,src/reversi/lib/revcore.so,$(REV_OBJS)))
$(eval $(call native_lib,src/checkers/lib/checkcore.so,$(CHECK_OBJS)))
$(eval $(call native_lib,src/go/lib/gocore.so,$(GO_OBJS)))
$(eval $(call native_lib,src/kdeconnect/lib/kdec.so,$(KDEC_OBJS)))

check: $(LIBS)
	$(PYTHON) -I $(G)/tools/check-native-syms.py --nm $(NM) --ksyms $(G)/build/gen/ksyms.c $(LIBS)

packages: $(LIBS) check
	@mkdir -p $(BUILD)/packages
	@for d in src/*/; do $(PYTHON) -I $(G)/tools/gxpack.py $$d $(BUILD)/packages/$$(basename $$d).gxa >/dev/null || exit 1; done
	@echo "packages: $$(ls $(BUILD)/packages | wc -l) in $(BUILD)/packages"

# The catalogue devices read: https://raw.githubusercontent.com/GlyphexOS/apps/main/index.ini
repo: $(LIBS) check
	$(PYTHON) -I $(G)/tools/mkappsrepo.py --packages src --out .

clean:
	rm -rf $(BUILD) $(LIBS)

-include $(shell find $(BUILD)/native -name '*.d' 2>/dev/null)
