PORTNAME=	lispfmt
DISTVERSION=	0.1
CATEGORIES=	devel textproc
MASTER_SITES=	https://github.com/moebiusV/hbnf/releases/download/lispfmt-${DISTVERSION}/

MAINTAINER=	david@clearbrookdistillery.com
COMMENT=	Formatter and linter for Scheme, Racket, Elisp and Common Lisp
WWW=		https://github.com/moebiusV/hbnf

LICENSE=	ISCL

USES=		gmake
HAS_CONFIGURE=	yes
CONFIGURE_ARGS=	--prefix=${PREFIX} --mandir=${PREFIX}/share/man
CONFIGURE_ENV=	CC="${CC}" CFLAGS="${CFLAGS}"
MAKE_ARGS=	CC="${CC}" CFLAGS="${CFLAGS}"

PLIST_FILES=	bin/lispfmt \
		share/man/man1/lispfmt.1.gz \
		share/man/man5/lispfmt.yaml.5.gz

do-test:
	cd ${WRKSRC} && ${GMAKE} check

.include <bsd.port.mk>
