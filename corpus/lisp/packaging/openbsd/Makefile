COMMENT =	formatter and linter for Scheme, Racket, Elisp and Common Lisp

V =		0.1
DISTNAME =	lispfmt-${V}
CATEGORIES =	devel textproc

HOMEPAGE =	https://github.com/moebiusV/hbnf
MAINTAINER =	David Walther <david@clearbrookdistillery.com>

# ISC
PERMIT_PACKAGE =	Yes

WANTLIB =		c

SITES =			https://github.com/moebiusV/hbnf/releases/download/lispfmt-${V}/

# make is BSD make here; the Makefile needs GNU make
BUILD_DEPENDS =		devel/gmake
MAKE_PROGRAM =		${LOCALBASE}/bin/gmake
CONFIGURE_STYLE =	simple
CONFIGURE_ARGS =	--prefix=${PREFIX} --mandir=${PREFIX}/man CC="${CC}" CFLAGS="${CFLAGS}"
MAKE_FLAGS =		CC="${CC}" CFLAGS="${CFLAGS}"
FAKE_FLAGS =		DESTDIR=${WRKINST}

# 'make check' in a tarball is a smoke test
do-test:
	cd ${WRKBUILD} && ${MAKE_PROGRAM} check

.include <bsd.port.mk>
