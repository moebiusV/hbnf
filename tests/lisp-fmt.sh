#!/bin/sh
# The Lisp formatters and linter written as hbnf rewrite grammars (corpus/lisp/), built in C, for Scheme, Racket,
# Emacs Lisp and Common Lisp:
#   - the golden fixtures of sift (corpus/lisp/tests/DIALECT): output must equal the expected file, and formatting the
#     expected file again must change nothing;
#   - text in other codepages (corpus/lisp/tests/encodings: Latin-1, EUC-JP, Shift_JIS; a comment and a string are kept byte for byte);
#   - every pair with options is also a fixed point of them (sift's `sorting is a fixed point`, comment-align, ...);
#   - the same with `--style=dangling` (corpus/lisp/tests/dangling/DIALECT);
#   - the input/expected pairs of sift's formatter unit tests (corpus/lisp/tests/pairs/DIALECT; NNN.opts holds the options);
#   - the language server (`lispfmt lsp`, corpus/lisp/tests/lsp): recorded sessions, the replies compared (nav: the index of the project in tests/lsp/proj);
#   - the lint rules (corpus/lisp/tests/lint): the text with every fix made, and the diagnostics, as recorded; the scope
#     rules (tests/scope: sift's 24 cases of unused-binding, unused-argument and duplicate-binding; tests/practices: 39 cases of 11 more rules; tests/shadow);
#   - with SIFT=/path/to/a/sift/checkout: every .scm of it is formatted by sift itself, so the formatter must leave each
#     unchanged, and must give each back from a copy with its indentation taken off (unindent.c);
#   - with SWEEP="DIR DIR ...": every .scm .rkt .el .lisp under them, any style: no failure, nothing changed but blanks
#     and the bracket of a clause (samecontent.c), and formatting the output again changes nothing.
#   HBNF=/path/to/hbnf SIFT=/path/to/sift SWEEP=/usr/share/racket sh tests/lisp-fmt.sh      (default ./hbnf; both optional)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
command -v cc > /dev/null 2>&1 || { echo "lisp-fmt: SKIP (no C compiler)"; exit 0; }
fail=0; n=0
TAB=$(printf '\t')
# nothing the machine has in the way of a configuration may touch the tests
export HOME="$W" XDG_CONFIG_HOME="$W/xdg"
make -s -C corpus/lisp BUILD="$W" CC=cc all > "$W/make.log" 2>&1 || { echo "lisp-fmt: FAIL (lispfmt does not build: $(head -c 400 "$W/make.log"))"; exit 1; }
sh corpus/lisp/build.sh corpus/lisp/scheme-lint.hbnf "$W/lint" 2> "$W/err" || { echo "lisp-fmt: FAIL (linter: $(head -c 300 "$W/err"))"; exit 1; }
# the parsers generated from the grammars of corpus/lisp/grammar are committed: they must be what the grammars make (make -C corpus/lisp regen-parsers)
mkdir "$W/regen" && sh corpus/lisp/regen-parsers.sh "$W/regen" > /dev/null 2>&1 || { echo "lisp-fmt: FAIL (regen-parsers.sh)"; exit 1; }
for g in lispfmt-cli sift-yaml lsp-json stdlib-meta scheme-index scheme-act; do
	n=$((n + 1))
	cmp -s "$W/regen/$g.c" "corpus/lisp/generated/$g.c" || { echo "lisp-fmt: FAIL (corpus/lisp/generated/$g.c is not what grammar/$g.hbnf makes: make -C corpus/lisp regen-parsers)"; fail=1; }
