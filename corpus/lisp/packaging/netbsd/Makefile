# $NetBSD$

DISTNAME=	lispfmt-0.1
CATEGORIES=	textproc devel
MASTER_SITES=	https://github.com/moebiusV/hbnf/releases/download/lispfmt-0.1/

MAINTAINER=	david@clearbrookdistillery.com
HOMEPAGE=	https://github.com/moebiusV/hbnf
COMMENT=	Formatter and linter for Scheme, Racket, Elisp and Common Lisp
LICENSE=	isc

USE_TOOLS+=		gmake
HAS_CONFIGURE=		yes
CONFIGURE_ARGS+=	--prefix=${PREFIX} --mandir=${PREFIX}/${PKGMANDIR}
CONFIGURE_ARGS+=	CC=${CC:Q}
INSTALL_MAKE_FLAGS+=	DESTDIR=${DESTDIR}
TEST_TARGET=		check

.include "../../mk/bsd.pkg.mk"
