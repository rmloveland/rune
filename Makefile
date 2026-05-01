EXE := rune
MACAPP := dist/Rune.app
MACAPP_INSTALL := /Applications/Rune.app
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

.PHONY: all macapp install-macapp register-macapp register-installed-macapp tidy readme readme-html install man critique podcheck bat winstall test clean diff

all: install

macapp: $(MACAPP)

$(MACAPP): scripts/build-macos-app scripts/Rune.jxa $(EXE).pl
	scripts/build-macos-app "$(MACAPP)"

install-macapp: $(MACAPP)
	rm -rf "$(MACAPP_INSTALL)"
	cp -R "$(MACAPP)" "$(MACAPP_INSTALL)"
	"$(LSREGISTER)" -f "$(MACAPP_INSTALL)"

register-macapp: $(MACAPP)
	"$(LSREGISTER)" -f "$(MACAPP)"

register-installed-macapp:
	"$(LSREGISTER)" -f "$(MACAPP_INSTALL)"

tidy:
	perltidy -b -bext='/' $(EXE).pl && \
	perltidy -b -bext='/' t/*.t

readme:
	podselect $(EXE).pl > README.pod

readme-html: readme
	pod2html README.pod > README.html

install: test man
	mkdir -p $$HOME/bin && \
	cp $(EXE).pl $$HOME/bin/$(EXE) && \
	chmod 755 $$HOME/bin/$(EXE) && \
	mv $(EXE).1 $(HOME)/local/share/man/man1

man: readme
	pod2man README.pod > $(EXE).1

critique:
	perlcritic $(EXE).pl

podcheck:
	podchecker $(EXE).pl

bat:
	pl2bat $(EXE).pl

winstall: bat
	mv $(EXE).pl.bat $(HOME)/bin/ 

test:
	prove -lv t/core.t

clean:
	@rm -f *.tdy *~ *.bak *.patch t/*.bak >/dev/null 2>&1 || true
	@rm -rf "$(MACAPP)" >/dev/null 2>&1 || true

diff:
	GIT_PAGER=less git diff .

# eof
