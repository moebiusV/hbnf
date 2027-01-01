pragma Ada_2022;

--  Copyright (c) 2026 David Walther
--
--  Permission to use, copy, modify, and/or distribute this software for any
--  purpose with or without fee is hereby granted, provided that the above
--  copyright notice and this permission notice appear in all copies.

with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with HBNF_Grammar;
with HBNF_Lookahead;
with HBNF_Shape;

--  HBNF_IR: the Tier-1 Parser IR (roadmap Phase 3.1; grammars/irops.hbnf is its grammar, hbnf-ir(5) its description).
--
--  A parser, as the code generators build it, is a tree of operations: a rule, a sequence, a choice, a literal, a call of another rule,
--  and so on.  This unit holds that tree and prints it as S-expressions, `(op atom... (child)...)`, which is the one text form every later
--  stage (layouts/, languages/) reads.  An atom is a symbol (`stmt`, `nocase`) or a quoted string (`"new"`); a node is its operation,
--  its atoms and its children, and nothing else, so a rewrite grammar can match on any part of it.
--
--  Step 1 (this unit): the tree, its printer, and `Dump`, which makes the tree of a grammar's rules as they are read, with no
--  optimisation decided yet.  The C generator does not use it until the later steps move its decisions here.
package HBNF_IR is

   subtype U is Ada.Strings.Unbounded.Unbounded_String;

   --  An atom: a symbol (printed as written) or a string (printed quoted, with the escapes of irops.hbnf).
   type Atom is record
      Text   : U;
      Quoted : Boolean := False;
   end record;

   package Atom_Vectors is new Ada.Containers.Vectors (Positive, Atom);

   type Node;
   type Node_Access is access Node;
   package Node_Vectors is new Ada.Containers.Vectors (Positive, Node_Access);

   type Node is record
      Op    : U;
      Atoms : Atom_Vectors.Vector;
      Kids  : Node_Vectors.Vector;
   end record;

   --  Building.
   function Make (Op : String) return Node_Access;
   procedure Sym (N : Node_Access; Text : String);
   procedure Str (N : Node_Access; Text : String);
   procedure Num (N : Node_Access; Value : Integer);
   procedure Add (N : Node_Access; Kid : Node_Access);

   --  The text form: one node per line when it has children, indented by two for each level; a node with atoms only stays on its line.
   function Image (N : Node_Access) return String;

   --  The tree of a grammar's rules: `(program (rule NAME ...)...)`, each rule's pattern as `seq`, `choice`, `lit`, `call` and the rest, with a
   --  repeat written `(repeat MIN MAX x)` (MAX `inf` when unbounded) and an option `(opt x)`.
   function Dump (Rules : HBNF_Grammar.Rule_Vectors.Vector) return Node_Access;

   --  `(rules (rule NAME [phrase] BODY)...)`: every rule's pattern as it is written, for what goes through it (a writer).  A rule
   --  with left recursion has `(left BASE TAIL)` for its body.
   function Patterns (Rules : HBNF_Grammar.Rule_Vectors.Vector) return Node_Access;

   --  The types of Rules as one tree, `(types (type NAME BODY)...)`, made once, and its use: after `Install_Program (Rules, T)`, `Enum_Type`,
   --  `Scalar_Type`, `Struct_Type`, `List_Type` and `Union_Type` look the types up in T (the tree a layout has passed over) instead of
   --  making them again, and `Dump` prints the same nodes.  A rule that is not the one installed for (another name, or a pattern of another
   --  length) is made afresh, so a vector of other rules is still right.  `Use_Program` is the two without a layout.
   function Program_Types (Rules : HBNF_Grammar.Rule_Vectors.Vector) return Node_Access;
   procedure Install_Program (Rules : HBNF_Grammar.Rule_Vectors.Vector; Types : Node_Access);
   procedure Use_Program (Rules : HBNF_Grammar.Rule_Vectors.Vector);

   --  The user's choices that change what a backend writes (`--spans`, `--parents`, `--ast`, `--ast-tools`, `--writer`): not decisions of
   --  the generator but of the person, so they are in the program as `(options spans writer)`, where a layout can read them.  The command line
   --  `Set_Option`s them before the program is made; once a program is installed, `Option` reads that program's, and before, the choices.
   procedure Set_Option (Name : String; On : Boolean := True);
   function Option (Name : String) return Boolean;

   --  Rule Idx as a choice of literals, or null when it is not one: `(literals (lit TEXT [nocase] MATCH)...)`, tried in the order
   --  written, the value being the place of the one that matched.  MATCH says where the literal may end: `word` (the whole word at the
   --  position is the literal), `boundary` (no word character may follow) or `bytes` (anywhere).
   function Literal_Choice (Rules : HBNF_Grammar.Rule_Vectors.Vector; Idx : Positive) return Node_Access;

   --  The type a rule that is a choice of literals makes, or null: `(enum (variant TEXT [N])...)`, the variants in the order written, N the
   --  number the author gave the alternative (`"icmp"@1`), left out when none was given.  The program holds it as `(type NAME (enum ...))`
   --  after the rules.  A backend names the variants in its own way and writes the type in its own idiom.
   function Enum_Type (Rules : HBNF_Grammar.Rule_Vectors.Vector; Idx : Positive) return Node_Access;
   function Variant_Literals (Enum : Node_Access) return HBNF_Shape.String_Vectors.Vector;
   function Variant_Value (Enum : Node_Access; K : Positive) return Integer;   --  -1: no number was given

   --  The type of a rule whose value is text or another rule's value, or null: `(text)` for a scanner, a token rule or a single
   --  element that is not a name, `(ref NAME)` for a single name.  The program holds it as `(type NAME (text))` or `(type NAME (ref OTHER))`.
   --  A backend picks the type it writes for text (a string) and for a reference (the other rule's type, in its own idiom).
   function Scalar_Type (Rules : HBNF_Grammar.Rule_Vectors.Vector; Idx : Positive) return Node_Access;

   --  The type of a rule that keeps fields, or null: `(struct (field NAME [list|partial])...)`, a field for each rule the pattern names (a name
   --  hidden from the tree has none), `list` when it is repeated, `partial` when only some alternatives of a choice hold it.  Not for a rule that is a choice of names only (a union), an enum,
   --  a scalar or a list.  A pattern that names a rule twice in one alternative has no type here: the backend refuses it, as it did.
   function Struct_Type (Rules : HBNF_Grammar.Rule_Vectors.Vector; Idx : Positive) return Node_Access;

   --  The type of a rule that is one repeated item, or null: `(list (ref NAME))` for a name, `(list (struct (field NAME [list])...))` for a
   --  group, `(list (text))` for anything else.  Item_Op says which: "ref", "struct" or "text".
   function List_Type (Rules : HBNF_Grammar.Rule_Vectors.Vector; Idx : Positive) return Node_Access;
   function Item_Op (List : Node_Access) return String;

   --  The type of a rule that is a choice of names only, or null: `(union (ref NAME)...)`, the names in the order written.  What a backend
   --  makes of it is its own: one value when every name has the same type, else a tagged one with a field for each name.
   function Union_Type (Rules : HBNF_Grammar.Rule_Vectors.Vector; Idx : Positive) return Node_Access;

   --  The names of a pattern that is a choice of names only (each branch one name, written once, or none), in order; empty when it is not.
   function Union_Refs (Els : HBNF_Grammar.Element_Vectors.Vector) return HBNF_Shape.String_Vectors.Vector;

   --  The fields each alternative of a choice holds, in the order of the alternatives: the `(alt (field NAME [list])...)` nodes of the rule's
   --  struct, union or list-item type, which the type holds when the pattern has an alternative (`a | b`); else one branch with every field.
   function Branch_Members (Rules : HBNF_Grammar.Rule_Vectors.Vector; Idx : Positive) return HBNF_Shape.Branch_Vectors.Vector;

   --  What `HBNF_Shape.Collect` gives for Els (the pattern of rule Idx, or a group in it), with the fields read from the rule's struct
   --  type when it has one.
   procedure Collect_Fields
     (Rules   : HBNF_Grammar.Rule_Vectors.Vector;
      Idx     : Positive;
      Els     : HBNF_Grammar.Element_Vectors.Vector;
      Members : in out HBNF_Shape.Member_Vectors.Vector;
      Lits    : in out HBNF_Shape.String_Vectors.Vector;
      Has_Alt : in out Boolean);

   --  What the core type Name reads: `string` (str), `bareword` (atom, word: not a keyword), `boolean` (bool, flag), or
   --  `signed N` / `unsigned N` for a number of N bits (int is `signed 64`).  "" for a name that is no core type.
   function Core_Kind (Name : String) return String;

   --  The scanners that take the place of the token rule Name while a grammar the parser switches to is in force:
   --  `(switched K RULE ...)`, the grammar's number and its rule, in ascending order of K; null when there are none.
   function Switched (Rules : HBNF_Grammar.Rule_Vectors.Vector; Name : String) return Node_Access;

   --  The frame a call from the rule Owner to the rule Name with the arguments Args gets: `(frame SLOTS ARITY (arg
   --  PART...)...)`, how many numbers Name's frame holds, how many of them are parameters, and each argument as written,
   --  in parts: `(text "...")`, or `(var K)` for the Owner's number K.  null when Name has no frame of its own.
   function Frame_Call (Owner, Name, Args : String) return Node_Access;

   --  A step that reads the rule or core type Name, with the arguments Args as written ("" for none).  A core type is
   --  `(scan TYPE KIND into NAME)`, KIND as Core_Kind has it.  A rule is `(call NAME YIELDS EMPTY [into NAME] ["ARGS"])`:
   --  YIELDS is `text` for a rule of characters, whose value is what it matched, and `tree` for any other; EMPTY is
   --  `may-be-empty` or `never-empty`; no `into` for a rule hidden from the tree, or when Kept is False.  A rule with a frame has its Frame_Call, from the rule Owner,
   --  and a `text` rule that a switch replaces its Switched list, last.
   function Reference_Step
     (Rules : HBNF_Grammar.Rule_Vectors.Vector; Owner, Name, Args : String; Kept : Boolean := True) return Node_Access;
   --  Rule Idx as a use of one other name, or null when it is not one: `(alias NAME core|rule ["ARGS"] [except OTHER])`.  `core`: a
   --  core type, scanned in place; `rule`: that rule, run with ARGS, and with `except` refused when OTHER matches exactly its text.
   function Alias_Of (Rules : HBNF_Grammar.Rule_Vectors.Vector; Idx : Positive) return Node_Access;

   --  Rule Idx as a scanner, or null when it is not one: `(native c CODE)`, hand-written code, or `(token [may-be-empty] [hidden]
   --  BODY)`, a rule of characters.  A scanner that matches nothing fails the rule unless it may be empty; a hidden rule's text is
   --  not wanted by anything.  May_Be_Empty is whether the rule can match the empty string (HBNF_Lookahead.Nullable_Set).
   function Scanner (Rules : HBNF_Grammar.Rule_Vectors.Vector; Idx : Positive; May_Be_Empty : Boolean) return Node_Access;

   --  Rule Idx as a plain run of literals and references, each exactly once, or null when it is not one: `(seq STEP...)`, the steps
   --  in order.  A step is `(skip)`, white space passed over; `(lit TEXT [nocase] MATCH)`; `(scan TYPE into NAME)`, a core type; or
   --  `(call NAME [into NAME] ["ARGS"] [skip-back-if-empty])`, another rule, its value kept when `into` is there; or `(bol)` and
   --  `(eol)`, tests of where the position is that consume nothing; `(as TAG)`, which keeps where the step before it began and how
   --  long its text is, as TAG; and `(same TAG [front "TEXT" word|bytes] [nocase])`, the text kept as TAG again, here, after the
   --  front text if there is one; and the contexts: `(in-ctx NAME)` / `(not-in-ctx NAME)`, a test that the text of the step before is (not)
   --  in the context NAME; `(add SET TAG)` / `(remove SET TAG)`, the text kept as TAG goes into the context SET or out of it;
   --  `(bind NAME "FIELD.PATH")`, the value of that field goes into the context NAME; and `(scope)`, what is bound after it ends with
   --  the run of steps it is in.  With
   --  `skip-back-if-empty` the white space the step before passed is given back when the rule matched nothing.
   function Plain_Sequence (Rules : HBNF_Grammar.Rule_Vectors.Vector; Idx : Positive) return Node_Access;

   --  A set of bytes, and its text form: hexadecimal bytes and ranges with blanks between, `30-39 3c`.
   type Byte_Set is array (0 .. 255) of Boolean;
   function Image_Of (T : Byte_Set) return String;
   function Set_Of (Text : String) return Byte_Set;

   --  What the branch B of the choice Els can begin with.  Starts: its first byte, when Has_Starts (else anything).  Guard: the same
   --  with both cases of a letter, when Has_Guard (a set that leaves some byte out).  Second: its second byte, when Has_Second.
   procedure Branch_Bytes
     (Rules : HBNF_Grammar.Rule_Vectors.Vector; La : HBNF_Lookahead.Analysis;
      Els : HBNF_Grammar.Element_Vectors.Vector; B : HBNF_Lookahead.Bounds;
      Starts : out Byte_Set; Has_Starts : out Boolean; Guard : out Byte_Set; Has_Guard : out Boolean;
      Second : out Byte_Set; Has_Second : out Boolean);

   --  The set with both cases of each letter.
   function Both_Cases (T : Byte_Set) return Byte_Set;

   --  Rule Idx as an ordered choice of plain runs, or null when it is not one: `(choose ITEM...)`, an item being
   --  `(branch N [starts BYTES] [then BYTES] (seq STEP...))` or `(shared (seq STEP...) ITEM...)`, alternatives that begin alike:
   --  the shared steps once, then each item tried from just after them.  A backend may flatten that (Flattened).  The branches are tried in the order written; one that fails gives back its position, the contexts it
   --  bound and what its `into`s set.  N is the branch as written.  `starts` and `then` are hints: the bytes the first and second
   --  can be (both cases are meant for a letter); a backend that ignores them is still correct.
   --  A choice of single names (`x = int | i64`) is this node too, each branch one `call` or `scan`: a backend may read it as a
   --  value, the first that matches (a union), or as fields.  Not yet here: `/` guards.
   function Plain_Choice
     (Rules : HBNF_Grammar.Rule_Vectors.Vector; La : HBNF_Lookahead.Analysis; Idx : Positive) return Node_Access;

   --  A `choose` with every `shared` written out: the branches in the order written, each with all its steps.
   function Flattened (Choice : Node_Access) return Node_Access;

   --  A rule that is one repeated item, or null when it is not one of these: `(list MIN MAX|inf [empty-ok] BODY)`.  BODY is what
   --  one entry reads: `(seq [(skip)] (call NAME ["ARGS"]))` or `(seq [(skip)] (scan TYPE))`, the entry being that value, or a
   --  `choose` for a group, whose `into`s are the entry's fields.  With `empty-ok` the body can match nothing: an iteration may
   --  begin at the end of the text, and one that reads nothing is the last.  Left recursion, written as a loop, is
   --  `(left-loop (choose BASE...) (choose TAIL...))`: the first entry is a base, each later one a tail; N in a branch is still
   --  the alternative as written in the rule.
   function Plain_List
     (Rules : HBNF_Grammar.Rule_Vectors.Vector; La : HBNF_Lookahead.Analysis; Idx : Positive) return Node_Access;

   --  The test `!x` / `&x` of element E of rule R, as `(not ALT...)` / `(ahead ALT...)`: each ALT a `(seq STEP...)` of `lit`, `scan` and
   --  `call` steps (none keeps a value) with `(skip)` between them in a phrase rule.  Nothing is consumed; in a phrase rule the
   --  test is made where the step before ended and, if blanks stood there, again after them.
   function Look_Of (Rules : HBNF_Grammar.Rule_Vectors.Vector; R : HBNF_Grammar.Rule; E : HBNF_Grammar.Element_Access) return Node_Access;

   --  The first string atom of a node, and the atom after the symbol S ("" when there is none).
   function Quoted_Text (N : Node_Access) return String;
   function Word_After (N : Node_Access; S : String) return String;

   --  Reading a node: its operation, its atom I ("" past the end) and whether one of its atoms is the symbol S.
   function Op (N : Node_Access) return String;
   --  `=> template`, `=>> template`: (reread restart|continue PART... [(with TAG ATTR TAG2)] [(hiding TAG)])
   function Reread_Step (E : HBNF_Grammar.Element_Access) return Node_Access;

   --  `->> template` is (tree PART...), `-> template` (yield PART...), the parts as in a `reread`
   function Template_Step (E : HBNF_Grammar.Element_Access) return Node_Access;

   --  The steps of a `seq` that read or test something, an any-order group followed by what its members read: one for each
   --  element of the rule the sequence came from.
   function Elements (Seq : Node_Access) return Node_Vectors.Vector;

   --  (fact "attr" "tag" "tag2"), (fact-inc "attr" "tag" "K"), (fact-test "attr" "tag" "op" "K") or (value-test "condition")
   function Fact_Step (E : HBNF_Grammar.Element_Access) return Node_Access;

   --  What a rule with numbers in a frame does: (spaces "count"), (guard "condition"), (column "name"), (number "name") and
   --  (column-test "condition")
   function Frame_Step (E : HBNF_Grammar.Element_Access) return Node_Access;

   --  (switch "grammar"), (switch-tag "tag"), (grammar-is [not] "names"), (intersect (call ...)) or
   --  (one-of (lit "text" [nocase]) (call "rule" "args")...)
   function Switch_Step (E : HBNF_Grammar.Element_Access) return Node_Access;

   --  `%exit`: (exit "context" [(filter "attr" "op" "K")] (does N "code") | (holds N "code") | (counts "attr" "op" "K"))
   function Exit_Step (E : HBNF_Grammar.Element_Access) return Node_Access;

   --  A rule that has a value or runs an %emit:  (valued (local "rule")... ITEM).  ITEM is (seq ITEM...), (alts CHOICE...),
   --  (repeat MIN MAX|inf [(enter LO HI...)] ITEM), (lit "x" [nocase] (seq step...)), (name "rule" "args" (seq step...)),
   --  (emit "code"), (scope ITEM), (any-order ...) or (element K N), the N elements from Parts (K) that are not said here.
   --  CHOICE is (branch [(on LO HI...)] ITEM) or (shared ITEM CHOICE...).  Null when the rule has no value.
   function Valued_Body
     (Rules : HBNF_Grammar.Rule_Vectors.Vector; La : HBNF_Lookahead.Analysis; Idx : Positive;
      Parts : in out HBNF_Grammar.Element_Vectors.Vector) return Node_Access;

   function Text (N : Node_Access; I : Positive) return String;
   function Has (N : Node_Access; S : String) return Boolean;

end HBNF_IR;