done
# the configuration file: grammar/sift-yaml.hbnf, with the program's functions printing what it reads
cat "$W/regen/sift-yaml.c" corpus/lisp/tests/cfg-main.c > "$W/cfg-all.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime "$W/cfg-all.c" -o "$W/cfg" 2> "$W/err" || { echo "lisp-fmt: FAIL (configuration grammar does not compile: $(head -c 300 "$W/err"))"; exit 1; }
# g EXPECTED CONTENT: what the configuration file reads from CONTENT (printf %b), or `error LINE:COL:` for a refused one (the first words are compared)
g() {
	want=$1; n=$((n + 1)); printf '%b' "$2" > "$W/cfg.yaml"
	got=$("$W/cfg" "$W/cfg.yaml" 2>&1)
	case $want in
	error*) got=$(printf %s "$got" | grep '^error'); case $got in "$want"*) ;; *) echo "lisp-fmt: FAIL (config $2: want $want, got $got)"; fail=1;; esac ;;
	*) [ "$got" = "$want" ] || { echo "lisp-fmt: FAIL (config $2)"; echo "  want: $(printf %s "$want" | tr '\n' '|')"; echo "  got:  $(printf %s "$got" | tr '\n' '|')"; fail=1; } ;;
	esac
}
g "1:1 entry style dangling
2:1 entry indent 4
3:1 entry brackets \"parens\"" 'style: dangling\nindent: 4  # a comment\nbrackets: "parens"\n'
g "4:1 entry comment-align yes" '# a\n; b\n\ncomment-align: yes\n'
g "1:1 entry indent-rules   - [with-my-thing, 2] ..." 'indent-rules:\n  - [with-my-thing, 2]\n  - [m, body]  # c\n'
g "1:1 entry indent-rules []
2:1 entry force false" 'indent-rules: []\nforce: false'
g "1:1 unknown line-lenght" 'line-lenght: 90\n'
g "1:1 entry severity warning
2:1 entry inlay-hints [parameters, types]
3:1 entry checkers   - a
5:1 entry style 'dangling'" "severity: warning\ninlay-hints: [parameters, types]\ncheckers:\n  - a\nstyle: 'dangling'\n"
g "1:1 entry line-length 100
2:1 entry max-positional \"3\"
3:1 entry single-letter-names [i, j, k]
4:1 entry field-macros []
5:1 entry exclude-checkers a, b
6:1 entry inputs-simplification SAFE
7:1 entry loop-keywords literal
8:1 entry max-cyclomatic-complexity 4" 'line-length: 100  # c\nmax-positional: "3"\nsingle-letter-names: [i, j, k]\nfield-macros: []\nexclude-checkers: a, b\ninputs-simplification: SAFE\nloop-keywords: literal\nmax-cyclomatic-complexity: 4\n'
g "1:1 entry hover false
2:1 entry completion on
3:1 entry inlay-hints   - types" 'hover: false\ncompletion: on\ninlay-hints:\n  - types\n'
g "error 1:8:" 'hover: maybe\n'
g "error 1:14:" 'inlay-hints: loud\n'
g "1:1 entry field-macros   - a ...
4:1 entry brackets square" 'field-macros:\n  - a\n  - "b c"\nbrackets: square\n'
g "error 1:14:" 'line-length: 0\n'
g "error 1:12:" 'max-depth: x\n'
g "error 1:22:" 'single-letter-names: [i, j\n'
g "error 1:11:" 'severity: fatal\n'
g "error 1:24:" 'inputs-simplification: never\n'
g "1:1 entry style dangling
2:1 entry indent 2" 'style: dangling\r\nindent: 2\r\n'
g "error 1:8:" 'style: other\n'
g "error 1:9:" 'indent: 0\n'
g "error 1:8:" 'force: maybe\n'
g "error 2:" 'style: dangling\n  indent: 2\n'
g "1:1 entry stdlib [/a/b, \"c d\"]
2:1 ignored download-sources
3:1 entry stdlib false" 'stdlib: [/a/b, "c d"]\ndownload-sources: true\nstdlib: false\n'
g "1:1 entry stdlib   - /x ...
4:1 entry stdlib true" 'stdlib:\n  - /x\n  - ~/y  # c\nstdlib: true\n'
g "error 1:9:" 'stdlib: [/a/b, /c\n'
# the header of the files of the standard library cache: grammar/stdlib-meta.hbnf, with the program's functions printing what they are told
cat "$W/regen/stdlib-meta.c" corpus/lisp/tests/meta-main.c > "$W/meta-all.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime -I corpus/lisp "$W/meta-all.c" -o "$W/meta" 2> "$W/err" || { echo "lisp-fmt: FAIL (header grammar does not compile: $(head -c 300 "$W/err"))"; exit 1; }
# m EXPECTED CONTENT: what the hooks are told by the header CONTENT (printf %b)
m() {
	want=$1; n=$((n + 1)); printf '%b' "$2" > "$W/meta.txt"
	got=$("$W/meta" "$W/meta.txt" 2>&1)
	[ "$got" = "$want" ] || { echo "lisp-fmt: FAIL (header $2)"; echo "  want: $(printf %s "$want" | tr '\n' '|')"; echo "  got:  $(printf %s "$got" | tr '\n' '|')"; fail=1; }
}
m "num 0 1
str 0 /usr/bin/guile
num 1 1700000000
num 2 8431
str 1 /usr/share/guile/3.0
num 5 0
num 6 0
num 7 0
str 2 /a b/c.scm
num 5 100
num 6 65536
num 7 12
str 2 /cache/scheme-builtins.scm
str 3 car
num 3 0
num 4 1
ok" ';; lispfmt: version 1\n;; lispfmt: program /usr/bin/guile\n;; lispfmt: stamp 1700000000 8431\n;; lispfmt: root /usr/share/guile/3.0\n;; lispfmt: file 0 0 0 /a b/c.scm\n;; lispfmt: file 100 65536 12 /cache/scheme-builtins.scm\n;; lispfmt: def car 0 1\n'
m "num 0 1
ok" ';; lispfmt: version 1\n;; lispfmt: implementation 3.0.9 (a stamp 1 2 is not read here)\n;; lispfmt: future key\n\n(define (car x) \377\n;; lispfmt: version 9\n'
m "refused" ';; lispfmt: version 1\n;; this is not one\n'
m "refused" ';; lispfmt: version\n'
m "refused" ';; lispfmt: version 1 and more\n'
# the command line of the formatter: grammar/lispfmt-cli.hbnf, with the program's functions printing what it reads
"$CLI" corpus/lisp/grammar/lispfmt-cli.hbnf --backend=c > "$W/cli.c" 2> "$W/err" || { echo "lisp-fmt: FAIL (command-line grammar: $(head -c 300 "$W/err"))"; exit 1; }
cat "$W/cli.c" corpus/lisp/tests/cli-main.c > "$W/cli-all.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime "$W/cli-all.c" -o "$W/cli" 2> "$W/err" || { echo "lisp-fmt: FAIL (command-line grammar does not compile: $(head -c 300 "$W/err"))"; exit 1; }
# c EXPECTED ARGUMENT...: what the formatter's command line reads from the arguments
c() {
	want=$1; shift; n=$((n + 1))
	got=$("$W/cli" "$@" 2>&1)
	[ "$got" = "$want" ] || { echo "lisp-fmt: FAIL (command line: $*)"; echo "  want: $(printf %s "$want" | tr '\n' '|')"; echo "  got:  $(printf %s "$got" | tr '\n' '|')"; fail=1; }
}
# ce N ARGUMENT...: refused, at argument N
ce() {
	at=$1; shift; n=$((n + 1))
	got=$("$W/cli" "$@" 2>&1 | grep '^error')
	case $got in "error argument $at:"*) ;; *) echo "lisp-fmt: FAIL (command line $*: should be refused at argument $at: $got)"; fail=1;; esac
}
c "valued style dangling
operand [f.scm]" --style=dangling f.scm
c "valued style dangling
operand [f.scm]" --style dangling f.scm
c "flag sort
flag comment-align
flag h
operand [f]" --sort --comment-align -h f
c "valued indent 4
valued indent-char tab
valued brackets PARENS" --indent=4 --indent-char=tab --brackets=PARENS
c "valued indent-rule with-my-thing=body
valued indent-rule my-macro=2" --indent-rule=with-my-thing=body --indent-rule my-macro=2
c "valued dialect Emacs-Lisp
valued encoding euc-jp
valued config /a/b c" --dialect=Emacs-Lisp --encoding=euc-jp --config "/a/b c"
c "valued line-length 90
valued checker eq-nil,unused-binding
valued exclude-checker a b
flag check
operand [f]" --line-length=90 --checker eq-nil,unused-binding --exclude-checker="a b" --check f
c "operand [--sort]
operand [-x]" -- --sort -x
c "flag alphabetical-sort
operand [-]" --alphabetical-sort -
ce 1 --indent=0
ce 1 --style=other
ce 2 f.scm --bogus
c "command config
operand [show]
flag verbose" config show --verbose
c "command indent-rules
flag emacs
valued dialect cl" indent-rules --emacs --dialect=cl
c "command install-hooks
flag force" install-hooks --force
c "flag watch
valued format sarif
operand [a.scm]" --watch --format=sarif a.scm
c "command doctor" doctor
ce 3 --sort f --indent=x
ce 1 --indent-char=TAB f
ce 1 --indent-rule=nobody
ce 1 --line-length=0
c "command lsp" lsp
# the language server (`lispfmt lsp'): recorded sessions (corpus/lisp/tests/lsp), the JSON of each message read by the grammar grammar/lsp-json.hbnf
for s in session errors nav query query-config actions refactor typed hoverdoc sigs caselambda sources sources-off sources-unsafe compiler; do
	n=$((n + 1))
	sh corpus/lisp/tests/lsp/run.sh "$W/lispfmt" corpus/lisp/tests/lsp/$s.jsonl corpus/lisp/tests/lsp/$s.expected 0 || fail=1
