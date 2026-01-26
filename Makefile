EXE := rvi

tidy:
	perltidy -pro=.perltidyrc -b *.pl lib/*.pm t/*.t

readme:
	podselect $(EXE).pl > README.pod

readme-html: readme
	pod2html README.pod > README.html

install:
	mkdir -p $$HOME/bin && \
	cp $(EXE).pl $$HOME/bin/$(EXE) && \
	chmod 755 $$HOME/bin/$(EXE) 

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

# eof
