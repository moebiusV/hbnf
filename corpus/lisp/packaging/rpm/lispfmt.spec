Name:           lispfmt
Version:        0.1
Release:        1%{?dist}
Summary:        Formatter and linter for Scheme, Racket, Emacs Lisp and Common Lisp
License:        ISC
URL:            https://github.com/moebiusV/hbnf
Source0:        %{url}/releases/download/lispfmt-%{version}/lispfmt-%{version}.tar.gz
BuildRequires:  gcc
BuildRequires:  make

%description
lispfmt formats and lints Scheme, Racket, Emacs Lisp and Common Lisp source
in the manner of sift, with the same indentation tables and options.  It
needs nothing at run time.

%prep
%autosetup

%build
./configure --prefix=%{_prefix} --mandir=%{_mandir} CFLAGS="%{optflags}"
make %{?_smp_mflags} LDFLAGS="%{?__global_ldflags}"

%check
make check

%install
make DESTDIR=%{buildroot} install

%files
%license COPYING
%doc README NEWS
%{_bindir}/lispfmt
%{_mandir}/man1/lispfmt.1*
%{_mandir}/man5/lispfmt.yaml.5*

%changelog
* Thu Dec 10 2026 David Walther <david@clearbrookdistillery.com> - 0.1-1
- Initial package.