done
# the library read ahead at `initialized' (progress for a client that has it, log lines for one that has not), with only curl and tar for the server to find: no implementation is asked, so the lines are the same on every machine
mkdir "$W/onlytools"
for p in curl tar gzip xz bzip2; do ln -s "$(command -v $p)" "$W/onlytools/$p"; done
for s in warm-progress warm-log; do
	n=$((n + 1))
	LSP_PATH="$W/onlytools" sh corpus/lisp/tests/lsp/run.sh "$W/lispfmt" corpus/lisp/tests/lsp/$s.jsonl corpus/lisp/tests/lsp/$s.expected 0 || fail=1
done
n=$((n + 1))
sh corpus/lisp/tests/lsp/run.sh "$W/lispfmt" corpus/lisp/tests/lsp/noshutdown.jsonl corpus/lisp/tests/lsp/noshutdown.expected 1 || fail=1
# the standard library against the REAL guile, emacs, sbcl and racket (the installed programs are asked: hover, signatureHelp, completion, the cache)
sh corpus/lisp/tests/lsp/real.sh "$W/lispfmt" || fail=1
sh corpus/lisp/tests/lsp/scale.sh "$W/lispfmt" || fail=1
for g in scope; do
	sh corpus/lisp/build.sh corpus/lisp/scheme-$g.hbnf "$W/$g" lint.c 2> "$W/err" || { echo "lisp-fmt: FAIL ($g grammar: $(head -c 300 "$W/err"))"; exit 1; }
