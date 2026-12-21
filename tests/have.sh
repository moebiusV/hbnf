# Sourced by the suites that build in more than one backend.  A tool that is not there is said aloud, once, as a SKIP line
# (tests/check.sh records such a suite as `skip`, not as passed), and the OK line names only what ran.
#   have TOOL   status 0 when TOOL is installed, else "SKIP (TOOL missing)"
#   others      the backends besides C that are here: "Rust, Zig, Ada", or what there is of them
_skipped=
have() {
	command -v "$1" > /dev/null 2>&1 && return 0
	case " $_skipped " in *" $1 "*) ;; *) _skipped="$_skipped $1"; echo "SKIP ($1 missing)" ;; esac
	return 1
}
others() {
	_o=
	for _t in rustc:Rust zig:Zig gnatmake:Ada; do
		command -v "${_t%:*}" > /dev/null 2>&1 && _o="$_o${_o:+, }${_t#*:}"
	done
	echo "${_o:-no other backend}"
}
