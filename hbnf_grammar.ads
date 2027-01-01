pragma Ada_2022;

with Ada.Containers.Vectors;
with Ada.Exceptions;
with Ada.Strings.Unbounded;
with Interfaces;
with HBNF_Wire;

--  HBNF_Grammar: the schema reader.  A schema is a grammar from which the
--  emitters (hbnf_c, hbnf_rust, hbnf_zig, hbnf_ada) generate a parser and
--  its typed tree.
--
--  The notation reads RFC 5234's syntax (`=/`, `%d13.10`, `*m`, a rule
--  going on to an indented line, <prose-val>), but it is not ABNF yet: `|`
--  is ordered choice and ABNF's `/` (union) is taken only between
--  alternatives of one character, a bare literal is case-sensitive unless
--  the file says `sensitivity`, and a literal matches one token of the
--  generated scanner (ABNF.md §4 lists the differences, and RFCPLAN.md the
--  plan to close them).  Types are *not* part of the
--  grammar: they are a reserved set of built-in rule names the emitters
--  interpret.  `str` is a quoted string; `atom` (synonym `word`) is a
--  bareword, not a number; `int`, `u8`..`u64`, `i8`..`i64`, `bool` and
--  `flag` are the typed scalars (`dec` and `float` are reserved too, but no
--  backend emits them).  This package reads the text into a flat list of rules, and
--  also holds the rewrites made to the rules before emission (Lift, and Tape_Layout
--  for `layout tape`).  The emitters walk these rules and read the shapes:
--
--     name      = str                      ; a field (single core type)
--     tls       = flag                     ; yes/no (the `flag` core type)
--     direction = "in" | "out"             ; an enum (literal alternation)
--     listen    = "on" iface "port" port   ; a directive (literals + refs)
--     options   = 1*( listen | root )      ; a list (a rule of its own)
--     server    = name options             ; a struct (ref + children)
package HBNF_Grammar is

   use Ada.Strings.Unbounded;

   Parse_Error : exception;
   --  Raised by Parse on malformed schema text; message carries "line: col:".

   --  The whole message of a Parse_Error.  GNAT keeps only the first 200
   --  characters of an exception's message; a message that quotes its line
   --  with a caret, or lists several problems, is longer.
   function Error_Message (E : Ada.Exceptions.Exception_Occurrence)
     return String;

   --  =====================================================================
   --  Warnings.
   --
   --  A Parse_Error stops generation; a warning does not.  The reader and
   --  the schema checks both need one (RFCPLAN.md step 12): 7a's `:` file
   --  warns once that `|` is first-match, and step 8's linter reports
   --  nullable repetitions, unreachable rules and shadowed alternatives
   --  through the same channel.
   --
   --  A warning carries where it is and what it is, goes to standard error
   --  as `hbnf: <where>: warning: <text>`, and is counted.  `Warn_Once`
   --  takes a key and reports only the first warning with that key, which
   --  is what a per-file notice needs.  With Werror set, Warnings > 0 is an
   --  error the caller raises at the end -- so the whole schema is still
   --  reported, rather than stopping at the first warning.
   --  =====================================================================

   procedure Warn (Where, Text : String);
   --  Report a warning.  Where is "file:line:col", "file" or "" (no
   --  location); Text is the message, which may carry its own newlines.

   procedure Warn_Once (Key, Where, Text : String);
   --  Warn, unless a warning with this Key was already reported.

   --  The sets a guard (Alt.Guard) tests the next code point against: what
   --  can follow the choice.  Guard_Eoi: the end of the input passes too.
   type Guard_Range is record
      Lo, Hi : Natural;
   end record;
   type Guard_Range_Array is array (Positive range <>) of Guard_Range;
   --  The exception `X = A - B` (ISO 14977's): X matches what A matches unless
   --  B matches exactly the same text.  A and B are rules of characters.
   function Prefixed (S : String) return String;
   --  The prefix of the grammar's dialect: `hyper_` for HyperBNF, `bnf_`, `ebnf_`, `abnf_`, `ybnf_` for the others.  A field that is a reserved word
   --  of the output language gets it (R682, R683), whatever `prefix` says about the types.
   function Dialect_Prefix return String;
   --  The name of a generated identifier built from the rule S: the dialect
   --  the file names (`dialect ybnf`, `--abnf`, ...) and an underscore in
   --  front (`ybnf_if`), so no rule is ever a reserved word of the language
   --  generated, and no per-name fix is needed.  A file that names no dialect,
   --  and a built-in (`word`, `int`, `u8`), keep their names.  Messages show
   --  the rule as written, never this.

   --  The value of Literal in the enum Rule_Name, or -1 when the enum has
   --  none of its own and its values are the places of its alternatives, 0
   --  up, in the order the backend gets them.  It has values when the author
   --  gave some (`"icmp"@1 | "tcp"@6`, as in C: an alternative without a
   --  number is the one before plus 1), and when the reader wrote the
   --  alternatives in another order to match them -- `/` over words puts a
   --  word after the longer words that begin with it -- since a word list's
   --  index is the word's place in the list (BIP-39) and not where the parser
   --  tries it.  A backend declares the enum's names in value order, with
   --  `= value` where a value is not the one before plus 1.
   function Enum_Value (Rule_Name, Literal : String) return Integer;

   --  What a backend needs to declare an enum: the values of its literals in
   --  the order the backend lists them (Values), the order to declare them in
   --  (Enum_Order: by value, or as they come when the enum has no values of
   --  its own), and for the J-th declared name the " = value" to write after
   --  it when the value is not the one before plus 1 (Enum_Init).
   type Value_Array is array (Positive range <>) of Integer;
   type Order_Array is array (Positive range <>) of Positive;
   function Enum_Order (Values : Value_Array) return Order_Array;
   function Enum_Init
     (Values : Value_Array; Order : Order_Array; J : Positive) return String;
   function Enum_Sparse (Values : Value_Array; Order : Order_Array)
     return Boolean;
   function Enum_Max (Values : Value_Array) return Natural;

   function Except_Base (Name : String) return String;
   --  The A of the exception rule Name, or "".
   function Except_Operand (Name : String) return String;
   --  The B of the exception rule Name, or "" when Name is not one.  Its A is
   --  the rule's own body, a single name.

   function Guard_Count return Natural;
   function Guard_Ranges (Id : Positive) return Guard_Range_Array;
   function Guard_Eoi (Id : Positive) return Boolean;

   function Spelled (Name : String) return String;
   --  A rule as its author wrote it, for a message: `<table reference>` for a
   --  rule a BNF file names that way, else the name.

   function Warnings return Natural;
   --  How many warnings have been reported since Reset_Warnings.

   procedure Reset_Warnings;
   --  Forget the count and every Warn_Once key.  Called per schema.

   procedure Set_Lint (On : Boolean);
   --  --lint: also say where an ordered choice `|` could be a union `/` (it would parse the same).

   procedure Set_Werror (On : Boolean);
   function Werror return Boolean;
   --  `--werror`: the caller treats Warnings > 0 as a failure.

   type Element_Kind is
     (Literal, Name, Group, Alt, Char_Range, Block, Negation, Bit_Field);
   --  Bit_Field = an element of the bit layer (RFCPLAN.md step 7b, WIRE.md): a
   --  field of N bits, a run of octets, a constant, a check.  It sits in a
   --  sequence like any other element; a rule that holds one is a bit rule, and
   --  is set aside by Finish for the wire emitters (Wire_Rules).
   --  Char_Range = a character-level terminal: %xHH (one code point) or
   --  %xHH-HH (a code-point range).  Unlike Literal (a whole token), a Char_Range
   --  matches one code point; it appears only inside a character-level rule.
   --  Literal = "quoted" keyword to match-and-skip; Name = a bare rule/core
   --  reference; Group = a parenthesized/bracketed group; Alt = a separator
   --  between a group's alternatives (a group's children are a flat list, Alt
   --  marking each split).

   type Element;
   type Element_Access is access Element;

   package Element_Vectors is new
     Ada.Containers.Vectors (Positive, Element_Access);

   --  `%label name` at the end of an alternative names it.  The name is kept
   --  against the alternative's first element; "" when there is none.
   function Label_Of (E : Element_Access) return String;

   --  The marker of an any-order group that `( a b c ) choose 2` or `permute 2` made: `C` for combinations (the members taken in
   --  the order written), `P` for permutations (in any order), ' ' for one that `all of`, `some of` or `any of` made; and the
   --  fewest and most members it takes.
   function Pick_Kind (E : Element_Access) return Character;
   function Pick_Min (E : Element_Access) return Natural;
   function Pick_Max (E : Element_Access) return Natural;
   procedure Set_Label (E : Element_Access; Name : String);

   --  What a Block is: an `%action{ }` between elements (lifted into a rule
   --  of its own), or one of the context operations (RFCPLAN.md decision 13)
   --  that stay where they are written.
   type Block_Op is
     (B_Action,      --  %action{ code }
      B_Emit,        --  %emit{ code }: runs where its place in the sequence is reached (step 15)
      B_Test,        --  `? types`: the text just matched is in a context
      B_Not_Test,    --  `?! types`: the text just matched is not in a context
      B_Bind,        --  %bind types += field.path
      B_Bind_Code,   --  %bind { code }
      B_Scope,       --  %scope: what is bound after it ends with the rule
      B_Where,       --  %where { code }: a test the alternative must pass
      B_Not,         --  !x: x does not match here; nothing is consumed
      B_And,         --  &x: x matches here; nothing is consumed
      B_As,          --  x as K: the text x matched is kept, as `K`
      B_Same,        --  $K: the text kept as `K` again, here (Path non-empty: `"END-" + $K`, Id 1 or 2 = ignore case)
      B_Spaces,      --  %spaces n: exactly n spaces (n a number expression)
      B_Col,         --  %col j: j is the column the parser is at
      B_Num,         --  x %num j: j is the decimal number x matched
      B_Guard,       --  the clause of a rule with numeric parameters applies: a test on the frame
      B_Bol,         --  bol: the position is the beginning of a line; nothing is consumed
      B_Eol,         --  eol: a line feed, a carriage return or the end of the input follows; nothing is consumed
      B_Any_Order,   --  `all of ( a [b] c )`: the Id elements after this one are its members, each at most once, in any order; Path has a character for each, `0` for one that may be left out and `1` for one that may not
      B_Both,        --  `a intersect b`, `a ∩ b`: b (Look, one rule) matches exactly the text the element before it matched
      B_Col_Test,    --  `x where (col = 6)`: a test of the column the position is in (Code: a C condition on `c_`, Path: as written); nothing is consumed
      B_Add,         --  `=> set += tag`: the text kept as `tag` (Ctx) is added to the context `set` (Path)
      B_Remove,      --  `=> set -= tag`: the same text is taken out of it
      B_Fact,        --  `=> tag.attr = tag2`: the text kept as tag2 (Code) is the `attr` (Path) of the name kept as tag (Ctx)
      B_Fact_Inc,    --  `=> tag.attr += K` / `-= K`: add signed integer delta (Code) to numeric `attr` (Path) of tag (Ctx)
      B_Fact_Test,   --  `%where (tag.attr <op> K)`: numeric comparison Id (0:== 1:!= 2:< 3:<= 4:> 5:>=) against integer K (Code)
      B_Exit,        --  `%exit(ctx as N [where ...]) { ... } | %action { ... } | %where ...`: run at committed %scope exit per active name added to ctx (Ctx) bound as N (Path); Id=0 action, 1 where-code, 2 where-fact; Look holds header filter and/or Id=2 test
      B_Reread,      --  `=> template [with tag.attr = tag2]`: the text of the template (Code; the with clause in Path) replaces the match and is read again
      B_Tree,        --  `->> template`: the tree of the rule is as if the template (Code) had matched; the input is not touched
      B_Yield,       --  `-> template`: the rule yields the text of the template (Code) as its member `str`; nothing reads it
      B_Switch,      --  `=> grammar(x)`: when the alternative has matched, x is the current grammar
                     --  (Path = "tag": Ctx is a tag bound by `as`, the text it kept names the grammar)
      B_Inside,      --  `g.rule in $R`: the rule (Look, first) reads the text kept as R (Ctx; Look, second, is the `$R`) and all of it; nothing is consumed
      B_Grammar_Is,  --  made by the reader where a switch target replaces a phrase rule: matches nothing, and holds only when the current grammar is one of those in Ctx (comma-separated included grammars; Path = "not": when it is none of them)
      B_Import,      --  `%import N`: the scope named by the tag N (Ctx) is visible from the current one (`using namespace`, a base class)
      B_Val_Test);   --  `x where (v <= 65535)`: the number the element before matched (v), and the column it starts in (col), must satisfy the condition (Path: as written; Code: C text)

   --  True once a grammar has read `as` or `$K`: a back-reference, which the
   --  C, Rust, Zig, Ada and tree-sitter backends emit (hbnf.adb checks the backend).
   function Uses_Backref return Boolean;

   --  True when a bit field of the grammar is typed by this text rule (`sub:4 of op-code`): the text backends that need a way to turn a
   --  number into the enum and back (Rust) write it for these rules.
   function Is_Enum_Field_Target (Rule_Name : String) return Boolean;

   --  `charset "NAME"` in the file the parse starts from: the code page the whole input is written in ("" when it has none: UTF-8).
   function Root_Charset return String;

   --  Switching grammars (`=> grammar(x)`): grammar 0 is the including
   --  grammar, 1 .. Switch_Count the scopes in name order (Switch_Prefix is a
   --  scope's mangled prefix, `x` for `include "f" as x`).  A rule belongs to
   --  the grammar Grammar_Of gives (0: the including grammar's).  A target
   --  is a scope some alternative switches to (any, when one switches to a
   --  matched name): its white space and the token rules it defines under a
   --  name the including grammar also has replace those while it is current.
   --  True once a grammar has a fact (`=> tag.attr = tag2`, or `tag.attr` in a template), or a rewrite (`=> template`).
   function Uses_Facts return Boolean;

   --  True once a grammar has read a named scope: `%scope(N)`, `x in types within N`, `%import N` (C only).
   function Uses_Scopes return Boolean;
   function Uses_Reread return Boolean;

   --  The rules a failed alternative can make the parser read again at the same place, level after level of the nesting (--lint
   --  names them); none where whether a rule matches can depend on more than the place (a test or an action in native code, a
   --  context, a back-reference, a bit field).  The C backend remembers where these failed.
   function Memo_Rule (Rule_Name : String) return Boolean;
   function Memo_Any return Boolean;
   function Uses_Rewind return Boolean;     --  a rewrite that reads the text again from its start, `=>>`
   function Uses_Continue return Boolean;   --  a rewrite that goes on reading at the start of what it replaced, `=>`
   --  True once a grammar has a `->>` (the tree rewrite): a tape of it may hold text in the tape itself.
   function Uses_Tree return Boolean;
   --  The first rule whose `->` or `->>` tags something that one of them rewrites, "" when none does: the tag holds the rewritten text.
   function Nested_Rewrite_Rule return String;

   --  The alternatives of the white-space rule that are not rules of characters: rules that are parsed, not scanned,
   --  where white space is skipped (a preprocessor's directives).  They are taken out of the white-space rule.
   function Ws_Hook_Count return Natural;
   function Ws_Hook (I : Positive) return String;
   --  The condition of `x where (col ...)` written in a backend's language (Lang: c, rust, zig or ada) on `c_`, the column.
   function Col_Condition_Text (S : String; Lang : String) return String;
   function Uses_Switch return Boolean;
   function Switch_Count return Natural;
   function Switch_Prefix (K : Positive) return String;
   function Switch_Dotted (K : Positive) return String;
   function Switch_Index (Prefix : String) return Natural;
   function Is_Switch_Target (K : Positive) return Boolean;
   function Grammar_Of (Rule_Name : String) return Natural;

   --  The text of generated code with every restore of the position, `Pat name;` (and
   --  `Pat name.0;`), written as Open & name & Close: where the parser goes back, the
   --  switches it passed are undone.
   function Hook_Restores (S, Pat, Open, Close : String) return String;

   --  Rules with parameters that are numbers worked out while parsing (an
   --  indentation: `block(K in 0..)`).  Such a rule runs in a frame of numbers,
   --  the parameters first and then the names `%col` and `%num` set, and the
   --  rules `Lift` makes from its groups share that frame.
   type Frame_Info is record
      Slots  : Unbounded_String := Null_Unbounded_String;
      --  The names of the frame's numbers, separated by a space; "" for a rule
      --  with no frame.
      Arity  : Natural := 0;       --  how many of them are parameters
      Shares : Boolean := False;   --  a lifted rule: runs in its owner's frame
   end record;
   function Frame_Of (Rule_Name : String) return Frame_Info;
   procedure Set_Frame (Rule_Name : String; F : Frame_Info);
   --  The position of Var among the frame's slots (0 is the first), or -1.
   function Slot_Of (Rule_Name, Var : String) return Integer;
   function Uses_Frames return Boolean;
   --  How many numbers a rule's frame holds (0 for a rule with none); the first rule's is made by the entry point.
   function Frame_Size (Rule_Name : String) return Natural;

   --  Up references (`$K^`, `$K^R`, ABNF.md): the Ctx of a B_Same that reads a
   --  capture through the frame is `K^` (the nearest enclosing rule that kept K),
   --  `K^R` (the enclosing rule R that kept it), or `~K` (the capture of this rule's
   --  own sequence, read in a group or a lookahead, which are rules of their
   --  own).  Up_Level is -1 for a plain `K`, 0 for `~K`, 1 for an up reference.
   --  The capture is two numbers of the frame, the offset of its text in the input
   --  and its length: Up_Slot (K, Via, 'p') and Up_Slot (K, Via, 'l'), Via being
   --  "~" for the rule's own, "" for the nearest, or the name of R.  A B_As whose
   --  Id is 1 also writes its own pair.
   function Up_Level (Ctx : String) return Integer;
   function Up_Name (Ctx : String) return String;
   function Up_Via (Ctx : String) return String;
   function Up_Slot (Tag : String; Via : String; Part : Character) return String;
   function Up_Slot_Of (Ctx : String; Part : Character) return String;

   --  A rule whose parameters are all numbers is made in a copy for each value of
   --  them (Expand), or run in a frame of them (Run).  Auto, the default, expands a
   --  small table (a few values, with a clause for particular ones) and runs the
   --  rest: a call that does little is cheaper without the frame, and one that
   --  scans is cheaper with it.  `--expand-params` and `--run-params` choose.
   type Params_Mode is (Auto, Expand, Run);
   procedure Set_Params_Mode (Mode : Params_Mode);

   --  A B_Guard's test, written as a tree:  (and a b ..)  (or a b ..)  (not a)
   --  (eq a b)  (ge a b)  (le a b), the numbers written out and `$k` the k-th
   --  number of the frame.  Render writes it in a language: Slot gives `$k`, and the
   --  operators are the language's.
   type Slot_Fn is access function (K : Natural) return String;
   function Render_Guard
     (Text : String; Slot : Slot_Fn;
      And_Op, Or_Op, Not_Op, Eq_Op, Ge_Op, Le_Op : String) return String;

   --  The template of a consequence (`->`, `->>`, `=>`, `=>>`), taken apart by the reader.
   type Part_Kind is
     (Part_Lit,    --  Text: the bytes
      Part_Tag,    --  Text: a tag kept with `as`
      Part_Fact,   --  Text: the tag; Arg: the attribute
      Part_Call,   --  Text: a function of the grammar's code; Arg: its tags, with commas
      Part_Param); --  `->` only.  Text: a number parameter of the rule; Arg: its place in the frame, when the rule is run

   type Template_Part is record
      Kind   : Part_Kind := Part_Lit;
      Text   : Unbounded_String;
      Arg    : Unbounded_String;
      --  a splice of a block that has its line to itself: what is before it, and whether the line's line feed is kept
      Indent     : Unbounded_String;
      Standalone : Boolean := False;
      Newline    : Boolean := True;
      Line       : Natural := 0;            --  in a block, its line; 0 elsewhere
   end record;

   package Part_Vectors is new Ada.Containers.Vectors (Positive, Template_Part);

   type Element (Kind : Element_Kind := Literal) is record
      Min : Natural := 1;   --  minimum occurrences (repetition)
      Max : Integer := 1;   --  -1 = unbounded
      case Kind is
         when Literal =>
            Lit : Unbounded_String;      --  keyword to match-and-skip
            No_Case : Boolean := False;  --  i"...", %i"...": any case matches
            Has_Value : Boolean := False;
            Value : Natural := 0;
            --  `"foo"@7`: the number this literal has as an enum value, as
            --  in C.  An alternative without one is the one before it plus 1
            --  (the first is 0).  See Enum_Value.
         when Name =>
            Name : Unbounded_String;     --  rule/core reference
            Fold : Boolean := False;
            Args : Unbounded_String := Null_Unbounded_String;
            --  The arguments of a use of a rule whose parameters are numbers
            --  worked out while parsing (`bmap(K + 1)`): the text between the
            --  parentheses, as written.  "" for any other reference.
            --  Written in a file with `sensitivity rule-name %i`: the
            --  reference finds a rule whatever the case of its name, and
            --  the reader rewrites Name to the definition's spelling.
         when Group =>
            Items : Element_Vectors.Vector;   --  flat; Alt splits alternatives
         when Bit_Field =>
            F_Kind    : HBNF_Wire.Item_Kind := HBNF_Wire.S_Bits;
            F_Name    : Unbounded_String;     --  the field; "" for a constant
            F_Bits    : Natural := 0;
            F_Value   : Interfaces.Unsigned_64 := 0;
            F_Signed  : Boolean := False;
            F_Little  : Boolean := False;
            F_At      : Integer := -1;        --  `name@K:N`
            F_Expr    : Unbounded_String;
            --  The text of the expression that is the octet count, the bit
            --  count, the repeat count or the condition, as written.
            F_Ref     : Unbounded_String;     --  the rule of a nested record
            F_Bitsof  : Boolean := False;
            F_Enum    : Boolean := False;   --  `name:4 of rule`: the field is the enum of the text rule F_Ref
            --  `name:bitsof(rule)`: rule is a text rule; its numbered tokens
            --  are the bits the rest of this rule reads.
            F_Min     : Natural := 0;         --  repeats of a nested record
            F_Max     : Integer := -1;
            F_Alts    : Element_Vectors.Vector;  --  a choice, Alt-separated
            F_Message : Unbounded_String;     --  `?(cond) "what is wrong"`
            F_Line    : Natural := 0;
            F_Col     : Natural := 0;
         when Negation =>
            Operand : Element_Vectors.Vector;
            --  `~x`: one code point not in the set x matches.  x is a class:
            --  a one-code-point literal or range, a rule of those, or a group
            --  of alternatives of those.  The reader resolves it into a rule
            --  of the complement's ranges before anything else sees it.
         when Char_Range =>
            Lo : Natural := 0;   --  low code point, inclusive
            Hi : Natural := 0;   --  high code point, inclusive (Lo <= Hi)
         when Alt =>
            Guard : Natural := 0;
            --  Non-zero: the branch before this separator is taken only if
            --  the next code point is in guard set Guard (Guard_Ranges), as
            --  RFC 3986 section 3.2.2 settles `host` by "first match wins".
            --  Written by the reader where a union needs backtracking.
            Union : Boolean := False;
            --  Written `/`, ABNF's union, rather than `|`.  The reader
            --  accepts it where both mean the same: between alternatives
            --  that each match exactly one code point.
         when Block =>
            Op   : Block_Op := B_Action;
            Ctx  : Unbounded_String := Null_Unbounded_String;  --  the context
            Path : Unbounded_String := Null_Unbounded_String;  --  %bind's value
            Id   : Natural := 0;                  --  the emitter's number
            Look : Element_Vectors.Vector;        --  what !x and &x look at
            Code : Unbounded_String := Null_Unbounded_String;
            Parts : Part_Vectors.Vector;          --  B_Reread, B_Tree, B_Yield: the template
            --  A `%action{ }` met *between* a rule's elements rather than at
            --  its end.  The reader leaves it here; `Lift` turns it into a
            --  hidden rule `<owner>_<n>` carrying the code, with an empty
            --  pattern, and puts a Name reference in its place, so no
            --  backend ever sees one.  A block at the end of an alternative
            --  is not this: it stays the rule's own Action_Code.
      end case;
   end record;

   --  A single ABNF rule:  name = pattern.  Comments in the schema are
   --  carried through: a `;` comment block on its own line(s) immediately
   --  before the rule is Leading_Comment; a `;` comment on the same line
   --  after the pattern is Trailing_Comment.  The emitter reproduces both.
   type Rule is record
      Name            : Unbounded_String;
      Pattern         : Element_Vectors.Vector := Element_Vectors.Empty_Vector;
      Leading_Comment : Unbounded_String := Null_Unbounded_String;
      Trailing_Comment : Unbounded_String := Null_Unbounded_String;
      Jet_Code        : Unbounded_String := Null_Unbounded_String;
      --  Non-empty for a scanner action: `name = %scan{ <code> }` (or `name = { <code> }`,
      --  or `<name> = C { <code> }`).  The code is a hand-written scanner
      --  body emitted verbatim; Pattern stays empty.  A scanner may also be
      --  written for another backend (`<name> = Rust { <code> }`): see
      --  Jet_Body.  One written for no C has No_C_Code here, so every test
      --  for "is a scanner action" still holds.
      Action_Code     : Unbounded_String := Null_Unbounded_String;
      --  Non-empty for an action: `name = pattern %action{ <C-code> }`
      --  (or `pattern { <C-code> }`), or a separate `action name { <C-code> }`
      --  (e.g. in a binding file).  The
      --  code is a fragment that builds the daemon's conf struct, run once
      --  after a successful parse in the bottom-up bind walk (children before
      --  parents), with the rule's node as `n` and the daemon's conf global
      --  in scope.  It never runs during parsing, so a backtracking re-parse
      --  cannot re-run its side effects.
      Left_Bases      : Natural := 0;
      --  Non-zero for a rule written with direct left recursion,
      --  `a = a t1 | a t2 | b1 | b2`, which the reader turns into the
      --  list `1*( b1 | b2 | t1 | t2 )`: the number of branches, at the
      --  front of the list's group, that are bases.  The first entry is
      --  read from the bases and every later one from the tails, so the
      --  list is exactly b (t)*, in a loop rather than by recursion.
      Whitespace      : Unbounded_String := Null_Unbounded_String;
      --  The name of the char rule a phrase rule's file skips between its
      --  elements, from that file's `whitespace ws` directive; "" when the
      --  file sets none (char rules never skip it).
   end record;

   --  The C body of a scanner written for no C backend.
   No_C_Code : constant String := "    return 0;";

   type Target is (C_Target, Rust_Target, Zig_Target, Ada_Target);

   function Jet_Body (Name : String; T : Target) return String;
   --  The code written for scanner Name in T's language, or "".  C's is the
   --  rule's Jet_Code (the file's own `language` and `%scan{}` spelling); the
   --  others come from `<name> = Rust { ... }`, `Zig`, `Ada`.

   package Rule_Vectors is new Ada.Containers.Vectors (Positive, Rule);

   --  The rules that hold bit fields, set aside by Finish (the text rules go on
   --  to the analyses and the text backends), in the order written, and whether
   --  the grammar's first rule is one of them -- then the wire emitters read the
   --  grammar, not the text backends.
   function Wire_Rules return Rule_Vectors.Vector;
   function Wire_Root return Boolean;

   --  True when a bit rule has this name: a text rule may name one, and the C
   --  emitter reads it as a rule whose type and reader the wire emitter makes.
   function Is_Wire_Rule (Name : String) return Boolean;

   --  A rule's `%emit{ code }`, "" when it has none.
   function Emit_Code (Rule_Name : String) return String;

   --  The prefix of the names the emitters make: "bnf_", the dialect's, the
   --  `prefix` line's, or "" for `prefix none`.
   function Name_Prefix return String;


   --  The base branches and the tail branches of a list rewritten from
   --  left recursion (R.Left_Bases > 0), each a flat vector with Alt
   --  separators, as a group's items are.
   function Base_Branches (R : Rule) return Element_Vectors.Vector;
   function Tail_Branches (R : Rule) return Element_Vectors.Vector;

   --  True when some rule has a %i literal, so an emitter writes its
   --  case-insensitive match only for a schema that uses one.
   function Has_No_Case (Rules : Rule_Vectors.Vector) return Boolean;

   package Word_Vectors is new
     Ada.Containers.Vectors (Positive, Unbounded_String);

   --  Parse schema text into a flat list of rules, in order.  A later
   --  `name =` overrides an earlier one: it replaces it in its place, so an
   --  overridden root is still the root; `name =/ alternatives` adds to
   --  it.  Text is one file; `include` lines are Parse_File's.  Called on
   --  its own, it finishes the schema as Parse_File does.
   --  The white-space rule of grammar Gx ("" when it skips none), and whether Name is the
   --  white-space rule of some grammar (False unless the parser switches).
   function Switch_Ws (Rules : Rule_Vectors.Vector; Gx : Natural) return String;
   function Is_Switch_Ws (Rules : Rule_Vectors.Vector; Name : String) return Boolean;

   function Is_Text_Rule
     (Rules : Rule_Vectors.Vector; Nm : String) return Boolean;
   --  A rule that is only text: literals, classes, groups, alternatives,
   --  repetitions and other such rules, with no built-in, no code, no cycle,
   --  and no whitespace skipped between its elements.  It has no named
   --  children worth keeping, so it is one token: scanned, and its value is
   --  the text it matched.

   function Except_Is_Token
     (Rules : Rule_Vectors.Vector; X : String) return Boolean;
   --  X is an exception rule (`X = A - B`) whose operands are both text hbnf
   --  can read exactly and that skips no whitespace inside: a built-in scanner,
   --  a rule of characters, or a rule made only of literals, classes and such
   --  rules in a file that skips nothing.  Then X is a token, scanned.  Any
   --  other exception, with a phrase for an operand, is a phrase rule: A is
   --  parsed, then B is tried on exactly the text A matched.

   procedure Note_Rule_Names (Rules : Rule_Vectors.Vector);
   --  The rules the backends will emit: Prefixed applies to these names and
   --  to no other string (an enum literal made from `"!"` is not a rule).

   function Parse (Text : String) return Rule_Vectors.Vector;

   --  Parse a schema file, resolving its `include "path"` lines (each path
   --  relative to the including file's directory).  The rules (RFCPLAN.md
   --  decisions 3 to 5):
   --  - A file is read once: a later include of it, by any path, does
   --    nothing.
   --  - Includes go before a file's first rule and are read before it,
   --    depth-first.  A later `name =` overrides an earlier one, in the same
   --    file or another: a file's own rule overrides one it includes, and
   --    of two included files the later one's wins.  So a daemon schema
   --    pulls in a common core and replaces just the rules that differ.
   --  - `name =/ alternatives` adds to the definition that stands, from
   --    this file or one read before it, joined with `/`.
   --  - The root is the top file's first new rule (defined with `=`, not
   --    overriding an earlier one); a file with none keeps the root of
   --    what it includes.
   --  - `language` is per file: the language of that file's code blocks,
   --    C when it has no `language` line.  So is `sensitivity`.
   --  - The other directives describe the one generated parser.  Any file
   --    may set one; two different values are an error, the same value
   --    twice is not.  `keywords` lists merge.  Code blocks (preambles,
   --    epilogues) are joined in the order the files are read, included
   --    files' first, like C's #include.
   --  - `action name { code }` attaches an action to the rule that
   --    stands once every file is read, so a binding file can include a
   --    grammar and add the daemon's actions and headers without touching
   --    it.
   --  Once every file is read, in the rules the parser uses (Reachable):
   --  a `/` must join alternatives of one code point each, a <prose-val>
   --  is reported as not written yet, with its line and a caret, and two
   --  rule names may not differ only in case.  A schema error names the
   --  file it is in (Error_Message has all of it).  State is reset at the
   --  start of each top-level call, so nothing carries over between
   --  schemas.
   function Parse_File (Path : String) return Rule_Vectors.Vector;

   --  Rules, minus those nothing uses: the root (Rules (1)), every rule
   --  reachable from it through references (groups included), and every scanner action
   --  rule (the lexer runs scanner actions whether or not a rule names them), in their
   --  original order.  An include like obconf.hbnf brings rules a
   --  grammar never references; emitting them costs code and unused-function
   --  warnings, and their literals would still become keywords.
   function Reachable (Rules : Rule_Vectors.Vector) return Rule_Vectors.Vector;

   --  Rules, with what the backends do not take inside a sequence given a
   --  rule of its own (RFCPLAN.md step 2), before code generation:
   --     x = a [ b c ] d        x = a x_1 d       x_1 = [ b c ]
   --     x = a *( "," b )       x = a x_1         x_1 = *( "," b )
   --     x = a ( b | c ) d      x = a x_1 d       x_1 = b | c
   --  A new rule is named `<rule>_<n>`, numbered in order within its rule
   --  and never the name of another; it is appended after the others.  A
   --  plain `( a b )` is spliced in.  A rule that is one group (a list, an
   --  optional, a grouped alternation) keeps it, and its branches are
   --  treated the same way; so are a left-recursive list's.
   --  A name reserved as a core type (`int`, `str`, `word`, `u8`, …).  A char
   --  rule with such a name is a lexer token (the `int`/`str`/`word` scanners),
   --  not a building block to inline.
   function Is_Core_Name (N : String) return Boolean;

   --  The bits N of a fixed-width number's name, `uN` or `iN`; 0 for any other name.  N is 1 to 64: a name outside that raises Parse_Error.
   function Int_Bits (Name : String) return Natural;

   --  The width of the machine type that holds that many bits: 8, 16, 32 or 64.  A backend whose language has no type of exactly N bits
   --  uses this one and checks the N-bit range as it reads.
   function Std_Width (Bits : Positive) return Positive is (if Bits <= 8 then 8 elsif Bits <= 16 then 16 elsif Bits <= 32 then 32 else 64);

   --  True when the named rule is character-level: its pattern is a sequence
   --  or alternation of Char_Range terminals, plain string literals and
   --  references to other char-level rules, each element matching some number
   --  of code points (Min..Max; Max = -1 unbounded).  Such a rule compiles to
   --  a scanner and a token kind, not a tree node.  A repetition is scanned
   --  one full DNF branch per iteration (multi-code-point included).  A %i
   --  literal or a group is not char-level (Char_DNF raises for the shapes it
   --  cannot yet scan).  The whitespace rule, and the rules it reaches, may
   --  also hold a lookahead (`!x`, `&x`) over char-level rules: they are
   --  scanned, never parsed, so the scanner looks at x a character at a time.
   function Is_Hidden (Nm : String) return Boolean;

   --  The type of the value a rule has (written in the backend's language), from `name :: type = ...` (RFCPLAN.md step 15); ""
   --  for a rule without one.  The rule's parameters, if the name has them, are left off.
   function Value_Type (Rule_Name : String) return String;

   --  `rollback { a, b }`: the lvalues (in the backend's language) that a grammar's `%emit` blocks change and that a retry
   --  puts back; "" when the grammar does not say, and a retry past an emit is then refused.
   function Rollback_State return String;

   --  `layout ast|tape|NAME` or --layout=: the data structure the parser builds; tape rewrites the rules
   --  to write a flat tape (RFCPLAN.md step 17), in Lift; any other name is layouts/NAME/layout.hbnf, read as an include (its prologue, layout_ops and epilogue).
   procedure Set_Layout (Mode : String);
   --  Where the layout files are (layouts/NAME/layout.hbnf).
   procedure Set_Layout_Dir (Dir : String);
   function Layout return String;

   --  A rule with an `%emit` of its own or a declared value: the backends generate it as a
   --  function that runs its pattern as written, and Lift leaves it alone.
   function Runs_Emits (R : Rule) return Boolean;
   --  True for a rule declared `hidden` (`hidden nl = ...`, or the line
   --  `hidden nl gap`), and for each instance of a hyperrule that is: the rule
   --  is matched and keeps nothing in the tree (its value is the empty string).

   function Is_Dfa_Token (Rules : Rule_Vectors.Vector; Nm : String)
      return Boolean;
   --  An operand of an exception (`A - B`) whose scanner is an automaton
   --  built from its text rather than a sequence of code points.

   --  A rule of a grammar the parser switches to that replaces one of the including grammar's while that grammar is in force.
   function Is_Token_Override (Rules : Rule_Vectors.Vector; Full : String) return Boolean;

   --  `ws as K`, where ws is the file's whitespace rule, keeps the blanks that stand at that place: the
   --  parser reads them there with no skip before, and a `$K` that repeats them is not preceded by one.
   function Is_Blanks_Element (Owner : Rule; E : Element_Access) return Boolean;
   function Is_Blanks_Capture (Rules : Rule_Vectors.Vector; K : String) return Boolean;

   function Is_Char_Rule (Rules : Rule_Vectors.Vector; Nm : String)
      return Boolean;

   --  The C backend scans a rule of characters that holds a lookahead (`!x`, `&x`) where it likes and
   --  repeats a group (`chardata = 1*( !( "<" | "&" ) any )`), instead of parsing it a character at a
   --  time into a node for each.  The C, Rust, Zig and Ada backends do (hbnf.adb passes On for them
   --  before the schema is read); tree-sitter does not.  Without it a lookahead is allowed only in the
   --  white-space rule and what it reaches.
   function Except_Of (Rule_Name : String) return String;
   --  For a rule written `x = A - B`: the name of B's rule (a literal B is a rule of its own, `x-except`); "" for any other rule.

   procedure Set_Tail_Loop (On : Boolean);
   --  --no-tail-loop: keep direct right recursion (`r = b | t r`) as recursion, with its nested node; by default it is read as a loop
   --  where the loop is the same language (see Right_Recursion_To_Loops in Finish).

   procedure Set_Scan_Look (On : Boolean);
   --  A rule of characters that is one only because of that (it holds a lookahead of its own and
   --  repeats something): the scanner is written for it in the way a lookahead needs.
   function Is_Wide_Rule (Rules : Rule_Vectors.Vector; Nm : String)
      return Boolean;

   --  True when the char rule named Nm is a lexer token: a core-type name
   --  (`int`/`str`/`word`), the root, or referenced directly by a phrase
   --  (non-char) rule.  The other char rules are building blocks, inlined
   --  into the tokens' scanners, not dispatched themselves.
   function Is_Char_Token (Rules : Rule_Vectors.Vector; Nm : String)
      return Boolean;

   function Lift (Rules : Rule_Vectors.Vector) return Rule_Vectors.Vector;

   --  The top-level file's `language C|Rust|Zig|Ada`, or "C" when it has
   --  none.  Untagged scanner code (`name = { ... }`) belongs to the backend of the file's language: in a C file, or one with
   --  no `language` line, it is the C scanner (Rule.Jet_Code); in a `language Rust|Zig|Ada` file it is that backend's (see
   --  Jet_Body) and C has none.  `name = Rust { ... }` (`Zig`, `Ada`, `C`) tags the code for a named backend, whatever the file says.
   function Language return String;

   --  The raw `{ ... }` code blocks before the rules (emitted before the
   --  declarations) from the files whose language is Lang, joined in
   --  include order; "" when there are none.  A backend asks for its own
   --  language, so a C preamble never lands in Rust.
   function Preamble (Lang : String) return String;

   --  The raw `{ ... }` code blocks after the rules (emitted after the
   --  parser), from the files whose language is Lang, joined in include
   --  order; "" when there are none.
   function Epilogue (Lang : String) return String;

   --  The raw code overriding one C list operation, from a `layout_ops { op { … } }`
   --  block (a layout's layout.hbnf, or a grammar); "" when absent, in
   --  which case the C emitter writes hbnf's own head/tail singly-linked
   --  list directly.  Op is one of "head", "entry", "init", "append",
   --  "foreach", "first", "next", "relink", "key", "generate".
   function List_Override (Op : String) return String;

   --  The prefix declared by a top-level `prefix "pf_"` (or set with
   --  Set_Type_Prefix, for hbnf's --prefix=, which wins), "" when absent.
   --  It is put in front of every generated C type and struct tag, so a rule
   --  named daddr becomes pf_daddr_t and cannot collide with <sys/types.h>.
   function Type_Prefix return String;
   procedure Set_Type_Prefix (Prefix : String);

   --  Start the grammar at rule Name instead of the first rule, for hbnf's
   --  --root=: the root is the rule a parser starts from, and the checks and
   --  the emitters see only what it reaches.  Say it before the schema is read;
   --  a name no rule has is an error there.  It lets one RFC's collected ABNF
   --  generate a parser for any of its rules (RFC 3986's `host`, say).
   procedure Set_Abnf (On : Boolean);
   --  `--abnf`: read every file as RFC 5234 reads it: nothing is skipped
   --  between a rule's elements (`whitespace none`) and a string is
   --  case-insensitive (`sensitivity string %i`), without either line in the
   --  file.  A file's own directives still win.

   procedure Set_Ebnf (On : Boolean);
   --  `--ebnf`: read every file as ISO 14977 EBNF: `;` ends a rule (and is
   --  not a comment), `,` joins elements, `{ x }` repeats, `n * x` is exactly
   --  n, `'x'` and `"x"` are strings without escapes, `? words ?` is a rule
   --  not written yet.  The line `dialect ebnf` does the same for one file.

   procedure Set_Dialect (Name : String);
   --  `--dialect=NAME`: bnf, ebnf, abnf, ybnf or hbnf, for every file.

   procedure Set_Root (Name : String);

   --  `statements`: the root rule is a list whose entries are statements,
   --  and the C parser reads the config one statement at a time, as
   --  parse.y's yyparse does.  A statement ends at a newline outside `{ }`
   --  (backslash-newline, and a next line starting with `{`, continue it).
   --  Each is lexed, parsed, bound and handed on before the next is read,
   --  a syntax error is reported and the parse goes on with the next
   --  statement, and only one statement's tokens are held at a time.
   function Statements return Boolean;

   --  `context types templates`: named sets of names the parser keeps while it
   --  reads (RFCPLAN.md decision 13).  `? types` asks, `%bind types += path`
   --  adds, `%scope` ends what is added after it with its rule, and a backtrack
   --  puts a context back as it was.
   function Context_Count return Natural;
   --  True when a `%where { }` or a `%bind { }` is written that names the node `n`: code that reads the tree.
   function Context_Code return Boolean;
   function Context_Name (K : Positive) return String;

   --  `macros varset`: a statement the named rule matches whole defines a
   --  macro, as parse.y's varset: its first token is the name, the tokens
   --  after `=` joined by spaces the value.  `$name` then expands, outside
   --  quotes and comments, to the value.  "" when absent.
   function Macros_Rule return String;

   --  `includes include`: a statement the named rule matches whole
   --  includes the file its last token names; the file's statements are
   --  read in its place.  "" when absent.
   function Includes_Rule return String;

   --  `keywords { all any anchor ... }`: the words the C lexer reserves, as
   --  parse.y's lookup() table does.  A letter-led literal in the table is a
   --  keyword: interned, refused as a `word`, dispatched on by id.  Any other
   --  literal matches a word by its text and reserves nothing, as parse.y's
   --  STRING compared with strcmp in an action.  A word in the table that no
   --  rule uses is still reserved.  Empty when the directive is absent, and
   --  then every letter-led literal is a keyword.
   function Keyword_Table return Word_Vectors.Vector;

   --  Whether a letter-led literal is a keyword at all.  It is where the grammar
   --  has words to keep it out of: some rule names `word` or `atom`, or the
   --  `keywords` directive lists some.  There it matches only as a whole word,
   --  so `in` never matches the front of `input`.  In a grammar with no words,
   --  an RFC's ABNF, a literal is the characters it spells and nothing more,
   --  and `"v"` matches the `v` of `v1.a`.
   function Keywords_Apply return Boolean;

   --  A literal of two or more characters that begins with a letter or `_`, in a grammar whose keywords do not apply (they match
   --  whole words by their own rule): in a phrase rule it is a whole word, and matches only where no letter, digit or `_` follows
   --  (`§26/34 & 51`).  A literal of one letter is a character (an alphabet).  The emitters add that the rule skips white space.
   function Boundary_Literal (Lit : String) return Boolean;

   --  A literal the word scanner matches: letter- or `_`-led, and in the keyword table when there is one.
   function Keyword_Literal (Lit : String) return Boolean;

   --  A core type: `str`, `atom`, `word`, `int`, `bool`, `flag`, `u8`.. and `i8`..
   function Core_Type_Name (Name : String) return Boolean;

   --  Does any phrase rule of Rules hold such a literal?  (A backend writes its whole-word matchers when it does.)
   function Uses_Boundary (Rules : Rule_Vectors.Vector) return Boolean;

end HBNF_Grammar;