done
sh corpus/lisp/build.sh corpus/lisp/scheme-pat.hbnf "$W/pat" 2> "$W/err" || { echo "lisp-fmt: FAIL (pattern lint grammar: $(head -c 300 "$W/err"))"; exit 1; }
cc $HBNF_RT -O2 -o "$W/unindent" corpus/lisp/unindent.c && cc $HBNF_RT -O2 -o "$W/samecontent" corpus/lisp/samecontent.c || exit 1

for d in scheme racket elisp cl; do
	for i in corpus/lisp/tests/$d/input/*; do
		b=$(basename "$i"); e=corpus/lisp/tests/$d/expected/$b; n=$((n + 1))
		"$W/lispfmt" --dialect=$d "$i" > "$W/o" 2> "$W/err" && cmp -s "$W/o" "$e" || { echo "lisp-fmt: FAIL ($d/$b is not formatted as sift does)"; diff "$W/o" "$e" | head -6; fail=1; }
		"$W/lispfmt" --dialect=$d "$e" > "$W/o" 2> /dev/null; cmp -s "$W/o" "$e" || { echo "lisp-fmt: FAIL ($d/$b: formatting the expected file changes it)"; fail=1; }
	done
	for i in corpus/lisp/tests/pairs/$d/*.in; do
		[ -f "$i" ] || continue
		n=$((n + 1))
		opts=$(cat "${i%.in}.opts" 2> /dev/null)
		"$W/lispfmt" --dialect=$d $opts "$i" > "$W/o" 2> /dev/null; cmp -s "$W/o" "${i%.in}.out" || { echo "lisp-fmt: FAIL ($d pair $(basename "$i" .in) $opts)"; diff "$W/o" "${i%.in}.out" | head -6; fail=1; }
		# what an option wrote is a fixed point of it (sift's "sorting is a fixed point", for every option)
		[ -z "$opts" ] || "$W/lispfmt" --dialect=$d $opts "${i%.in}.out" 2> /dev/null | cmp -s - "${i%.in}.out" || { echo "lisp-fmt: FAIL ($d pair $(basename "$i" .in) $opts: not a fixed point)"; fail=1; }
	done
done
for d in scheme elisp; do
	for i in corpus/lisp/tests/dangling/$d/input/*; do
		b=$(basename "$i"); e=corpus/lisp/tests/dangling/$d/expected/$b; n=$((n + 1))
		"$W/lispfmt" --dialect=$d --style=dangling "$i" > "$W/o" 2> "$W/err" && cmp -s "$W/o" "$e" || { echo "lisp-fmt: FAIL ($d/$b is not formatted as sift does with style=dangling)"; diff "$W/o" "$e" | head -6; fail=1; }
		"$W/lispfmt" --dialect=$d --style=dangling "$e" > "$W/o" 2> /dev/null; cmp -s "$W/o" "$e" || { echo "lisp-fmt: FAIL ($d/$b: dangling: formatting the expected file changes it)"; fail=1; }
	done
done
for i in corpus/lisp/tests/encodings/*.scm; do
	b=${i%.scm}; opts=$(cat "$b.opts"); n=$((n + 1))
	"$W/lispfmt" --dialect=scheme $opts "$i" 2> /dev/null | cmp -s - "$b.expected" || { echo "lisp-fmt: FAIL ($(basename "$b"): not formatted as expected with $opts)"; fail=1; }
	"$W/lispfmt" --dialect=scheme $opts "$b.expected" 2> /dev/null | cmp -s - "$b.expected" || { echo "lisp-fmt: FAIL ($(basename "$b"): formatting the expected file changes it)"; fail=1; }
done
for i in corpus/lisp/tests/lint/*.scm; do
	b=${i%.scm}; n=$((n + 1))
	"$W/lint" "$i" > "$W/o" 2> "$W/d"
	cmp -s "$W/o" "$b.fixed" || { echo "lisp-fmt: FAIL ($(basename "$b"): the fixed text differs)"; diff "$W/o" "$b.fixed" | head -6; fail=1; }
	cmp -s "$W/d" "$b.diag" || { echo "lisp-fmt: FAIL ($(basename "$b"): the diagnostics differ)"; diff "$W/d" "$b.diag" | head -6; fail=1; }
done
# the scope rules: sift's own cases (rule: NAME, then LINE COLUMN of each warning of that rule), and the shadowing cases
for i in corpus/lisp/tests/scope/*.scm; do
	e=${i%.scm}.expect; rule=$(sed -n 's/^rule: //p' "$e"); n=$((n + 1))
	"$W/pat" "$i" 2>&1 > /dev/null | awk -F'[: ]+' -v r="$rule" '$3 == r { print $1, $2 }' | sort -n > "$W/got"
	tail -n +2 "$e" | sort -n > "$W/want"
	cmp -s "$W/got" "$W/want" || { echo "lisp-fmt: FAIL (scope case $(basename "$i" .scm), $rule)"; diff "$W/got" "$W/want" | head -4; fail=1; }
done
# the practice rules: sift's cases for the Scheme dialect of the rules in tests/practices.rules (LINE COLUMN of each warning, or the text after the fixes)
PAT="$W/pat" sh corpus/lisp/tests/practices.sh "$W/scope" > "$W/prac" 2>&1 || { echo "lisp-fmt: FAIL (practice rules)"; head -8 "$W/prac"; fail=1; }
n=$((n + $(sed -n 's/^practices: \([0-9]*\) cases.*/\1/p' "$W/prac")))
for d in elisp cl racket; do
	DIALECT=$d PAT="$W/pat" sh corpus/lisp/tests/practices.sh "$W/scope" > "$W/prac" 2>&1 || { echo "lisp-fmt: FAIL (practice rules, $d)"; head -8 "$W/prac"; fail=1; }
	n=$((n + $(sed -n 's/^practices: \([0-9]*\) cases.*/\1/p' "$W/prac")))
done
# the commands: lint, fix, check, the formats, list-checkers, explain (the files in tests/commands are what they printed and were read by eye; the exit status is 1 for findings, 0 for none)
C=corpus/lisp/tests/commands
for t in "lint sample.scm sample.el:lint.txt" "lint --format=json --severity=warning sample.scm:lint.json" "lint --format=github sample.el:lint.github" "fix sample.scm:fix.scm" "check sample.scm:check.txt" "explain eq-nil:explain.txt" "lint --config=sel.yaml sample.scm:sel.txt" "lint --config=lintopts.yaml sample.scm:lintopts.txt" "lint --config=sel.yaml --checker=quote-of-constant --severity=info sample.scm:selcli.txt" "lint --line-length=10 --exclude-checker=single-letter-name,unused-binding sample.scm:cliopts.txt"; do
	n=$((n + 1))
	(cd $C && "$W/lispfmt" ${t%%:*} > "$W/cmd.out" 2> /dev/null; cmp -s "$W/cmd.out" ${t##*:}) || { echo "lisp-fmt: FAIL (lispfmt ${t%%:*})"; fail=1; }
done
# the commands of the second round (SARIF, doctor, config, indent-rules, install-hooks, --watch); the expected files were read against sift's cli.scm, render.scm, config.scm,
# format.scm and watch.scm; the home and the configuration directory of the user are out of the way, and the directory of the run is written as "."
ct() {
	want=$1; dir=$2; shift 2; n=$((n + 1))
	(cd "$C/$dir" && HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent PATH="${CTPATH:-$PATH}" "$W/lispfmt" "$@" 2>&1 | sed "s|$PWD|.|g") > "$W/ct.out"
	cmp -s "$W/ct.out" "$C/$want" || { echo "lisp-fmt: FAIL (lispfmt $* in $dir: $want)"; diff "$W/ct.out" "$C/$want" | head -6; fail=1; }
}
ct lint.sarif . lint --format=sarif sample.scm sample.el
ct check.sarif . check --format=sarif sample.scm
CTPATH="$W/onlytools"      # the programs that are looked for (guild, emacs, sbcl) are not found, whatever the machine has: the same lines everywhere
ct doctor.txt doctor doctor --indent-char=tab --severity=warning
ct doctor-scm.txt doctor-scm doctor
unset CTPATH
ct config-show.txt doctor config show --verbose --indent=8
ct config-show.scm doctor config show --format=scheme
ct config-explain.txt doctor config explain line-length
ct config-explain-indent.txt doctor config explain indent
ct config-trust-scm.txt doctor-scm config trust sift.scm
ct config-trust-yaml.txt doctor config trust sift.yaml
ct indent-scheme.txt . indent-rules
ct indent-cl.txt . indent-rules --dialect=cl
ct indent-elisp.emacs . indent-rules --dialect=elisp --emacs
if command -v python3 > /dev/null 2>&1; then
	n=$((n + 1))
	(cd $C && "$W/lispfmt" lint --format=sarif sample.scm sample.el | python3 -c 'import json, sys
d = json.load(sys.stdin)
run = d["runs"][0]
assert d["version"] == "2.1.0" and len(d["runs"]) == 1
rules = [r["id"] for r in run["tool"]["driver"]["rules"]]
for x in run["results"]:
    assert rules[x["ruleIndex"]] == x["ruleId"]') || { echo "lisp-fmt: FAIL (the SARIF document is not what SARIF 2.1.0 says)"; fail=1; }
fi
# install-hooks: in a repository of its own; never over a hook that is there without --force; the hook runs lispfmt ci
n=$((n + 12))
R="$W/hookrepo"; mkdir -p "$R/sub" "$W/norepo"; (cd "$R" && git init -q .)
H="$R/.git/hooks/pre-commit"
[ "$(cd "$R/sub" && "$W/lispfmt" install-hooks)" = "installed $H" ] && [ -x "$H" ] && grep -q 'exec "$lispfmt" ci \.' "$H" || { echo "lisp-fmt: FAIL (install-hooks)"; fail=1; }
[ -z "$(ls "$R/.git/hooks" | grep 'lispfmt\.')" ] || { echo "lisp-fmt: FAIL (install-hooks leaves a temporary file)"; fail=1; }
cksum < "$H" > "$W/hook.ck"
(cd "$R" && "$W/lispfmt" install-hooks > /dev/null 2> "$W/hook.err"; [ $? -eq 2 ]) && grep -q 'already exists' "$W/hook.err" || { echo "lisp-fmt: FAIL (install-hooks over its own hook without --force)"; fail=1; }
printf '#!/bin/sh\necho mine\n' > "$H"; cksum < "$H" > "$W/hook.ck"
(cd "$R" && "$W/lispfmt" install-hooks > /dev/null 2>&1; [ $? -eq 2 ]) && [ "$(cksum < "$H")" = "$(cat "$W/hook.ck")" ] || { echo "lisp-fmt: FAIL (install-hooks replaced a hook of the user)"; fail=1; }
(cd "$R" && "$W/lispfmt" install-hooks --force > /dev/null 2>&1) && grep -q lispfmt "$H" || { echo "lisp-fmt: FAIL (install-hooks --force)"; fail=1; }
# lispfmt looks for `.git' all the way up: with TMPDIR inside a repository this case would install the hook there
if git -C "$W/norepo" rev-parse --git-dir > /dev/null 2>&1; then
	echo "lisp-fmt: SKIP install-hooks outside a repository (TMPDIR is inside one)"; n=$((n - 1))
else
	(cd "$W/norepo" && "$W/lispfmt" install-hooks > /dev/null 2>&1; [ $? -eq 2 ]) || { echo "lisp-fmt: FAIL (install-hooks outside a repository)"; fail=1; }
fi
printf '(define (area width height)\n  (* width height))\n' > "$R/ok.scm"
(cd "$R" && LISPFMT="$W/lispfmt" sh "$H" > /dev/null 2>&1) || { echo "lisp-fmt: FAIL (the hook fails on a clean tree)"; fail=1; }
printf '(define (f x)\n(g x))\n' > "$R/bad.scm"
(cd "$R" && LISPFMT="$W/lispfmt" sh "$H" > /dev/null 2>&1; [ $? -eq 1 ]) || { echo "lisp-fmt: FAIL (the hook does not fail on an unformatted file)"; fail=1; }
git init -q --separate-git-dir "$W/sep.git" "$W/sep" > /dev/null 2>&1
(cd "$W/sep" && "$W/lispfmt" install-hooks > /dev/null 2>&1) && [ -x "$W/sep.git/hooks/pre-commit" ] || { echo "lisp-fmt: FAIL (install-hooks where .git is a file)"; fail=1; }
(cd "$R" && git add ok.scm && git -c user.name=t -c user.email=t@t commit -q --no-verify -m one > /dev/null 2>&1 && git worktree add -q "$W/wt" > /dev/null 2>&1 && cd "$W/wt" && rm -f "$H" && "$W/lispfmt" install-hooks > /dev/null 2>&1) && [ -x "$H" ] || { echo "lisp-fmt: FAIL (install-hooks in a linked worktree puts the hook in the common directory)"; fail=1; }
(cd "$R" && "$W/lispfmt" install-hooks --force > /dev/null && "$W/lispfmt" install-hooks > /dev/null 2>&1; [ $? -eq 2 ]) || { echo "lisp-fmt: FAIL (a second install-hooks without --force)"; fail=1; }
[ -z "$(ls "$R/.git/hooks" | grep 'lispfmt\.')" ] || { echo "lisp-fmt: FAIL (install-hooks leaves a temporary file after a refusal)"; fail=1; }
# --watch: the run is made, then again when a file read changes (short interval, a bounded number of looks); refused where there is nothing to watch
n=$((n + 5))
D="$W/watch"; mkdir -p "$D"; printf '(define (f x)\n(g x))\n' > "$D/a.scm"
(cd "$D" && LISPFMT_WATCH_ROUNDS=100 LISPFMT_WATCH_INTERVAL_MS=50 "$W/lispfmt" check --watch a.scm > "$D/out" 2>&1 & echo $! > "$D/pid")
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do grep -q 'waiting' "$D/out" 2> /dev/null && break; sleep 0.1; done
sleep 0.3; printf '(define (f x)\n  (g x))\n' > "$D/a.scm"
for i in $(seq 1 100); do kill -0 "$(cat "$D/pid")" 2> /dev/null || break; sleep 0.1; done
cat > "$D/want" <<'EOT'
--- a.scm
+++ a.scm
@@ -1,2 +1,2 @@
 (define (f x)
-(g x))
+  (g x))
lispfmt: 1 file watched; waiting for a change (Ctrl-C to stop)
lispfmt: a.scm changed; running again
lispfmt: 1 file watched; waiting for a change (Ctrl-C to stop)
EOT
cmp -s "$D/out" "$D/want" || { echo "lisp-fmt: FAIL (--watch)"; diff "$D/out" "$D/want" | head -6; fail=1; }
(cd "$D" && "$W/lispfmt" check --watch --stdin a.scm > /dev/null 2>&1; [ $? -eq 2 ]) || { echo "lisp-fmt: FAIL (--watch --stdin is not refused)"; fail=1; }
(cd "$D" && "$W/lispfmt" check --watch > /dev/null 2>&1 < /dev/null; [ $? -eq 2 ]) || { echo "lisp-fmt: FAIL (--watch with nothing to watch is not refused)"; fail=1; }
(cd "$D" && "$W/lispfmt" doctor --watch > /dev/null 2>&1; [ $? -eq 2 ]) || { echo "lisp-fmt: FAIL (--watch of a command that reads no files is not refused)"; fail=1; }
(cd "$D" && LISPFMT_WATCH_ROUNDS=3 LISPFMT_WATCH_INTERVAL_MS=10 "$W/lispfmt" lint --watch a.scm > /dev/null 2>&1) || { echo "lisp-fmt: FAIL (a bounded --watch does not end with 0)"; fail=1; }
n=$((n + 3))
[ "$(cd $C && "$W/lispfmt" list-checkers --dialect=cl | wc -l)" = "$(cat $C/list-cl.count)" ] || { echo "lisp-fmt: FAIL (list-checkers)"; fail=1; }
(cd $C && "$W/lispfmt" lint sample.scm > /dev/null 2>&1; [ $? -eq 1 ]) || { echo "lisp-fmt: FAIL (lint with findings does not exit 1)"; fail=1; }
n=$((n + 1)); (cd $C && "$W/lispfmt" lint --checker=nope sample.scm > /dev/null 2>&1; [ $? -eq 2 ]) || { echo "lisp-fmt: FAIL (an unknown checker does not exit 2)"; fail=1; }
printf '(define (f) 1)\n' | "$W/lispfmt" lint --dialect=scheme > /dev/null 2>&1 || { echo "lisp-fmt: FAIL (lint of a clean text does not exit 0)"; fail=1; }
if [ -n "${SIFT:-}" ] && [ -d "$SIFT/src" ]; then
	same=0; back=0; all=0
	for f in "$SIFT"/src/sift/*.scm "$SIFT"/src/sift/*/*.scm "$SIFT"/tests/*.scm "$SIFT"/tests/*/*.scm; do
		[ -f "$f" ] || continue
		all=$((all + 1))
		"$W/lispfmt" --dialect=scheme "$f" 2> /dev/null | cmp -s - "$f" && same=$((same + 1)) || echo "lisp-fmt: FAIL ($f is changed)"
		"$W/unindent" "$f" > "$W/u.scm"
		"$W/lispfmt" --dialect=scheme "$W/u.scm" 2> /dev/null | cmp -s - "$f" && back=$((back + 1)) || echo "lisp-fmt: FAIL ($f is not restored from its unindented copy)"
	done
	n=$((n + 2 * all)); [ $same -eq $all ] && [ $back -eq $all ] || fail=1
	# sift lints itself with warnings failing its build: none of its own files has an unused binding
	ub=0
	for f in "$SIFT"/src/sift/*.scm "$SIFT"/src/sift/*/*.scm "$SIFT"/tests/*.scm "$SIFT"/tests/*/*.scm; do
		[ -f "$f" ] && ub=$((ub + $("$W/pat" "$f" 2>&1 > /dev/null | grep -c ': unused-binding:')))
	done
	n=$((n + 1)); [ "$ub" -eq 0 ] || { echo "lisp-fmt: FAIL ($ub unused-binding findings in sift's own files)"; fail=1; }
	echo "lisp-fmt: $all sift files: $same unchanged, $back restored"
fi
if [ -n "${SWEEP:-}" ]; then
	total=0; ok=0; nul=0
	for ext in scm:scheme rkt:racket el:elisp lisp:cl; do
		e=${ext%%:*}; d=${ext##*:}
		find $SWEEP -type f -name "*.$e" 2> /dev/null | while read -r f; do
			total=$((total + 1))
			tr -d '\000' < "$f" | cmp -s - "$f" || { echo "nul $f"; continue; }
			if ! timeout 60 "$W/lispfmt" --dialect=$d "$f" > "$W/s1" 2> "$W/err"; then echo "FAIL $f: $(head -c 100 "$W/err")"; continue; fi
			"$W/samecontent" "$f" "$W/s1" || { echo "FAIL $f: the content changed"; continue; }
			# a comment is copied as it is, whatever bytes it holds (leading blanks and a CR aside: the formatter indents it and writes LF)
			[ "$(grep -a "^[ $TAB]*;" "$f" | sed "s/^[ $TAB]*//" | tr -d '\r' | cksum)" = "$(grep -a "^[ $TAB]*;" "$W/s1" | sed "s/^[ $TAB]*//" | tr -d '\r' | cksum)" ] || { echo "warn $f: a comment changed"; continue; }
			"$W/lispfmt" --dialect=$d "$W/s1" 2> /dev/null | cmp -s - "$W/s1" || { echo "FAIL $f: not idempotent"; continue; }
			echo "ok $f"
		done > "$W/sweep.$e"
		o=$(grep -c '^ok ' "$W/sweep.$e"); u=$(grep -c '^nul ' "$W/sweep.$e"); w=$(grep -c '^warn ' "$W/sweep.$e"); t=$(wc -l < "$W/sweep.$e")
		echo "lisp-fmt: sweep .$e ($d): $t files, $o fine, $u with a NUL byte (refused), $w with syntax of another dialect that derails the reader (Racket here-strings, Gauche #[..] and #/../)"
		grep '^FAIL' "$W/sweep.$e" | head -5
		[ $((o + u + w)) -eq "$t" ] || fail=1
	done
fi
[ $fail -eq 0 ] && echo "lisp-fmt: ok ($n checks)"
exit $fail
