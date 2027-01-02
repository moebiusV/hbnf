pragma Ada_2022;

with Ada.Characters.Handling;
with Ada.Environment_Variables;
with HBNF_Lookahead;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Containers.Indefinite_Hashed_Sets;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Containers.Ordered_Maps;
with System.Storage_Elements;
with Ada.Strings.Hash;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;
with Ada.Directories;
with Ada.Text_IO;
with GNAT.OS_Lib;

package body HBNF_Grammar is


   --  Blanks, then `(`, from position I of T: `where (col = 6)` (the lexer's test).
   function Open_Paren_After_Blank (T : String; I : Natural) return Boolean is
      J : Natural := I;
   begin
      while J <= T'Last and then T (J) in ' ' | ASCII.HT loop
         J := J + 1;
      end loop;
      return J > I and then J <= T'Last and then T (J) = '(';
   end Open_Paren_After_Blank;

   --  The index just after the word W when it is the next text after the blanks from I of T, as a whole word; 0 when not.
   function Next_Word_End (T : String; I : Natural; W : String) return Natural is
      J : Natural := I;
   begin
      while J <= T'Last and then T (J) in ' ' | ASCII.HT loop
         J := J + 1;
      end loop;
      if J + W'Length - 1 <= T'Last and then T (J .. J + W'Length - 1) = W
        and then (J + W'Length > T'Last
                  or else T (J + W'Length) not in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-')
      then
         return J + W'Length;
      end if;
      return 0;
   end Next_Word_End;

   --  After the blanks from I of T a digit begins: the count of `choose` and `permute`.
   function Count_After (T : String; I : Natural) return Boolean is
      J : Natural := I;
   begin
      while J <= T'Last and then T (J) in ' ' | ASCII.HT loop
         J := J + 1;
      end loop;
      return J > I and then J <= T'Last and then T (J) in '0' .. '9';
   end Count_After;

   --  The marker's Code of a pick is `P:min:max` or `C:min:max`.
   function Pick_Kind (E : Element_Access) return Character is
      C : constant String := To_String (E.Code);
   begin
      return (if C'Length > 1 and then C (C'First) in 'P' | 'C' | 'S' and then C (C'First + 1) = ':' then C (C'First) else ' ');
   end Pick_Kind;

   function Pick_Part (E : Element_Access; Which : Positive) return Natural is
      C : constant String := To_String (E.Code);
      Seen : Natural := 0;
      From : Natural := 0;
      R    : Natural := 0;
   begin
      for I in C'Range loop
         if C (I) = ':' then
            Seen := Seen + 1;
            From := I + 1;
            if Seen = Which then
               exit;
            end if;
         end if;
      end loop;
      if From = 0 then
         return 0;     --  `all of`, `some of` and `any of` have no count
      end if;
      for I in From .. C'Last loop
         exit when C (I) not in '0' .. '9';
         R := R * 10 + Character'Pos (C (I)) - Character'Pos ('0');
      end loop;
      return R;
   end Pick_Part;

   function Pick_Min (E : Element_Access) return Natural is (Pick_Part (E, 1));
   function Pick_Max (E : Element_Access) return Natural is (Pick_Part (E, 2));

   --  After the blanks from I of T a name or a `(` begins: what `in S`, `one of ( ... )` and `intersect y` take.  The words `in`, `not in`,
   --  `one of` and `intersect` have the one meaning (CONTEXTS section 29): a grammar with a rule of one of those names renames it.
   function Dollar_After (T : String; I : Natural) return Boolean is
      J : Natural := I;
   begin
      while J <= T'Last and then T (J) in ' ' | ASCII.HT loop
         J := J + 1;
      end loop;
      return J > I and then J < T'Last and then T (J) = '$';
   end Dollar_After;

   function Operand_After (T : String; I : Natural) return Boolean is
      J : Natural := I;
   begin
      while J <= T'Last and then T (J) in ' ' | ASCII.HT loop
         J := J + 1;
      end loop;
      return J > I and then J <= T'Last
        and then (T (J) in 'a' .. 'z' | 'A' .. 'Z' | '_' | '(' | '<');
   end Operand_After;


   --  Labels of alternatives, by the address of the element they sit on.
   package Label_Maps is new Ada.Containers.Ordered_Maps
     (Key_Type => System.Storage_Elements.Integer_Address,
      Element_Type => Unbounded_String,
      "<" => System.Storage_Elements."<");
   Label_Table : Label_Maps.Map;

   function Key (E : Element_Access) return System.Storage_Elements.Integer_Address
   is (System.Storage_Elements.To_Integer (E.all'Address));

   function Label_Of (E : Element_Access) return String is
      C : constant Label_Maps.Cursor := Label_Table.Find (Key (E));
   begin
      return (if Label_Maps.Has_Element (C)
              then To_String (Label_Maps.Element (C)) else "");
   end Label_Of;

   procedure Set_Label (E : Element_Access; Name : String) is
   begin
      Label_Table.Include (Key (E), To_Unbounded_String (Name));
   end Set_Label;

   --  Schema-level metadata gathered by Parse.  A directive is one of two
   --  kinds (RFCPLAN.md decision 5):
   --  - per file: `language`, the language of the file's own code blocks;
   --  - whole parser: the rest.  Any file may set one; two settings that
   --    differ are refused (Set_Directive), `keywords` lists merge, and
   --    code blocks are joined in include order.
   --  Schema_Language is the language of the file read last, which is the
   --  top-level one (its includes are read before it).
   Schema_Language : Unbounded_String := To_Unbounded_String ("C");

   --  The state `%emit` changes, which a retry puts back (`rollback { tape_n }`).
   Rollback_Text : Unbounded_String;

   --  `layout ast|tape|NAME` (or --layout=): the data structure the parser builds.  A NAME other than
   --  ast and tape is a directory layouts/NAME of the layouts directory (layout.hbnf), which a grammar fragment reads
   --  as an include: its prologue, its layout_ops, its epilogue.
   Layout_Text  : Unbounded_String := To_Unbounded_String ("ast");
   Layout_Given : Boolean := False;
   Layout_Dir   : Unbounded_String;
   In_Layout    : Natural := 0;     --  while a layout file (or what it includes) is being read

   --  The `{ ... }` code blocks before the rules (preamble) and after them
   --  (epilogue), each with the language of the file it came from, in
   --  include order.
   type Code_Piece is record
      Lang : Unbounded_String;
      Code : Unbounded_String;
   end record;
   package Piece_Vectors is new Ada.Containers.Vectors (Positive, Code_Piece);
   Preamble_Pieces : Piece_Vectors.Vector;
   Epilogue_Pieces : Piece_Vectors.Vector;

   Type_Prefix_Code : Unbounded_String := Null_Unbounded_String;
   List_Head_Code    : Unbounded_String := Null_Unbounded_String;
   List_Entry_Code   : Unbounded_String := Null_Unbounded_String;
   List_Init_Code    : Unbounded_String := Null_Unbounded_String;
   List_Append_Code  : Unbounded_String := Null_Unbounded_String;
   List_Foreach_Code : Unbounded_String := Null_Unbounded_String;
   List_First_Code   : Unbounded_String := Null_Unbounded_String;
   List_Next_Code    : Unbounded_String := Null_Unbounded_String;
   List_Relink_Code  : Unbounded_String := Null_Unbounded_String;
   List_Key_Code     : Unbounded_String := Null_Unbounded_String;   --  not an operation: @key@ in the others
   List_Generate_Code : Unbounded_String := Null_Unbounded_String;  --  once per list type, after its structs

   --  `statements`, `macros <rule>`, `includes <rule>`: how the C parser
   --  reads a config (see the spec).
   Statements_On   : Boolean := False;
   --  The line of the last `include` in the file being read; a code block after it, before any
   --  rule, belongs to the end of the file (the included rules come first), not the start.
   Epilogue_After_Line : Natural := 0;
   --  The blocks (`"""`) the lexer has read.  In the text of a consequence a block is SOH, its number, STX.
   package Block_Vectors is new Ada.Containers.Vectors (Positive, Part_Vectors.Vector, Part_Vectors."=");
   Blocks          : Block_Vectors.Vector;

   Context_Words   : Word_Vectors.Vector;
   Facts_Seen      : Boolean := False;     --  a fact or a template that reads one
   Scopes_Seen     : Boolean := False;     --  a named scope: `%scope(N)`, `within N`, `%import N`
   Group_Depth     : Natural := 0;         --  how many groups and options the reader is inside
   Reread_Seen     : Boolean := False;     --  a rewrite, `=> template` or `=>> template`
  Rewind_Seen     : Boolean := False;     --  one that rewinds, `=>>`
  Continue_Seen   : Boolean := False;     --  one that goes on reading, `=>`
   Tree_Seen       : Boolean := False;     --  a tree rewrite, `-> template`
   Yield_Seen      : Boolean := False;     --  a text rewrite, `-> template`
   Nested_Tree     : Unbounded_String;     --  the first rule whose `->` tags something that another `->` rewrites, or null
   Ctx_Code        : Boolean := False;   --  a `%where { }` or a `%bind { }` is written somewhere

   --  Whether the code of a `%where { }` or `%bind { }` names the node (`n`, not `x.n` or `p->n`): only code that
   --  does reads the tree, and needs its strings as C strings and its nodes as they are written.
   function Reads_Node (Code : String) return Boolean is
      I : Natural := Code'First;
   begin
      while I <= Code'Last loop
         if Code (I) = '/' and then I < Code'Last and then Code (I + 1) = '*' then
            I := I + 2;                       --  a comment
            while I < Code'Last and then not (Code (I) = '*' and then Code (I + 1) = '/') loop
               I := I + 1;
            end loop;
            I := I + 2;
         elsif Code (I) = '/' and then I < Code'Last and then Code (I + 1) = '/' then
            while I <= Code'Last and then Code (I) /= ASCII.LF loop
               I := I + 1;
            end loop;
         elsif Code (I) = '"' or else Code (I) = ''' then
            declare
               Q : constant Character := Code (I);   --  a string or a character literal
            begin
               I := I + 1;
               while I <= Code'Last and then Code (I) /= Q loop
                  I := I + (if Code (I) = '\' then 2 else 1);
               end loop;
               I := I + 1;
            end;
         elsif Code (I) in 'a' .. 'z' | 'A' .. 'Z' | '_' then
            declare
               B : constant Natural := I;
            begin
               while I <= Code'Last
                 and then Code (I) in 'a' .. 'z' | 'A' .. 'Z' | '_' | '0' .. '9'
               loop
                  I := I + 1;
               end loop;
               if I - B = 1 and then Code (B) = 'n'
                 and then not (B > Code'First
                               and then (Code (B - 1) = '.' or else Code (B - 1) = '>'))
               then
                  return True;
               end if;
            end;
         else
            I := I + 1;
         end if;
      end loop;
      return False;
   end Reads_Node;
   Macros_Name     : Unbounded_String := Null_Unbounded_String;
   Includes_Name   : Unbounded_String := Null_Unbounded_String;

   --  `keywords { ... }`: the reserved words (empty: every letter-led
   --  literal is one).
   Keyword_Words   : Word_Vectors.Vector;

   --  `action name { code }` directives waiting for their rule: a binding
   --  file attaches actions to rules an included grammar defines, so they
   --  are resolved once the includes are merged (Parse_File).
   type Attach is record
      Name : Unbounded_String;
      Code : Unbounded_String;
      File : Unbounded_String;   --  where it is written, for messages
      Line : Positive := 1;
   end record;
   package Attach_Vectors is new Ada.Containers.Vectors (Positive, Attach);
   Pending_Actions : Attach_Vectors.Vector;

   --  Parse_File nesting: 0 outside any call, 1 for the top-level schema.
   File_Depth : Natural := 0;

   --  Does any rule name `word` or `atom`?
   function Names_A_Word (Rules : Rule_Vectors.Vector) return Boolean is
      function Names_Word (Els : Element_Vectors.Vector) return Boolean is
        (for some E of Els =>
           (E.Kind = Name and then To_String (E.Name) in "word" | "atom")
           or else (E.Kind = Group and then Names_Word (E.Items)));
   begin
      return (for some R of Rules => Names_Word (R.Pattern));
   end Names_A_Word;

   --  The whole text of the last schema error.  GNAT keeps only the first
   --  200 characters of an exception's message, and a message that quotes
   --  its line, or lists several problems, runs longer (Error_Message).
   Full_Error : Unbounded_String := Null_Unbounded_String;

   procedure Fail (Msg : String) with No_Return;

   procedure Fail (Msg : String) is
   begin
      Full_Error := To_Unbounded_String (Msg);
      raise Parse_Error with Msg;
   end Fail;

   function Error_Message (E : Ada.Exceptions.Exception_Occurrence)
     return String
   is
      M : constant String := Ada.Exceptions.Exception_Message (E);
   begin
      if Length (Full_Error) >= M'Length
        and then Slice (Full_Error, 1, M'Length) = M
      then
         return To_String (Full_Error);
      end if;
      return M;
   end Error_Message;

   --  =====================================================================
   --  Warnings (see the spec).  A warning goes to standard error and is
   --  counted; Werror makes the caller fail at the end rather than here, so
   --  every warning in a schema is reported before anything stops.
   --  =====================================================================

   package Key_Sets is new Ada.Containers.Indefinite_Hashed_Sets
     (Element_Type        => String,
      Hash                => Ada.Strings.Hash,
      Equivalent_Elements => "=");

   Warn_Count : Natural := 0;
   Warn_Keys  : Key_Sets.Set;

   --  The rules declared `hidden`: by the name they were written with (a
   --  hyperrule's family) and by the name of each instance made from one.
   Hidden_Bases : Key_Sets.Set;

   --  The rules declared `phrase`: blanks are skipped between their parts even where they hold only text (a rule that is only
   --  plain text with an option or a group is otherwise a token, `ver = DIG [ "." DIG ]`).  Where each was written, for messages.
   Phrase_Bases : Key_Sets.Set;
   Enum_Targets : Key_Sets.Set;     --  the text rules a bit field is typed by (`sub:4 of op-code`)
   Phrase_Used  : Key_Sets.Set;     --  the hyperrules named in `phrase` that made an instance (they have no rule of their own)

   --  The rules declared `flat`: under `layout tape` they keep their children and write no node.
   Flat_Bases : Key_Sets.Set;

   --  The C type of the value a rule has (`name :: type = ...`, RFCPLAN.md step 15), by rule name
   --  with its parameters left off.
   package Value_Type_Maps is new
     Ada.Containers.Indefinite_Hashed_Maps (String, String, Ada.Strings.Hash, "=");
   Value_Types : Value_Type_Maps.Map;
   Phrase_At   : Value_Type_Maps.Map;     --  where each `phrase` name was written, "line:col"
   Hidden_Rules : Key_Sets.Set;
   Pat_Instances : Key_Sets.Set;     --  the rules made from a parameterised rule with a pattern or a literal as an argument

   function Value_Type (Rule_Name : String) return String is
      Base : Natural := Rule_Name'First;
   begin
      while Base <= Rule_Name'Last and then Rule_Name (Base) /= '(' loop
         Base := Base + 1;
      end loop;
      return (if Value_Types.Contains (Rule_Name (Rule_Name'First .. Base - 1))
              then Value_Types.Element (Rule_Name (Rule_Name'First .. Base - 1)) else "");
   end Value_Type;

   function Is_Hidden (Nm : String) return Boolean is
     (Hidden_Rules.Contains (Nm) or else Hidden_Bases.Contains (Nm));
   Werror_On  : Boolean := False;

   procedure Warn (Where, Text : String) is
   begin
      Warn_Count := Warn_Count + 1;
      Ada.Text_IO.Put_Line
        (Ada.Text_IO.Standard_Error,
         "hbnf: " & (if Where = "" then "" else Where & ": ")
         & "warning: " & Text);
   end Warn;

   --  Said once for a place, however many times the rule is looked at.
   procedure Lint (Key, Text : String) is
   begin
      if Warn_Keys.Contains ("lint:" & Key) then
         return;
      end if;
      Warn_Keys.Insert ("lint:" & Key);
      Ada.Text_IO.Put_Line
        (Ada.Text_IO.Standard_Error, "hbnf: " & Text);
   end Lint;

   procedure Warn_Once (Key, Where, Text : String) is
   begin
      if Warn_Keys.Contains (Key) then
         return;
      end if;
      Warn_Keys.Insert (Key);
      Warn (Where, Text);
   end Warn_Once;

   Lint_On : Boolean := False;

   procedure Set_Lint (On : Boolean) is
   begin
      Lint_On := On;
   end Set_Lint;

   function Warnings return Natural is (Warn_Count);

   procedure Reset_Warnings is
   begin
      Warn_Count := 0;
      Warn_Keys.Clear;
      Hidden_Bases.Clear;
      Flat_Bases.Clear;
      Value_Types.Clear;
      Hidden_Rules.Clear;
      Phrase_Bases.Clear;
      Phrase_Used.Clear;
      Enum_Targets.Clear;
      Phrase_At.Clear;
      Pat_Instances.Clear;
   end Reset_Warnings;

   procedure Set_Werror (On : Boolean) is
   begin
      Werror_On := On;
   end Set_Werror;

   function Werror return Boolean is (Werror_On);

   --  The file Parse is reading ("" for Parse (Text)), for messages, and
   --  the line of its first rule (0 before one), which no include may
   --  follow.
   Current_File    : Unbounded_String := Null_Unbounded_String;
   First_Rule_Line : Natural := 0;

   --  The first rule the file Parse read defines with `=` that no file
   --  read before it defines ("" when there is none): its root.
   First_Defined : Unbounded_String := Null_Unbounded_String;

   --  Include once: the files read so far, by resolved path.
   package Path_Sets is new Ada.Containers.Indefinite_Hashed_Sets
     (String, Ada.Strings.Hash, "=");
   Seen_Files : Path_Sets.Set;

   package Name_Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);
   Plain_Yes, Plain_No : Name_Sets.Set;   --  Is_Char_Rule_Plain, per rule count
   Wide_Yes : Name_Sets.Set;              --  of those, the rules read as text only because of Scan_Look
   Scan_Look : Boolean := False;          --  Set_Scan_Look
   Tail_Loop : Boolean := True;           --  Set_Tail_Loop: right (tail) recursion is read as a loop

   --  `include "file" as x`: the file's rules live in the scope `x`, a rule
   --  `statement` of it being the rule `x--statement` for everything after
   --  the lexer (the name is a legal identifier in every backend, and Spelled
   --  gives `x.statement` back for a message).  A scope nests (`a--b`).
   --  Scope_Stack is the scopes open while a file is read, outermost first;
   --  Scope_Defs holds, for each scope that was ever open, the names its files
   --  define (found before the files are read, so a name used before its
   --  definition resolves too).
   type Scope_Info is record
      Prefix : Unbounded_String;   --  "a--b"
   end record;
   package Scope_Vectors is new Ada.Containers.Vectors (Positive, Scope_Info);
   package Defs_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (String, Path_Sets.Set, Ada.Strings.Hash, "=", Path_Sets."=");
   package Sorted_Names is new Ada.Containers.Indefinite_Ordered_Sets (String);
   Scope_Stack   : Scope_Vectors.Vector;
   Scope_Defs    : Defs_Maps.Map;
   --  The scope the next Parse_File opens (set by the include line that names it).
   Pending_Scope : Unbounded_String := Null_Unbounded_String;
   --  Where each scoped rule is defined (file:line), for messages.
   package Where_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (String, String, Ada.Strings.Hash, "=");
   Rule_Where    : Where_Maps.Map;

   Scope_Sep : constant String := "--";

   --  `^.name` written in a grammar included `as` a scope, where the including grammar is the root:
   --  the rule is the plain `name`, which must exist when every file is read.
   type Up_Root_Ref is record
      Base, Scope, Written, Where : Unbounded_String;
   end record;
   package Up_Root_Vectors is new Ada.Containers.Vectors (Positive, Up_Root_Ref);
   Up_Root_Refs : Up_Root_Vectors.Vector;

   --  `=> grammar(x)`: the scopes some alternative switches to by name
   --  (Switch_Static), whether one switches to a scope named by matched text
   --  (any scope then may be a target), and whether a switch is used at all.
   Switch_Seen   : Boolean := False;
   Tag_Switch    : Boolean := False;
   Backref_Seen  : Boolean := False;
   Ups_Done      : array (1 .. 2) of Boolean := (others => False);   --  Resolve_Ups, per phase
   function Uses_Backref return Boolean is (Backref_Seen);

   --  This file's `charset "NAME"` (set by Parse, read by Parse_File), and the root file's.
   File_Charset_Name : Unbounded_String := Null_Unbounded_String;
   Root_Charset_Name : Unbounded_String := Null_Unbounded_String;
   function Root_Charset return String is (To_String (Root_Charset_Name));
   Switch_Static : Path_Sets.Set;

   function Name_Start_Char (C : Character) return Boolean is
     (C in 'a' .. 'z' | 'A' .. 'Z' | '_');
   function Name_Char_Ok (C : Character) return Boolean is
     (Name_Start_Char (C) or else C in '0' .. '9' | '-');

   function Scope_Prefix return String is
     (if Scope_Stack.Is_Empty then ""
      else To_String (Scope_Stack.Last_Element.Prefix));

   function Child_Prefix (Scope : String) return String is
     (if Scope = "" then Scope_Prefix
      elsif Scope_Prefix = "" then Scope
      else Scope_Prefix & Scope_Sep & Scope);

   --  A file is read once per scope it is included in.
   function Seen_Key (Resolved_Path, Prefix : String) return String is
     (if Prefix = "" then Resolved_Path else Resolved_Path & "|" & Prefix);

   --  `a--b` as the author writes it: `a.b`.
   function Dotted (Mangled : String) return String is
      R : Unbounded_String;
      I : Natural := Mangled'First;
   begin
      while I <= Mangled'Last loop
         if I < Mangled'Last and then Mangled (I .. I + 1) = Scope_Sep then
            Append (R, '.');
            I := I + 2;
         else
            Append (R, Mangled (I));
            I := I + 1;
         end if;
      end loop;
      return To_String (R);
   end Dotted;

   --  Each whole-parser directive set so far (`layout_ops init` for one list
   --  operation), with its value and where it was set.
   type Setting is record
      Value : Unbounded_String;
      File  : Unbounded_String;
      Line  : Positive := 1;
      Weak  : Boolean := False;   --  set by a layout file: another file, or the grammar, may change it
   end record;
   package Setting_Maps is new Ada.Containers.Indefinite_Ordered_Maps
     (String, Setting);
   Settings : Setting_Maps.Map;

   --  Set a whole-parser directive: Target gets Value unless another file,
   --  or this one, already set Name to something else.
   procedure Set_Directive
     (Target : in out Unbounded_String; Name, Value : String; Line : Positive)
   is
      C : constant Setting_Maps.Cursor := Settings.Find (Name);

      function Where (F : Unbounded_String; L : Positive) return String is
        ((if F = Null_Unbounded_String then "line " else To_String (F) & ":")
         & Integer'Image (L) (2 .. Integer'Image (L)'Last));
   begin
      if Setting_Maps.Has_Element (C) then
         declare
            Was : constant Setting := Setting_Maps.Element (C);
         begin
            if To_String (Was.Value) /= Value and then Was.Weak and then In_Layout = 0 then
               --  the grammar changes what a layout set: the layout is specialised
               Settings.Replace
                 (Name, Setting'(Value => To_Unbounded_String (Value), File => Current_File,
                                 Line => Line, Weak => False));
            elsif To_String (Was.Value) /= Value and then not Was.Weak and then In_Layout > 0 then
               return;        --  a layout does not undo what the grammar said
            elsif To_String (Was.Value) /= Value and then Was.Weak then
               Settings.Replace      --  a layout over a layout: the later one
                 (Name, Setting'(Value => To_Unbounded_String (Value), File => Current_File,
                                 Line => Line, Weak => True));
            elsif To_String (Was.Value) /= Value then
               raise Parse_Error with
                 Integer'Image (Line) & ": `" & Name & "` is set here to `"
                 & Value & "` and at " & Where (Was.File, Was.Line)
                 & " to `" & To_String (Was.Value) & "`; it describes the "
                 & "one generated parser, so it can have one value";
            end if;
         end;
      else
         Settings.Insert
           (Name, Setting'(Value => To_Unbounded_String (Value),
                           File  => Current_File,
                           Line  => Line,
                           Weak  => In_Layout > 0));
      end if;
      Target := To_Unbounded_String (Value);
   end Set_Directive;

   --  A rule's place in a rule list, by name (0 where Finish finds more
   --  than one).
   package Index_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (String, Natural, Ada.Strings.Hash, "=");

   --  The named domains of a file: `level ::= 1..17`.  The body is
   --  kept as written (comments out); Expand_Params reads it where a parameter
   --  says `N in level`.
   package Domain_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (String, String, Ada.Strings.Hash, "=");
   Domain_Bodies : Domain_Maps.Map;
   Domains_Used  : Index_Maps.Map;        --  the domains a parameter names
   --  A context named where none is declared (`%bind C += x`, `x ? C`), with where it was first
   --  named: it is a rule parameter, until the expansion of the hyperrules says it is not.
   package Pending_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, String);
   Ctx_Pending   : Pending_Maps.Map;

   --  Where a literal stood among its rule's alternatives as written, for a
   --  rule whose alternatives the reader put in another order to match them
   --  (`/`, longest first).  Key: rule NUL literal.  See Enum_Rank.
   package Rank_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (String, Natural, Ada.Strings.Hash, "=");
   Enum_Ranks : Rank_Maps.Map;

   --  Code and declarations of the bit layer (see Split_Wire).
   package Text_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (String, String, Ada.Strings.Hash, "=");
   Emit_Table      : Text_Maps.Map;      --  rule -> its %emit code
   Wire_Store      : Rule_Vectors.Vector;
   Wire_Root_Flag  : Boolean := False;

   function Is_Wire_Rule (Name : String) return Boolean is
   begin
      for R of Wire_Store loop
         if To_String (R.Name) = Name then
            return True;
         end if;
      end loop;
      return False;
   end Is_Wire_Rule;

   function Wire_Rules return Rule_Vectors.Vector is (Wire_Store);
   function Wire_Root return Boolean is (Wire_Root_Flag);

   function Emit_Code (Rule_Name : String) return String is
     (if Emit_Table.Contains (Rule_Name) then Emit_Table (Rule_Name) else "");

   function Enum_Value (Rule_Name, Literal : String) return Integer is
      C : constant Rank_Maps.Cursor :=
        Enum_Ranks.Find (Rule_Name & ASCII.NUL & Literal);
   begin
      return (if Rank_Maps.Has_Element (C) then Rank_Maps.Element (C) else -1);
   end Enum_Value;

   function Enum_Order (Values : Value_Array) return Order_Array is
      Result : Order_Array (Values'Range) :=
        [for K in Values'Range => K - Values'First + 1];
   begin
      if Values'Length = 0 or else Values (Values'First) < 0 then
         return Result;
      end if;
      --  A stable insertion sort by value; the lists are dense and nearly in
      --  order when they are long.
      for K in Values'First + 1 .. Values'Last loop
         declare
            Item : constant Positive := Result (K);
            J    : Integer := K - 1;
         begin
            while J >= Values'First
              and then Values (Values'First + Result (J) - 1)
                       > Values (Values'First + Item - 1)
            loop
               Result (J + 1) := Result (J);
               J := J - 1;
            end loop;
            Result (J + 1) := Item;
         end;
      end loop;
      return Result;
   end Enum_Order;

   function Enum_Init
     (Values : Value_Array; Order : Order_Array; J : Positive) return String
   is
      First : constant Integer := Values'First;
   begin
      if Values'Length = 0 or else Values (First) < 0 then
         return "";
      end if;
      declare
         V    : constant Integer := Values (First + Order (Order'First + J - 1) - 1);
         Prev : constant Integer :=
           (if J = 1 then 0
            else Values (First + Order (Order'First + J - 2) - 1) + 1);
      begin
         return (if V = Prev then "" else " =" & Integer'Image (V));
      end;
   end Enum_Init;

   function Enum_Sparse (Values : Value_Array; Order : Order_Array)
     return Boolean is
   begin
      for J in 1 .. Values'Length loop
         if Enum_Init (Values, Order, J) /= "" then
            return True;
         end if;
      end loop;
      return False;
   end Enum_Sparse;

   function Enum_Max (Values : Value_Array) return Natural is
      M : Natural := 0;
   begin
      for V of Values loop
         M := Natural'Max (M, Natural'Max (V, 0));
      end loop;
      return M;
   end Enum_Max;

   --  Add R to Rules.  A later `=` overrides: a rule already there with
   --  R's name is replaced in its place, so an overridden root is still
   --  the root.
   procedure Define (Rules : in out Rule_Vectors.Vector;
                     Index : in out Index_Maps.Map;
                     R     : Rule)
   is
      C : constant Index_Maps.Cursor := Index.Find (To_String (R.Name));
   begin
      if Index_Maps.Has_Element (C) then
         Rules.Replace_Element (Index_Maps.Element (C), R);
      else
         Rules.Append (R);
         Index.Insert (To_String (R.Name), Natural (Rules.Length));
      end if;
   end Define;

   --  Per file, from its `sensitivity` line, for Parse_Atom: a bare
   --  literal matches any case (File_No_Case); a rule reference finds its
   --  rule whatever the case (File_Fold_Names).
   File_No_Case    : Boolean := False;
   File_Fold_Names : Boolean := False;

   --  Per file, from its `whitespace ws` line: the char rule a phrase rule
   --  in this file skips between its elements.  "" when the file sets none.
   File_Whitespace : Unbounded_String := Null_Unbounded_String;

   --  Some rule names `word` or `atom`, as of the last schema read.
   Words_Used : Boolean := False;

   --  `--abnf` (Set_Abnf): files read as RFC 5234 reads them by default.
   Abnf_Mode : Boolean := False;

   --  `--ebnf` (Set_Ebnf): files read as ISO 14977 reads them.
   Ebnf_Mode : Boolean := False;

   --  `--dialect=bnf|ebnf|ybnf`: `|` is the union, as in those notations.
   Union_Bar_Mode : Boolean := False;

   --  The rule to start from instead of the first one (Set_Root), or "".
   Root_Rule : Unbounded_String := Null_Unbounded_String;

   --  The text of the file Parse is reading, and where each of its lines
   --  starts, for a message that quotes a line.
   Current_Source : Unbounded_String := Null_Unbounded_String;
   package Natural_Vectors is new Ada.Containers.Vectors (Positive, Natural);
   Line_Starts : Natural_Vectors.Vector;

   function Source_Line (N : Positive) return String is
      S : constant String := To_String (Current_Source);
      I : Natural;
      J : Natural;
   begin
      if N > Natural (Line_Starts.Length) then
         return "";
      end if;
      I := Line_Starts (N);
      J := I;
      while J <= S'Last and then S (J) not in ASCII.LF | ASCII.CR loop
         J := J + 1;
      end loop;
      return S (I .. J - 1);
   end Source_Line;

   --  Where something was written, for a message that quotes its line
   --  with a caret under it: a <prose-val> (Text is its words) or a `/`
   --  (Alt is the separator it became; Text is "/" or "=/").
   type Site is record
      File : Unbounded_String;
      Line : Positive := 1;
      Col  : Positive := 1;
      Src  : Unbounded_String;
      Text : Unbounded_String;
      Alt  : Element_Access;
   end record;
   package Site_Vectors is new Ada.Containers.Vectors (Positive, Site);
   Prose_Sites : Site_Vectors.Vector;

   --  A rule written `<table reference>` in a BNF file is the rule
   --  `table-reference`; the spelling the author used, for the messages.
   package Spelling_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (String, String, Ada.Strings.Hash, "=");
   Bnf_Spellings : Spelling_Maps.Map;

   --  Scanners written for other backends (`name = Rust { ... }`).
   type Jet_Entry is record
      Rust, Zig, Ada : Unbounded_String := Null_Unbounded_String;
   end record;
   package Jet_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (String, Jet_Entry, Ada.Strings.Hash, "=");
   Jets : Jet_Maps.Map;

   --  Exception rules, `X = A - B`: X to its B, and to its A, for the check.
   package Except_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (String, String, Ada.Strings.Hash, "=");
   Excepts       : Except_Maps.Map;   --  X -> B
   Except_Bases  : Except_Maps.Map;   --  X -> A
   Pending_Except_A : Unbounded_String;   --  set by Parse_Body for its rule
   Pending_Except_B : Unbounded_String;
   Pending_Except_Lit : Unbounded_String;   --  `A - "lit"`: the literal, which gets a rule of its own where the rule is defined
   Pending_Except_Is_Lit : Boolean := False;

   --  The dialect, for the prefix on generated identifiers: the one a flag
   --  named (kept across files), else the first a file's `dialect` line named.
   Flag_Dialect : Unbounded_String;
   --  `prefix none` in a file, `--prefix=none` on the command line: the
   --  generated identifiers keep the names of the rules.
   No_Name_Prefix : Boolean := False;
   Token_Yes, Token_No : Path_Sets.Set;   --  Except_Is_Token, per rule count
   Text_Yes, Text_No   : Path_Sets.Set;   --  Is_Text_Rule, per rule count
   Flag_No_Prefix : Boolean := False;
   Emitted_Rules : Path_Sets.Set;
   File_Dialect : Unbounded_String;
   --  What the last Lex call found out about the notation of its text, for
   --  the parser made from it: hbnf's own, and ABNF.
   Last_Lex_Hbnf : Boolean := True;
   Last_Lex_Abnf : Boolean := False;

   --  A rule by name.  A grammar with parameterised rules has thousands, and the
   --  checks ask for them hundreds of thousands of times, so the names are kept
   --  in a table that is made again when the number of rules is not the one it
   --  was made for.  A hit is checked against the rule it names, and a miss
   --  falls back to looking through the rules, so a table that is out of date
   --  costs time and never gives a wrong answer.
   package Name_Index_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, Natural);
   Name_Index     : Name_Index_Maps.Map;
   Name_Index_Len : Natural := 0;

   function Index_Of (Rules : Rule_Vectors.Vector; Name : String)
      return Natural is
      N : constant Natural := Natural (Rules.Length);
   begin
      if N /= Name_Index_Len then
         Name_Index.Clear;
         for I in 1 .. N loop
            declare
               Nm : constant String := To_String (Rules (I).Name);
            begin
               if not Name_Index.Contains (Nm) then
                  Name_Index.Insert (Nm, I);
               end if;
            end;
         end loop;
         Name_Index_Len := N;
      end if;
      declare
         C : constant Name_Index_Maps.Cursor := Name_Index.Find (Name);
      begin
         if Name_Index_Maps.Has_Element (C) then
            declare
               J : constant Natural := Name_Index_Maps.Element (C);
            begin
               if J <= N and then To_String (Rules (J).Name) = Name then
                  return J;
               end if;
            end;
         end if;
      end;
      for I in 1 .. N loop
         if To_String (Rules (I).Name) = Name then
            Name_Index_Len := 0;       --  the table is out of date
            return I;
         end if;
      end loop;
      return 0;
   end Index_Of;

   --  The names of the whitespace rule and of every rule it reaches (through a
   --  name, a group, or what a lookahead looks at).  The parser skips the
   --  whitespace rule with a scanner, so these are rules of characters even
   --  where they hold a group or a lookahead.
   function Ws_Reach (Rules : Rule_Vectors.Vector) return Path_Sets.Set is
      Seen : Path_Sets.Set;

      procedure Visit (N : String);

      procedure Walk (V : Element_Vectors.Vector) is
      begin
         for E of V loop
            if E.Kind = Name then
               Visit (To_String (E.Name));
            elsif E.Kind = Group then
               Walk (E.Items);
            elsif E.Kind = Block then
               Walk (E.Look);
            end if;
         end loop;
      end Walk;

      procedure Visit (N : String) is
         J : constant Natural := Index_Of (Rules, N);
      begin
         if J /= 0 and then not Seen.Contains (N) then
            Seen.Insert (N);
            Walk (Rules (J).Pattern);
         end if;
      end Visit;
   begin
      for R of Rules loop
         if R.Whitespace /= Null_Unbounded_String then
            Visit (To_String (R.Whitespace));
         end if;
      end loop;
      return Seen;
   end Ws_Reach;

   function Is_Char_Rule_Plain (Rules : Rule_Vectors.Vector; Nm : String)
      return Boolean;
   --  The scanner shapes (a sequence of code points ending in one repetition),
   --  without the exception rules and their operands.

   --  yacc's %token declarations (see the parser): each name, with the
   --  spelling the comment under it gives, if any.
   type Declared_Token is record
      Name     : Unbounded_String;
      Spelling : Unbounded_String;
      Line     : Positive;
   end record;
   package Declared_Vectors is new Ada.Containers.Vectors
     (Positive, Declared_Token);
   Declared_Tokens : Declared_Vectors.Vector;
   package String_Lists is new Ada.Containers.Vectors
     (Positive, Unbounded_String);

   --  The sets Alt.Guard names (see Guard_Ranges).
   package Range_Lists is new Ada.Containers.Vectors (Positive, Guard_Range);
   type Guard_Set is record
      Ranges : Range_Lists.Vector;
      Eoi    : Boolean := False;
   end record;
   package Guard_Vectors is new Ada.Containers.Vectors (Positive, Guard_Set);
   Guards : Guard_Vectors.Vector;

   Union_Sites : Site_Vectors.Vector;
   Pipe_Sites  : Site_Vectors.Vector;    --  the `|` of an ordered choice, for --lint
   Greedy_Sites : Site_Vectors.Vector;   --  elements that repeat a variable number of times
   Fold_Sites  : Element_Vectors.Vector; --  uses of parameterised rules written under `sensitivity string %i`
   Regex_Sites  : Site_Vectors.Vector;   --  the groups `r"..."` became, for the rules they stand in

   function Here (Line, Col : Positive; Text : String;
                  Alt : Element_Access := null) return Site is
     (Site'(File => Current_File, Line => Line, Col => Col,
            Src  => To_Unbounded_String (Source_Line (Line)),
            Text => To_Unbounded_String (Text), Alt => Alt));

   function Img (N : Natural) return String is
     (Integer'Image (N) (2 .. Integer'Image (N)'Last));

   --  "file:line:col: Msg", then the line, and a caret under the column
   --  (a tab in the line stays a tab, so the caret lines up).
   function Pointed (S : Site; Msg : String) return String is
      Src : constant String := To_String (S.Src);
      Pad : Unbounded_String;
   begin
      for I in Src'First .. Src'First + S.Col - 2 loop
         exit when I > Src'Last;
         Append (Pad, (if Src (I) = ASCII.HT then ASCII.HT else ' '));
      end loop;
      return (if S.File = Null_Unbounded_String then ""
              else To_String (S.File) & ":")
        & Img (S.Line) & ":" & Img (S.Col) & ": " & Msg & ASCII.LF
        & "  " & Src & ASCII.LF & "  " & To_String (Pad) & "^";
   end Pointed;

   --  The definition that stands for each rule name so far, in the order
   --  the files are read, with its pattern as written (before left
   --  recursion is rewritten into a loop), which `=/` extends.
   type Standing_Rule is record
      R   : Rule;
      Raw : Element_Vectors.Vector;
   end record;
   package Standing_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (String, Standing_Rule, Ada.Strings.Hash, "=");
   Standing : Standing_Maps.Map;

   --  A new top-level schema: nothing carries over from the last one read
   --  in this process.
   procedure Reset is
   begin
      Schema_Language := To_Unbounded_String ("C");
      Rollback_Text := Null_Unbounded_String;
      if not Layout_Given then
         Layout_Text := To_Unbounded_String ("ast");
      end if;
      Domain_Bodies.Clear;
      Domains_Used.Clear;
      Preamble_Pieces.Clear;
      Epilogue_Pieces.Clear;
      Type_Prefix_Code := Null_Unbounded_String;
      List_Head_Code := Null_Unbounded_String;
      List_Entry_Code := Null_Unbounded_String;
      List_Init_Code := Null_Unbounded_String;
      List_Append_Code := Null_Unbounded_String;
      List_Foreach_Code := Null_Unbounded_String;
      List_First_Code := Null_Unbounded_String;
      List_Next_Code := Null_Unbounded_String;
      List_Relink_Code := Null_Unbounded_String;
      List_Key_Code := Null_Unbounded_String;
      List_Generate_Code := Null_Unbounded_String;
      Statements_On := False;
      Context_Words.Clear;
      Facts_Seen := False;
      Scopes_Seen := False;
      Group_Depth := 0;
      Reread_Seen := False;
      Rewind_Seen := False;
      Continue_Seen := False;
      Tree_Seen := False;
      Yield_Seen := False;
      Nested_Tree := Null_Unbounded_String;
      Ctx_Code := False;
      Ctx_Pending.Clear;
      Macros_Name := Null_Unbounded_String;
      Includes_Name := Null_Unbounded_String;
      Keyword_Words.Clear;
      Pending_Actions.Clear;
      Settings.Clear;
      Seen_Files.Clear;
      Scope_Stack.Clear;
      Scope_Defs.Clear;
      Switch_Seen := False;
      Tag_Switch := False;
      Ups_Done := (others => False);
      Switch_Static.Clear;
      Rule_Where.Clear;
      Up_Root_Refs.Clear;
      Pending_Scope := Null_Unbounded_String;
      Current_File := Null_Unbounded_String;
      First_Rule_Line := 0;
      Prose_Sites.Clear;
      Bnf_Spellings.Clear;
      Jets.Clear;
      Guards.Clear;
      Excepts.Clear;
      Except_Bases.Clear;
      File_Dialect := Null_Unbounded_String;
      No_Name_Prefix := False;
      Token_Yes.Clear;
      Token_No.Clear;
      Text_Yes.Clear;
      Plain_Yes.Clear;
      Plain_No.Clear;
      Wide_Yes.Clear;
      Text_No.Clear;
      Pending_Except_B := Null_Unbounded_String;
      Pending_Except_Is_Lit := False;
      Declared_Tokens.Clear;
      Union_Sites.Clear;
      Pipe_Sites.Clear;
      Greedy_Sites.Clear;
      Fold_Sites.Clear;
      Regex_Sites.Clear;
      Standing.Clear;
      Enum_Ranks.Clear;
      Emit_Table.Clear;
      Wire_Store.Clear;
      Wire_Root_Flag := False;
   end Reset;

   --  ====================================================================
   --  Lexer
   --  ====================================================================

   --  T_Pct: `%` and the word after it (`%i`, `%s`, `%scan`, `%action`,
   --  `%x20-7E`); its Text is the word without the `%`.
   --  T_Plus: the `+` of a literal join, `"END-" + K`; the lexer makes one only
   --  between a literal or a name and the literal or name after it.
   --  T_Eq_Slash: `=/`, ABNF's incremental alternatives.  T_Slash: `/`,
   --  ABNF's union.  T_Prose: a <prose-val>; its Text is what is between
   --  the angle brackets.
   type Tok_Kind is (T_Name, T_String, T_Number, T_Eq, T_Eq_Slash, T_Bar,
                     T_Slash, T_LParen, T_RParen, T_LBrack, T_RBrack, T_Star,
                     T_Code, T_Comment, T_Newline, T_Pct, T_Char, T_Dash,
                     T_Prose, T_Tilde, T_At, T_Colon, T_Octets, T_Count, T_Bits,
                     T_Guard, T_Hash, T_Meta, T_Arrow, T_Tree, T_Yield, T_Plus, T_Prefix, T_DotDot, T_Raw, T_EOF);
   --  T_Prefix: the flags of a prefixed string, `i`, `s`, `r`, `ir` or `sr`,
   --  which the string token after it (T_String) belongs to.  T_DotDot: `..`,
   --  the range of two code points.

   type Token is record
      Kind : Tok_Kind;
      Line : Positive         := 1;
      Col  : Positive         := 1;
      Text : Unbounded_String := Null_Unbounded_String;
   end record;

   package Token_Vectors is new Ada.Containers.Vectors (Positive, Token);

   type Lang_Kind is (C_Lang, Rust_Lang, Zig_Lang, Ada_Lang);

   --  Find the `language X` declaration (the first word "language" followed
   --  by a name); defaults to C.  Drives the brace counter's comment/char
   --  handling inside `{ }` code blocks, which differs per language.
   function Detect_Language (Text : String) return Lang_Kind is
      Lang : Lang_Kind := C_Lang;
      I    : Natural  := Text'First;
   begin
      while I <= Text'Last loop
         if Text (I) in 'a' .. 'z' or else Text (I) in 'A' .. 'Z'
           or else Text (I) = '_'
         then
            declare
               S : constant Natural := I;
            begin
               while I <= Text'Last
                 and then (Text (I) in 'a' .. 'z' or else Text (I) in 'A' .. 'Z'
                   or else Text (I) in '0' .. '9' or else Text (I) = '_'
                   or else Text (I) = '-')
               loop
                  I := I + 1;
               end loop;
               if Text (S .. I - 1) = "language" then
                  while I <= Text'Last
                    and then Text (I) in ' ' | ASCII.HT
                  loop
                     I := I + 1;
                  end loop;
                  if I <= Text'Last
                    and then (Text (I) in 'a' .. 'z'
                      or else Text (I) in 'A' .. 'Z')
                  then
                     declare
                        S2 : constant Natural := I;
                     begin
                        while I <= Text'Last
                          and then (Text (I) in 'a' .. 'z'
                            or else Text (I) in 'A' .. 'Z')
                        loop
                           I := I + 1;
                        end loop;
                        if Text (S2 .. I - 1) = "Rust" then
                           Lang := Rust_Lang;
                        elsif Text (S2 .. I - 1) = "Zig" then
                           Lang := Zig_Lang;
                        elsif Text (S2 .. I - 1) = "Ada" then
                           Lang := Ada_Lang;
                        end if;
                        return Lang;
                     end;
                  end if;
               end if;
            end;
         else
            I := I + 1;
         end if;
      end loop;
      return Lang;
   end Detect_Language;

   function Trim (S : String) return String is
      First : Natural := S'First;
      Last  : Natural := S'Last;
   begin
      while First <= Last
        and then (S (First) = ' ' or else S (First) = ASCII.HT)
      loop
         First := First + 1;
      end loop;
      while Last >= First
        and then (S (Last) = ' ' or else S (Last) = ASCII.HT)
      loop
         Last := Last - 1;
      end loop;
      if First > Last then
         return "";
      end if;
      return S (First .. Last);
   end Trim;

   function Hex_Digit (C : Character) return Integer is
   begin
      if C in '0' .. '9' then
         return Character'Pos (C) - Character'Pos ('0');
      elsif C in 'a' .. 'f' then
         return Character'Pos (C) - Character'Pos ('a') + 10;
      elsif C in 'A' .. 'F' then
         return Character'Pos (C) - Character'Pos ('A') + 10;
      else
         return -1;
      end if;
   end Hex_Digit;

   --  The value of a number as the lexer reads it, whatever its form: decimal, `0x` hex, `0b` binary, `0o` octal.
   --  Every place that takes a number (an enum value, a bit position, a width, a repeat count) goes through this one
   --  function, so no spelling works in one place and not another.
   function Number_Value (S : String) return Long_Long_Integer is
      Base  : Long_Long_Integer := 10;
      First : Positive := S'First;
      V     : Long_Long_Integer := 0;
      D     : Integer;
   begin
      if S'Length > 2 and then S (S'First) = '0' then
         case S (S'First + 1) is
            when 'x' | 'X' => Base := 16;  First := S'First + 2;
            when 'b' | 'B' => Base := 2;   First := S'First + 2;
            when 'o' | 'O' => Base := 8;   First := S'First + 2;
            when others    => null;
         end case;
      end if;
      for I in First .. S'Last loop
         D := Hex_Digit (S (I));
         if D < 0 or else Long_Long_Integer (D) >= Base then
            raise Constraint_Error with "bad digit in the number " & S;
         end if;
         V := V * Base + Long_Long_Integer (D);
      end loop;
      return V;
   end Number_Value;

   --  The rule a `<...>` names: its words joined with `-`, so `<table
   --  reference>` is `table-reference` and `<pchar>` is `pchar`.  Text that is
   --  not a name (`<host, see [URI], Section 3.2.2>`) keeps its characters as
   --  `_` and a checksum, so it is a rule of its own that nothing defines.
   function Prose_Id (S : String) return String is
      R       : Unbounded_String;
      Gap     : Boolean := False;
      Altered : Boolean := False;
      Sum     : Natural := 0;
      Hex     : constant String := "0123456789abcdef";
   begin
      for C of S loop
         Sum := (Sum * 31 + Character'Pos (C)) mod 65536;
         if C = ' ' or else C = ASCII.HT then
            Gap := Length (R) > 0;
         else
            if Gap then
               Append (R, '-');
               Gap := False;
            end if;
            if C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' then
               Append (R, C);
            else
               Append (R, '_');
               Altered := True;
            end if;
         end if;
      end loop;
      if Length (R) = 0 then
         return "";
      end if;
      if To_String (R) (1) in '0' .. '9' | '-' then
         R := To_Unbounded_String ("n-") & R;
      end if;
      if Altered then
         Append (R, "_" & Hex (Sum / 4096 + 1) & Hex (Sum / 256 mod 16 + 1)
                 & Hex (Sum / 16 mod 16 + 1) & Hex (Sum mod 16 + 1));
      end if;
      return To_String (R);
   end Prose_Id;

   --  True when the text is words and nothing else: a rule's name, not a
   --  description with punctuation in it.
   function Plain_Words (S : String) return Boolean is
     (S'Length > 0
      and then (for all C of S =>
                  C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-'
                       | ' ' | ASCII.HT));

   --  What to add to "unexpected character" when it is another notation's
   --  symbol: how that notation writes it and how hbnf does.
   function Character_Hint (C : Character) return String is
      LF2 : constant String := (1 => ASCII.LF) & "  ";
   begin
      case C is
         when ',' =>
            return LF2 & "In EBNF (ISO 14977) `,` joins the elements of a "
              & "rule, and `{ x }` repeats `x`.  hbnf joins elements by "
              & "writing them in a row, and repeats with `*x`: `a , { b }` is "
              & "`a *b`.  (`[ x ]` and `( x )` mean the same in both.)  To "
              & "read a file as EBNF, put a line `ebnf` in it, or pass "
              & "`--ebnf`.";
         when '.' =>
            return LF2 & "In Wirth's EBNF a rule ends with `.`.  hbnf's rule "
              & "ends at the end of the line (a line that goes on is "
              & "indented), so leave the `.` out.  (In BNF `...` abbreviates "
              & "a list of terminals: write them out, or a range such as "
              & "`0x30..0x39`.)";
         when '>' =>
            return LF2 & "`>` closes a BNF rule name `<name>`, and no `<` "
              & "opened one here.";
         when '+' =>
            return LF2 & "`+` joins a literal or a rule name to the one before it, "
              & "on the same line, with nothing skipped between them (`IDENT + ""(""`, "
              & "`""END-"" + K`): it needs one on each side.";
         when others =>
            return LF2 & "If this is a terminal, hbnf writes it in quotes, "
              & "`""x""`, or as `'x'` for one character"
              & ".";
      end case;
   end Character_Hint;

   function Lex (Text : String) return Token_Vectors.Vector is
      Toks : Token_Vectors.Vector;
      I    : Natural  := Text'First;
      Line : Positive := 1;
      Col  : Positive := 1;
      Lang : constant Lang_Kind := Detect_Language (Text);

      --  `dialect abnf | ebnf | ...`, a directive on a line of its own, or
      --  `--dialect=` / `--abnf` / `--ebnf`.  The lexer needs two of them
      --  ahead of the lexing they change: ABNF reads a backslash in a string
      --  as a backslash; ISO 14977 ends a rule with `;`, repeats with
      --  `{ x }`, joins with `,`, and reads `n * x` as exactly n.
      function Dialect_Is (Name : String) return Boolean is
         K : Natural := Text'First;
      begin
         while K <= Text'Last loop
            declare
               L : Natural := K;
               E : Natural;
            begin
               while L <= Text'Last and then Text (L) in ' ' | ASCII.HT loop
                  L := L + 1;
               end loop;
               E := L;
               while E <= Text'Last and then Text (E) /= ASCII.LF loop
                  E := E + 1;
               end loop;
               if E - L > 8 and then Text (L .. L + 7) = "dialect "
               then
                  declare
                     V : Natural := L + 8;
                     W : Natural;
                  begin
                     while V < E and then Text (V) in ' ' | ASCII.HT loop
                        V := V + 1;
                     end loop;
                     W := V;
                     while W < E and then Text (W) not in ' ' | ASCII.HT
                       | ';' | ASCII.CR
                     loop
                        W := W + 1;
                     end loop;
                     if Text (V .. W - 1) = Name then
                        return True;
                     end if;
                  end;
               end if;
               K := E + 1;
            end;
         end loop;
         return False;
      end Dialect_Is;

      Abnf_Here : constant Boolean := Abnf_Mode or else Dialect_Is ("abnf");
      Ebnf_Here : constant Boolean := Ebnf_Mode or else Dialect_Is ("ebnf");

      --  In BNF, EBNF and YBNF (yacc) a bar is the union, as `/` is in ABNF.
      Bar_Is_Union : constant Boolean :=
        Union_Bar_Mode or else Dialect_Is ("bnf") or else Dialect_Is ("ebnf")
        or else Dialect_Is ("ybnf");

      --  A backslash in a string is a backslash, in ABNF and in EBNF.
      Raw_Strings : constant Boolean := Abnf_Here or else Ebnf_Here;

      --  In hbnf `=` defines a rule, `:=` a rule with parameters (a hyperrule)
      --  and `::=` a domain (a metarule), as in the ALGOL 68 Report's `:` and
      --  `::`.  A file that names another notation (`dialect bnf`, `ybnf`,
      --  `ebnf`, `abnf`) reads every operator as the one that defines a rule.
      Legacy_Ops : constant Boolean := Bar_Is_Union or else Raw_Strings;

      --  hbnf's own notation: `0x41` and `i"abc"` where ABNF writes `%x41` and
      --  `%i"abc"`.  The other dialects read the spellings of their notations.
      Hbnf_Notation : constant Boolean := not Legacy_Ops;

      --  `C(( a b c ), 2)`: the lexer reads the group as usual and then skips the `, 2)` it has already read
      Pick_Skip_At, Pick_Skip_To : Natural := 0;

      --  The string that comes next is `r"..."`: raw, a backslash only keeps
      --  the character after it from closing the string.
      Regex_Next : Boolean := False;

      --  First_Col is the token's first column, for a token Emit sees
      --  only once it has been read past (a quoted string); 0 means Col.
      procedure Emit
        (K : Tok_Kind; S : String := ""; First_Col : Natural := 0) is
      begin
         Token_Vectors.Append
           (Toks, Token'(K, Line, (if First_Col = 0 then Col else First_Col),
                         To_Unbounded_String (S)));
      end Emit;

      --  What follows `=>` or `->`, to the end of the alternative (a line end, `|`, a closing bracket, a `%`
      --  word, a comment), is the consequence: one token of text that the reader splits (CONTEXTS.md section 30).
      --  A template may have blocks in it (three or more `"` that end their line, `r` before them for a raw one),
      --  and strings and blocks go on over the indented lines that begin with one.  Gives_Text: `->` or `->>`.
      procedure Raw_Consequence (I : in out Natural; Col : in out Natural; Gives_Text : Boolean := False) is
         Out_Text   : Unbounded_String;
         J          : Natural := I;
         Depth      : Natural := 0;
         Quoted     : Boolean := False;
         Start_Line : constant Positive := Line;
         Line_Start : Natural := 0;            --  where the line J is on begins, once it is not the first
         Blank      : constant Ada.Strings.Maps.Character_Set := Ada.Strings.Maps.To_Set (" " & ASCII.HT);

         function Quotes_At (K : Natural) return Natural is
            E : Natural := K;
         begin
            while E <= Text'Last and then Text (E) = '"' loop
               E := E + 1;
            end loop;
            return E - K;
         end Quotes_At;

         --  the length of a fence at K that opens a block: three quotes or more and nothing after them on the line
         function Opens (K : Natural) return Natural is
            N : constant Natural := (if K <= Text'Last then Quotes_At (K) else 0);
            E : Natural := K + N;
         begin
            if N < 3 or else (K > Text'First and then Text (K - 1) = '"') then
               return 0;
            end if;
            while E <= Text'Last and then Text (E) in ' ' | ASCII.HT | ASCII.CR loop
               E := E + 1;
            end loop;
            return (if E > Text'Last or else Text (E) = ASCII.LF then N else 0);
         end Opens;

         --  The block whose fence of N quotes is at J: its parts are kept, and J is left after the closing fence.
         procedure Block (Is_Raw : Boolean; N : Positive) is
            type Span is record
               First, Last : Natural;
               Line        : Positive;
            end record;
            package Span_Vectors is new Ada.Containers.Vectors (Positive, Span);
            Lines        : Span_Vectors.Vector;
            Parts        : Part_Vectors.Vector;
            Lit          : Unbounded_String;
            Open_Line    : constant Positive := Line;
            Margin_First : Natural;
            Margin_Last  : Natural;
            Chomp        : Boolean := False;
            K            : Natural := J + N;

            procedure Flush is
            begin
               if Length (Lit) > 0 then
                  Parts.Append (Template_Part'(Kind => Part_Lit, Text => Lit, others => <>));
                  Lit := Null_Unbounded_String;
               end if;
            end Flush;

            procedure Splice (Inner : String; Indent : String; Alone : Boolean; Newline : Boolean; At_Line : Positive) is
            begin
               Flush;
               --  what is in it is read by the reader, which knows the tags
               Parts.Append (Template_Part'(Kind => Part_Tag, Text => To_Unbounded_String (Inner), Arg => Null_Unbounded_String,
                                            Indent => To_Unbounded_String (Indent), Standalone => Alone,
                                            Newline => Newline, Line => At_Line));
            end Splice;
         begin
            while K <= Text'Last and then Text (K) /= ASCII.LF loop
               K := K + 1;
            end loop;
            K := K + 1;
            loop
               if K > Text'Last then
                  Fail (Integer'Image (Open_Line) & ": the block opened with " & [1 .. N => '"'] & " is not closed");
               end if;
               Line := Line + 1;
               declare
                  E : Natural := K;
                  W : Natural := K;
               begin
                  while E <= Text'Last and then Text (E) /= ASCII.LF loop
                     E := E + 1;
                  end loop;
                  while W < E and then Text (W) in ' ' | ASCII.HT loop
                     W := W + 1;
                  end loop;
                  --  the closing fence; `-"""` leaves out the block's last line feed
                  Chomp := W < E and then Text (W) = '-' and then Quotes_At (W + 1) = N;
                  if Chomp or else (W < E and then Quotes_At (W) = N) then
                     Margin_First := K;
                     Margin_Last := W - 1;
                     Line_Start := K;
                     J := W + N + (if Chomp then 1 else 0);
                     exit;
                  end if;
                  Lines.Append (Span'(K, (if E > K and then Text (E - 1) = ASCII.CR then E - 2 else E - 1), Line));
                  K := E + 1;
               end;
            end loop;
            for Index in Lines.First_Index .. Lines.Last_Index loop
               declare
                  L       : constant Span := Lines (Index);
                  Is_Last : constant Boolean := Index = Lines.Last_Index;
                  Margin  : constant String := Text (Margin_First .. Margin_Last);
                  Ends    : constant String := (if Is_Last and then Chomp then "" else [1 => ASCII.LF]);
               begin
                  if (for all C of Text (L.First .. L.Last) => C in ' ' | ASCII.HT) then
                     Append (Lit, Ends);
                  else
                     if L.Last - L.First + 1 < Margin'Length
                       or else Text (L.First .. L.First + Margin'Length - 1) /= Margin
                     then
                        Fail (Integer'Image (L.Line)
                              & ": this line of a block is indented less than the fence that closes the block");
                     end if;
                     declare
                        Body_Text : constant String := Text (L.First + Margin'Length .. L.Last);
                        S         : Natural := Body_Text'First;
                        T         : Natural := Body_Text'Last;
                        At_K      : Natural := Body_Text'First;

                        --  the `}` that ends the splice that begins at From
                        function Closer (From : Natural) return Natural is
                        begin
                           for Q in From + 2 .. Body_Text'Last loop
                              if Body_Text (Q) = '}' then
                                 return Q;
                              end if;
                           end loop;
                           Fail (Integer'Image (L.Line) & ": `%{` has no `}` on its line");
                        end Closer;

                        function Has (From : Natural; Word : String) return Boolean is
                          (From + Word'Length - 1 <= Body_Text'Last
                           and then Body_Text (From .. From + Word'Length - 1) = Word);
                     begin
                        while S <= T and then Body_Text (S) in ' ' | ASCII.HT loop
                           S := S + 1;
                        end loop;
                        while T >= S and then Body_Text (T) in ' ' | ASCII.HT loop
                           T := T - 1;
                        end loop;
                        if Is_Raw then
                           Append (Lit, Body_Text & Ends);
                        elsif Has (S, "%{") and then Closer (S) = T then
                           Splice (Body_Text (S + 2 .. T - 1), Body_Text (Body_Text'First .. S - 1), True,
                                   Ends /= "", L.Line);
                        else
                           while At_K <= Body_Text'Last loop
                              if Has (At_K, "%%{") then
                                 Append (Lit, "%{");
                                 At_K := At_K + 3;
                              elsif Has (At_K, "%{") then
                                 declare
                                    C : constant Natural := Closer (At_K);
                                 begin
                                    Splice (Body_Text (At_K + 2 .. C - 1), "", False, True, L.Line);
                                    At_K := C + 1;
                                 end;
                              else
                                 Append (Lit, Body_Text (At_K));
                                 At_K := At_K + 1;
                              end if;
                           end loop;
                           Append (Lit, Ends);
                        end if;
                     end;
                  end if;
               end;
            end loop;
            Flush;
            Blocks.Append (Parts);
            declare
               Number : constant String := Natural'Image (Natural (Blocks.Length));
            begin
               Append (Out_Text, String'(ASCII.SOH & Number (Number'First + 1 .. Number'Last) & ASCII.STX));
            end;
         end Block;

         --  J is at the end of a line: does the template go on?  Then J is moved to it.
         function Goes_On return Boolean is
            So_Far : constant String := Ada.Strings.Fixed.Trim (To_String (Out_Text), Blank, Blank);
            K      : Natural := J;
            W      : Natural;
         begin
            if Depth > 0 or else So_Far = ""
              or else not (Gives_Text or else So_Far (So_Far'Last) in '"' | ASCII.STX)
            then
               return False;
            end if;
            if K <= Text'Last and then Text (K) = ASCII.CR then
               K := K + 1;
            end if;
            if K > Text'Last or else Text (K) /= ASCII.LF then
               return False;
            end if;
            K := K + 1;
            W := K;
            while W <= Text'Last and then Text (W) in ' ' | ASCII.HT loop
               W := W + 1;
            end loop;
            if W = K or else W > Text'Last
              or else not (Text (W) = '"' or else (Text (W) = 'r' and then Opens (W + 1) > 0))
            then
               return False;
            end if;
            Line := Line + 1;
            Line_Start := K;
            J := W;
            Append (Out_Text, ' ');
            return True;
         end Goes_On;
      begin
         loop
            while J <= Text'Last loop
               declare
                  C : constant Character := Text (J);
               begin
                  if Quoted then
                     exit when C in ASCII.LF | ASCII.CR;
                     if C = '\' and then J < Text'Last and then Text (J + 1) not in ASCII.LF | ASCII.CR then
                        Append (Out_Text, C);
                        J := J + 1;          --  `\"` does not close the string
                     elsif C = '"' then
                        Quoted := False;
                     end if;
                  elsif C = '"' and then Opens (J) > 0 then
                     Block (False, Opens (J));
                     goto Next_Character;
                  elsif C = 'r' and then J > Text'First and then Text (J - 1) in ' ' | ASCII.HT | ASCII.LF
                    and then Opens (J + 1) > 0
                  then
                     J := J + 1;
                     Block (True, Opens (J));
                     goto Next_Character;
                  elsif C = '"' then
                     Quoted := True;
                  elsif C = '(' then
                     Depth := Depth + 1;
                  elsif C = ')' then
                     exit when Depth = 0;
                     Depth := Depth - 1;
                  else
                     exit when C in ASCII.LF | ASCII.CR | '|' | ']' | '%' | ';';
                  end if;
                  Append (Out_Text, Text (J));
                  J := J + 1;
               end;
               <<Next_Character>>
            end loop;
            exit when Quoted or else not Goes_On;
         end loop;
         declare
            Whole    : constant String := Ada.Strings.Fixed.Trim (To_String (Out_Text), Blank, Blank);
            End_Line : constant Positive := Line;
         begin
            if Whole /= "" then
               Line := Start_Line;
               Emit (T_Raw, Whole);
               Line := End_Line;
            end if;
         end;
         Col := (if Line_Start = 0 then Col + (J - I) else J - Line_Start + 1);
         I := J;
      end Raw_Consequence;

      --  The index of the bracket that closes the one at From (`(`, `[`),
      --  0 if none does; quoted strings are skipped.
      function Matching (From : Positive) return Natural is
         Depth : Natural := 0;
         K     : Natural := From;
      begin
         while K <= Text'Last loop
            case Text (K) is
               when '(' | '[' =>
                  Depth := Depth + 1;
               when ')' | ']' =>
                  Depth := Depth - 1;
                  if Depth = 0 then
                     return K;
                  end if;
               when '"' =>
                  K := K + 1;
                  while K <= Text'Last and then Text (K) /= '"' loop
                     K := K + 1;
                  end loop;
               when others =>
                  null;
            end case;
            K := K + 1;
         end loop;
         return 0;
      end Matching;

      --  The text of a bit field's expression is kept as written, for the wire
      --  layer's own expression reader: from the bracket at I to its mate.
      procedure Take_Raw (K : Tok_Kind) is
         M : constant Natural := Matching (I);
      begin
         if M = 0 then
            raise Parse_Error with
              Integer'Image (Line) & ":" & Integer'Image (Col)
              & ": this `" & Text (I) & "` is never closed";
         end if;
         Emit (K, Text (I + 1 .. M - 1));
         for J in I .. M loop
            if Text (J) = ASCII.LF then
               Line := Line + 1;
               Col := 1;
            else
               Col := Col + 1;
            end if;
         end loop;
         I := M + 1;
      end Take_Raw;

      --  A `:` glued to the name (or the number of `name@K`) before it is a
      --  width.  The `:` after a rule's name in column 1 is the operator.
      function Glued_Width_Colon return Boolean is
      begin
         if Toks.Is_Empty or else I >= Text'Last then
            return False;
         end if;
         if Text (I + 1) in ' ' | ASCII.HT | ASCII.LF | ASCII.CR | '=' | ':'
         then
            return False;
         end if;
         declare
            P : constant Token := Toks.Last_Element;
         begin
            if P.Line /= Line then
               return False;
            elsif P.Kind = T_Name then
               return P.Col /= 1 and then P.Col + Length (P.Text) = Col;
            elsif P.Kind = T_Number and then Natural (Toks.Length) >= 2 then
               return Toks (Toks.Last_Index - 1).Kind = T_At
                 and then P.Col + Length (P.Text) = Col;
            end if;
            return False;
         end;
      end Glued_Width_Colon;

      function Name_Start (C : Character) return Boolean is
         ((C in 'a' .. 'z') or (C in 'A' .. 'Z') or C = '_');

      function Name_Char (C : Character) return Boolean is
         (Name_Start (C) or (C in '0' .. '9') or C = '-');

      --  The `+` at J joins when a literal or a name is before it and a
      --  literal or a name after it, on the same line: `"END-" + K`.  Any
      --  other `+` is not hbnf's, and is refused as an unexpected character.
      --  `^.` from K on, repeated, and then a name: the start of `^.rule`.
      function Up_Path_At (K : Natural) return Boolean is
         J : Natural := K;
      begin
         while J < Text'Last and then Text (J) = '^' and then Text (J + 1) = '.' loop
            J := J + 2;
         end loop;
         return J > K and then J <= Text'Last and then Name_Start (Text (J));
      end Up_Path_At;

      function Joins_Here (J : Positive) return Boolean is
         K : Natural := J + 1;
      begin
         if Toks.Is_Empty
           or else Toks.Last_Element.Kind not in T_String | T_Name
         then
            return False;
         end if;
         while K <= Text'Last and then Text (K) in ' ' | ASCII.HT loop
            K := K + 1;
         end loop;
         return K <= Text'Last
           and then (Text (K) = '"' or else Name_Start (Text (K))
                     or else (Text (K) = '$' and then Hbnf_Notation
                              and then K < Text'Last
                              and then Name_Start (Text (K + 1))));
      end Joins_Here;

      --  Only the letters i, s and r, then a quote, from K on.
      function Flags_Then_Quote (K : Positive) return Boolean is
         J : Natural := K;
      begin
         while J <= Text'Last and then Text (J) in 'i' | 's' | 'r' loop
            J := J + 1;
         end loop;
         return J <= Text'Last and then Text (J) = '"';
      end Flags_Then_Quote;

      --  Open `(` and `[`: inside them a newline is only white space.
      Group_Depth : Natural := 0;

      --  J starts a line.  The start of the next line with content when
      --  that line is indented, skipping indented comment-only lines, so
      --  the rule goes on there (ABNF's c-wsp); 0 when it is not: the next
      --  line is blank, starts in column 1, or there is none.  Skipped
      --  counts the lines passed over.
      function Continuation (J : Natural; Skipped : out Natural)
        return Natural
      is
         K       : Natural := J;
         L_Start : Natural;
      begin
         Skipped := 0;
         loop
            if K > Text'Last or else Text (K) not in ' ' | ASCII.HT then
               return 0;
            end if;
            L_Start := K;
            while K <= Text'Last and then Text (K) in ' ' | ASCII.HT loop
               K := K + 1;
            end loop;
            if K > Text'Last or else Text (K) in ASCII.LF | ASCII.CR then
               return 0;
            elsif Text (K) = ';' then
               while K <= Text'Last and then Text (K) /= ASCII.LF loop
                  K := K + 1;
               end loop;
               K := K + 1;
               Skipped := Skipped + 1;
            else
               return L_Start;
            end if;
         end loop;
      end Continuation;

      --  A block comment, `/* ... */` (C, yacc, POSIX BNF) or `(* ... *)`
      --  (Wirth, ISO 14977), read alongside `;` (RFCPLAN.md step 7a).  I is
      --  at the opening `/` or `(`; Close is the two characters that end it.
      --  Neither form nests.  The comment is white space: the lines inside
      --  it are counted but no T_Newline is emitted for them, which is yacc's
      --  reading and what a pasted grammar needs.  A comment that opened and
      --  closed on one line becomes a T_Comment, exactly as `;` does, so a
      --  trailing comment still round-trips into the generated output; one
      --  that spanned lines is dropped, because there is no single line for
      --  it to trail.
      procedure Block_Comment (Close : String) is
         Open_Line : constant Positive := Line;
         CC        : constant Positive := Col;
         Start     : constant Positive := I + 2;
      begin
         I := I + 2;
         Col := Col + 2;
         loop
            if I > Text'Last then
               raise Parse_Error with
                 Integer'Image (Open_Line) & ":" & Integer'Image (CC)
                 & ": a `" & Text (Start - 2 .. Start - 1)
                 & "` comment is never closed; it needs a `" & Close & "`";
            end if;
            exit when I < Text'Last
              and then Text (I) = Close (Close'First)
              and then Text (I + 1) = Close (Close'Last);
            if Text (I) = ASCII.LF then
               Line := Line + 1;
               Col := 1;
            else
               Col := Col + 1;
            end if;
            I := I + 1;
         end loop;
         declare
            Body_Text : constant String := Text (Start .. I - 1);
         begin
            I := I + 2;
            Col := Col + 2;
            --  Inside ( ) or [ ] a comment is part of the rule and is
            --  dropped, as a `;` comment there is.
            if Group_Depth = 0 and then Line = Open_Line then
               Token_Vectors.Append
                 (Toks, Token'(T_Comment, Open_Line, CC,
                               To_Unbounded_String (Trim (Body_Text))));
            end if;
         end;
      end Block_Comment;

   begin
      Last_Lex_Hbnf := Hbnf_Notation;
      Last_Lex_Abnf := Abnf_Here;
      while I <= Text'Last loop
         if Pick_Skip_At /= 0 and then I = Pick_Skip_At then
            Col := Col + (Pick_Skip_To - I);
            I := Pick_Skip_To;
            Pick_Skip_At := 0;
         end if;
         exit when I > Text'Last;
         case Text (I) is
            when ' ' | ASCII.HT =>
               I := I + 1;  Col := Col + 1;
            when ASCII.LF =>
               if Ebnf_Here then
                  --  A line end is white space; only `;` ends a rule.  But a
                  --  directive (`ebnf`, `include "x"`, `language C`) is a line.
                  declare
                     K : Natural := Natural (Toks.Length);
                  begin
                     while K > 1 and then Toks (K - 1).Line = Line loop
                        K := K - 1;
                     end loop;
                     if K >= 1 and then Natural (Toks.Length) >= K
                       and then Toks (K).Line = Line
                       and then Toks (K).Kind = T_Name
                       and then (To_String (Toks (K).Text) in
                                  "dialect" | "include" | "language"
                                  | "sensitivity" | "whitespace" | "keywords"
                                  | "statements" | "macros" | "includes"
                                  | "context" | "rollback" | "layout" | "layout_ops" | "flat"
                                  | "prefix" | "wordchars" | "charset"
                                 or else (To_String (Toks (K).Text) = "root" and then Natural (Toks.Length) = K + 1
                                          and then Toks (K + 1).Kind = T_Name))
                     then
                        Emit (T_Newline);
                     elsif K >= 1 and then Natural (Toks.Length) >= K
                       and then Toks (K).Line = Line
                       and then Toks (K).Kind = T_Name
                       and then To_String (Toks (K).Text) in "hidden" | "phrase"
                       and then not (for some J in K .. Natural (Toks.Length) =>
                                       Toks (J).Kind in T_Eq | T_Eq_Slash)
                     then
                        --  `hidden nl gap`: a directive line.  `hidden nl = ...`
                        --  is a rule and goes on to its end.
                        Emit (T_Newline);
                     end if;
                  end;
                  I := I + 1;  Line := Line + 1;  Col := 1;
               else
                  declare
                     Skipped : Natural;
                     Next_At : constant Natural :=
                       (if Group_Depth > 0 then 0
                        else Continuation (I + 1, Skipped));
                  begin
                     if Group_Depth > 0 or else Next_At /= 0 then
                        --  The rule goes on: inside ( ) or [ ], or on an
                        --  indented line.  A comment at the end of this line
                        --  is inside the rule, and is dropped.
                        if not Toks.Is_Empty
                          and then Toks.Last_Element.Kind = T_Comment
                          and then Toks.Last_Element.Line = Line
                        then
                           Toks.Delete_Last;
                        end if;
                        I := I + 1;  Line := Line + 1;  Col := 1;
                        if Next_At /= 0 then
                           I := Next_At;
                           Line := Line + Skipped;
                        end if;
                     else
                        Emit (T_Newline);  I := I + 1;  Line := Line + 1;
                        Col := 1;
                     end if;
                  end;
               end if;
            when ASCII.CR =>
               I := I + 1;
            when ';' =>
               if Ebnf_Here then
                  --  ISO 14977: `;` ends a rule.
                  Emit (T_Newline);  I := I + 1;  Col := Col + 1;
               else
                  declare
                     CL    : constant Positive := Line;
                     CC    : constant Positive := Col;
                     Start : constant Positive := I + 1;
                  begin
                     I := I + 1;
                     while I <= Text'Last and then Text (I) /= ASCII.LF loop
                        I := I + 1;
                     end loop;
                     --  Inside ( ) or [ ] a comment is part of the rule and
                     --  is dropped.
                     if Group_Depth = 0 then
                        Token_Vectors.Append
                          (Toks, Token'(T_Comment, CL, CC,
                                        To_Unbounded_String
                                          (Trim (Text (Start .. I - 1)))));
                     end if;
                  end;
               end if;
            when '"' =>
               declare
                  Buf    : Unbounded_String := Null_Unbounded_String;
                  Closed : Boolean := False;
                  At_Col : constant Natural := Col;
               begin
                  I := I + 1;
                  Col := Col + 1;
                  while I <= Text'Last loop
                     if Text (I) = '"' then
                        I := I + 1;
                        Col := Col + 1;
                        Closed := True;
                        exit;
                     elsif Regex_Next and then Text (I) = '\'
                       and then I < Text'Last and then Text (I + 1) /= ASCII.LF
                     then
                        --  `r"\d+"`: no escape is read here; the regular
                        --  expression reads them.  `\"` does not close the string.
                        Append (Buf, Text (I));
                        Append (Buf, Text (I + 1));
                        I := I + 2;
                        Col := Col + 2;
                     elsif Text (I) = '\' and then not Raw_Strings then
                        --  (Under `--abnf` a backslash is a backslash, as
                        --  RFC 5234 reads `"\"`.)
                        --  Decode a C escape, as a C string literal has them:
                        --  \a \b \f \n \r \t \v \\ \" \' \?, \ooo (one to
                        --  three octal digits) and \xHH (hex digits, greedy).
                        I := I + 1;
                        Col := Col + 1;
                        if I > Text'Last then
                           raise Parse_Error with
                             Integer'Image (Line) & ":" & Integer'Image (Col) &
                             ": escape at end of string";
                        end if;
                        if Text (I) in '0' .. '7' then
                           --  C's octal escape: one to three digits.
                           declare
                              Val : Natural := 0;
                              N   : Natural := 0;
                           begin
                              while N < 3 and then I <= Text'Last
                                and then Text (I) in '0' .. '7'
                              loop
                                 Val := Val * 8
                                   + (Character'Pos (Text (I))
                                      - Character'Pos ('0'));
                                 N := N + 1;
                                 I := I + 1;
                                 Col := Col + 1;
                              end loop;
                              if Val > 255 then
                                 raise Parse_Error with
                                   Integer'Image (Line) & ":" &
                                   Integer'Image (Col) & ": bad octal escape";
                              end if;
                              Append (Buf, Character'Val (Val));
                           end;
                        elsif Text (I) = 'x' then
                           declare
                              Val : Natural := 0;
                              N   : Natural := 0;
                           begin
                              I := I + 1;
                              Col := Col + 1;
                              while I <= Text'Last
                                and then Hex_Digit (Text (I)) >= 0
                              loop
                                 Val := Val * 16 + Hex_Digit (Text (I));
                                 N := N + 1;
                                 I := I + 1;
                                 Col := Col + 1;
                              end loop;
                              if N = 0 or else Val > 255 then
                                 raise Parse_Error with
                                   Integer'Image (Line) & ":" &
                                   Integer'Image (Col) & ": bad hex escape";
                              end if;
                              Append (Buf, Character'Val (Val));
                           end;
                        else
                           declare
                              Ch : Character;
                           begin
                              case Text (I) is
                                 when 'a' => Ch := Character'Val (7);
                                 when 'b' => Ch := Character'Val (8);
                                 when 'f' => Ch := Character'Val (12);
                                 when 'n' => Ch := Character'Val (10);
                                 when 'r' => Ch := Character'Val (13);
                                 when 't' => Ch := Character'Val (9);
                                 when 'v' => Ch := Character'Val (11);
                                 when '\' => Ch := '\';
                                 when '"' => Ch := '"';
                                 when ''' => Ch := ''';
                                 when '?' => Ch := '?';
                                 when others =>
                                    raise Parse_Error with
                                      Integer'Image (Line) & ":" &
                                      Integer'Image (Col) &
                                      ": unknown escape '" & Text (I) & "'";
                              end case;
                              Append (Buf, Ch);
                              I := I + 1;
                              Col := Col + 1;
                           end;
                        end if;
                     elsif Text (I) = ASCII.LF then
                        --  A literal does not run onto the next line.  The
                        --  usual cause is ABNF's `"\"`, the one-character
                        --  string: here a backslash starts an escape, so
                        --  `\"` is a quote inside the string and it goes on.
                        raise Parse_Error with
                          Integer'Image (Line) & ":" & Integer'Image (At_Col) &
                          ": this string literal does not end on its line.  "
                          & "A backslash in ""..."" starts an escape, so `\""` "
                          & "is a quote inside the string and `""\""` never "
                          & "closes: write a backslash as `\\` or %x5C";
                     else
                        Append (Buf, Text (I));
                        I := I + 1;
                        Col := Col + 1;
                     end if;
                  end loop;
                  if not Closed then
                     raise Parse_Error with
                       Integer'Image (Line) & ":" & Integer'Image (Col) &
                       ": unterminated string literal";
                  end if;
                  Regex_Next := False;
                  Emit (T_String, To_String (Buf), At_Col);
               end;
            when '.' =>
               if Hbnf_Notation and then I < Text'Last and then Text (I + 1) = '.'
               then
                  Emit (T_DotDot);  I := I + 2;  Col := Col + 2;
               else
                  raise Parse_Error with
                    Integer'Image (Line) & ":" & Integer'Image (Col) &
                    ": unexpected character '.'" & Character_Hint ('.');
               end if;
            when '%' =>
               declare
                  Start : constant Positive := I + 1;
               begin
                  I := I + 1;
                  while I <= Text'Last
                    and then (Text (I) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9'
                                        | '.' | '-')
                  loop
                     I := I + 1;
                  end loop;
                  if Text (Start .. I - 1) in "as" | "same" then
                     --  `%as` and `%same` were hbnf's own words, not ABNF's:
                     --  they are written `x as K` and `$K`.
                     raise Parse_Error with
                       Integer'Image (Line) & ":" & Integer'Image (Col)
                       & ": `%" & Text (Start .. I - 1) & "` is "
                       & (if Text (Start .. I - 1) = "as"
                          then "written `as`: `x as K` keeps the text x "
                               & "matched under the name K"
                          else "written `$`: `$K` is the text kept as K, "
                               & "again, later in the same sequence")
                       & (if Hbnf_Notation
                          then ".  (tools/hbnf_modernize.py rewrites a "
                               & "grammar.)"
                          else ".  ABNF and the other dialects have no "
                               & "back-reference; take the `dialect` line out "
                               & "to read the file in hbnf's own notation, "
                               & "where `x as K` and `$K` are written.");
                  end if;
                  Emit (T_Pct, Text (Start .. I - 1));
                  Col := Col + (I - Start + 1);
                  --  `%spaces(k + 1)`: the number is an expression in
                  --  parentheses, one name for the parser (`%spaces k` is a name).
                  if (Text (Start .. I - 1) in "spaces" | "col" | "num"
                      and then I <= Text'Last and then Text (I) = '(')
                    or else (Text (Start .. I - 1) in "where" | "exit"
                             and then I <= Text'Last
                             and then Text (I) in ' ' | ASCII.HT | '(')
                  then
                     declare
                        Op_Pos : Natural := I;
                     begin
                        while Op_Pos <= Text'Last
                          and then Text (Op_Pos) in ' ' | ASCII.HT
                        loop
                           Op_Pos := Op_Pos + 1;
                        end loop;
                        if Op_Pos <= Text'Last and then Text (Op_Pos) = '(' then
                           declare
                              Depth : Natural := 0;
                              J     : Positive := Op_Pos;
                           begin
                              while J <= Text'Last loop
                                 if Text (J) = ASCII.LF then
                                    raise Parse_Error with
                                      Integer'Image (Line) & ":" & Integer'Image (Col)
                                      & ": `%" & Text (Start .. I - 1) & "(`: the "
                                      & "expression ends with `)` on the same line";
                                 elsif Text (J) = '(' then
                                    Depth := Depth + 1;
                                 elsif Text (J) = ')' then
                                    Depth := Depth - 1;
                                    exit when Depth = 0;
                                 end if;
                                 J := J + 1;
                              end loop;
                              if J > Text'Last then
                                 raise Parse_Error with
                                   Integer'Image (Line) & ":" & Integer'Image (Col)
                                   & ": `%" & Text (Start .. I - 1) & "(`: the "
                                   & "expression ends with `)`";
                              end if;
                              Emit (T_Name, Text (Op_Pos + 1 .. J - 1));
                              Col := Col + (J + 1 - I);
                              I := J + 1;
                           end;
                        end if;
                     end;
                  end if;
                  --  `%bind types += declarators.name`: the context, then the
                  --  path of the field to add.  (`%bind { code }` is code.)
                  if Text (Start .. I - 1) = "bind" then
                     declare
                        J : Natural := I;
                        function Word_Char (C : Character; Dot : Boolean)
                          return Boolean is
                          (C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-'
                           or else (Dot and then C = '.'));
                        procedure Skip is
                        begin
                           while J <= Text'Last
                             and then Text (J) in ' ' | ASCII.HT
                           loop
                              J := J + 1;
                           end loop;
                        end Skip;
                        Ctx_First, Ctx_Last, Path_First, Path_Last : Natural;
                     begin
                        Skip;
                        if J <= Text'Last and then Word_Char (Text (J), False)
                        then
                           Ctx_First := J;
                           while J <= Text'Last
                             and then Word_Char (Text (J), False)
                           loop
                              J := J + 1;
                           end loop;
                           Ctx_Last := J - 1;
                           Skip;
                           if J + 1 > Text'Last
                             or else Text (J .. J + 1) /= "+="
                           then
                              raise Parse_Error with
                                Integer'Image (Line) & ":" & Integer'Image (Col)
                                & ": `%bind` adds a field to a context: "
                                & "`%bind types += declarators.name`";
                           end if;
                           J := J + 2;
                           Skip;
                           Path_First := J;
                           while J <= Text'Last
                             and then Word_Char (Text (J), True)
                           loop
                              J := J + 1;
                           end loop;
                           Path_Last := J - 1;
                           if Path_Last < Path_First then
                              raise Parse_Error with
                                Integer'Image (Line) & ":" & Integer'Image (Col)
                                & ": `%bind " & Text (Ctx_First .. Ctx_Last)
                                & " +=` needs the field to add: "
                                & "`%bind types += declarators.name`";
                           end if;
                           Emit (T_Name, Text (Ctx_First .. Ctx_Last));
                           Emit (T_Name, Text (Path_First .. Path_Last));
                           Col := Col + (J - I);
                           I := J;
                        end if;
                     end;
                  end if;
               end;
            when '@' =>
               --  `"icmp"@1`: the value of an enum's literal.
               Emit (T_At);  I := I + 1;  Col := Col + 1;
            when '=' =>
               --  `=/` adds alternatives to a rule (RFC 5234 §3.3).
               if I < Text'Last and then Text (I + 1) = '/' then
                  Emit (T_Eq_Slash);  I := I + 2;  Col := Col + 2;
               elsif I < Text'Last and then Text (I + 1) = '>' then
                  --  `=>`: what happens because the alternative matched.  What follows, to the end
                  --  of the alternative (a line end, `|`, a closing bracket, a `%` word, a
                  --  comment), is the consequences, one token of text that the reader splits at
                  --  the commas (CONTEXTS.md section 30).  `=>>` is the same with a rewrite that rewinds:
                  --  the parse is read again from the start of the text (the token's text is `>`), where `=>`
                  --  goes on reading at the start of the text it replaced.
                  if I + 1 < Text'Last and then Text (I + 2) = '>' then
                     Emit (T_Arrow, ">");  I := I + 3;  Col := Col + 3;
                  else
                     Emit (T_Arrow);  I := I + 2;  Col := Col + 2;
                  end if;
                  Raw_Consequence (I, Col);
               else
                  Emit (T_Eq, (if Legacy_Ops then "" else "="));
                  I := I + 1;  Col := Col + 1;
               end if;
            when ':' =>
               --  The other notations' assignment operators, so a grammar
               --  lifted out of a spec reads as written (RFCPLAN.md step
               --  7a): `::=` is Naur's and ALGOL 60's, `:=` is Wirth's,
               --  and a bare `:` is yacc's and POSIX's.  All three are `=`.
               --
               --  When wire widths land (step 7b) a width is a `:` glued to
               --  a name and followed by a digit; nothing here may consume
               --  that, so the `:` cases stay as narrow as they are.
               if not Legacy_Ops and then I + 2 <= Text'Last
                 and then Text (I .. I + 2) = "::="
                 and then not Toks.Is_Empty
                 and then Toks.Last_Element.Kind = T_Name
                 and then Toks.Last_Element.Col = 1
               then
                  --  A metarule (`level ::= 1..17`): it defines a domain, a set
                  --  of values, and its body is kept as written, through the
                  --  lines that continue it.
                  declare
                     J    : Positive := I + 3;
                     Raw  : Unbounded_String;
                     In_Q : Boolean := False;
                  begin
                     loop
                        while J <= Text'Last and then Text (J) /= ASCII.LF loop
                           if Text (J) = '"' then
                              In_Q := not In_Q;
                              Append (Raw, '"');
                           elsif Text (J) = ';' and then not In_Q then
                              while J <= Text'Last and then Text (J) /= ASCII.LF loop
                                 J := J + 1;
                              end loop;
                              exit;
                           else
                              Append (Raw, Text (J));
                           end if;
                           J := J + 1;
                        end loop;
                        exit when J >= Text'Last;
                        if Text (J + 1) in ' ' | ASCII.HT | '|' | '/' then
                           Append (Raw, ' ');
                           J := J + 1;
                           Line := Line + 1;
                           Col := 1;
                        else
                           exit;
                        end if;
                     end loop;
                     Emit (T_Meta, To_String (Raw));
                     I := J;
                  end;
               elsif not Legacy_Ops and then I + 2 <= Text'Last
                 and then Text (I + 1) = ':'
                 and then Text (I + 2) in ' ' | ASCII.HT
               then
                  --  `name :: type = ...`: the type of the value a rule has (RFCPLAN.md
                  --  step 15).  A word of its own, `::`, which the rule head reads.
                  Emit (T_Name, "::");  I := I + 2;  Col := Col + 2;
               elsif I + 1 < Text'Last and then Text (I + 1) = ':'
                 and then Text (I + 2) = '='
               then
                  Emit (T_Eq);  I := I + 3;  Col := Col + 3;
               elsif I < Text'Last and then Text (I + 1) = '=' then
                  Emit (T_Eq, (if Legacy_Ops then "" else ":="));
                  I := I + 2;  Col := Col + 2;
               elsif Glued_Width_Colon then
                  --  `ttl:8`, `data:[len]`, `src:(n)*rec`, `n:bits(w)`: the
                  --  bit layer.  An expression is kept as the text written.
                  Emit (T_Colon);  I := I + 1;  Col := Col + 1;
                  if Text (I) = '[' then
                     Take_Raw (T_Octets);
                  elsif Text (I) = '(' then
                     declare
                        M : constant Natural := Matching (I);
                        K : Natural := M + 1;
                     begin
                        while M /= 0 and then K <= Text'Last
                          and then Text (K) in ' ' | ASCII.HT
                        loop
                           K := K + 1;
                        end loop;
                        if M /= 0 and then K <= Text'Last
                          and then Text (K) = '*'
                        then
                           Take_Raw (T_Count);
                        end if;
                     end;
                  elsif I + 4 <= Text'Last and then Text (I .. I + 4) = "bits("
                  then
                     I := I + 4;  Col := Col + 4;
                     Take_Raw (T_Bits);
                  end if;
               else
                  --  A bare `:` is yacc's, and yacc's `|` is unordered: its
                  --  tables resolve the choice.  hbnf's `|` is PEG
                  --  first-match, so a pasted yacc grammar compiles and can
                  --  mean something else.  Say so once per file — silently
                  --  changing a grammar's meaning is the one outcome 7a
                  --  must not produce.
                  if not Bar_Is_Union then
                  Warn_Once
                    ("yacc-colon:" & To_String (Current_File),
                     (if Current_File = Null_Unbounded_String then ""
                      else To_String (Current_File) & ":")
                     & Img (Line),
                     "`:` is yacc's assignment operator, and yacc's `|` is "
                     & "unordered — its tables resolve the choice.  hbnf's "
                     & "`|` is ordered: the first branch that matches wins, "
                     & "so write the longer alternative first.  Where order "
                     & "should not matter (yacc's `|`, BNF's, EBNF's), write "
                     & "`/`: hbnf finds an order that gives the same language, "
                     & "or says why none does.  Or name the notation: the line "
                     & "`dialect ybnf` reads `|` as the union.");
                  end if;
                  Emit (T_Eq);  I := I + 1;  Col := Col + 1;
               end if;
            --  `|` separates alternatives, as in BNF, EBNF and yacc, and
            --  means ordered choice.  `/` is ABNF's union (RFCPLAN.md,
            --  decision 1); the reader takes it where the two mean the same.
            when '|' =>
               Emit (if Bar_Is_Union then T_Slash else T_Bar);
               I := I + 1;  Col := Col + 1;
            when '/' =>
               if I < Text'Last and then Text (I + 1) = '*' then
                  Block_Comment ("*/");
               else
                  Emit (T_Slash);  I := I + 1;  Col := Col + 1;
               end if;
            when '(' | '[' =>
               --  `(*` opens a Wirth comment only when a blank follows it.
               --  `(*word)` is a group holding a repetition and stays one;
               --  ISO 14977 writes `(* text *)`, so the blank is the whole
               --  of the difference and it is cheap to require.
               if Text (I) = '(' and then I + 1 < Text'Last
                 and then Text (I + 1) = '*'
                 and then Text (I + 2) in ' ' | ASCII.HT | ASCII.LF | ASCII.CR
               then
                  Block_Comment ("*)");
               else
                  Emit (if Text (I) = '(' then T_LParen else T_LBrack);
                  Group_Depth := Group_Depth + 1;
                  I := I + 1;  Col := Col + 1;
               end if;
            when ')' | ']' =>
               Emit (if Text (I) = ')' then T_RParen else T_RBrack);
               if Group_Depth > 0 then
                  Group_Depth := Group_Depth - 1;
               end if;
               I := I + 1;  Col := Col + 1;
            when '<' =>
               --  `<...>` names a rule, and may have spaces, as a section
               --  does in literate programming: `<table reference>` is the
               --  rule `table-reference`, and `<pchar>` is `pchar`.  At the
               --  start of a line it is a rule's name; anywhere else it is a
               --  reference, which Finish resolves, or reports as a rule that
               --  is not written yet (what ABNF calls a prose-val: words
               --  for a rule).  It ends at the `>` on the same line.
               declare
                  At_Col : constant Positive := Col;
                  Start  : constant Positive := I + 1;
               begin
                  I := I + 1;  Col := Col + 1;
                  while I <= Text'Last and then Text (I) not in '>' | ASCII.LF
                  loop
                     I := I + 1;  Col := Col + 1;
                  end loop;
                  if I > Text'Last or else Text (I) /= '>' then
                     raise Parse_Error with
                       Integer'Image (Line) & ":" & Integer'Image (At_Col)
                       & ": a `<...>` rule name ends with `>` on the same "
                       & "line";
                  end if;
                  if At_Col = 1 then
                     declare
                        Id : constant String := Prose_Id (Text (Start .. I - 1));
                     begin
                        if Id = "" then
                           raise Parse_Error with
                             Integer'Image (Line) & ": 1: `<>` names no rule";
                        end if;
                        if not Bnf_Spellings.Contains (Id) then
                           Bnf_Spellings.Insert
                             (Id, Text (Start - 1 .. I));
                        end if;
                        Emit (T_Name, Id, At_Col);
                     end;
                  else
                     Emit (T_Prose, Text (Start .. I - 1), At_Col);
                  end if;
                  I := I + 1;  Col := Col + 1;
               end;
            when '*' =>
               if Ebnf_Here and then not Toks.Is_Empty
                 and then Toks.Last_Element.Kind = T_Number
               then
                  --  ISO 14977's `n * x` is exactly n, which is `nx` here.
                  I := I + 1;  Col := Col + 1;
               elsif I > Text'First and then Text (I - 1) in ' ' | ASCII.HT
                 and then not Toks.Is_Empty
                 and then Toks.Last_Element.Kind = T_Number
                 and then Toks.Last_Element.Line = Line
                 --  In hbnf's own notation `65 *x` and `0x2E *x` are a code
                 --  point and a repetition; only `3 * x`, spaced on both
                 --  sides, is EBNF's way of writing a count.
                 and then (not Hbnf_Notation
                           or else (I < Text'Last
                                    and then Text (I + 1) in ' ' | ASCII.HT
                                    and then not (Length (Toks.Last_Element.Text) > 2
                                      and then Ada.Strings.Unbounded.Element (Toks.Last_Element.Text, 1) = '0'
                                      and then Ada.Strings.Unbounded.Element (Toks.Last_Element.Text, 2)
                                                 in 'x' | 'X' | 'b' | 'B')))
               then
                  raise Parse_Error with
                    Integer'Image (Line) & ":" & Integer'Image (Col)
                    & ": `" & To_String (Toks.Last_Element.Text) & " * x` is "
                    & "EBNF's way of writing exactly "
                    & To_String (Toks.Last_Element.Text) & ", which neither "
                    & "ABNF nor hbnf spells that way" & ASCII.LF
                    & "  Write `" & To_String (Toks.Last_Element.Text)
                    & "x` for exactly " & To_String (Toks.Last_Element.Text)
                    & " (`" & To_String (Toks.Last_Element.Text)
                    & "*x` is that many or more), or read the file as EBNF: "
                    & "a line `ebnf` in it, or `--ebnf`";
               else
                  Emit (T_Star);   I := I + 1;  Col := Col + 1;
               end if;
            when '-' =>
               if I + 1 < Text'Last and then Text (I + 1) = '>' and then Text (I + 2) = '>' then
                  --  `->>`: the tree is as if what follows had matched
                  Emit (T_Tree);  I := I + 3;  Col := Col + 3;
                  Raw_Consequence (I, Col, Gives_Text => True);
               elsif I < Text'Last and then Text (I + 1) = '>' then
                  --  `->`: the rule yields the text of what follows
                  Emit (T_Yield);  I := I + 2;  Col := Col + 2;
                  Raw_Consequence (I, Col, Gives_Text => True);
               else
                  Emit (T_Dash);   I := I + 1;  Col := Col + 1;
               end if;
            when '~' => Emit (T_Tilde);  I := I + 1;  Col := Col + 1;
            when '#' =>
               --  `n#m x`: x, comma, x ... (decision 12).
               Emit (T_Hash);  I := I + 1;  Col := Col + 1;
            when '!' =>
               --  `!x`: x must not match here (nothing is consumed).
               Emit (T_Pct, "not");  I := I + 1;  Col := Col + 1;
            when '&' =>
               --  `&x`: x must match here (nothing is consumed).
               Emit (T_Pct, "and");  I := I + 1;  Col := Col + 1;
            when ''' =>
               if Ebnf_Here then
                  --  ISO 14977: 'abc' is a string, as "abc" is.
                  declare
                     At_Col : constant Positive := Col;
                     Start  : constant Positive := I + 1;
                  begin
                     I := I + 1;  Col := Col + 1;
                     while I <= Text'Last and then Text (I) not in ''' | ASCII.LF
                     loop
                        I := I + 1;  Col := Col + 1;
                     end loop;
                     if I > Text'Last or else Text (I) /= ''' then
                        raise Parse_Error with
                          Integer'Image (Line) & ":" & Integer'Image (At_Col)
                          & ": this string does not end on its line";
                     end if;
                     Emit (T_String, Text (Start .. I - 1), At_Col);
                     I := I + 1;  Col := Col + 1;
                  end;
               else
                  --  A character literal 'c' (or a C escape): one code point.
                  declare
                     At_Col : constant Natural := Col;
                     Buf    : Unbounded_String := Null_Unbounded_String;
                  begin
                     I := I + 1;  Col := Col + 1;
                     if I > Text'Last then
                        raise Parse_Error with
                          Integer'Image (Line) & ":" & Integer'Image (Col) &
                          ": unterminated character literal";
                     end if;
                     if Text (I) = ''' then
                        raise Parse_Error with
                          Integer'Image (Line) & ":" & Integer'Image (Col) &
                          ": empty character literal";
                     end if;
                     if Text (I) = '\' and then I < Text'Last and then Text (I + 1) = '''
                       and then (I + 1 = Text'Last or else Text (I + 2) /= ''')
                     then
                        --  `'\'`: a backslash directly before the closing quote is a backslash (CONTEXTS section 26,
                        --  item 2); `'\''` is still an escaped quote
                        Append (Buf, '\');
                        I := I + 1;  Col := Col + 1;
                     elsif Text (I) = '\' then
                        I := I + 1;  Col := Col + 1;
                        if I > Text'Last then
                           raise Parse_Error with
                             Integer'Image (Line) & ":" & Integer'Image (Col) &
                             ": escape at end of character literal";
                        end if;
                        if Text (I) in '0' .. '7' then
                           declare
                              Val : Natural := 0;
                              N   : Natural := 0;
                           begin
                              while N < 3 and then I <= Text'Last
                                and then Text (I) in '0' .. '7' loop
                                 Val := Val * 8
                                   + (Character'Pos (Text (I))
                                      - Character'Pos ('0'));
                                 N := N + 1;  I := I + 1;  Col := Col + 1;
                              end loop;
                              if Val > 255 then
                                 raise Parse_Error with
                                   Integer'Image (Line) & ":" &
                                   Integer'Image (Col) & ": bad octal escape";
                              end if;
                              Append (Buf, Character'Val (Val));
                           end;
                        elsif Text (I) = 'x' then
                           declare
                              Val : Natural := 0;
                              N   : Natural := 0;
                           begin
                              I := I + 1;  Col := Col + 1;
                              while I <= Text'Last
                                and then Hex_Digit (Text (I)) >= 0 loop
                                 Val := Val * 16 + Hex_Digit (Text (I));
                                 N := N + 1;  I := I + 1;  Col := Col + 1;
                              end loop;
                              if N = 0 or else Val > 255 then
                                 raise Parse_Error with
                                   Integer'Image (Line) & ":" &
                                   Integer'Image (Col) & ": bad hex escape";
                              end if;
                              Append (Buf, Character'Val (Val));
                           end;
                        else
                           declare
                              Ch : Character;
                           begin
                              case Text (I) is
                                 when 'a' => Ch := Character'Val (7);
                                 when 'b' => Ch := Character'Val (8);
                                 when 'f' => Ch := Character'Val (12);
                                 when 'n' => Ch := Character'Val (10);
                                 when 'r' => Ch := Character'Val (13);
                                 when 't' => Ch := Character'Val (9);
                                 when 'v' => Ch := Character'Val (11);
                                 when '\' => Ch := '\';
                                 when '"' => Ch := '"';
                                 when ''' => Ch := ''';
                                 when '?' => Ch := '?';
                                 when others =>
                                    raise Parse_Error with
                                      Integer'Image (Line) & ":" &
                                      Integer'Image (Col) & ": unknown escape '"
                                      & Text (I) & "'";
                              end case;
                              Append (Buf, Ch);
                              I := I + 1;  Col := Col + 1;
                           end;
                        end if;
                     else
                        --  'é': the bytes of one UTF-8 character are one
                        --  code point.
                        declare
                           Lead : constant Natural := Character'Pos (Text (I));
                        begin
                           Append (Buf, Text (I));
                           I := I + 1;  Col := Col + 1;
                           while Lead >= 16#C0# and then I <= Text'Last
                             and then Character'Pos (Text (I)) in 16#80# .. 16#BF#
                           loop
                              Append (Buf, Text (I));
                              I := I + 1;
                           end loop;
                        end;
                     end if;
                     if I > Text'Last or else Text (I) /= ''' then
                        raise Parse_Error with
                          Integer'Image (Line) & ":" & Integer'Image (Col) &
                          ": character literal must be one character";
                     end if;
                     I := I + 1;  Col := Col + 1;   --  closing quote
                     Emit (T_Char, To_String (Buf), At_Col);
                  end;
               end if;
            when '{' =>
               if Ebnf_Here
                 and then not (not Toks.Is_Empty
                               and then Toks.Last_Element.Kind = T_Pct)
               then
                  --  ISO 14977: `{ x }` repeats x, zero or more times.
                  Emit (T_Star);  Emit (T_LParen);
                  I := I + 1;  Col := Col + 1;
               else
                  --  A raw code block (preamble, scanner action, or epilogue): capture the
                  --  text between matching braces.  Braces nest, and a `"` string
                  --  literal is copied verbatim so a `}` inside one is not taken
                  --  as the block's close.
                  declare
                     Depth : Natural := 1;
                     Buf   : Unbounded_String := Null_Unbounded_String;

                     --  `<name> = Rust { ... }`: the block is that language's,
                     --  whatever the file's `language` is.
                     Block_Lang : Lang_Kind := Lang;
                  begin
                     if Natural (Toks.Length) >= 2
                       and then Toks.Last_Element.Kind = T_Name
                       and then Toks (Toks.Last_Index - 1).Kind = T_Eq
                     then
                        declare
                           Tag : constant String :=
                             Ada.Characters.Handling.To_Lower
                               (To_String (Toks.Last_Element.Text));
                        begin
                           if Tag = "c" then Block_Lang := C_Lang;
                           elsif Tag = "rust" then Block_Lang := Rust_Lang;
                           elsif Tag = "zig" then Block_Lang := Zig_Lang;
                           elsif Tag = "ada" then Block_Lang := Ada_Lang;
                           end if;
                        end;
                     end if;
                     I := I + 1;  Col := Col + 1;
                     while I <= Text'Last loop
                        case Text (I) is
                           when '{' =>
                              Depth := Depth + 1;
                              Append (Buf, Text (I));
                              I := I + 1;  Col := Col + 1;
                           when '}' =>
                              Depth := Depth - 1;
                              if Depth = 0 then
                                 I := I + 1;  Col := Col + 1;
                                 exit;
                              end if;
                              Append (Buf, Text (I));
                              I := I + 1;  Col := Col + 1;
                           when '"' =>
                              Append (Buf, Text (I));
                              I := I + 1;  Col := Col + 1;
                              while I <= Text'Last and then Text (I) /= '"' loop
                                 if Text (I) = '\' and then I < Text'Last then
                                    Append (Buf, Text (I));
                                    I := I + 1;  Col := Col + 1;
                                 end if;
                                 Append (Buf, Text (I));
                                 I := I + 1;  Col := Col + 1;
                              end loop;
                              if I <= Text'Last then
                                 Append (Buf, Text (I));
                                 I := I + 1;  Col := Col + 1;
                              end if;
                           when ''' =>
                              if Block_Lang = Ada_Lang and then I > Text'First
                                and then (Text (I - 1) in 'a' .. 'z'
                                  or else Text (I - 1) in 'A' .. 'Z'
                                  or else Text (I - 1) in '0' .. '9'
                                  or else Text (I - 1) = '_')
                              then
                                 --  Ada attribute (X'Pos): skip quote + name.
                                 Append (Buf, Text (I));
                                 I := I + 1;  Col := Col + 1;
                                 while I <= Text'Last
                                   and then (Text (I) in 'a' .. 'z'
                                     or else Text (I) in 'A' .. 'Z'
                                     or else Text (I) in '0' .. '9'
                                     or else Text (I) = '_')
                                 loop
                                    Append (Buf, Text (I));
                                    I := I + 1;  Col := Col + 1;
                                 end loop;
                              else
                                 --  Char literal 'x': copied verbatim.
                                 Append (Buf, Text (I));
                                 I := I + 1;  Col := Col + 1;
                                 while I <= Text'Last and then Text (I) /= ''' loop
                                    if Text (I) = '\' and then I < Text'Last then
                                       Append (Buf, Text (I));
                                       I := I + 1;  Col := Col + 1;
                                    end if;
                                    Append (Buf, Text (I));
                                    I := I + 1;  Col := Col + 1;
                                 end loop;
                                 if I <= Text'Last then
                                    Append (Buf, Text (I));
                                    I := I + 1;  Col := Col + 1;
                                 end if;
                              end if;
                           when '/' =>
                              if (Block_Lang = C_Lang or else Block_Lang = Rust_Lang)
                                and then I < Text'Last and then Text (I + 1) = '*'
                              then
                                 --  Block comment: skip to */.
                                 Append (Buf, Text (I));
                                 Append (Buf, Text (I + 1));
                                 I := I + 2;  Col := Col + 2;
                                 while I <= Text'Last loop
                                    if Text (I) = '*' and then I < Text'Last
                                      and then Text (I + 1) = '/'
                                    then
                                       Append (Buf, Text (I));
                                       Append (Buf, Text (I + 1));
                                       I := I + 2;  Col := Col + 2;
                                       exit;
                                    end if;
                                    if Text (I) = ASCII.LF then
                                       Line := Line + 1;  Col := 1;
                                    else
                                       Col := Col + 1;
                                    end if;
                                    Append (Buf, Text (I));
                                    I := I + 1;
                                 end loop;
                              elsif Block_Lang /= Ada_Lang
                                and then I < Text'Last and then Text (I + 1) = '/'
                              then
                                 --  Line comment: skip to newline.
                                 while I <= Text'Last and then Text (I) /= ASCII.LF loop
                                    Append (Buf, Text (I));
                                    I := I + 1;  Col := Col + 1;
                                 end loop;
                              else
                                 Append (Buf, Text (I));
                                 I := I + 1;  Col := Col + 1;
                              end if;
                           when '-' =>
                              if Block_Lang = Ada_Lang and then I < Text'Last
                                and then Text (I + 1) = '-'
                              then
                                 --  Ada line comment: skip to newline.
                                 while I <= Text'Last and then Text (I) /= ASCII.LF loop
                                    Append (Buf, Text (I));
                                    I := I + 1;  Col := Col + 1;
                                 end loop;
                              else
                                 Append (Buf, Text (I));
                                 I := I + 1;  Col := Col + 1;
                              end if;
                           when ASCII.LF =>
                              Append (Buf, Text (I));
                              I := I + 1;  Line := Line + 1;  Col := 1;
                           when others =>
                              Append (Buf, Text (I));
                              I := I + 1;  Col := Col + 1;
                        end case;
                     end loop;
                     if Depth > 0 then
                        raise Parse_Error with
                          Integer'Image (Line) & ":" & Integer'Image (Col) &
                          ": unterminated code block (missing '}')";
                     end if;
                     Emit (T_Code, To_String (Buf));
                  end;
               end if;
            when '}' =>
               if Ebnf_Here then
                  Emit (T_RParen);  I := I + 1;  Col := Col + 1;
               else
                  raise Parse_Error with
                    Integer'Image (Line) & ":" & Integer'Image (Col) &
                    ": unexpected character '}'" & Character_Hint ('}');
               end if;
            when ',' =>
               if Ebnf_Here then
                  I := I + 1;  Col := Col + 1;   --  concatenation
               else
                  raise Parse_Error with
                    Integer'Image (Line) & ":" & Integer'Image (Col) &
                    ": unexpected character ','" & Character_Hint (',');
               end if;
            when '?' =>
               if not Ebnf_Here and then I < Text'Last
                 and then Text (I + 1) = '('
               then
                  --  `?(cond)`: a condition on what has been read.
                  I := I + 1;  Col := Col + 1;
                  Take_Raw (T_Guard);
               elsif Ebnf_Here then
                  --  ISO 14977's special sequence `? words ?`: a rule
                  --  described in words, so a rule not written yet.
                  declare
                     At_Col : constant Positive := Col;
                     Start  : constant Positive := I + 1;
                  begin
                     I := I + 1;  Col := Col + 1;
                     while I <= Text'Last and then Text (I) not in '?' | ASCII.LF
                     loop
                        I := I + 1;  Col := Col + 1;
                     end loop;
                     if I > Text'Last or else Text (I) /= '?' then
                        raise Parse_Error with
                          Integer'Image (Line) & ":" & Integer'Image (At_Col)
                          & ": a special sequence `? ... ?` ends with `?` on "
                          & "the same line";
                     end if;
                     Emit (T_Prose, Text (Start .. I - 1), At_Col);
                     I := I + 1;  Col := Col + 1;
                  end;
               elsif I < Text'Last
                 and then Text (I + 1) in ' ' | ASCII.HT
                 and then (for some K in I + 1 .. Text'Last =>
                             (for all J in I + 1 .. K - 1 =>
                                Text (J) in ' ' | ASCII.HT)
                             and then Text (K) in 'a' .. 'z' | 'A' .. 'Z')
               then
                  --  `identifier ? types`: the text just matched is in a
                  --  context (RFCPLAN.md decision 13).  In hbnf's notation it is written `in` (R647).
                  if Hbnf_Notation then
                     raise Parse_Error with
                       Integer'Image (Line) & ":" & Integer'Image (Col)
                       & ": `x ? S` is written `x in S` (or `x ∈ S`): `identifier in types`";
                  end if;
                  Emit (T_Pct, "test");
                  I := I + 1;  Col := Col + 1;
               elsif I + 2 <= Text'Last and then Text (I + 1) = '!'
                 and then Text (I + 2) in ' ' | ASCII.HT
               then
                  --  `identifier ?! types`: the text just matched is not in it.  In hbnf's notation it is written `not in` (R647).
                  if Hbnf_Notation then
                     raise Parse_Error with
                       Integer'Image (Line) & ":" & Integer'Image (Col)
                       & ": `x ?! S` is written `x not in S` (or `x ∉ S`): `identifier not in types`";
                  end if;
                  Emit (T_Pct, "nottest");
                  I := I + 2;  Col := Col + 2;
               else
                  raise Parse_Error with
                    Integer'Image (Line) & ":" & Integer'Image (Col) &
                    ": unexpected character '?'" & Character_Hint ('?');
               end if;
            when '0' .. '9' =>
               declare
                  Start : constant Positive := I;
               begin
                  if Text (I) = '0' and then I + 2 <= Text'Last
                    and then Text (I + 1) in 'x' | 'X'
                    and then Hex_Digit (Text (I + 2)) >= 0
                  then
                     --  0x86DD: an enum value (`"ipv6"@0x86DD`), or a constant
                     --  of the bit layer, as wide as its digits.
                     I := I + 2;
                     while I <= Text'Last and then Hex_Digit (Text (I)) >= 0
                     loop
                        I := I + 1;
                     end loop;
                  elsif Text (I) = '0' and then I + 2 <= Text'Last
                    and then Text (I + 1) in 'o' | 'O'
                    and then Text (I + 2) in '0' .. '7'
                  then
                     --  0o17: octal, three bits to a digit in the bit layer.
                     I := I + 2;
                     while I <= Text'Last and then Text (I) in '0' .. '7' loop
                        I := I + 1;
                     end loop;
                  elsif Text (I) = '0' and then I + 2 <= Text'Last
                    and then Text (I + 1) in 'b' | 'B'
                    and then Text (I + 2) in '0' | '1'
                  then
                     --  0b101: a constant of the bit layer, a bit to a digit.
                     I := I + 2;
                     while I <= Text'Last and then Text (I) in '0' | '1' loop
                        I := I + 1;
                     end loop;
                  else
                     while I <= Text'Last and then Text (I) in '0' .. '9' loop
                        I := I + 1;
                     end loop;
                  end if;
                  Emit (T_Number, Text (Start .. I - 1));
                  Col := Col + (I - Start);
               end;
            when others =>
               if Hbnf_Notation and then I + 2 <= Text'Last
                 and then Text (I) = Character'Val (16#E2#) and then Text (I + 1) = Character'Val (16#88#)
                 and then Text (I + 2) in Character'Val (16#88#) | Character'Val (16#89#)
               then
                  --  `∈` and `∉` (U+2208, U+2209): what `in` and `not in` say, as `?` and `?!` do (CONTEXTS section 29)
                  Emit (T_Pct, (if Text (I + 2) = Character'Val (16#88#) then "test" else "nottest"));
                  I := I + 3;  Col := Col + 1;
               elsif Hbnf_Notation and then I + 2 <= Text'Last
                 and then Text (I) = Character'Val (16#E2#) and then Text (I + 1) = Character'Val (16#88#)
                 and then Text (I + 2) = Character'Val (16#A9#)
               then
                  --  `∩` (U+2229): what `intersect` says
                  Emit (T_Pct, "both");
                  I := I + 3;  Col := Col + 1;
               elsif Text (I) in 'i' | 's' | 'r'
                 and then (Hbnf_Notation or else Abnf_Here)
                 and then Flags_Then_Quote (I)
               then
                  --  `i"abc"`, `s"abc"`, `r"\d+"`, `ir"[a-f]+"`: a string
                  --  with flags, as Python has them.  The flags are the
                  --  letters against the quote.
                  declare
                     Start : constant Positive := I;
                  begin
                     while Text (I) /= '"' loop
                        I := I + 1;
                     end loop;
                     declare
                        Flags : constant String := Text (Start .. I - 1);
                        Fix   : constant String :=
                          (if Flags = "ri" then "ir" elsif Flags = "rs" then "sr"
                           else "");
                     begin
                        if Abnf_Here then
                           raise Parse_Error with
                             Integer'Image (Line) & ":" & Integer'Image (Col)
                             & ": `" & Flags & """...""` is hbnf's spelling; "
                             & "ABNF writes `%i""...""` (RFC 7405) or "
                             & "`%s""...""`, and has no regular expressions.  "
                             & "Take the line `dialect abnf` out to read the "
                             & "file as hbnf";
                        elsif Fix /= "" then
                           raise Parse_Error with
                             Integer'Image (Line) & ":" & Integer'Image (Col)
                             & ": the flags of a string go in the order `"
                             & Fix & """...""`, the case flag before `r`; `"
                             & Flags & """...""` is refused";
                        elsif Flags not in "i" | "s" | "r" | "ir" | "sr" then
                           raise Parse_Error with
                             Integer'Image (Line) & ":" & Integer'Image (Col)
                             & ": `" & Flags & """...""`: the flags of a "
                             & "string are `i` (any case), `s` (this case), "
                             & "`r` (a regular expression), and `ir` or `sr`";
                        end if;
                        Emit (T_Prefix, Flags);
                        Col := Col + Flags'Length;
                        Regex_Next := (for some C of Flags => C = 'r');
                     end;
                  end;
               elsif Name_Start (Text (I)) or else Up_Path_At (I) then
                  declare
                     Start : constant Positive := I;
                  begin
                     --  `^.rule`, `^.^.rule`: the rule of the grammar that includes this
                     --  one, one level out for each `^.`
                     while Up_Path_At (I) and then Text (I) = '^' loop
                        I := I + 2;
                     end loop;
                     --  `scope.rule`, and `a.b.rule`: a dot between names is
                     --  the scope operator (Scoped reads it), never a part of
                     --  a name.  EBNF ends a rule with `.`, so it has none.
                     loop
                        while I <= Text'Last and then Name_Char (Text (I)) loop
                           I := I + 1;
                        end loop;
                        exit when Ebnf_Here or else I >= Text'Last
                          or else Text (I) /= '.'
                          or else not Name_Start (Text (I + 1));
                        I := I + 1;
                     end loop;
                     --  `name(args)` with the parenthesis against the name is a
                     --  parameterised rule's head or a use of one: the whole
                     --  call is one name, read by Expand_Params.
                     if I <= Text'Last and then Text (I) = '('
                       and then Text (Start .. I - 1) not in "bitsof" | "bits"
                       and then not (Hbnf_Notation and then Text (Start .. I - 1) in "C" | "P" | "Cr" | "Pr"
                                     and then I < Text'Last and then Text (I + 1) = '(')
                       and then not (not Toks.Is_Empty
                                     and then Toks.Last_Element.Kind = T_Colon)
                     then
                        declare
                           Depth : Natural := 0;
                           In_Q  : Boolean := False;
                           Q     : Character := '"';
                        begin
                           while I <= Text'Last loop
                              if Text (I) = ASCII.LF then
                                 raise Parse_Error with
                                   Integer'Image (Line) & ":" & Integer'Image (Col)
                                   & ": `" & Text (Start .. I - 1) & "`: the "
                                   & "arguments of a parameterised rule end with "
                                   & "`)` on the same line";
                              end if;
                              if In_Q then
                                 In_Q := Text (I) /= Q;
                              elsif Text (I) in '"' | ''' then
                                 In_Q := True;
                                 Q := Text (I);
                              else
                                 if Text (I) = '(' then
                                    Depth := Depth + 1;
                                 elsif Text (I) = ')' then
                                    Depth := Depth - 1;
                                    if Depth = 0 then
                                       I := I + 1;
                                       exit;
                                    end if;
                                 end if;
                              end if;
                              I := I + 1;
                           end loop;
                           if Depth /= 0 then
                              raise Parse_Error with
                                Integer'Image (Line) & ":" & Integer'Image (Col)
                                & ": `" & Text (Start .. Text'Last)
                                & "`: the arguments of a parameterised rule "
                                & "end with `)`";
                           end if;
                        end;
                     end if;
                     if Hbnf_Notation and then Text (Start .. I - 1) = "as" then
                        --  `x as K`: a word of hbnf's own notation, so no
                        --  rule is named `as` (it is not ABNF's, EBNF's or
                        --  yacc's: those dialects keep it a name).
                        if Col = 1 then
                           raise Parse_Error with
                             Integer'Image (Line) & ":" & Integer'Image (Col)
                             & ": `as` is a word of hbnf's notation (`x as K` keeps the "
                             & "text x matched under the name K), so no rule is named "
                             & "`as`; call this one `as-word`, or the like";
                        end if;
                        Emit (T_Pct, "as");
                     elsif Hbnf_Notation and then Text (Start .. I - 1) = "in" and then Col > 1
                       and then Dollar_After (Text, I)
                     then
                        --  `g.rule in $R`: the rule reads the text kept as R, all of it (a bounded island)
                        Emit (T_Pct, "inside");
                     elsif Hbnf_Notation and then Text (Start .. I - 1) = "within" and then Col > 1
                       and then Operand_After (Text, I)
                       and then Natural (Toks.Length) >= 2
                       and then Toks.Last_Element.Kind = T_Name
                       and then Toks (Toks.Last_Index - 1).Kind = T_Pct
                       and then To_String (Toks (Toks.Last_Index - 1).Text) in "test" | "nottest" | "within"
                     then
                        --  `x in types within A within B`: the name is looked up in the scope A, then B inside it (named
                        --  scopes, C only); a `within` anywhere else is an ordinary word
                        Emit (T_Pct, "within");
                     elsif Hbnf_Notation and then Text (Start .. I - 1) = "in" and then Col > 1
                       and then Operand_After (Text, I)
                     then
                        --  `x in S`: the text x matched is in the set S, as `x ? S` says (CONTEXTS section 29, Q1);
                        --  `in ( "a" "b" )` is one of those
                        Emit (T_Pct, "test");
                     elsif Hbnf_Notation and then Text (Start .. I - 1) = "one" and then Col > 1
                       and then Next_Word_End (Text, I, "of") > 0
                       and then Operand_After (Text, Next_Word_End (Text, I, "of"))
                     then
                        --  `one of ( "a" "ab" )`: the plain words for `in ( ... )` (CONTEXTS section 29, R644)
                        Emit (T_Pct, "test");
                        I := Next_Word_End (Text, I, "of");
                     elsif Hbnf_Notation and then Text (Start .. I - 1) in "choose" | "permute" and then Col > 1
                       and then Count_After (Text, I)
                     then
                        --  `( a b c ) choose 2`, `permute 1*3`: how many of the members, from n or n*m (R659);
                        --  `with replacement` is read below (R permute, S choose); the Rust, Zig and Ada backends refuse S (choose)
                        declare
                           J    : Natural := I;
                           Lo, Hi : Natural := 0;
                           Repl : Boolean := False;
                        begin
                           while Text (J) in ' ' | ASCII.HT loop
                              J := J + 1;
                           end loop;
                           while J <= Text'Last and then Text (J) in '0' .. '9' loop
                              Lo := Lo * 10 + Character'Pos (Text (J)) - Character'Pos ('0');
                              J := J + 1;
                           end loop;
                           Hi := Lo;
                           if J < Text'Last and then Text (J) = '*' and then Text (J + 1) in '0' .. '9' then
                              J := J + 1;
                              Hi := 0;
                              while J <= Text'Last and then Text (J) in '0' .. '9' loop
                                 Hi := Hi * 10 + Character'Pos (Text (J)) - Character'Pos ('0');
                                 J := J + 1;
                              end loop;
                           end if;
                           declare
                              W1 : constant Natural := Next_Word_End (Text, J, "with");
                              W2 : constant Natural := (if W1 > 0 then Next_Word_End (Text, W1, "replacement") else 0);
                           begin
                              if W1 > 0 and then W2 = 0 then
                                 raise Parse_Error with
                                   Integer'Image (Line) & ":" & Integer'Image (Col) & ": `with` here is `with replacement`";
                              elsif W2 > 0 then
                                 --  members may be taken again: R for permute, S for choose
                                 Repl := True;
                                 J := W2;
                              end if;
                           end;
                           if Hi < Lo then
                              raise Parse_Error with
                                Integer'Image (Line) & ":" & Integer'Image (Col) & ": the count of `" & Text (Start .. I - 1)
                                & "` is n or n*m with n up to m";
                           end if;
                           Emit (T_Pct, "pick");
                           Emit (T_Name, (if Text (Start) = 'c' then (if Repl then 'S' else 'C') else (if Repl then 'R' else 'P'))
                                 & ':' & Ada.Strings.Fixed.Trim (Natural'Image (Lo), Ada.Strings.Both) & ':'
                                 & Ada.Strings.Fixed.Trim (Natural'Image (Hi), Ada.Strings.Both));
                           I := J;
                        end;
                     elsif Hbnf_Notation and then Text (Start .. I - 1) in "C" | "P" | "Cr" | "Pr" and then Col > 1
                       and then I < Text'Last and then Text (I) = '(' and then Text (I + 1) = '('
                     then
                        --  `C(( a b c ), 2)`, `P(...)`, `Cr(...)`, `Pr(...)`: the short forms of `( a b c ) choose 2`, `permute 2`,
                        --  and those `with replacement` (R659): the count follows the group, after a comma
                        declare
                           W     : constant String := Text (Start .. I - 1);
                           Open  : constant Natural := I + 1;     --  the group's `(`
                           J     : Natural := Open;
                           Depth : Natural := 0;
                           Lo, Hi : Natural := 0;
                           In_Q  : Boolean := False;
                           Q     : Character := '"';
                           Where_M : constant String := Integer'Image (Line) & ":" & Integer'Image (Col) & ": `" & W & "(( ... ), k)`: ";
                        begin
                           if Pick_Skip_At /= 0 then
                              raise Parse_Error with Where_M & "a short form inside another is not read";
                           end if;
                           while J <= Text'Last and then Text (J) /= ASCII.LF loop
                              if In_Q then
                                 In_Q := Text (J) /= Q;
                              elsif Text (J) = '"' or else Text (J) = ''' then
                                 In_Q := True;
                                 Q := Text (J);
                              elsif Text (J) = '(' then
                                 Depth := Depth + 1;
                              elsif Text (J) = ')' then
                                 Depth := Depth - 1;
                                 exit when Depth = 0;
                              end if;
                              J := J + 1;
                           end loop;
                           if J > Text'Last or else Text (J) /= ')' then
                              raise Parse_Error with Where_M & "the group ends with `)` on the same line";
                           end if;
                           Pick_Skip_At := J + 1;          --  after the group's `)`: `, k )` follows
                           J := J + 1;
                           while J <= Text'Last and then Text (J) in ' ' | ASCII.HT loop
                              J := J + 1;
                           end loop;
                           if J > Text'Last or else Text (J) /= ',' then
                              raise Parse_Error with Where_M & "the count follows the group, after a comma";
                           end if;
                           J := J + 1;
                           while J <= Text'Last and then Text (J) in ' ' | ASCII.HT loop
                              J := J + 1;
                           end loop;
                           if J > Text'Last or else Text (J) not in '0' .. '9' then
                              raise Parse_Error with Where_M & "the count is n or n*m";
                           end if;
                           while J <= Text'Last and then Text (J) in '0' .. '9' loop
                              Lo := Lo * 10 + Character'Pos (Text (J)) - Character'Pos ('0');
                              J := J + 1;
                           end loop;
                           Hi := Lo;
                           if J < Text'Last and then Text (J) = '*' and then Text (J + 1) in '0' .. '9' then
                              J := J + 1;
                              Hi := 0;
                              while J <= Text'Last and then Text (J) in '0' .. '9' loop
                                 Hi := Hi * 10 + Character'Pos (Text (J)) - Character'Pos ('0');
                                 J := J + 1;
                              end loop;
                           end if;
                           while J <= Text'Last and then Text (J) in ' ' | ASCII.HT loop
                              J := J + 1;
                           end loop;
                           if J > Text'Last or else Text (J) /= ')' then
                              raise Parse_Error with Where_M & "the count ends with `)`";
                           end if;
                           if Hi < Lo then
                              raise Parse_Error with Where_M & "the count is n or n*m with n up to m";
                           end if;
                           Pick_Skip_To := J + 1;
                           Emit (T_Pct, "pickfn");
                           Emit (T_Name, (if W (W'First) = 'C' then (if W'Length = 2 then 'S' else 'C') else (if W'Length = 2 then 'R' else 'P'))
                                 & ':' & Ada.Strings.Fixed.Trim (Natural'Image (Lo), Ada.Strings.Both) & ':'
                                 & Ada.Strings.Fixed.Trim (Natural'Image (Hi), Ada.Strings.Both));
                           I := Open;                      --  go on at the group
                        end;
                     elsif Hbnf_Notation and then Text (Start .. I - 1) = "all" and then Col > 1
                       and then Next_Word_End (Text, I, "of") > 0
                       and then Operand_After (Text, Next_Word_End (Text, I, "of"))
                     then
                        --  `all of ( a b c )`: each member once, in any order (CONTEXTS section 29, R649)
                        Emit (T_Pct, "allof");
                        I := Next_Word_End (Text, I, "of");
                     elsif Hbnf_Notation and then Text (Start .. I - 1) in "any" | "some" and then Col > 1
                       and then Next_Word_End (Text, I, "of") > 0
                       and then Operand_After (Text, Next_Word_End (Text, I, "of"))
                     then
                        --  `any of ( a b c )`: none or more of the members, `some of ( a b c )`: one or more, each once,
                        --  in any order (R661)
                        Emit (T_Pct, (if Text (Start .. I - 1) = "any" then "anyof" else "someof"));
                        I := Next_Word_End (Text, I, "of");
                     elsif Hbnf_Notation and then Text (Start .. I - 1) = "intersect" and then Col > 1
                       and then Operand_After (Text, I)
                     then
                        --  `a intersect b`: b matches exactly the text a matched (CONTEXTS section 29, Q2)
                        Emit (T_Pct, "both");
                     elsif Hbnf_Notation and then Text (Start .. I - 1) = "not" and then Col > 1
                       and then Next_Word_End (Text, I, "in") > 0
                       and then Operand_After (Text, Next_Word_End (Text, I, "in"))
                     then
                        --  `x not in S`: as `x ?! S`
                        Emit (T_Pct, "nottest");
                        I := Next_Word_End (Text, I, "in");
                     elsif Hbnf_Notation and then Text (Start .. I - 1) = "where" and then Col > 1
                       and then I < Text'Last and then Text (I) in ' ' | ASCII.HT
                       and then Open_Paren_After_Blank (Text, I)
                     then
                        --  `x where (col = 6)`: the condition, up to its `)` on this line, is one name for the parser
                        declare
                           J     : Natural := I;
                           Depth : Natural := 0;
                           K     : Natural;
                        begin
                           while Text (J) in ' ' | ASCII.HT loop
                              J := J + 1;
                           end loop;
                           K := J;
                           while K <= Text'Last and then Text (K) /= ASCII.LF loop
                              if Text (K) = '(' then
                                 Depth := Depth + 1;
                              elsif Text (K) = ')' then
                                 Depth := Depth - 1;
                                 exit when Depth = 0;
                              end if;
                              K := K + 1;
                           end loop;
                           if K > Text'Last or else Text (K) /= ')' then
                              raise Parse_Error with
                                Integer'Image (Line) & ":" & Integer'Image (Col)
                                & ": `where (`: the condition ends with `)` on the same line";
                           end if;
                           Emit (T_Pct, "where");
                           Emit (T_Name, Text (J + 1 .. K - 1));
                           I := K + 1;
                        end;
                     else
                        Emit (T_Name, Text (Start .. I - 1));
                     end if;
                     Col := Col + (I - Start);
                  end;
               elsif Text (I) = '$' and then Hbnf_Notation and then I < Text'Last
                 and then Name_Start (Text (I + 1))
               then
                  --  `$K`: the text kept as K by `x as K`, again.  (Inside a
                  --  string, `$` is a character like any other; the strings
                  --  are read above.)
                  declare
                     Start : constant Positive := I + 1;
                  begin
                     I := I + 1;
                     while I <= Text'Last and then Name_Char (Text (I)) loop
                        I := I + 1;
                     end loop;
                     --  `$K^` is the capture of the nearest enclosing rule that kept
                     --  K, `$K^R` that of the enclosing rule R: the up step stays
                     --  with the name, as `K^` and `K^R`.
                     if I <= Text'Last and then Text (I) = '^' then
                        I := I + 1;
                        if I <= Text'Last and then Name_Start (Text (I)) then
                           while I <= Text'Last and then Name_Char (Text (I)) loop
                              I := I + 1;
                           end loop;
                        end if;
                     end if;
                     Emit (T_Pct, "same");
                     Col := Col + 1;
                     Emit (T_Name, Text (Start .. I - 1));
                     Col := Col + (I - Start);
                  end;
               elsif Text (I) = '+' and then Joins_Here (I) then
                  Emit (T_Plus);  I := I + 1;  Col := Col + 1;
               else
                  raise Parse_Error with
                    Integer'Image (Line) & ":" & Integer'Image (Col) &
                    ": unexpected character '" & Text (I) & "'"
                    & Character_Hint (Text (I));
               end if;
         end case;
      end loop;
      Emit (T_EOF);
      return Toks;
   end Lex;

   --  ====================================================================
   --  Parser
   --  ====================================================================

   type Parser is record
      Toks : Token_Vectors.Vector;
      Pos  : Positive := 1;
      --  The file is written in hbnf's own notation (no `dialect` line, or
      --  `dialect hbnf`): `0x41` and `i"abc"` spell what `%x41` and `%i"abc"`
      --  spell in ABNF.  Abnf is the file that says `dialect abnf`.
      Hbnf : Boolean := True;
      Abnf : Boolean := False;
      --  The rule being read holds bit fields, where `0x05` is a constant as
      --  wide as its digits and not a code point; and the names that are the
      --  value sets of such fields.
      Wire       : Boolean := False;
      Wire_Names : Path_Sets.Set;
      --  The names of the parameters of the rule being read, each between spaces: a `->` template may name them.
      Params     : Unbounded_String;
   end record;

   function Cur (P : Parser) return Token is (P.Toks (P.Pos));

   --  Store the raw C for one list operation ("head", "entry", "init",
   --  "append", "foreach", "first", "next", "relink"; "key", which is no operation but the text that
   --  @key@ stands for in the others, the key of the element @e@, and @key(X)@ the key of X; and
   --  "generate", text written once for each list type after the structs, for the code a container
   --  needs per type: RB_GENERATE and the comparison it calls).
   procedure Set_List_Override (Op : String; Code : String; Line : Positive)
   is
      N : constant String := "layout_ops " & Op;
   begin
      if Op = "head" then
         Set_Directive (List_Head_Code, N, Code, Line);
      elsif Op = "entry" then
         Set_Directive (List_Entry_Code, N, Code, Line);
      elsif Op = "init" then
         Set_Directive (List_Init_Code, N, Code, Line);
      elsif Op = "append" then
         Set_Directive (List_Append_Code, N, Code, Line);
      elsif Op = "foreach" then
         Set_Directive (List_Foreach_Code, N, Code, Line);
      elsif Op = "first" then
         Set_Directive (List_First_Code, N, Code, Line);
      elsif Op = "next" then
         Set_Directive (List_Next_Code, N, Code, Line);
      elsif Op = "relink" then
         Set_Directive (List_Relink_Code, N, Code, Line);
      elsif Op = "key" then
         Set_Directive (List_Key_Code, N, Code, Line);
      elsif Op = "generate" then
         Set_Directive (List_Generate_Code, N, Code, Line);
      else
         raise Parse_Error with "layout_ops: unknown operation `" & Op & "`";
      end if;
   end Set_List_Override;

   --  A prefix must start a C identifier and continue one.
   function Valid_Prefix (S : String) return Boolean is
     (S'Length > 0
      and then (S (S'First) in 'a' .. 'z' | 'A' .. 'Z' | '_')
      and then (for all C of S => C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_'));

   procedure Next (P : in out Parser) is
   begin
      P.Pos := P.Pos + 1;
   end Next;

   procedure Expect (P : in out Parser; K : Tok_Kind; What : String) is
      T : constant Token := Cur (P);
   begin
      if T.Kind /= K then
         raise Parse_Error with
           Integer'Image (T.Line) & ":" & Integer'Image (T.Col) &
           ": expected " & What;
      end if;
      Next (P);
   end Expect;

   function Expect_Name (P : in out Parser) return Unbounded_String is
      T : constant Token := Cur (P);
   begin
      if T.Kind /= T_Name then
         raise Parse_Error with
           Integer'Image (T.Line) & ":" & Integer'Image (T.Col) &
           ": expected a name";
      end if;
      Next (P);
      return T.Text;
   end Expect_Name;

   function Parse_Atom (P : in out Parser) return Element_Access;
   function Parse_Element (P : in out Parser) return Element_Access;
   function Parse_Pattern (P : in out Parser) return Element_Vectors.Vector;
   function Parse_Alternation (P : in out Parser)
     return Element_Vectors.Vector;

   procedure Append_All
     (Dst : in out Element_Vectors.Vector; Src : Element_Vectors.Vector) is
   begin
      for E of Src loop
         Element_Vectors.Append (Dst, E);
      end loop;
   end Append_All;

   --  True when a literal has a letter, so that case could tell two spellings
   --  of it apart.  `"1"` is `"1"` whatever the file's `sensitivity`, and a
   --  literal that is no different either way is a plain one, which also lets
   --  a rule made of such literals be a character rule.
   function Has_Letter (S : Unbounded_String) return Boolean is
     (for some C of To_String (S) => C in 'a' .. 'z' | 'A' .. 'Z');

   --  The literal join (ABNF.md): `"END-" + K`, `"__" + "const" + "__"`.  First
   --  is the operand before the first `+`, read already.  Joined literals are
   --  one literal, with no white space between the parts, here and now.  With a
   --  name among them (a word parameter of the rule it is in) the join is kept as
   --  a name whose text is the join, `"END-"+K`, with `%i` first in a file whose
   --  literals ignore case; Expand_Params puts the word in and makes the literal.
   function Parse_Join (P : in out Parser; First : Token) return Element_Access is
      Parts   : Token_Vectors.Vector;
      Shown   : Unbounded_String;      --  as written, for messages
      Joined  : Unbounded_String;      --  the literals alone
      Code    : Unbounded_String;      --  the text a name keeps
      Is_Name : Boolean := False;

      procedure Bad (T : Token; Msg : String) is
      begin
         raise Parse_Error with
           Integer'Image (T.Line) & ":" & Integer'Image (T.Col) & ": " & Msg;
      end Bad;

      function Show (T : Token) return String is
        (if T.Kind = T_String then """" & To_String (T.Text) & """"
         else To_String (T.Text));
   begin
      Parts.Append (First);
      while Cur (P).Kind = T_Plus loop
         Next (P);
         declare
            T : constant Token := Cur (P);
         begin
            if T.Kind = T_Pct and then To_String (T.Text) = "same" then
               --  `"END-" + $K`: a captured text.  The tag is the name that
               --  follows; the part is kept as a T_Pct whose text is the tag.
               Next (P);
               if Cur (P).Kind /= T_Name then
                  Bad (T, "`$` takes the name of a capture: `""END-"" + $K`, "
                       & "with `x as K` earlier in the sequence");
               end if;
               Parts.Append (Token'(T_Pct, T.Line, T.Col, Cur (P).Text));
               Next (P);
            else
               if T.Kind not in T_String | T_Name then
                  Bad (T, "`+` joins literals and word parameters, and what follows "
                       & "it here is neither: write a quoted literal or the name of a "
                       & "parameter after it, `""END-"" + K`, or a captured text, "
                       & "`""END-"" + $K`");
               end if;
               Parts.Append (T);
               Next (P);
            end if;
         end;
      end loop;
      --  A captured text: one literal, then `$K`, and nothing else.
      if (for some T of Parts => T.Kind = T_Pct) then
         if Natural (Parts.Length) /= 2 or else Parts (1).Kind /= T_String
           or else Parts (2).Kind /= T_Pct
         then
            Bad (First, "a join with a captured text is a literal and `$K`: "
                 & "`""END-"" + $K` (the one word END- and the text kept as K, "
                 & "no white space between); it takes no other part");
         end if;
         if (for some C of To_String (Parts (1).Text) => C in ' ' | ASCII.HT | ASCII.LF) then
            Bad (First, "the literal of a join with `$K` is the front of one word, "
                 & "and has a blank in it");
         end if;
         Backref_Seen := True;
         return new Element'
           (Kind => Block, Parts => <>, Min => 1, Max => 1, Op => B_Same,
            Ctx => Parts (2).Text, Path => Parts (1).Text,
            Id => (if File_No_Case and then Has_Letter (Parts (1).Text) then 2 else 1),
            Look => <>, Code => <>);
      end if;
      for T of Parts loop
         Append (Shown, (if Length (Shown) > 0 then " + " else "") & Show (T));
         if T.Kind = T_Name then
            Is_Name := True;
            if (for some C of To_String (T.Text) => C = '(') then
               Bad (T, "`" & To_String (Shown) & "`: only literals and word "
                    & "parameters can be joined, and `" & To_String (T.Text)
                    & "` is a use of a parameterised rule");
            end if;
         end if;
      end loop;
      for T of Parts loop
         if T.Kind = T_String then
            Append (Joined, T.Text);
            if Is_Name and then (for some C of To_String (T.Text) => C = '"') then
               Bad (T, "`" & To_String (Shown) & "`: the literal " & Show (T)
                    & " has a quote in it, which a join with a parameter "
                    & "cannot keep; write the quote in the word instead");
            end if;
         end if;
         Append (Code, (if Length (Code) > 0 then "+" else "") & Show (T));
      end loop;
      if not Is_Name then
         return new Element'(Kind => Literal, Min => 1, Max => 1, Lit => Joined,
                             Has_Value => False, Value => 0,
                             No_Case => File_No_Case and then Has_Letter (Joined));
      end if;
      return new Element'
        (Kind => Name, Min => 1, Max => 1,
         Name => (if File_No_Case then "%i" else "") & Code,
         Fold => False, Args => Null_Unbounded_String);
   end Parse_Join;

   --  ====================================================================
   --  Regular expressions: r"..."
   --  ====================================================================

   --  A regular expression is read when the grammar is, into the elements a
   --  rule of characters written out would hold: a Group of code point
   --  ranges, groups, alternatives and repetitions.  The meaning is hbnf's,
   --  not a regex engine's: a repetition takes as many as match and gives
   --  none back, and `|` tries its branches in order.  `.` is any code point
   --  but a line feed.  What would need backtracking, or looks around, or
   --  anchors, is refused with the hbnf spelling.
   type Cp_Pair is record
      Lo, Hi : Natural;
   end record;
   package Cp_Pair_Vectors is new Ada.Containers.Vectors (Positive, Cp_Pair);

   --  The repetitions inside Items, for the check that warns of a repetition
   --  followed by text that could begin like one more of it.
   procedure Note_Regex_Repeats
     (Items : Element_Vectors.Vector; Line, Col : Positive; Src : String) is
   begin
      for E of Items loop
         if E.Min /= E.Max then
            Greedy_Sites.Append (Here (Line, Col, Src, E));
         end if;
         if E.Kind = Group then
            Note_Regex_Repeats (E.Items, Line, Col, Src);
         end if;
      end loop;
   end Note_Regex_Repeats;

   function Regex_Group
     (Src : String; Fold : Boolean; Line, Col : Positive) return Element_Access
   is
      Pos : Natural := Src'First;

      procedure Bad (Msg : String) is
      begin
         raise Parse_Error with
           Integer'Image (Line) & ":" & Integer'Image (Col) & ": r""" & Src
           & """: " & Msg;
      end Bad;

      function Look (K : Natural := 0) return Character is
        (if Pos + K <= Src'Last then Src (Pos + K) else ASCII.NUL);

      --  The code point at Pos, a UTF-8 character.
      function Take_Cp return Natural is
         B0  : constant Natural := Character'Pos (Src (Pos));
         Len : constant Natural :=
           (if B0 < 16#C0# then 1 elsif B0 < 16#E0# then 2
            elsif B0 < 16#F0# then 3 else 4);
         V   : Natural;
      begin
         if Pos + Len - 1 > Src'Last then
            Bad ("a character cut short at the end");
         end if;
         V := (if Len = 1 then B0
               elsif Len = 2 then B0 - 16#C0#
               elsif Len = 3 then B0 - 16#E0# else B0 - 16#F0#);
         for K in 1 .. Len - 1 loop
            V := V * 64 + Character'Pos (Src (Pos + K)) mod 64;
         end loop;
         Pos := Pos + Len;
         return V;
      end Take_Cp;

      function Hex (N : Positive; Esc : Character) return Natural is
         V : Natural := 0;
      begin
         for K in 1 .. N loop
            if Hex_Digit (Look) < 0 then
               Bad ("`\" & Esc & "` takes " & Img (N) & " hex digits");
            end if;
            V := V * 16 + Hex_Digit (Look);
            Pos := Pos + 1;
         end loop;
         return V;
      end Hex;

      function Cr (Lo, Hi : Natural) return Element_Access is
        (new Element'(Kind => Char_Range, Min => 1, Max => 1, Lo => Lo, Hi => Hi));

      function Bar return Element_Access is
        (new Element'(Kind => Alt, Min => 1, Max => 1, Guard => 0,
                      Union => False));

      --  A set of code points; with the `i` flag a letter brings its other case.
      procedure Add (Set : in out Cp_Pair_Vectors.Vector; Lo, Hi : Natural) is
      begin
         Set.Append (Cp_Pair'(Lo, Hi));
         if Fold then
            if Hi >= 65 and then Lo <= 90 then
               Set.Append (Cp_Pair'(Natural'Max (Lo, 65) + 32, Natural'Min (Hi, 90) + 32));
            end if;
            if Hi >= 97 and then Lo <= 122 then
               Set.Append (Cp_Pair'(Natural'Max (Lo, 97) - 32, Natural'Min (Hi, 122) - 32));
            end if;
         end if;
      end Add;

      --  Sorted, with overlapping and adjacent ranges joined.
      procedure Merge (Set : in out Cp_Pair_Vectors.Vector) is
         Joined : Cp_Pair_Vectors.Vector;
      begin
         for I in 2 .. Natural (Set.Length) loop
            declare
               K : Natural := I;
               X : constant Cp_Pair := Set (I);
            begin
               while K > 1 and then Set (K - 1).Lo > X.Lo loop
                  Set.Replace_Element (K, Set (K - 1));
                  K := K - 1;
               end loop;
               Set.Replace_Element (K, X);
            end;
         end loop;
         for P of Set loop
            if not Joined.Is_Empty
              and then P.Lo <= Joined.Last_Element.Hi + 1
            then
               Joined.Replace_Element
                 (Joined.Last_Index,
                  Cp_Pair'(Joined.Last_Element.Lo,
                           Natural'Max (Joined.Last_Element.Hi, P.Hi)));
            else
               Joined.Append (P);
            end if;
         end loop;
         Set := Joined;
      end Merge;

      --  The set as an element: one range, or alternatives of ranges; `~`
      --  of that when negated.
      function Set_Element
        (Set : in out Cp_Pair_Vectors.Vector; Negated : Boolean)
         return Element_Access
      is
         One : Element_Access;
      begin
         Merge (Set);
         if Natural (Set.Length) = 1 then
            One := Cr (Set (1).Lo, Set (1).Hi);
         else
            declare
               Items : Element_Vectors.Vector;
            begin
               for P of Set loop
                  if not Items.Is_Empty then
                     Items.Append (Bar);
                  end if;
                  Items.Append (Cr (P.Lo, P.Hi));
               end loop;
               One := new Element'(Kind => Group, Min => 1, Max => 1,
                                   Items => Items);
            end;
         end if;
         if Negated then
            declare
               N : constant Element_Access :=
                 new Element'(Kind => Negation, Min => 1, Max => 1,
                              Operand => Element_Vectors.Empty_Vector);
            begin
               N.Operand.Append (One);
               return N;
            end;
         end if;
         return One;
      end Set_Element;

      type Esc_Kind is (E_Char, E_Digit, E_Word, E_Space,
                        E_Not_Digit, E_Not_Word, E_Not_Space);

      --  After the backslash, which Pos is at.
      procedure Read_Escape (Kind : out Esc_Kind; Cp : out Natural) is
         C : constant Character := Look;
      begin
         Kind := E_Char;
         Cp := 0;
         if Pos > Src'Last then
            Bad ("a backslash at the end; `\\` is a backslash");
         end if;
         case C is
            when 'd' => Kind := E_Digit;      Pos := Pos + 1;
            when 'D' => Kind := E_Not_Digit;  Pos := Pos + 1;
            when 'w' => Kind := E_Word;       Pos := Pos + 1;
            when 'W' => Kind := E_Not_Word;   Pos := Pos + 1;
            when 's' => Kind := E_Space;      Pos := Pos + 1;
            when 'S' => Kind := E_Not_Space;  Pos := Pos + 1;
            when 'n' => Cp := 10;  Pos := Pos + 1;
            when 'r' => Cp := 13;  Pos := Pos + 1;
            when 't' => Cp := 9;   Pos := Pos + 1;
            when 'f' => Cp := 12;  Pos := Pos + 1;
            when 'v' => Cp := 11;  Pos := Pos + 1;
            when 'x' => Pos := Pos + 1;  Cp := Hex (2, 'x');
            when 'u' => Pos := Pos + 1;  Cp := Hex (4, 'u');
            when 'b' | 'B' | 'A' | 'Z' | 'z' | 'G' =>
               Bad ("`\" & C & "` is an anchor, and a regular expression "
                    & "here has none: it is read at one place in the text.  "
                    & "To test what is next, write `!x` or `&x` beside the "
                    & "rule");
            when '1' .. '9' =>
               Bad ("`\" & C & "` is a back-reference, which needs a regular "
                    & "expression engine to backtrack; hbnf keeps a text "
                    & "with `x as K` and repeats it with `$K`");
            when 'p' | 'P' =>
               Bad ("`\" & C & "` is a Unicode property class; write the "
                    & "ranges, `[\u00C0-\u00FF]`");
            when others =>
               if C in 'a' .. 'z' | 'A' .. 'Z' | '0' then
                  Bad ("unknown escape `\" & C & "`.  The escapes are \d \D "
                       & "\w \W \s \S \n \r \t \f \v \xHH \uHHHH, and a "
                       & "backslash before a punctuation character is that "
                       & "character");
               end if;
               Cp := Take_Cp;
         end case;
      end Read_Escape;

      procedure Add_Shorthand (Set : in out Cp_Pair_Vectors.Vector; K : Esc_Kind)
      is
      begin
         case K is
            when E_Digit | E_Not_Digit =>
               Add (Set, 48, 57);
            when E_Word | E_Not_Word =>
               Add (Set, 48, 57);  Add (Set, 65, 90);
               Add (Set, 95, 95);  Add (Set, 97, 122);
            when E_Space | E_Not_Space =>
               Add (Set, 9, 13);  Add (Set, 32, 32);
            when E_Char =>
               null;
         end case;
      end Add_Shorthand;

      function Class return Element_Access is
         Set     : Cp_Pair_Vectors.Vector;
         Negated : Boolean := False;
         Start   : constant Natural := Pos;

         --  One item of a class; Shorthand is true for \d \w \s, which
         --  add themselves and are no end of a range.
         procedure Item (Cp : out Natural; Shorthand : out Boolean) is
            K : Esc_Kind;
         begin
            Shorthand := False;
            Cp := 0;
            if Look = '\' then
               Pos := Pos + 1;
               Read_Escape (K, Cp);
               if K in E_Not_Digit | E_Not_Word | E_Not_Space then
                  Bad ("`\" & Src (Pos - 1) & "` inside a class: write the "
                       & "negated class `[^...]`");
               elsif K /= E_Char then
                  Add_Shorthand (Set, K);
                  Shorthand := True;
               end if;
            elsif Look = '[' and then Look (1) = ':' then
               Bad ("a POSIX class `[:name:]` is not supported; write the "
                    & "ranges, `[a-zA-Z]`");
            else
               Cp := Take_Cp;
            end if;
         end Item;
      begin
         Pos := Pos + 1;                             --  the [
         if Look = '^' then
            Negated := True;
            Pos := Pos + 1;
         end if;
         if Look = ']' then
            Bad ("an empty class; a `]` in a class is written `\]`");
         end if;
         loop
            if Pos > Src'Last then
               Pos := Start;
               Bad ("this `[` is never closed");
            end if;
            exit when Look = ']';
            declare
               Lo, Hi : Natural;
               Sh     : Boolean;
            begin
               Item (Lo, Sh);
               if not Sh then
                  if Look = '-' and then Pos < Src'Last and then Look (1) /= ']'
                  then
                     Pos := Pos + 1;
                     Item (Hi, Sh);
                     if Sh then
                        Bad ("a range ends at a character, not at a class");
                     elsif Hi < Lo then
                        Bad ("the range " & Img (Lo) & "-" & Img (Hi)
                             & " runs from a code point down to a lower one");
                     end if;
                     Add (Set, Lo, Hi);
                  else
                     Add (Set, Lo, Lo);
                  end if;
               end if;
            end;
         end loop;
         Pos := Pos + 1;                             --  the ]
         return Set_Element (Set, Negated);
      end Class;

      function Alternatives return Element_Vectors.Vector;

      --  One thing that can be repeated.
      function Atom return Element_Access is
         C : constant Character := Look;
      begin
         case C is
            when '(' =>
               Pos := Pos + 1;
               if Look = '?' then
                  case Look (1) is
                     when ':' =>
                        Pos := Pos + 2;
                     when '=' | '!' =>
                        Bad ("`(?" & Look (1) & "` looks ahead; write `"
                             & (if Look (1) = '=' then "&" else "!")
                             & "x` in the rule, before the text it tests");
                     when '<' =>
                        if Look (2) in '=' | '!' then
                           Bad ("`(?<" & Look (2) & "` looks behind, which "
                                & "hbnf does not do: the parser reads "
                                & "forward only");
                        else
                           Bad ("a named group `(?<name>...)` names what it "
                                & "matched; a rule of its own is the name "
                                & "in hbnf");
                        end if;
                     when 'P' =>
                        Bad ("a named group `(?P<name>...)` names what it "
                             & "matched; a rule of its own is the name in "
                             & "hbnf");
                     when others =>
                        Bad ("`(?" & Look (1) & "` is an inline flag or an "
                             & "extension; the case flag is the prefix, "
                             & "`ir""...""`, and a plain group is `(?:...)`");
                  end case;
               end if;
               declare
                  Items : constant Element_Vectors.Vector := Alternatives;
               begin
                  if Look /= ')' then
                     Bad ("a `(` is never closed");
                  end if;
                  Pos := Pos + 1;
                  return new Element'(Kind => Group, Min => 1, Max => 1,
                                      Items => Items);
               end;
            when '[' =>
               return Class;
            when '.' =>
               Pos := Pos + 1;
               declare
                  N : constant Element_Access :=
                    new Element'(Kind => Negation, Min => 1, Max => 1,
                                 Operand => Element_Vectors.Empty_Vector);
               begin
                  N.Operand.Append (Cr (10, 10));
                  return N;
               end;
            when '\' =>
               declare
                  K   : Esc_Kind;
                  Cp  : Natural;
                  Set : Cp_Pair_Vectors.Vector;
               begin
                  Pos := Pos + 1;
                  Read_Escape (K, Cp);
                  if K = E_Char then
                     Add (Set, Cp, Cp);
                     return Set_Element (Set, False);
                  end if;
                  Add_Shorthand (Set, K);
                  return Set_Element
                    (Set, K in E_Not_Digit | E_Not_Word | E_Not_Space);
               end;
            when '^' | '$' =>
               Bad ("`" & C & "` is an anchor, and a regular expression "
                    & "here has none.  hbnf has the rule `"
                    & (if C = '^' then "bol" else "eol")
                    & "` for "
                    & (if C = '^' then "the beginning of a line" else "the end of a line")
                    & ": write it beside the regular expression, `"
                    & (if C = '^' then "bol r""...""" else "r""..."" eol")
                    & "`, in the rule of characters that holds it");
            when '*' | '+' | '?' =>
               Bad ("`" & C & "` has nothing to repeat");
            when '{' | '}' | ']' | ')' =>
               Bad ("`" & C & "` here: write `\" & C & "` for the character"
                    & (if C = '{' then ", or `{m}`, `{m,}`, `{m,n}` after "
                       & "what is repeated" else ""));
            when others =>
               declare
                  Set : Cp_Pair_Vectors.Vector;
                  Cp  : constant Natural := Take_Cp;
               begin
                  Add (Set, Cp, Cp);
                  return Set_Element (Set, False);
               end;
         end case;
         return null;
      end Atom;

      --  What follows an atom: `* + ? {m} {m,} {m,n}`.
      procedure Repeat (E : Element_Access) is
         C   : constant Character := Look;
         Min : Natural;
         Max : Integer;

         function Count return Natural is
            V : Natural := 0;
            N : Natural := 0;
         begin
            while Look in '0' .. '9' loop
               V := V * 10 + Character'Pos (Look) - 48;
               N := N + 1;
               Pos := Pos + 1;
               if V > 65535 then
                  Bad ("a count above 65535");
               end if;
            end loop;
            if N = 0 then
               Bad ("`{` is not a count; write `\{` for the character, or "
                    & "`{m}`, `{m,}`, `{m,n}` after what is repeated");
            end if;
            return V;
         end Count;
      begin
         case C is
            when '*' => Min := 0;  Max := -1;  Pos := Pos + 1;
            when '+' => Min := 1;  Max := -1;  Pos := Pos + 1;
            when '?' => Min := 0;  Max := 1;   Pos := Pos + 1;
            when '{' =>
               Pos := Pos + 1;
               Min := Count;
               if Look = ',' then
                  Pos := Pos + 1;
                  if Look = '}' then
                     Max := -1;
                  else
                     Max := Count;
                     if Max < Min then
                        Bad ("`{" & Img (Min) & "," & Img (Max)
                             & "}`: the most is below the least");
                     end if;
                  end if;
               else
                  Max := Min;
               end if;
               if Look /= '}' then
                  Bad ("`{` is not a count; write `\{` for the character, "
                       & "or `{m}`, `{m,}`, `{m,n}` after what is repeated");
               end if;
               Pos := Pos + 1;
            when others =>
               return;
         end case;
         case Look is
            when '?' =>
               Bad ("a lazy repetition (`*?`, `+?`, `??`) gives back what it "
                    & "took until the rest matches, which hbnf never does: a "
                    & "repetition takes every one that matches.  Write what "
                    & "ends it after it, as a rule of its own, or use `!x`");
            when '+' =>
               Bad ("a possessive repetition (`*+`, `++`) is what every "
                    & "repetition is in hbnf, so write the plain one");
            when '*' | '{' =>
               Bad ("a repetition of a repetition; group the first, "
                    & "`(?:a*)*`");
            when others =>
               null;
         end case;
         E.Min := Min;
         E.Max := Max;
      end Repeat;

      function Alternatives return Element_Vectors.Vector is
         V : Element_Vectors.Vector;
      begin
         loop
            loop
               exit when Pos > Src'Last or else Look in '|' | ')';
               declare
                  E : constant Element_Access := Atom;
               begin
                  Repeat (E);
                  V.Append (E);
               end;
            end loop;
            exit when Pos > Src'Last or else Look = ')';
            Pos := Pos + 1;                          --  the |
            V.Append (Bar);
         end loop;
         return V;
      end Alternatives;

      Items : Element_Vectors.Vector;
   begin
      if Src = "" then
         Bad ("an empty regular expression");
      end if;
      Items := Alternatives;
      if Pos <= Src'Last then
         Bad ("this `)` closes nothing; write `\)` for the character");
      end if;
      Note_Regex_Repeats (Items, Line, Col, Src);
      return new Element'(Kind => Group, Min => 1, Max => 1, Items => Items);
   end Regex_Group;

   --  A field of the bit layer, after its name: `ttl:8`, `version@0:4`,
   --  `options:[ihl*4 - 20]`, `payload:*u8`, `src:addr`, `body:(n)*rec`,
   --  `payload:( ?(t == 6) tcp | rest:*u8 )`.  The name token was read; the
   --  caller has seen that a `:` or a `@` is glued to it.
   function Parse_Field (P : in out Parser; Name_Tok : Token)
     return Element_Access
   is
      F : constant Element_Access :=
        new Element'(Kind => Bit_Field, Min => 1, Max => 1,
                     F_Name => Name_Tok.Text, F_Line => Name_Tok.Line,
                     F_Col => Name_Tok.Col, others => <>);

      procedure Bad (T : Token; Msg : String) is
      begin
         raise Parse_Error with
           Integer'Image (T.Line) & ":" & Integer'Image (T.Col) & ": " & Msg;
      end Bad;

      --  A number is a number, in whatever form it is written (Number_Value).
      function Is_Plain_Decimal (T : Token) return Boolean is
        (T.Kind = T_Number);
   begin
      if Cur (P).Kind = T_At then
         Next (P);
         if not Is_Plain_Decimal (Cur (P)) then
            Bad (Cur (P), "expected the bit the field starts at after `@` "
                 & "(`" & To_String (Name_Tok.Text) & "@0:4`)");
         end if;
         F.F_At := Integer (Number_Value (To_String (Cur (P).Text)));
         Next (P);
         if Cur (P).Kind /= T_Colon then
            Bad (Cur (P), "`" & To_String (Name_Tok.Text) & "@"
                 & Integer'Image (F.F_At) & "` needs its width: `"
                 & To_String (Name_Tok.Text) & "@K:W`");
         end if;
      end if;
      Next (P);                                  --  the `:`
      declare
         T : constant Token := Cur (P);
      begin
         case T.Kind is
            when T_Number =>
               if not Is_Plain_Decimal (T) then
                  Bad (T, "a width is a decimal number of bits; "
                       & To_String (T.Text) & " is a constant (write it as an "
                       & "item of its own)");
               end if;
               Next (P);
               if Cur (P).Kind = T_Star then
                  --  `n*rule`, `n*m rule`
                  Next (P);
                  F.F_Min := Natural (Number_Value (To_String (T.Text)));
                  F.F_Max := -1;
                  if Is_Plain_Decimal (Cur (P)) then
                     F.F_Max := Integer (Number_Value (To_String (Cur (P).Text)));
                     Next (P);
                  end if;
                  if Cur (P).Kind /= T_Name then
                     Bad (Cur (P), "expected a rule name after `*`");
                  end if;
                  F.F_Kind := HBNF_Wire.S_Array;
                  F.F_Ref := Cur (P).Text;
                  Next (P);
                  if To_String (F.F_Ref) = "u8" then
                     Bad (T, "`*u8` is octets; a count of them is "
                          & "`name:[count]`");
                  end if;
               else
                  declare
                     W : constant Long_Long_Integer :=
                       Number_Value (To_String (T.Text));
                  begin
                     if W = 0 or else W > 64 then
                        Bad (T, "a field of" & Long_Long_Integer'Image (W)
                             & " bits: fields are 1 to 64 bits; for more, say "
                             & "how many octets with `name:["
                             & Integer'Image (Integer (W) / 8) & "]`");
                     end if;
                     F.F_Kind := HBNF_Wire.S_Bits;
                     F.F_Bits := Natural (W);
                  end;
                  if Cur (P).Kind = T_Name
                    and then Cur (P).Line = T.Line
                    and then Cur (P).Col = T.Col + Length (T.Text)
                  then
                     declare
                        M : constant String := To_String (Cur (P).Text);
                     begin
                        if not HBNF_Wire.Is_Modifier (M) then
                           Bad (Cur (P), "`" & M & "` after a width: the "
                                & "modifiers are `s` (signed), `le` and `be` "
                                & "(byte order, big the default), as in "
                                & "`ttl:8`, `delta:8s`, `port:16le`");
                        end if;
                        F.F_Signed := M (M'First) = 's';
                        F.F_Little := M'Length >= 2
                          and then M (M'Last - 1 .. M'Last) = "le";
                        Next (P);
                     end;
                  end if;
                  --  `sub:4 of op-code`: the field is the enum of the text rule
                  if Cur (P).Kind = T_Name and then To_String (Cur (P).Text) = "of"
                    and then Cur (P).Line = T.Line
                  then
                     Next (P);
                     if Cur (P).Kind /= T_Name then
                        Bad (Cur (P), "expected a text rule of enum words after `of`: `sub:4 of op-code`, "
                             & "`op-code = ""ADD""@0 | ""SUB""@1`");
                     end if;
                     F.F_Ref := Cur (P).Text;
                     F.F_Enum := True;
                     Enum_Targets.Include (To_String (Cur (P).Text));
                     Next (P);
                  end if;
               end if;
            when T_Octets =>
               F.F_Kind := HBNF_Wire.S_Octets;
               F.F_Expr := T.Text;
               Next (P);
            when T_Bits =>
               F.F_Kind := HBNF_Wire.S_Bit_Expr;
               F.F_Expr := T.Text;
               Next (P);
            when T_Star =>
               Next (P);
               if Cur (P).Kind /= T_Name then
                  Bad (Cur (P), "expected a rule name after `*`");
               end if;
               F.F_Ref := Cur (P).Text;
               Next (P);
               if To_String (F.F_Ref) = "u8" then
                  F.F_Kind := HBNF_Wire.S_Rest;
               else
                  F.F_Kind := HBNF_Wire.S_Array;
                  F.F_Min := 0;
                  F.F_Max := -1;
               end if;
            when T_Count =>
               Next (P);
               if Cur (P).Kind /= T_Star then
                  Bad (Cur (P), "expected `*` and a rule after the count");
               end if;
               Next (P);
               if Cur (P).Kind /= T_Name then
                  Bad (Cur (P), "expected a rule name after `*`");
               end if;
               F.F_Kind := HBNF_Wire.S_Array;
               F.F_Expr := T.Text;
               F.F_Ref := Cur (P).Text;
               Next (P);
            when T_LParen =>
               Next (P);
               F.F_Kind := HBNF_Wire.S_Choice;
               F.F_Alts := Parse_Alternation (P);
               Expect (P, T_RParen, "')'");
            when T_Name =>
               declare
                  Is_Fixed : Boolean;
                  Bits     : Natural;
                  Sg, Lt   : Boolean;
               begin
                  HBNF_Wire.Fixed_Type (To_String (T.Text), Is_Fixed, Bits, Sg, Lt);
                  Next (P);
                  if To_String (T.Text) = "bitsof"
                    and then Cur (P).Kind = T_LParen
                  then
                     --  `name:bitsof(rule)`
                     Next (P);
                     if Cur (P).Kind /= T_Name then
                        Bad (Cur (P), "expected a text rule after `bitsof(`");
                     end if;
                     F.F_Kind := HBNF_Wire.S_Ref;
                     F.F_Ref := Cur (P).Text;
                     F.F_Bitsof := True;
                     Next (P);
                     Expect (P, T_RParen, "')'");
                  elsif Is_Fixed then
                     F.F_Kind := HBNF_Wire.S_Bits;
                     F.F_Bits := Bits;
                     F.F_Signed := Sg;
                     F.F_Little := Lt;
                  else
                     F.F_Kind := HBNF_Wire.S_Ref;
                     F.F_Ref := T.Text;
                  end if;
               end;
            when others =>
               Bad (T, "expected a width after `:`, found `"
                    & To_String (T.Text) & "`");
         end case;
      end;
      if Cur (P).Kind = T_At and then Cur (P).Line = Name_Tok.Line then
         Bad (Cur (P), "the place comes before the width: write `"
              & To_String (Name_Tok.Text) & "@K:W`, `@` the bit it starts at "
              & "and `:` how many bits");
      end if;
      return F;
   end Parse_Field;

   --  ====================================================================
   --  Code points: 0x41, 0b1000001, 65, 'A', and the range 0x41..0x5A
   --  ====================================================================

   --  The code point a character literal holds: a byte, or the UTF-8 bytes of
   --  one character.
   function Cp_Of_Char (S : String) return Natural is
      function B (K : Natural) return Natural is
        (Character'Pos (S (S'First + K)));
   begin
      if S'Length = 1 or else B (0) < 16#C0# then
         return B (0);
      elsif S'Length = 2 then
         return (B (0) - 16#C0#) * 64 + B (1) mod 64;
      elsif S'Length = 3 then
         return (B (0) - 16#E0#) * 4096 + (B (1) mod 64) * 64 + B (2) mod 64;
      else
         return (B (0) - 16#F0#) * 262144 + (B (1) mod 64) * 4096
                + (B (2) mod 64) * 64 + B (3) mod 64;
      end if;
   end Cp_Of_Char;

   --  Is the number at the cursor a repetition count (`3DIGIT`, `2("x")`,
   --  `1*2DIGIT`, `2#x`)?  It is when it is against what it repeats, or is
   --  followed by `*` or `#`.
   function Is_Count (P : Parser) return Boolean is
      T : constant Token := Cur (P);
      N : constant Token := P.Toks (P.Pos + 1);
   begin
      return N.Kind in T_Star | T_Hash
        or else (N.Line = T.Line and then N.Col = T.Col + Length (T.Text)
                 and then N.Kind in T_Name | T_String | T_LParen | T_LBrack
                                    | T_Pct | T_Char | T_Prose | T_Tilde
                                    | T_Prefix);
   end Is_Count;

   --  Is the number at the cursor a code point?  In hbnf's own notation, in a
   --  rule that is not of bit fields (where `0x05` is a constant as wide as
   --  its digits): `0x` and `0b` numbers always, a decimal number when it is
   --  no repetition count.
   function Is_Code_Point (P : Parser) return Boolean is
      T : constant Token := Cur (P);
      S : constant String := To_String (T.Text);
   begin
      if not P.Hbnf or else P.Wire or else T.Kind /= T_Number then
         return False;
      elsif S'Length > 2 and then S (S'First) = '0' then
         return S (S'First + 1) in 'x' | 'X' | 'b' | 'B'
           or else (S (S'First + 1) not in 'o' | 'O' and then not Is_Count (P));
      end if;
      return not Is_Count (P);
   end Is_Code_Point;

   --  Is the rule whose body the cursor is at a rule of bit fields?  It is when
   --  the body holds a field (`name:8`, `data:[n]`, `?(cond)`), or the rule is
   --  the value set of one.  There `0x05` is a constant and `%x` is still
   --  read; elsewhere a number is a code point.
   procedure Note_Wire (P : in out Parser; Name : String) is
      K : Positive := P.Pos;
   begin
      P.Wire := P.Wire_Names.Contains (Name);
      while not P.Wire and then P.Toks (K).Kind not in T_Newline | T_EOF loop
         P.Wire := P.Toks (K).Kind in
           T_Colon | T_Guard | T_Octets | T_Count | T_Bits;
         K := K + 1;
      end loop;
   end Note_Wire;

   --  A rule that is only a regular expression, `name = r"..."`, is a rule of
   --  characters: what the expression holds stands as the rule's own pattern,
   --  and the rule skips no white space, whatever the file does between the
   --  parts of its other rules.
   function Unwrap_Regex
     (V : Element_Vectors.Vector; Alone : out Boolean)
      return Element_Vectors.Vector is
   begin
      Alone := False;
      if Natural (V.Length) = 1 and then V.First_Element.Kind = Group
        and then V.First_Element.Min = 1 and then V.First_Element.Max = 1
      then
         for S of Regex_Sites loop
            if S.Alt = V.First_Element then
               Alone := True;
               S.Alt := V.First_Element.Items.First_Element;
               exit;
            end if;
         end loop;
      end if;
      return (if Alone then V.First_Element.Items else V);
   end Unwrap_Regex;

   --  A code point: a number, or a character literal.
   function Cp_Operand (P : in out Parser) return Natural is
      T : constant Token := Cur (P);
      S : constant String := To_String (T.Text);
      V : Long_Long_Integer;
   begin
      case T.Kind is
         when T_Char =>
            Next (P);
            return Cp_Of_Char (S);
         when T_Number =>
            if S'Length > 1 and then S (S'First) = '0'
              and then (for all C of S => C in '0' .. '9')
            then
               raise Parse_Error with
                 Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                 & ": `" & S & "` has a leading zero, which C reads as an "
                 & "octal number and hbnf does not read as a number at all"
                 & ASCII.LF & "  Write the code point in decimal without the "
                 & "zero, or in hex, `0x41`";
            end if;
            V := Number_Value (S);
            if V > 16#10FFFF# then
               raise Parse_Error with
                 Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                 & ": " & S & " is above the last Unicode code point, "
                 & "0x10FFFF";
            end if;
            Next (P);
            return Natural (V);
         when others =>
            raise Parse_Error with
              Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
              & ": expected a code point: a number (`0x41`, `65`, "
              & "`0b1000001`) or a character (`'A'`)";
      end case;
   end Cp_Operand;

   --  `0x41`, `65`, `'A'`, and `0x41..0x5A`: one element that matches one
   --  code point of the range.
   function Code_Point_Atom (P : in out Parser) return Element_Access is
      T  : constant Token := Cur (P);
      Lo : constant Natural := Cp_Operand (P);
      Hi : Natural := Lo;
   begin
      if Cur (P).Kind = T_DotDot then
         Next (P);
         Hi := Cp_Operand (P);
         if Hi < Lo then
            raise Parse_Error with
              Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
              & ": a range runs from the lower code point to the higher: "
              & "write it the other way round";
         end if;
      end if;
      return new Element'(Kind => Char_Range, Min => 1, Max => 1,
                          Lo => Lo, Hi => Hi);
   end Code_Point_Atom;

   --  How hbnf writes what an ABNF numeric value (`%x41-5A`, `%d13.10`)
   --  writes, for the message that refuses it.
   function Modern_Spelling (W : String) return String is
      Result : Unbounded_String;
      Base   : constant Natural :=
        (case W (W'First) is when 'b' | 'B' => 2, when 'd' | 'D' => 10,
                             when 'o' | 'O' => 8, when others => 16);
      St     : Positive := W'First + 1;

      function Hex_Of (V : Natural) return String is
         Digits_16 : constant String := "0123456789ABCDEF";
      begin
         return (if V < 16 then (1 => Digits_16 (V + 1))
                 else Hex_Of (V / 16) & Digits_16 (V mod 16 + 1));
      end Hex_Of;

      function One (D : String) return String is
         V : Natural := 0;
      begin
         for C of D loop
            V := V * Base + Natural'Max (0, Hex_Digit (C));
         end loop;
         return (case W (W'First) is
                    when 'b' | 'B' => "0b" & D,
                    when 'd' | 'D' => Img (V),
                    when 'o' | 'O' => "0x" & Hex_Of (V),
                    when others => "0x" & D);
      end One;
   begin
      for I in W'First + 1 .. W'Last + 1 loop
         if I > W'Last or else W (I) in '-' | '.' then
            if I > St then
               Append (Result, One (W (St .. I - 1)));
            end if;
            if I <= W'Last then
               Append (Result, (if W (I) = '-' then ".." else " "));
            end if;
            St := I + 1;
         end if;
      end loop;
      return To_String (Result);
   end Modern_Spelling;

   function Parse_Atom (P : in out Parser) return Element_Access is
   begin
      if Is_Code_Point (P) then
         return Code_Point_Atom (P);
      end if;
      case Cur (P).Kind is
         when T_Prefix =>
            --  `i"abc"`, `s"abc"`, `r"\d+"`, `ir"[a-f]+"`.
            declare
               T     : constant Token := Cur (P);
               Flags : constant String := To_String (T.Text);
               S     : constant Token := P.Toks (P.Pos + 1);
               Rx    : constant Boolean := (for some C of Flags => C = 'r');
               Fold  : constant Boolean := (for some C of Flags => C = 'i');
            begin
               Next (P);
               Next (P);
               if Rx then
                  declare
                     E : constant Element_Access :=
                       Regex_Group (To_String (S.Text), Fold, T.Line, T.Col);
                  begin
                     Regex_Sites.Append
                       (Here (T.Line, T.Col, To_String (S.Text), E));
                     return E;
                  end;
               end if;
               return new Element'(Kind => Literal, Min => 1, Max => 1,
                                   Lit => S.Text, Has_Value => False,
                                   Value => 0,
                                   No_Case => Fold and then Has_Letter (S.Text));
            end;
         when T_String =>
            declare
               Tok : constant Token := Cur (P);
               Lit : constant Unbounded_String := Tok.Text;
            begin
               Next (P);
               if Cur (P).Kind = T_Plus then
                  return Parse_Join (P, Tok);
               end if;
               --  A bare literal takes its file's `sensitivity string`.
               return new Element'(Kind => Literal, Min => 1, Max => 1,
                                   Lit => Lit, Has_Value => False, Value => 0,
                                   No_Case => File_No_Case
                                              and then Has_Letter (Lit));
            end;
         when T_Pct =>
            declare
               T  : constant Token := Cur (P);
               --  ABNF's own strings are case-insensitive, so `%X41` and
               --  `%I"..."` are the same as `%x41` and `%i"..."`.
               W  : constant String :=
                 Ada.Characters.Handling.To_Lower (To_String (T.Text));
            begin
               if P.Hbnf and then not P.Wire
                 and then (W = "i" or else W = "s")
               then
                  raise Parse_Error with
                    Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                    & ": `%" & W & """...""` is ABNF's spelling (RFC 7405); "
                    & "hbnf writes `" & W & """...""`.  (A file that says "
                    & "`dialect abnf` reads the `%` form.)";
               elsif P.Hbnf and then not P.Wire and then W'Length > 1
                 and then W (W'First) in 'b' | 'd' | 'o' | 'u' | 'x'
                 and then (for all C of W (W'First + 1 .. W'Last) =>
                             Hex_Digit (C) >= 0 or else C in '.' | '-')
               then
                  raise Parse_Error with
                    Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                    & ": `%" & W & "` is ABNF's spelling of a code point; "
                    & "hbnf writes `" & Modern_Spelling (W) & "`" & ASCII.LF
                    & "  A code point is `0x41`, `65` or `0b1000001`, a range "
                    & "`0x41..0x5A`, a run of them the numbers one after "
                    & "another.  (A file that says `dialect abnf` reads the "
                    & "`%` form.)";
               end if;
               if W = "i" or else W = "s" then
                  --  RFC 7405's case markers.  hbnf literals are
                  --  case-sensitive, so %s is the default spelled out.
                  Next (P);
                  if Cur (P).Kind /= T_String then
                     raise Parse_Error with
                       Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                       & ": expected a quoted literal after %" & W;
                  end if;
                  declare
                     Lit : constant Unbounded_String := Cur (P).Text;
                  begin
                     Next (P);
                     return new Element'(Kind => Literal, Min => 1, Max => 1,
                                         Lit => Lit, Has_Value => False,
                                         Value => 0,
                                         No_Case => W = "i" and then Has_Letter (Lit));
                  end;
               end if;
               if W'Length > 0
                 and then W (W'First) in 'b' | 'd' | 'o' | 'u' | 'x'
               then
                  --  %b.. / %d.. / %o.. / %x.., each with an optional
                  --  -suffix for a range: a single code point or a range, in
                  --  binary/decimal/octal/hex (RFC 5234 §2.3's numeric
                  --  terminals, plus %o as C's octal spelling).  These are
                  --  the character-layer terminals.
                  declare
                     Base : constant Positive :=
                       (if W (W'First) = 'b' then 2
                        elsif W (W'First) = 'o' then 8
                        elsif W (W'First) = 'd' then 10
                        else 16);

                     function Num_Val (S : String) return Natural is
                        V : Natural := 0;
                        D : Integer;
                     begin
                        for C of S loop
                           D := Hex_Digit (C);
                           if D < 0 or else D >= Base then
                              raise Parse_Error with
                                Integer'Image (T.Line) & ":" &
                                Integer'Image (T.Col) & ": bad digit in %"
                                & W;
                           end if;
                           V := V * Base + D;
                        end loop;
                        return V;
                     end Num_Val;

                     Dash : Natural := 0;
                     Lo   : Natural;
                     Hi   : Natural;
                  begin
                     if W'Length = 1 then
                        raise Parse_Error with
                          Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                          & ": %" & W & " needs digits";
                     end if;
                     if (for some C of W => C = '.') then
                        --  `%d13.10`: the code points in sequence (RFC 5234
                        --  §2.3), returned as a group that Parse_Pattern
                        --  splices into the sequence around it.
                        if (for some C of W => C = '-') then
                           raise Parse_Error with
                             Integer'Image (T.Line) & ":"
                             & Integer'Image (T.Col) & ": %" & W
                             & ": a numeric value is a range or a sequence, "
                             & "not both";
                        end if;
                        declare
                           Items : Element_Vectors.Vector;
                           St    : Positive := W'First + 1;
                        begin
                           for I in W'First + 1 .. W'Last + 1 loop
                              if I > W'Last or else W (I) = '.' then
                                 if I = St then
                                    raise Parse_Error with
                                      Integer'Image (T.Line) & ":"
                                      & Integer'Image (T.Col) & ": %" & W
                                      & ": empty value between dots";
                                 end if;
                                 declare
                                    V : constant Natural :=
                                      Num_Val (W (St .. I - 1));
                                 begin
                                    Items.Append
                                      (new Element'(Kind => Char_Range,
                                                    Min => 1, Max => 1,
                                                    Lo => V, Hi => V));
                                 end;
                                 St := I + 1;
                              end if;
                           end loop;
                           Next (P);
                           return new Element'(Kind => Group, Min => 1,
                                               Max => 1, Items => Items);
                        end;
                     end if;
                     for I in W'First + 1 .. W'Last loop
                        if W (I) = '-' then
                           Dash := I;
                           exit;
                        end if;
                     end loop;
                     if Dash = 0 then
                        Lo := Num_Val (W (W'First + 1 .. W'Last));
                        Hi := Lo;
                     else
                        Lo := Num_Val (W (W'First + 1 .. Dash - 1));
                        Hi := Num_Val (W (Dash + 1 .. W'Last));
                     end if;
                     if Lo > Hi then
                        --  The endpoint order does not matter: %x39-30 is the
                        --  range [30, 39], the same as %x30-39.
                        declare
                           T : constant Natural := Lo;
                        begin
                           Lo := Hi;
                           Hi := T;
                        end;
                     end if;
                     if W (W'First) = 'u' and then Hi > 16#10FFFF# then
                        raise Parse_Error with
                          Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                          & ": code point out of Unicode range in %" & W;
                     end if;
                     Next (P);
                     return new Element'
                       (Kind => Char_Range, Min => 1, Max => 1,
                        Lo => Lo, Hi => Hi);
                  end;
               end if;

               raise Parse_Error with
                 Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                 & ": %" & W & ": expected %i or %s before a literal, or a "
                 & "%b/%d/%o/%u/%x numeric terminal";
            end;
         when T_Char =>
            --  A character literal 'c': a single code point, or with a
            --  following '-' a code-point range ('a'-'c').
            declare
               S   : constant String := To_String (Cur (P).Text);
               Cp1 : constant Natural := Cp_Of_Char (S);
            begin
               Next (P);
               if Cur (P).Kind = T_DotDot then
                  --  `'a'..'z'`, or `'0'..0x39`.
                  declare
                     Hi : Natural;
                  begin
                     Next (P);
                     Hi := Cp_Operand (P);
                     if Hi < Cp1 then
                        raise Parse_Error with
                          Integer'Image (Cur (P).Line) & ":"
                          & Integer'Image (Cur (P).Col)
                          & ": a range runs from the lower code point to the "
                          & "higher: write it the other way round";
                     end if;
                     return new Element'
                       (Kind => Char_Range, Min => 1, Max => 1,
                        Lo => Cp1, Hi => Hi);
                  end;
               elsif Cur (P).Kind = T_Dash then
                  Next (P);
                  if Cur (P).Kind /= T_Char then
                     raise Parse_Error with
                       Integer'Image (Cur (P).Line) & ":" &
                       Integer'Image (Cur (P).Col) &
                       ": expected a character literal after '-'";
                  end if;
                  declare
                     S2  : constant String := To_String (Cur (P).Text);
                     Cp2 : constant Natural := Cp_Of_Char (S2);
                  begin
                     Next (P);
                     return new Element'
                       (Kind => Char_Range, Min => 1, Max => 1,
                        Lo => Natural'Min (Cp1, Cp2),
                        Hi => Natural'Max (Cp1, Cp2));
                  end;
               end if;
               return new Element'
                 (Kind => Char_Range, Min => 1, Max => 1,
                  Lo => Cp1, Hi => Cp1);
            end;
         when T_Name =>
            declare
               T : constant Token := Cur (P);
               N : constant Unbounded_String := Expect_Name (P);
            begin
               --  `name:8`, `name@4:4`: a field of the bit layer.
               if Cur (P).Kind in T_Colon | T_At
                 and then Cur (P).Line = T.Line
                 and then Cur (P).Col = T.Col + Length (T.Text)
               then
                  return Parse_Field (P, T);
               end if;
               if Cur (P).Kind = T_Plus then
                  return Parse_Join (P, T);
               end if;
               --  `bol` and `eol` are rules the grammar does not define: tests of
               --  the position that consume nothing.
               if To_String (N) in "bol" | "eol" then
                  return new Element'
                    (Kind => Block, Parts => <>, Min => 1, Max => 1,
                     Op => (if To_String (N) = "bol" then B_Bol else B_Eol),
                     Ctx => <>, Path => <>, Id => 0, Look => <>, Code => <>);
               end if;
               declare
                  E : constant Element_Access := new Element'
                    (Kind => Name, Min => 1, Max => 1, Name => N,
                     Fold => File_Fold_Names, Args => Null_Unbounded_String);
               begin
                  --  A use of a parameterised rule remembers the literals of
                  --  its pattern arguments are in a file that ignores case.
                  --  (And a name that stands for a parameter: its literal is read ignoring case too, CONTEXTS section 26, item 23.)
                  if File_No_Case then
                     Fold_Sites.Append (E);
                  end if;
                  return E;
               end;
            end;
         when T_Guard =>
            --  `?(cond)` (with `"words"` after it for a check that has them):
            --  a condition on what has been read.
            declare
               T   : constant Token := Cur (P);
               Msg : Unbounded_String;
            begin
               Next (P);
               if Cur (P).Kind = T_String then
                  Msg := Cur (P).Text;
                  Next (P);
               end if;
               return new Element'
                 (Kind => Bit_Field, Min => 1, Max => 1,
                  F_Kind => HBNF_Wire.S_Assert, F_Expr => T.Text,
                  F_Message => Msg, F_Line => T.Line, F_Col => T.Col,
                  others => <>);
            end;
         when T_Prose =>
            --  `<...>` in a rule: a reference to the rule it names.  Plain
            --  words (`<table reference>`, `<pchar>`) are the name they
            --  spell, as a bare `pchar` is, so a rule may refer to itself and
            --  Finish finds what defines it.  Anything else (`<host, see
            --  [URI]>`) stands as a reference to "<n>", a name no rule can
            --  have, which Finish resolves against a rule of that spelling
            --  or reports.  Either way the position is kept for the message.
            declare
               T  : constant Token := Cur (P);
               Id : constant String := Prose_Id (To_String (T.Text));
            begin
               Next (P);
               if Id /= "" and then Plain_Words (To_String (T.Text)) then
                  declare
                     E : constant Element_Access := new Element'
                       (Kind => Name, Min => 1, Max => 1,
                        Name => To_Unbounded_String (Id), Fold => False, Args => Null_Unbounded_String);
                  begin
                     Prose_Sites.Append
                       (Here (T.Line, T.Col, To_String (T.Text), E));
                     if not Bnf_Spellings.Contains (Id) then
                        Bnf_Spellings.Insert (Id, "<" & To_String (T.Text) & ">");
                     end if;
                     return E;
                  end;
               end if;
               Prose_Sites.Append (Here (T.Line, T.Col, To_String (T.Text)));
               return new Element'
                 (Kind => Name, Min => 1, Max => 1,
                  Name => To_Unbounded_String
                            ("<" & Img (Natural (Prose_Sites.Length)) & ">"),
                  Fold => False, Args => Null_Unbounded_String);
            end;
         when T_Plus =>
            declare
               T : constant Token := Cur (P);
            begin
               raise Parse_Error with
                 Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                 & ": `+` joins a quoted literal or a word parameter to the "
                 & "literal or word parameter before it, `""END-"" + K`; "
                 & "nothing here to join";
            end;
         when T_LParen =>
            Next (P);
            Group_Depth := Group_Depth + 1;
            declare
               Items : constant Element_Vectors.Vector :=
                 Parse_Alternation (P);
            begin
               Group_Depth := Group_Depth - 1;
               Expect (P, T_RParen, "')'");
               return new Element'
                 (Kind => Group, Min => 1, Max => 1, Items => Items);
            end;
         when T_LBrack =>
            Next (P);
            Group_Depth := Group_Depth + 1;
            declare
               Items : constant Element_Vectors.Vector :=
                 Parse_Alternation (P);
            begin
               Group_Depth := Group_Depth - 1;
               Expect (P, T_RBrack, "']'");
               return new Element'
                 (Kind => Group, Min => 0, Max => 1, Items => Items);
            end;
         when others =>
            declare
               T : constant Token := Cur (P);
            begin
               raise Parse_Error with
                 Integer'Image (T.Line) & ":" & Integer'Image (T.Col) &
                 ": expected a literal, name, or group"
                 & (if T.Kind = T_Number then
                      ASCII.LF & "  A bare number: Backus-Naur form writes a "
                      & "terminal bare, but hbnf writes it in quotes, `"""
                      & To_String (T.Text) & """`.  (A number in front of an "
                      & "element repeats it: `3DIGIT`.)"
                    else "");
            end;
      end case;
   end Parse_Atom;

   function Parse_Element (P : in out Parser) return Element_Access is
      Start      : constant Token := Cur (P);
      Min        : Natural := 1;
      Max        : Integer := 1;
      Has_Prefix : Boolean := False;
   begin
      --  A constant of the bit layer, as wide as its digits: 0x0800, 0b101.
      if Cur (P).Kind = T_Number and then Length (Cur (P).Text) > 2
        and then Ada.Strings.Unbounded.Element (Cur (P).Text, 1) = '0'
        and then Ada.Strings.Unbounded.Element (Cur (P).Text, 2) in 'x' | 'X' | 'b' | 'B' | 'o' | 'O'
        and then not Is_Code_Point (P)
      then
         if P.Abnf then
            raise Parse_Error with
              Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
              & ": `" & To_String (Cur (P).Text) & "` is hbnf's spelling of "
              & "a code point; ABNF writes `%x41`, `%d65` or `%b1000001`.  "
              & "Take the line `dialect abnf` out to read the file as hbnf";
         end if;
         declare
            T      : constant Token := Cur (P);
            S      : constant String := To_String (T.Text);
            Hexa   : constant Boolean := S (S'First + 1) in 'x' | 'X';
            Octal  : constant Boolean := S (S'First + 1) in 'o' | 'O';
            Dgs    : constant String := S (S'First + 2 .. S'Last);
            Bits   : constant Natural := Dgs'Length * (if Hexa then 4 elsif Octal then 3 else 1);
         begin
            Next (P);
            if Bits > 64 then
               raise Parse_Error with
                 Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                 & ": a constant of" & Natural'Image (Bits)
                 & " bits: constants are at most 64 bits";
            end if;
            return new Element'
              (Kind => Bit_Field, Min => 1, Max => 1,
               F_Kind => HBNF_Wire.S_Const, F_Bits => Bits,
               F_Value => Interfaces.Unsigned_64'Value
                            ((if Hexa then "16#" elsif Octal then "8#" else "2#") & Dgs & "#"),
               F_Line => T.Line, F_Col => T.Col, others => <>);
         end;
      end if;
      --  A comma list, `#x`, `n#x`, `n#m x`: x and then, each after a comma,
      --  more of it, in all at least n and at most m (decision 12).  It is
      --  `x *("," x)`, and a list that may be empty is `[ x *("," x) ]`.
      if Cur (P).Kind = T_Hash
        or else (Cur (P).Kind = T_Number
                 and then P.Toks (P.Pos + 1).Kind = T_Hash)
      then
         declare
            At_T  : constant Token := Cur (P);
            N     : Natural := 1;
            M     : Integer := -1;
            One   : Element_Access;
            Tail  : Element_Access;
            Outer : Element_Access;
         begin
            if Cur (P).Kind = T_Number then
               N := Natural (Number_Value (To_String (Cur (P).Text)));
               Next (P);
            end if;
            Next (P);                                   --  the #
            if Cur (P).Kind = T_Number
              and then P.Toks (P.Pos + 1).Kind in
                         T_Name | T_String | T_LParen | T_LBrack | T_Pct
                         | T_Char | T_Prose | T_Tilde | T_Prefix
            then
               M := Integer (Number_Value (To_String (Cur (P).Text)));
               Next (P);
            end if;
            if M >= 0 and then M < N then
               raise Parse_Error with
                 Integer'Image (At_T.Line) & ":" & Integer'Image (At_T.Col)
                 & ": a list of at least" & Natural'Image (N) & " and at most"
                 & Integer'Image (M) & " elements";
            end if;
            One := Parse_Atom (P);
            if M = 1 then
               One.Min := N;  One.Max := 1;
               return One;
            end if;
            Tail := new Element'(Kind => Group, Min => (if N > 1 then N - 1 else 0),
                                 Max => (if M < 0 then -1 else M - 1),
                                 Items => Element_Vectors.Empty_Vector);
            Tail.Items.Append
              (new Element'(Kind => Literal, Min => 1, Max => 1,
                            Lit => To_Unbounded_String (","), No_Case => False,
                            Has_Value => False, Value => 0));
            Tail.Items.Append (new Element'(One.all));
            Outer := new Element'(Kind => Group, Min => (if N = 0 then 0 else 1),
                                  Max => 1,
                                  Items => Element_Vectors.Empty_Vector);
            Outer.Items.Append (One);
            Outer.Items.Append (Tail);
            return Outer;
         end;
      end if;
      --  ABNF prefix repetition:  *elem, 1*elem, n*melem, nelem.
      if Cur (P).Kind = T_Star then
         Min := 0;  Max := -1;  Has_Prefix := True;  Next (P);
         --  `*m`: at most m (`*2DIGIT`).
         if Cur (P).Kind = T_Number and then not Is_Code_Point (P) then
            Max := Integer (Number_Value (To_String (Cur (P).Text)));  Next (P);
         end if;
      elsif Cur (P).Kind = T_Number and then not Is_Code_Point (P) then
         Min := Natural (Number_Value (To_String (Cur (P).Text)));
         --  A number with nothing to repeat is a bare terminal, as Backus-Naur
         --  form writes `0`; hbnf writes it in quotes.
         if P.Toks (P.Pos + 1).Kind in T_Bar | T_Slash | T_Newline | T_EOF
           | T_RParen | T_RBrack | T_Comment | T_Code
         then
            raise Parse_Error with
              Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
              & ": a bare number" & ASCII.LF
              & "  Backus-Naur form writes a terminal bare, `"
              & To_String (Cur (P).Text) & "`; hbnf writes it in quotes, `"""
              & To_String (Cur (P).Text) & """`.  (A number in front of an "
              & "element repeats it: `3DIGIT`.  In a rule of bit fields a "
              & "constant is as wide as its digits: 0x05, or 0b101.)";
         end if;
         Next (P);
         if Cur (P).Kind = T_Star then
            Next (P);
            if Cur (P).Kind = T_Number and then not Is_Code_Point (P) then
               Max := Integer (Number_Value (To_String (Cur (P).Text)));  Next (P);
            else
               Max := -1;
            end if;
         else
            Max := Min;
         end if;
         Has_Prefix := True;
      end if;

      declare
         E : Element_Access;
      begin
         if Cur (P).Kind = T_Tilde then
            --  `~x`, or `*~x`: one code point not in the set x matches.
            declare
               --  `~~x` is the class x again, written so it reads in order.
               function Negated return Element_Access is
                  N : Element_Access;
               begin
                  Next (P);
                  N := new Element'(Kind => Negation, Min => 1, Max => 1,
                                    Operand => Element_Vectors.Empty_Vector);
                  N.Operand.Append
                    (if Cur (P).Kind = T_Tilde then Negated
                     else Parse_Atom (P));
                  return N;
               end Negated;
            begin
               E := Negated;
            end;
         else
            E := Parse_Atom (P);
         end if;
         --  `"icmp"@1`: this literal's value as an enum constant.
         if E.Kind = Literal and then Cur (P).Kind = T_At
           and then P.Toks (P.Pos + 1).Kind = T_Number
         then
            declare
               T : constant String := To_String (P.Toks (P.Pos + 1).Text);
               V : Long_Long_Integer;
            begin
               V := Number_Value (T);
               if V > 2_147_483_647 then
                  raise Parse_Error with
                    Integer'Image (P.Toks (P.Pos + 1).Line) & ":"
                    & Integer'Image (P.Toks (P.Pos + 1).Col)
                    & ": " & T & " does not fit an enum constant (31 bits)";
               end if;
               E.Has_Value := True;
               E.Value := Natural (V);
               P.Pos := P.Pos + 2;
            end;
         end if;
         if Has_Prefix then
            E.Min := Min;  E.Max := Max;
            if E.Kind = Block and then E.Op in B_Bol | B_Eol then
               raise Parse_Error with
                 Integer'Image (Start.Line) & ":" & Integer'Image (Start.Col)
                 & ": `" & (if E.Op = B_Bol then "bol" else "eol") & "` tests the position and "
                 & "consumes nothing, so a count in front of it means nothing; write it once, "
                 & "or in `[ ]` to allow it and not insist";
            end if;
         end if;
         if E.Min /= E.Max then
            Greedy_Sites.Append (Here (Start.Line, Start.Col, "", E));
         end if;
         return E;
      end;
   end Parse_Element;

   --  One of the context operations (RFCPLAN.md decision 13): `? types`,
   --  `%bind types += field.path` or `%bind { code }`, `%scope`,
   --  `%where { code }`.  They stay in the sequence where they are written.
   --  The frames of rules with parameters that are numbers worked out while
   --  parsing, by rule name.
   Frames_Seen : Boolean := False;
   package Frame_Maps is new Ada.Containers.Indefinite_Ordered_Maps
     (String, Frame_Info);
   Frame_Table : Frame_Maps.Map;

   function Uses_Frames return Boolean is
     (Frames_Seen or else not Frame_Table.Is_Empty);

   function Frame_Of (Rule_Name : String) return Frame_Info is
      C : constant Frame_Maps.Cursor := Frame_Table.Find (Rule_Name);
   begin
      return (if Frame_Maps.Has_Element (C) then Frame_Maps.Element (C)
              else (others => <>));
   end Frame_Of;

   procedure Set_Frame (Rule_Name : String; F : Frame_Info) is
   begin
      Frame_Table.Include (Rule_Name, F);
   end Set_Frame;

   Params_Mode_Now : Params_Mode := Auto;
   procedure Set_Params_Mode (Mode : Params_Mode) is
   begin
      Params_Mode_Now := Mode;
   end Set_Params_Mode;

   function Render_Guard
     (Text : String; Slot : Slot_Fn;
      And_Op, Or_Op, Not_Op, Eq_Op, Ge_Op, Le_Op : String) return String
   is
      Pos : Natural := Text'First;

      procedure Skip is
      begin
         while Pos <= Text'Last and then Text (Pos) = ' ' loop
            Pos := Pos + 1;
         end loop;
      end Skip;

      function Term return String is
      begin
         Skip;
         if Text (Pos) = '$' then
            declare
               Start : constant Positive := Pos + 1;
            begin
               Pos := Start;
               while Pos <= Text'Last and then Text (Pos) in '0' .. '9' loop
                  Pos := Pos + 1;
               end loop;
               return Slot (Natural'Value (Text (Start .. Pos - 1)));
            end;
         elsif Text (Pos) = '(' then
            declare
               Start : constant Positive := Pos + 1;
               Op    : Unbounded_String;
               Parts : Unbounded_String;
               Count : Natural := 0;
            begin
               Pos := Start;
               while Text (Pos) /= ' ' loop
                  Pos := Pos + 1;
               end loop;
               Op := To_Unbounded_String (Text (Start .. Pos - 1));
               loop
                  Skip;
                  exit when Text (Pos) = ')';
                  declare
                     T : constant String := Term;
                  begin
                     if Count > 0 then
                        Append (Parts, ASCII.NUL);
                     end if;
                     Append (Parts, T);
                     Count := Count + 1;
                  end;
               end loop;
               Pos := Pos + 1;
               declare
                  P : constant String := To_String (Parts);
                  Items : array (1 .. Count) of Unbounded_String;
                  K, B : Natural := 1;
                  Joiner : constant String :=
                    (if To_String (Op) = "and" then " " & And_Op & " "
                     elsif To_String (Op) = "or" then " " & Or_Op & " "
                     elsif To_String (Op) = "eq" then " " & Eq_Op & " "
                     elsif To_String (Op) = "ge" then " " & Ge_Op & " "
                     elsif To_String (Op) = "le" then " " & Le_Op & " "
                     else "");
                  R : Unbounded_String;
               begin
                  for I in P'Range loop
                     if P (I) = ASCII.NUL then
                        Items (K) := To_Unbounded_String (P (B .. I - 1));
                        K := K + 1;
                        B := I + 1;
                     end if;
                  end loop;
                  if Count > 0 then
                     Items (K) := To_Unbounded_String (P (B .. P'Last));
                  end if;
                  if To_String (Op) = "not" then
                     return "(" & Not_Op & To_String (Items (1)) & ")";
                  end if;
                  for I in 1 .. Count loop
                     if I > 1 then
                        Append (R, Joiner);
                     end if;
                     Append (R, Items (I));
                  end loop;
                  return "(" & To_String (R) & ")";
               end;
            end;
         else
            declare
               Start : constant Positive := Pos;
            begin
               while Pos <= Text'Last and then Text (Pos) not in ' ' | ')' loop
                  Pos := Pos + 1;
               end loop;
               return Text (Start .. Pos - 1);
            end;
         end if;
      end Term;
   begin
      return Term;
   end Render_Guard;

   function Frame_Size (Rule_Name : String) return Natural is
      S : constant String := To_String (Frame_Of (Rule_Name).Slots);
      N : Natural := (if S'Length = 0 then 0 else 1);
   begin
      for C of S loop
         if C = ' ' then
            N := N + 1;
         end if;
      end loop;
      return N;
   end Frame_Size;

   function Up_Level (Ctx : String) return Integer is
   begin
      if Ctx'Length > 0 and then Ctx (Ctx'First) = '~' then
         return 0;
      end if;
      for C of Ctx loop
         if C = '^' then
            return 1;
         end if;
      end loop;
      return -1;
   end Up_Level;

   function Up_Name (Ctx : String) return String is
      F : Natural := Ctx'First;
      L : Natural := Ctx'Last;
   begin
      if F <= L and then Ctx (F) = '~' then
         F := F + 1;
      end if;
      for I in F .. L loop
         if Ctx (I) = '^' then
            return Ctx (F .. I - 1);
         end if;
      end loop;
      return Ctx (F .. L);
   end Up_Name;

   function Up_Via (Ctx : String) return String is
   begin
      for I in Ctx'Range loop
         if Ctx (I) = '^' then
            return Ctx (I + 1 .. Ctx'Last);
         end if;
      end loop;
      return "";
   end Up_Via;

   function Up_Slot (Tag : String; Via : String; Part : Character) return String is
      function Clean (S : String) return String is
         T : String := S;
      begin
         for C of T loop
            if C = '-' then
               C := '_';
            end if;
         end loop;
         return T;
      end Clean;
   begin
      return (if Via = "~" then "upo_" & Clean (Tag) & "_" & Part
              elsif Via = "" then "upn_" & Clean (Tag) & "_" & Part
              else "upr_" & Clean (Tag) & "_" & Clean (Via) & "_" & Part);
   end Up_Slot;

   function Up_Slot_Of (Ctx : String; Part : Character) return String is
     (if Up_Level (Ctx) = 1 then Up_Slot (Up_Name (Ctx), Up_Via (Ctx), Part)
      else Up_Slot (Up_Name (Ctx), "~", Part));

   function Slot_Of (Rule_Name, Var : String) return Integer is
      S     : constant String := To_String (Frame_Of (Rule_Name).Slots);
      Start : Positive := S'First;
      N     : Integer := 0;
   begin
      for I in S'First .. S'Last + 1 loop
         if I > S'Last or else S (I) = ' ' then
            if I > Start and then S (Start .. I - 1) = Var then
               return N;
            end if;
            if I > Start then
               N := N + 1;
            end if;
            Start := I + 1;
         end if;
      end loop;
      return -1;
   end Slot_Of;

   --  Does the condition of a `where ( )` name `v`, the number the element matched?
   function Has_Value_Word (S : String) return Boolean is
      I : Natural := S'First;
   begin
      while I <= S'Last loop
         if S (I) in 'a' .. 'z' | 'A' .. 'Z' | '_' then
            declare
               J : Natural := I;
            begin
               while J <= S'Last and then S (J) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' loop
                  J := J + 1;
               end loop;
               if S (I .. J - 1) = "v" then
                  return True;
               end if;
               I := J;
            end;
         else
            I := I + 1;
         end if;
      end loop;
      return False;
   end Has_Value_Word;

   --  The condition of `x where (col = 6)` as an expression of a backend's language on `c_` (`Cc` in Ada), the column (code points since
   --  the line began): comparisons of `col` and numbers joined by `and`, `or`, `not` and parentheses; `and` binds tighter
   --  than `or`.  Anything else is refused here, with what is allowed.  Lang is "c", "rust", "zig" or "ada".
   function Col_Condition_Lang (S : String; Where : String; Lang : String) return String is
      Out_Text : Unbounded_String;
      I        : Natural := S'First;
      Ada_Like : constant Boolean := Lang = "ada";
      Zig_Like : constant Boolean := Lang = "zig";

      procedure Fail (What : String) is
      begin
         raise Parse_Error with
           Where & "`where (" & S & ")`: " & What
           & "; a condition is comparisons (= != <> < <= > >=) of `col`, `v` (the number the element matched) and numbers, joined by `and`, `or`, `not` and parentheses";
      end Fail;

      procedure Skip is
      begin
         while I <= S'Last and then S (I) in ' ' | ASCII.HT loop
            I := I + 1;
         end loop;
      end Skip;

      function Word return String is
         J : Natural := I;
      begin
         while J <= S'Last and then (S (J) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_') loop
            J := J + 1;
         end loop;
         return S (I .. J - 1);
      end Word;

      procedure Operand is
         Sign : constant Boolean := I <= S'Last and then S (I) = '-';
      begin
         if Sign then
            Append (Out_Text, "-");
            I := I + 1;
         end if;
         declare
         W : constant String := Word;
      begin
         if W = "col" then
            Append (Out_Text, (if Ada_Like then "Cc" else "c_"));
         elsif W = "v" then
            Append (Out_Text, (if Ada_Like then "Vv" else "v_"));
         elsif W'Length > 0 and then (for all C of W => C in '0' .. '9') then
            Append (Out_Text, W);
         else
            Fail ("`" & (if W'Length > 0 then W else S (I .. I)) & "` is not `col`, `v` or a number");
         end if;
         I := I + W'Length;
         end;
      end Operand;

      procedure Or_Expr;

      procedure Unary is
      begin
         Skip;
         if I <= S'Last and then S (I) = '(' then
            Append (Out_Text, "(");
            I := I + 1;
            Or_Expr;
            Skip;
            if I > S'Last or else S (I) /= ')' then
               Fail ("a `)` is missing");
            end if;
            Append (Out_Text, ")");
            I := I + 1;
            return;
         end if;
         if Word = "not" then
            I := I + 3;
            Append (Out_Text, (if Ada_Like then "not (" else "!("));
            Unary;
            Append (Out_Text, ")");
            return;
         end if;
         Append (Out_Text, "(");
         Operand;
         Skip;
         if I + 1 <= S'Last and then S (I .. I + 1) in "<=" | ">=" | "!=" | "<>" then
            Append (Out_Text,
                    (if S (I .. I + 1) in "!=" | "<>" then (if Ada_Like then " /= " else " != ")
                     else " " & S (I .. I + 1) & " "));
            I := I + 2;
         elsif I <= S'Last and then S (I) in '<' | '>' then
            Append (Out_Text, " " & S (I .. I) & " ");
            I := I + 1;
         elsif I <= S'Last and then S (I) = '=' then
            Append (Out_Text, (if Ada_Like then " = " else " == "));
            I := I + 1;
         else
            Fail ("a comparison is missing after the first operand");
         end if;
         Skip;
         Operand;
         Append (Out_Text, ")");
      end Unary;

      procedure And_Expr is
      begin
         Append (Out_Text, "(");
         Unary;
         loop
            Skip;
            exit when Word /= "and";
            I := I + 3;
            Append (Out_Text, (if Ada_Like then " and then " elsif Zig_Like then " and " else " && "));
            Unary;
         end loop;
         Append (Out_Text, ")");
      end And_Expr;

      procedure Or_Expr is
      begin
         And_Expr;
         loop
            Skip;
            exit when Word /= "or";
            I := I + 2;
            Append (Out_Text, (if Ada_Like then " or else " elsif Zig_Like then " or " else " || "));
            And_Expr;
         end loop;
      end Or_Expr;
   begin
      Or_Expr;
      Skip;
      if I <= S'Last then
         Fail ("`" & S (I .. S'Last) & "` is not part of a condition");
      end if;
      return To_String (Out_Text);
   end Col_Condition_Lang;

   function Col_Condition_Text (S : String; Lang : String) return String is
     (Col_Condition_Lang (S, "", Lang));

   function Col_Condition (S : String; Where : String) return String is
     (Col_Condition_Lang (S, Where, "c"));

   function Parse_Context_Op (P : in out Parser) return Element_Access is
      T : constant Token := Cur (P);
      W : constant String := To_String (T.Text);

      function Where return String is
        (Integer'Image (T.Line) & ":" & Integer'Image (T.Col) & ": ");

      procedure Declared (Name : Token) is
      begin
         if not (for some C of Context_Words => C = Name.Text)
           and then not Ctx_Pending.Contains (To_String (Name.Text))
         then
            --  not yet an error: a parameter of a hyperrule may stand here
            Ctx_Pending.Insert
              (To_String (Name.Text),
               Integer'Image (Name.Line) & ":" & Integer'Image (Name.Col));
         end if;
      end Declared;

      procedure Fact_Attr_Used (Attr : String) is
      begin
         if not (for some C of Context_Words => To_String (C) = Attr) then
            Context_Words.Append (To_Unbounded_String (Attr));
         end if;
         Facts_Seen := True;
      end Fact_Attr_Used;

      function Parse_Fact_Cond
        (Raw : String) return Element_Access
      is
         S : constant String := Ada.Strings.Fixed.Trim (Raw, Ada.Strings.Both);

         function Ident_Ok (Name : String) return Boolean is
           (Name'Length > 0
            and then (for all C of Name =>
                        C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-'));

         Op_Pos : Natural := 0;
         Op_Len : Natural := 0;
         Op_Id  : Natural := 0;
      begin
         for K in S'Range loop
            if K < S'Last and then S (K .. K + 1) = "==" then
               Op_Pos := K;  Op_Len := 2;  Op_Id := 0;  exit;
            elsif K < S'Last and then S (K .. K + 1) = "!=" then
               Op_Pos := K;  Op_Len := 2;  Op_Id := 1;  exit;
            elsif K < S'Last and then S (K .. K + 1) = "<=" then
               Op_Pos := K;  Op_Len := 2;  Op_Id := 3;  exit;
            elsif K < S'Last and then S (K .. K + 1) = ">=" then
               Op_Pos := K;  Op_Len := 2;  Op_Id := 5;  exit;
            elsif S (K) = '<' then
               Op_Pos := K;  Op_Len := 1;  Op_Id := 2;  exit;
            elsif S (K) = '>' then
               Op_Pos := K;  Op_Len := 1;  Op_Id := 4;  exit;
            elsif S (K) = '=' then
               Op_Pos := K;  Op_Len := 1;  Op_Id := 0;  exit;
            end if;
         end loop;
         if Op_Pos = 0 or else Op_Pos = S'First then
            raise Parse_Error with
              Where & "`%where (" & S & ")`: expected `tag.attr <op> K` (e.g. `N.uses == 1`)";
         end if;
         declare
            LHS : constant String := Ada.Strings.Fixed.Trim (S (S'First .. Op_Pos - 1), Ada.Strings.Both);
            RHS : constant String := Ada.Strings.Fixed.Trim (S (Op_Pos + Op_Len .. S'Last), Ada.Strings.Both);
            Dot : Natural := 0;
         begin
            for K in LHS'Range loop
               if LHS (K) = '.' then
                  Dot := K;
                  exit;
               end if;
            end loop;
            if Dot = 0 or else Dot = LHS'First or else Dot = LHS'Last then
               raise Parse_Error with
                 Where & "`%where (" & S & ")`: left side must be `tag.attr`";
            end if;
            declare
               Tag  : constant String := LHS (LHS'First .. Dot - 1);
               Attr : constant String := LHS (Dot + 1 .. LHS'Last);
               Neg  : Boolean := False;
               Idx  : Natural := RHS'First;
            begin
               if not Ident_Ok (Tag) or else not Ident_Ok (Attr) then
                  raise Parse_Error with
                    Where & "`%where (" & S & ")`: invalid `tag.attr` name";
               end if;
               if RHS'Length > 0 and then RHS (Idx) in '+' | '-' then
                  Neg := RHS (Idx) = '-';
                  Idx := Idx + 1;
               end if;
               if Idx > RHS'Last or else not (for all C of RHS (Idx .. RHS'Last) => C in '0' .. '9') then
                  raise Parse_Error with
                    Where & "`%where (" & S & ")`: right side must be an integer constant";
               end if;
               Fact_Attr_Used (Attr);
               return new Element'
                 (Kind => Block, Parts => <>, Min => 1, Max => 1, Op => B_Fact_Test,
                  Ctx  => To_Unbounded_String (Tag),
                  Path => To_Unbounded_String (Attr),
                  Id   => Op_Id, Look => <>,
                  Code => To_Unbounded_String
                    ((if Neg then "-" else "") & RHS (Idx .. RHS'Last)));
            end;
         end;
      end Parse_Fact_Cond;

      E : Element_Access :=
        new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1, Op => B_Scope,
                     Ctx => <>, Path => <>, Id => 0, Look => <>, Code => <>);
   begin
      Next (P);
      if W = "not" or else W = "and" then
         --  `!x`, `&x`: x is a literal, a rule (a token, or a phrase that is parsed and thrown away), or alternatives of those.
         declare
            --  `!'b'`, `&'c'`: a character literal of ASCII looks at the literal of length one (CONTEXTS section 26, item 1);
            --  a range (`'a'..'z'`) is a range
            function Char_As_Literal return Element_Access is
               T : constant Token := Cur (P);
            begin
               Next (P);
               return new Element'(Kind => Literal, Min => 1, Max => 1, Lit => T.Text, Has_Value => False,
                                   Value => 0, No_Case => False);
            end Char_As_Literal;

            --  `!$K^`: the text kept as K, again, is what must not (or must) follow
            A : constant Element_Access :=
              (if Cur (P).Kind = T_Pct and then To_String (Cur (P).Text) = "same"
               then Parse_Context_Op (P)
               elsif Cur (P).Kind = T_Char and then P.Toks (P.Pos + 1).Kind /= T_DotDot
                 and then Length (Cur (P).Text) = 1 and then Character'Pos (Ada.Strings.Unbounded.Element (Cur (P).Text, 1)) < 128
               then Char_As_Literal
               else Parse_Atom (P));
         begin
            E.Op := (if W = "not" then B_Not else B_And);
            if A.Kind = Group then
               E.Look := A.Items;
            else
               E.Look.Append (A);
            end if;
            --  `!0x7B`: a single code point is the literal of length one, as `!"{"` is (a range is not: it is named by a rule)
            for I in 1 .. Natural (E.Look.Length) loop
               declare
                  X : constant Element_Access := E.Look (I);
               begin
                  if X.Kind = Char_Range and then X.Lo = X.Hi and then X.Lo in 1 .. 127
                    and then X.Min = 1 and then X.Max = 1
                  then
                     E.Look.Replace_Element
                       (I, new Element'(Kind => Literal, Min => 1, Max => 1,
                                        Lit => To_Unbounded_String ((1 => Character'Val (X.Lo))),
                                        Has_Value => False, Value => 0, No_Case => False));
                  end if;
               end;
            end loop;
            for X of E.Look loop
               if X.Kind = Block and then X.Op = B_Same and then X.Path = Null_Unbounded_String then
                  null;
               elsif not (X.Kind in Literal | Name | Alt)
                 or else (X.Kind in Literal | Name
                          and then (X.Min /= 1 or else X.Max /= 1))
               then
                  raise Parse_Error with
                    Where & "`" & (if W = "not" then "!" else "&")
                    & "` looks at a literal, a single code point, a rule or alternatives of "
                    & "those: `!"":""`, `!0x7B`, `&("";"" / ""}"")`; a range is named by a rule: "
                    & "`digit = 0x30..0x39`, `!digit`";
               end if;
            end loop;
         end;
      elsif W = "as" or else W = "same" then
         --  `x as K` keeps the text x matched; `$K` is that text again.  The
         --  tag is local to the sequence they stand in.  (The lexer makes
         --  T_Pct "as" of the word `as` and T_Pct "same" of `$`.)
         if Cur (P).Kind /= T_Name then
            raise Parse_Error with
              Where & (if W = "as" then "`as` takes the name of a capture: `x as K` ... `$K`"
                       else "`$` takes the name of a capture: `x as K` ... `$K`");
         end if;
         E.Op := (if W = "as" then B_As else B_Same);
         E.Ctx := Cur (P).Text;
         --  `$K` compares as the element it repeats matched; where that element has no flag of
         --  its own, as the file says (Resolve_Captures reads the flag; 2 ignores case)
         if W = "same" and then File_No_Case then
            E.Id := 2;
         end if;
         Backref_Seen := True;
         Next (P);
      elsif W = "spaces" or else W = "col" or else W = "num" then
         --  `%spaces n`, `%spaces(k + 1)`: exactly that many spaces.
         --  `%col j`: j is the column the parser is at.
         --  `x %num j`: j is the decimal number the element before it matched.
         --  The numbers are the frame of the rule they stand in (a rule with a
         --  parameter `k in 0..`).
         if Cur (P).Kind not in T_Name | T_Number then
            raise Parse_Error with
              Where & "`%" & W & "` takes "
              & (if W = "spaces" then "a number: `%spaces k` or `%spaces(k + 1)`"
                 else "a name for the number: `%" & W & " j`");
         end if;
         E.Op := (if W = "spaces" then B_Spaces
                  elsif W = "col" then B_Col else B_Num);
         E.Ctx := Cur (P).Text;
         Frames_Seen := True;
         Next (P);
      elsif W = "inside" then
         --  `g.rule in $R`: the rule before it (the sequence step takes it) reads the text kept as R
         if not (Cur (P).Kind = T_Pct and then To_String (Cur (P).Text) = "same") then
            raise Parse_Error with Where & "`in` takes a capture: `g.rule in $R`";
         end if;
         Next (P);
         if Cur (P).Kind /= T_Name then
            raise Parse_Error with Where & "`$` takes the name of a capture: `x as R` ... `g.rule in $R`";
         end if;
         if (for some C of To_String (Cur (P).Text) => C = '^') then
            raise Parse_Error with Where & "`in $R` reads a capture of its own sequence or of one around it, not `$R^`";
         end if;
         E.Op := B_Inside;
         E.Ctx := Cur (P).Text;
         Backref_Seen := True;
         Next (P);
      elsif W = "scope" then
         E.Op := B_Scope;
         --  `%scope(N)`, the paren glued to the word: a scope with a name, whose names stay when it ends (named scopes, C only)
         if Cur (P).Kind = T_LParen and then Cur (P).Line = T.Line
           and then Cur (P).Col = T.Col + 1 + W'Length
         then
            Next (P);
            if Cur (P).Kind /= T_Name then
               raise Parse_Error with
                 Where & "`%scope(` takes the tag that names the scope: `name as N ... %scope(N)`";
            end if;
            E.Path := Cur (P).Text;
            Scopes_Seen := True;
            Next (P);
            if Cur (P).Kind /= T_RParen then
               raise Parse_Error with Where & "`%scope(N` is closed by `)`";
            end if;
            Next (P);
         end if;
      elsif W = "import" then
         --  `%import N`: the scope the tag N names is visible from the current one (named scopes, C only)
         if Cur (P).Kind /= T_Name then
            raise Parse_Error with
              Where & "`%import` takes the tag that names a scope: `name as N ... %import N`";
         end if;
         E.Op := B_Import;
         E.Ctx := Cur (P).Text;
         Scopes_Seen := True;
         Next (P);
      elsif W = "both" then
         --  `a intersect b`: b, a rule, matches exactly the text the element before matched
         declare
            A : constant Element_Access := Parse_Atom (P);
         begin
            if A.Kind /= Name or else A.Min /= 1 or else A.Max /= 1 then
               raise Parse_Error with
                 Where & "`intersect` takes a rule: `x intersect y` (write a literal or a group as a rule of its own)";
            end if;
            E.Op := B_Both;
            E.Look.Append (A);
         end;
      elsif W = "pickfn" then
         --  `C(( a b c ), 2)`: the lexer gave the count, and the group follows
         E.Op := B_Any_Order;
         E.Id := 0;
         E.Code := Cur (P).Text;
         Next (P);
         declare
            G : constant Element_Access := Parse_Atom (P);
         begin
            if G.Kind /= Group or else G.Min /= 1 or else G.Max /= 1 then
               raise Parse_Error with Where & "`C`, `P`, `Cr` and `Pr` take a group of members: `C(( a b c ), 2)`";
            end if;
            E.Look.Append (G);
         end;
      elsif W = "pick" then
         --  `( a b c ) choose 2`: the marker waits for the group it follows, which the caller takes the members from
         E.Op := B_Any_Order;
         E.Id := 0;
         E.Code := Cur (P).Text;
         Next (P);
      elsif W in "allof" | "anyof" | "someof" then
         --  `all of ( a [b] c )`: the members once each, in any order: the marker, then the members as the
         --  elements of the sequence they are in, so the record has a field for each.  `any of ( a b c )` is none or
         --  more of them, `some of ( a b c )` one or more: every member may be left out, and for `some of` not all
         if Cur (P).Kind /= T_LParen then
            raise Parse_Error with Where & "`" & (if W = "allof" then "all" elsif W = "anyof" then "any" else "some")
              & " of` takes the members in parentheses: `" & (if W = "allof" then "all" elsif W = "anyof" then "any" else "some")
              & " of ( a b c )`";
         end if;
         declare
            Items : Element_Vectors.Vector;
            N     : Natural := 0;
            Mask  : Unbounded_String;
         begin
            Next (P);
            while Cur (P).Kind /= T_RParen loop
               if Cur (P).Kind in T_EOF | T_Newline then
                  raise Parse_Error with Where & "`all of ( ... )`: the members end with `)`";
               end if;
               declare
                  A : constant Element_Access := Parse_Element (P);
                  M : Element_Access;
               begin
                  if A.Kind = Group and then A.Min = 0 and then A.Max = 1 then
                     --  `[ ... ]`: a member that may be left out; a rule alone in it is that rule
                     if Natural (A.Items.Length) = 1 and then A.Items.First_Element.Kind = Name
                       and then A.Items.First_Element.Min = 1 and then A.Items.First_Element.Max = 1
                     then
                        M := new Element'(A.Items.First_Element.all);
                     else
                        M := new Element'(Kind => Group, Min => 1, Max => 1, Items => A.Items);
                     end if;
                     Append (Mask, '0');
                  elsif A.Kind in Name | Literal | Group then
                     --  a rule, a literal, a group or any of those repeated: a repeated one that may be empty may be left out
                     M := A;
                     Append (Mask, (if W = "allof" and then A.Min >= 1 then '1' else '0'));
                  else
                     raise Parse_Error with
                       Where & "`" & (if W = "allof" then "all" elsif W = "anyof" then "any" else "some")
                       & " of ( ... )` takes rules, literals and groups, each as written or repeated, and `[ ... ]` for one that may be left out";
                  end if;
                  for X of Items loop
                     if M.Kind = Name and then M.Min = 1 and then M.Max = 1 and then X.Kind = Name and then X.Min = 1
                       and then X.Max = 1 and then X.Name = M.Name
                     then
                        raise Parse_Error with
                          Where & "`all of ( ... )` names `" & To_String (M.Name) & "` twice; each member is used once";
                     end if;
                  end loop;
                  Items.Append (M);
                  N := N + 1;
               end;
            end loop;
            Next (P);
            if N = 0 then
               raise Parse_Error with Where & "`all of ( )` has no member";
            end if;
            Items.Prepend (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1, Op => B_Any_Order, Ctx => <>, Path => Mask,
                                        Id => N, Look => <>,
                                        Code => (if W = "someof" then To_Unbounded_String ("some") else Null_Unbounded_String)));
            return new Element'(Kind => Group, Min => 1, Max => 1, Items => Items);
         end;
      elsif W = "test" and then Cur (P).Kind = T_LParen then
         --  `in ( "a" "ab" )`: one of the literals written, the longest first (CONTEXTS section 29, Q1), so that a member
         --  that is the front of another does not hide it
         declare
            Members : Element_Vectors.Vector;
            Items   : Element_Vectors.Vector;
            All_Lit : Boolean := True;
         begin
            Next (P);
            while Cur (P).Kind /= T_RParen loop
               if Cur (P).Kind in T_EOF | T_Newline then
                  raise Parse_Error with
                    Where & "`in ( ... )`: the set ends with `)`";
               end if;
               declare
                  A : constant Element_Access := Parse_Atom (P);
               begin
                  if A.Kind not in Literal | Name or else A.Min /= 1 or else A.Max /= 1 then
                     raise Parse_Error with
                       Where & "`one of ( ... )` takes literals or rules: `one of ( ""a"" ""b"" )`, `one of ( x y )`";
                  end if;
                  if A.Kind /= Literal then
                     All_Lit := False;
                  end if;
                  Members.Append (A);
               end;
            end loop;
            Next (P);
            if Members.Is_Empty then
               raise Parse_Error with Where & "`in ( )` has no member";
            end if;
            --  literals only: the order written, except that a literal that has an earlier one as its front goes ahead of it
            --  (R670, S5), so that `"ab"` is not hidden by `"a"`; rules: the order written, as `|` reads
            if All_Lit then
               declare
                  Ordered : Element_Vectors.Vector;
               begin
                  for X of Members loop
                     declare
                        Pos : Natural := 0;     --  the first earlier literal that is the front of X
                        Idx : Natural := 0;
                     begin
                        for Y of Ordered loop
                           Idx := Idx + 1;
                           if Length (Y.Lit) < Length (X.Lit)
                             and then Slice (X.Lit, 1, Length (Y.Lit)) = To_String (Y.Lit)
                           then
                              Pos := Idx;
                              exit;
                           end if;
                        end loop;
                        if Pos = 0 then
                           Ordered.Append (X);
                        else
                           Ordered.Insert (Ordered.First_Index + Pos - 1, X);
                        end if;
                     end;
                  end loop;
                  Members := Ordered;
               end;
            end if;
            for I in Members.First_Index .. Members.Last_Index loop
               if I > Members.First_Index then
                  Items.Append (new Element'(Kind => Alt, Min => 1, Max => 1, Guard => 0, Union => False));
               end if;
               Items.Append (Members (I));
            end loop;
            return new Element'(Kind => Group, Min => 1, Max => 1, Items => Items);
         end;
      elsif W = "test" or else W = "nottest" then
         if Cur (P).Kind /= T_Name then
            raise Parse_Error with
              Where & "`?` takes the context to ask: `identifier ? types`";
         end if;
         Declared (Cur (P));
         E.Op := (if W = "test" then B_Test else B_Not_Test);
         E.Ctx := Cur (P).Text;
         Next (P);
         --  `x in types within A within B`: looked up in the scope named A, then B inside it; the tags, outermost first,
         --  are kept in Path, separated by blanks (named scopes, C only)
         while Cur (P).Kind = T_Pct and then To_String (Cur (P).Text) = "within" loop
            Next (P);
            if Cur (P).Kind /= T_Name then
               raise Parse_Error with
                 Where & "`within` takes the tag that names a scope: `x in types within N`, `N` kept with `as` before it";
            end if;
            E.Path := E.Path & (if Length (E.Path) > 0 then " " else "") & Cur (P).Text;
            Scopes_Seen := True;
            Next (P);
         end loop;
      elsif W = "where" and then Cur (P).Kind = T_Name then
         declare
            Expr : constant String := To_String (Cur (P).Text);
         begin
            if (for some Ch of Expr => Ch = '.') then
               E := Parse_Fact_Cond (Expr);
            else
               --  `x where (col = 6)`: the column the element starts in (CONTEXTS section 24); it is a test of the
               --  position, so the caller puts it before the element it follows
               --  `x where (v <= 65535)`: the number the element matched; it is known after the element, so the test follows it
               E.Op := (if Has_Value_Word (Expr) then B_Val_Test else B_Col_Test);
               E.Path := (if E.Op = B_Val_Test then To_Unbounded_String (Trim (Expr)) else Cur (P).Text);
               E.Code := To_Unbounded_String
                 (Col_Condition (Expr, Where));
            end if;
            Next (P);
         end;
      elsif W = "exit" then
         --  `%exit(ctx as N [where N.attr <op> K]) { ... } | %action { ... } | %where { ... } | %where (N.attr <op> K)`
         if Cur (P).Kind /= T_Name then
            raise Parse_Error with
              Where & "`%exit` takes `(ctx as N)` followed by `{ ... }`, `%action { ... }`, or `%where ...`";
         end if;
         declare
            Hdr : constant String := Ada.Strings.Fixed.Trim (To_String (Cur (P).Text), Ada.Strings.Both);
            I   : Positive := Hdr'First;
            procedure Skip_Blanks is
            begin
               while I <= Hdr'Last and then Hdr (I) in ' ' | ASCII.HT loop
                  I := I + 1;
               end loop;
            end Skip_Blanks;
            function Take_Word return String is
               S : constant Positive := I;
            begin
               while I <= Hdr'Last
                 and then Hdr (I) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-'
               loop
                  I := I + 1;
               end loop;
               return Hdr (S .. I - 1);
            end Take_Word;
         begin
            Skip_Blanks;
            declare
               Ctx_N : constant String := Take_Word;
               Kw    : Unbounded_String;
               Tag_N : Unbounded_String;
            begin
               Skip_Blanks;
               Kw := To_Unbounded_String (Take_Word);
               Skip_Blanks;
               Tag_N := To_Unbounded_String (Take_Word);
               if Ctx_N = "" or else To_String (Kw) /= "as" or else Tag_N = Null_Unbounded_String then
                  raise Parse_Error with
                    Where & "`%exit(" & Hdr & ")`: expected `ctx as N` or `ctx as N where N.attr <op> K`";
               end if;
               if not (for some C of Context_Words => To_String (C) = Ctx_N)
                 and then not Ctx_Pending.Contains (Ctx_N)
               then
                  Ctx_Pending.Insert (Ctx_N, Integer'Image (T.Line) & ":" & Integer'Image (T.Col));
               end if;
               E.Op := B_Exit;
               E.Ctx := To_Unbounded_String (Ctx_N);
               E.Path := Tag_N;
               Skip_Blanks;
               if I <= Hdr'Last then
                  declare
                     W_Kw : constant String := Take_Word;
                  begin
                     if W_Kw /= "where" then
                        raise Parse_Error with
                          Where & "`%exit(" & Hdr & ")`: unexpected `" & W_Kw & "` after `" & To_String (Tag_N) & "`";
                     end if;
                     Skip_Blanks;
                     if I > Hdr'Last then
                        raise Parse_Error with
                          Where & "`%exit(" & Hdr & ")`: expected `N.attr <op> K` after `where`";
                     end if;
                     declare
                        Filt : constant Element_Access := Parse_Fact_Cond (Hdr (I .. Hdr'Last));
                     begin
                        if Filt.Ctx /= Tag_N then
                           raise Parse_Error with
                             Where & "`%exit(" & Hdr & ")`: filter references `"
                             & To_String (Filt.Ctx) & "` instead of loop tag `"
                             & To_String (Tag_N) & "`";
                        end if;
                        E.Look.Append (Filt);
                     end;
                  end;
               end if;
               Next (P);
               if Cur (P).Kind = T_Code then
                  E.Id := 0;
                  if Reads_Node (To_String (Cur (P).Text)) then
                     Ctx_Code := True;
                  end if;
                  E.Code := Cur (P).Text;
                  Next (P);
               elsif Cur (P).Kind = T_Pct and then To_String (Cur (P).Text) = "action" then
                  Next (P);
                  if Cur (P).Kind /= T_Code then
                     raise Parse_Error with
                       Where & "`%exit(...) %action` takes `{ code }`";
                  end if;
                  E.Id := 0;
                  if Reads_Node (To_String (Cur (P).Text)) then
                     Ctx_Code := True;
                  end if;
                  E.Code := Cur (P).Text;
                  Next (P);
               elsif Cur (P).Kind = T_Pct and then To_String (Cur (P).Text) = "where" then
                  Next (P);
                  if Cur (P).Kind = T_Code then
                     E.Id := 1;
                     if Reads_Node (To_String (Cur (P).Text)) then
                        Ctx_Code := True;
                     end if;
                     E.Code := Cur (P).Text;
                     Next (P);
                  elsif Cur (P).Kind = T_Name then
                     declare
                        Pred : constant Element_Access := Parse_Fact_Cond (To_String (Cur (P).Text));
                     begin
                        if Pred.Ctx /= Tag_N then
                           raise Parse_Error with
                             Where & "`%exit(...) %where (" & To_String (Cur (P).Text)
                             & ")`: predicate references `" & To_String (Pred.Ctx)
                             & "` instead of loop tag `" & To_String (Tag_N) & "`";
                        end if;
                        E.Look.Append (Pred);
                        E.Id := 2;
                        Next (P);
                     end;
                  else
                     raise Parse_Error with
                       Where & "`%exit(...) %where` takes `{ code }` or `(N.attr <op> K)`";
                  end if;
               else
                  raise Parse_Error with
                    Where & "`%exit(...)` takes `{ code }`, `%action { code }`, `%where { code }`, or `%where (N.attr <op> K)`";
               end if;
               Facts_Seen := True;
            end;
         end;
      elsif W = "where" then
         if Cur (P).Kind /= T_Code then
            raise Parse_Error with
              Where & "`%where` takes code that decides: "
              & "`%where { return ok (text, len); }`";
         end if;
         E.Op := B_Where;
         if Reads_Node (To_String (Cur (P).Text)) then
            Ctx_Code := True;
         end if;
         E.Code := Cur (P).Text;
         Next (P);
      else
         if Cur (P).Kind = T_Code then
            E.Op := B_Bind_Code;
            if Reads_Node (To_String (Cur (P).Text)) then
               Ctx_Code := True;
            end if;
            E.Code := Cur (P).Text;
            Next (P);
         elsif Cur (P).Kind = T_Name
           and then P.Toks (P.Pos + 1).Kind = T_Name
         then
            Declared (Cur (P));
            E.Op := B_Bind;
            E.Ctx := Cur (P).Text;
            Next (P);
            E.Path := Cur (P).Text;
            Next (P);
         else
            raise Parse_Error with
              Where & "`%bind` adds a field to a context: "
              & "`%bind types += declarators.name`, or code: `%bind { ... }`";
         end if;
      end if;
      return E;
   end Parse_Context_Op;

   --  Parse a sequence of elements up to any structural token.  The caller
   --  inspects what stopped it.
   function Parse_Pattern (P : in out Parser) return Element_Vectors.Vector is
      V : Element_Vectors.Vector;

      --  True when the token at K ends this sequence (or ends the rule): the
      --  elements after it — if any — belong to something else.
      function Ends_Pattern (K : Positive) return Boolean is
        (P.Toks (K).Kind in
           T_Newline | T_RParen | T_RBrack | T_Bar | T_Slash | T_Comment
           | T_Code | T_Arrow | T_Tree | T_Yield | T_EOF
         or else (P.Toks (K).Kind = T_Pct
                  and then To_String (P.Toks (K).Text)
                           in "scan" | "action" | "emit" | "label"));
      --  True when what follows the block at K, past line ends, closes the alternative: the
      --  next alternative (`|`, `/`), the end of a group or an option.  An `%emit` before one
      --  of these belongs to its alternative; the end of the rule is read by the rule.
      function Emit_Ends_Alternative (K : Positive) return Boolean is
         J : Positive := K;
      begin
         while P.Toks (J).Kind in T_Newline | T_Comment loop
            J := J + 1;
         end loop;
         return P.Toks (J).Kind in T_Bar | T_Slash | T_RParen | T_RBrack;
      end Emit_Ends_Alternative;
   begin
      loop
         --  A block *between* elements is lifted into a rule of its own (Lift
         --  names it `<owner>_<n>`), which is what gives a multi-alternative
         --  rule one block per alternative.  A block that ends the sequence
         --  stays the rule's own action, read by the caller.  `%scan` is
         --  never lifted: it takes the place of a pattern.
         if Cur (P).Kind = T_Pct
           and then To_String (Cur (P).Text) = "action"
           and then P.Toks (P.Pos + 1).Kind = T_Code
           and then not Ends_Pattern (P.Pos + 2)
         then
            Element_Vectors.Append
              (V, new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1,
                               Op => B_Action, Ctx => <>, Path => <>, Id => 0,
                               Look => <>,
                               Code => P.Toks (P.Pos + 1).Text));
            P.Pos := P.Pos + 2;
         elsif Cur (P).Kind = T_Pct
           and then To_String (Cur (P).Text) = "emit"
           and then P.Toks (P.Pos + 1).Kind = T_Code
           and then (not Ends_Pattern (P.Pos + 2) or else Emit_Ends_Alternative (P.Pos + 2))
         then
            Element_Vectors.Append
              (V, new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1,
                               Op => B_Emit, Ctx => <>, Path => <>, Id => 0,
                               Look => <>,
                               Code => P.Toks (P.Pos + 1).Text));
            P.Pos := P.Pos + 2;
         elsif Cur (P).Kind = T_Pct
           and then To_String (Cur (P).Text)
                    in "test" | "nottest" | "bind" | "scope" | "import" | "where" | "exit" | "not" | "and" | "both" | "allof" | "anyof" | "someof" | "pick" | "pickfn"
                       | "as" | "same" | "spaces" | "col" | "num" | "inside"
         then
            if V.Is_Empty and then To_String (Cur (P).Text) = "as" then
               raise Parse_Error with
                 Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                 & ": `as` follows the element whose text it keeps: `x as K`.  "
                 & "It is a word of hbnf's notation, so no rule is named `as`";
            end if;
            declare
               Op : constant Element_Access := Parse_Context_Op (P);

               --  The tags a named scope is written with (`%scope(N)`, `%import N`, `within N`) are kept with `as` earlier in this
               --  alternative; a group, an option or a repetition is a sequence of its own, so an outer tag is not seen in it.
               procedure Check_Scope_Tags is
                  Tags : Unbounded_String;
               begin
                  if Op.Kind /= Block then
                     return;
                  elsif Op.Op = B_Scope then
                     Tags := Op.Path;
                  elsif Op.Op = B_Import then
                     Tags := Op.Ctx;
                  elsif Op.Op in B_Test | B_Not_Test then
                     Tags := Op.Path;
                  end if;
                  declare
                     Text  : constant String := To_String (Tags) & " ";
                     Start : Positive := Text'First;
                  begin
                     for I in Text'Range loop
                        if Text (I) = ' ' then
                           if I > Start then
                              declare
                                 Tag   : constant String := Text (Start .. I - 1);
                                 Found : Boolean := False;
                              begin
                                 for J in reverse V.First_Index .. V.Last_Index loop
                                    exit when V (J).Kind = Alt;
                                    if V (J).Kind = Block and then V (J).Op = B_As and then To_String (V (J).Ctx) = Tag then
                                       Found := True;
                                       exit;
                                    end if;
                                 end loop;
                                 if not Found then
                                    raise Parse_Error with
                                      Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                                      & ": no `as " & Tag & "` stands earlier in this alternative: a scope is named by a tag, "
                                      & "`name as " & Tag & "` before it (a group, an option or a repetition is a sequence of "
                                      & "its own, and does not see the tags outside it)";
                                 end if;
                              end;
                           end if;
                           Start := I + 1;
                        end if;
                     end loop;
                  end;
               end Check_Scope_Tags;
            begin
               Check_Scope_Tags;
               if Op.Kind = Block and then Op.Op = B_Val_Test and then (V.Is_Empty or else V.Last_Element.Kind = Alt) then
                  raise Parse_Error with
                    Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                    & ": `where (v ...)` follows the element whose number it tests: `int where (v <= 65535)`";
               elsif Op.Kind = Block and then Op.Op = B_Col_Test then
                  --  the column is where the element before it starts
                  if V.Is_Empty then
                     raise Parse_Error with
                       Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                       & ": `where (...)` follows the element it tests: `""foo"" where (col = 6)`";
                  end if;
                  Element_Vectors.Insert (V, V.Last_Index, Op);
               elsif Op.Kind = Block and then Op.Op = B_Inside then
                  --  the rule before it is the reader, and `$R` the text it reads
                  if V.Is_Empty or else V.Last_Element.Kind /= Name or else V.Last_Element.Min /= 1
                    or else V.Last_Element.Max /= 1
                  then
                     raise Parse_Error with
                       Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                       & ": `in $R` follows a rule: `g.rule in $R` (write a literal or a group as a rule of its own)";
                  end if;
                  Op.Look.Append (V.Last_Element);
                  Op.Look.Append
                    (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1, Op => B_Same, Ctx => Op.Ctx, Path => <>,
                                  Id => (if File_No_Case then 2 else 0), Look => <>, Code => <>));
                  V.Delete_Last;
                  Element_Vectors.Append (V, Op);
               elsif Op.Kind = Block and then Op.Op = B_Both and then (V.Is_Empty or else V.Last_Element.Kind = Alt) then
                  raise Parse_Error with
                    Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                    & ": `intersect` follows the element it intersects: `x intersect y`";
               elsif Op.Kind = Block and then Op.Op = B_Any_Order then
                  --  `( a b c ) choose 2` (the group before it is the members) or `C(( a b c ), 2)` (the group is held in the
                  --  marker): the members, each taken at most once; `permute 2 with replacement` is `2*( a | b | c )`, a
                  --  repetition of the choice, and `choose 2 with replacement` the members in order, each repeated, with
                  --  the count of all of them checked
                  declare
                     Held : constant Boolean := not Op.Look.Is_Empty;
                     G    : Element_Access;
                     Mask : Unbounded_String;
                     Mem  : Element_Vectors.Vector;
                     Code : constant String := To_String (Op.Code);
                     Kind : constant Character := Code (Code'First);
                  begin
                     if Held then
                        G := Op.Look.First_Element;
                     elsif V.Is_Empty or else V.Last_Element.Kind /= Group or else V.Last_Element.Min /= 1
                       or else V.Last_Element.Max /= 1
                     then
                        raise Parse_Error with
                          Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                          & ": `choose` and `permute` follow a group of rules: `( a b c ) choose 2`";
                     else
                        G := V.Last_Element;
                     end if;
                     for X of G.Items loop
                        if X.Kind not in Name | Literal | Group then
                           raise Parse_Error with
                             Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                             & ": the members of `choose` and `permute` are rules, literals and groups: `( a b c ) choose 2`";
                        end if;
                        for Y of Mem loop
                           if X.Kind = Name and then X.Min = 1 and then X.Max = 1 and then Y.Kind = Name and then Y.Min = 1
                             and then Y.Max = 1 and then Y.Name = X.Name
                           then
                              raise Parse_Error with
                                Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                                & ": `choose` and `permute` name `" & To_String (X.Name) & "` twice; each member is used once";
                           end if;
                        end loop;
                        Mem.Append (X);
                        Append (Mask, '0');
                     end loop;
                     if Mem.Is_Empty then
                        raise Parse_Error with
                          Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                          & ": `choose` and `permute` take at least one member";
                     end if;
                     if not Held then
                        V.Delete_Last;
                     end if;
                     if Kind = 'R' then
                        --  permute with replacement: lo..hi of the members, in any order, each as often as it comes
                        declare
                           Alts : Element_Vectors.Vector;
                           Lo   : constant Natural := Natural'Value (Code (Code'First + 2 .. Ada.Strings.Fixed.Index (Code, ":", Code'First + 2) - 1));
                           Hi   : constant Natural := Natural'Value (Code (Ada.Strings.Fixed.Index (Code, ":", Code'First + 2) + 1 .. Code'Last));
                        begin
                           for X of Mem loop
                              if not Alts.Is_Empty then
                                 Alts.Append (new Element'(Kind => Alt, Min => 1, Max => 1, Guard => 0, Union => False));
                              end if;
                              Alts.Append (X);
                           end loop;
                           V.Append (new Element'(Kind => Group, Min => Lo, Max => Hi, Items => Alts));
                        end;
                     else
                        V.Append (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1, Op => B_Any_Order, Ctx => <>, Path => Mask,
                                               Id => Natural (Mem.Length), Look => <>, Code => Op.Code));
                        for X of Mem loop
                           if Kind = 'S' then
                              --  with replacement, in order: each member is taken as often as it comes, up to the most
                              declare
                                 Hi : constant Natural :=
                                   Natural'Value (Code (Ada.Strings.Fixed.Index (Code, ":", Code'First + 2) + 1 .. Code'Last));
                                 R  : constant Element_Access := new Element'(X.all);
                              begin
                                 R.Min := 0;
                                 R.Max := (if Hi = 0 then 1 else Hi);
                                 V.Append (R);
                              end;
                           else
                              V.Append (X);
                           end if;
                        end loop;
                     end if;
                  end;
               elsif Op.Kind = Group and then not Op.Items.Is_Empty and then Op.Items.First_Element.Kind = Block
                 and then Op.Items.First_Element.Op = B_Any_Order
               then
                  --  `all of ( a b c )`: the marker and the members are elements of this sequence
                  for X of Op.Items loop
                     V.Append (X);
                  end loop;
               elsif Op.Kind = Group and then not Op.Items.Is_Empty and then Op.Items.First_Element.Kind in Literal | Name
                 and then (V.Is_Empty or else V.Last_Element.Kind = Alt) and then Ends_Pattern (P.Pos)
               then
                  --  `kw = in ( "a" "ab" )`: the whole alternative is one of the literals, the longest first, so it is the
                  --  alternation of them and not a group (an enum, as `"ab" | "a"` is)
                  for X of Op.Items loop
                     V.Append (X);
                  end loop;
               elsif Op.Kind = Group and then not V.Is_Empty and then V.Last_Element.Kind /= Alt then
                  --  `x in ( "a" "b" )`: x's text is one of them; that is an intersection (`x intersect ( "a" | "b" )`) with the
                  --  set, which the backend checks the text against
                  declare
                     B : constant Element_Access :=
                       new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1, Op => B_Both, Ctx => <>, Path => <>, Id => 0,
                                    Look => <>, Code => <>);
                  begin
                     B.Look.Append (Op);
                     V.Append (B);
                  end;
               else
                  Element_Vectors.Append (V, Op);
               end if;
            end;
         elsif Cur (P).Kind = T_Code
           and then not Ends_Pattern (P.Pos + 1)
         then
            Element_Vectors.Append
              (V, new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1,
                               Op => B_Action, Ctx => <>, Path => <>, Id => 0,
                               Look => <>,
                               Code => Cur (P).Text));
            Next (P);
         else
            exit when Ends_Pattern (P.Pos);
            if Cur (P).Kind = T_Pct
              and then (for some C of To_String (Cur (P).Text) => C = '.')
            then
               --  `%d13.10` is two elements of this sequence.
               Append_All (V, Parse_Atom (P).Items);
            else
               Element_Vectors.Append (V, Parse_Element (P));
            end if;
         end if;
      end loop;
      return V;
   end Parse_Pattern;

   --  The grammars (scopes) an `include "f" as x` has made, as the author
   --  writes them, for a message.
   function Known_Scopes return String is
      Known : Sorted_Names.Set;
      List  : Unbounded_String;
   begin
      for C in Scope_Defs.Iterate loop
         Known.Include (Dotted (Defs_Maps.Key (C)));
      end loop;
      for S of Known loop
         if List /= Null_Unbounded_String then
            Append (List, ", ");
         end if;
         Append (List, S);
      end loop;
      return To_String (List);
   end Known_Scopes;

   --  `=>` at the end of an alternative whose pattern is B: what happens because the alternative
   --  matched (CONTEXTS.md sections 15 and 30).  The lexer read the text after the arrow, to the end
   --  of the alternative, as one token; its consequences are separated by commas, and each is a
   --  zero-width element after the pattern, done when the alternative has matched and undone with it
   --  when it is given back:
   --    grammar(NAME)   the grammar NAME (`include "f" as NAME`, or a tag bound with `as`) is current;
   --    SET += TAG      the text kept as TAG (`x as TAG`) is added to the context SET;
   --    SET -= TAG      the same text is taken out of it.
   --    tag.attr = tag2 the text kept as tag2 is the attribute `attr` of the name kept as `tag` (a fact);
   --    template [with tag.attr = tag2]   the match is replaced by the template and read again.
   --  The tree rewrite `-> template` is not read here but by Tree_Consequence below.
   procedure Append_Switch (P : in out Parser; B : in out Element_Vectors.Vector; Tree, Yield : Boolean := False) is
      T : constant Token := Cur (P);
      Where : constant String := Integer'Image (T.Line) & ":" & Integer'Image (T.Col) & ": ";

      function Trim_Blanks (S : String) return String is
        (Ada.Strings.Fixed.Trim (S, Ada.Strings.Both));

      --  `grammar(NAME)`: the switch of the grammar (the first slice, section 19)
      procedure Grammar_Switch (Txt : String) is
      begin
      if not Scope_Stack.Is_Empty then
         Fail (Where & "`=> grammar(...)` is written in the grammar that includes the "
               & "others, not yet inside one included `as` a scope (`"
               & Dotted (Scope_Prefix) & "`)");
      end if;
         declare
            Arg : constant String := Txt (Txt'First + 8 .. Txt'Last - 1);
            Tag : Boolean := False;
            Pre : Unbounded_String;
         begin
            if Arg = "^" then
               --  back to the including grammar: a jump, with no stack
               if Known_Scopes = "" then
                  Fail (Where & "`grammar(^)` goes back to the including grammar, and no grammar is included `as` anything "
                        & "here, so there is nothing to come back from");
               end if;
               Switch_Seen := True;
               B.Append
                 (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1,
                               Op => B_Switch, Ctx => Null_Unbounded_String,
                               Path => Null_Unbounded_String,
                               Id => 0, Look => <>, Code => Null_Unbounded_String));
               return;
            end if;
            if Arg = "" or else not (for all Ch of Arg =>
                 Ch in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' | '.')
            then
               Fail (Where & "`grammar(" & Arg & ")` takes a name: a grammar "
                     & "included `as name`, or a tag bound earlier in the alternative "
                     & "by `word as tag`");
            end if;
            for E of B loop
               if E.Kind = Block and then E.Op = B_As and then To_String (E.Ctx) = Arg then
                  Tag := True;
               end if;
            end loop;
            Switch_Seen := True;
            if Tag then
               Tag_Switch := True;
               Pre := To_Unbounded_String (Arg);
            else
               declare
                  Path : Unbounded_String;
               begin
                  for Ch of Arg loop
                     if Ch = '.' then
                        Append (Path, Scope_Sep);
                     else
                        Append (Path, Ch);
                     end if;
                  end loop;
                  declare
                     Cand : constant String :=
                       (if Scope_Stack.Is_Empty then To_String (Path)
                        else To_String (Scope_Stack.Last_Element.Prefix) & Scope_Sep
                             & To_String (Path));
                  begin
                     if not Scope_Defs.Contains (Cand) then
                        Fail (Where & "`grammar(" & Arg & ")`: no grammar is included "
                              & "`as " & Arg & "`, and no earlier `as " & Arg
                              & "` in this alternative names a tag; "
                              & (if Known_Scopes = ""
                                 then "no grammar is included `as` anything here"
                                 else "the grammars included `as` here are: "
                                      & Known_Scopes));
                     end if;
                     Pre := To_Unbounded_String (Cand);
                     Switch_Static.Include (Cand);
                  end;
               end;
            end if;
            B.Append
              (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1,
                            Op => B_Switch, Ctx => Pre,
                            Path => (if Tag then To_Unbounded_String ("tag")
                                     else Null_Unbounded_String),
                            Id => 0, Look => <>, Code => Null_Unbounded_String));
         end;

      end Grammar_Switch;

      --  `SET += TAG` and `SET -= TAG`
      procedure Context_Consequence (Item : String; Op : Block_Op; At_Op : Natural) is
         Set : constant String := Trim_Blanks (Item (Item'First .. At_Op - 1));
         Tag : constant String := Trim_Blanks (Item (At_Op + 2 .. Item'Last));
         Bound : Boolean := False;
      begin
         if Set = "" or else Tag = ""
           or else not (for all Ch of Set => Ch in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-')
           or else not (for all Ch of Tag => Ch in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-')
         then
            Fail (Where & "`" & Item & "`: a consequence on a context is `set += tag` or `set -= tag`, "
                  & "the set a `context` names and the tag one the alternative kept with `as`");
         end if;
         for E of B loop
            if E.Kind = Block and then E.Op = B_As and then To_String (E.Ctx) = Tag then
               Bound := True;
            end if;
         end loop;
         if not Bound then
            Fail (Where & "`" & Item & "`: no `as " & Tag & "` stands earlier in this alternative; "
                  & "write `x as " & Tag & "` after the text that is to go in");
         end if;
         if not (for some C of Context_Words => To_String (C) = Set)
           and then not Ctx_Pending.Contains (Set)
         then
            Ctx_Pending.Insert (Set, Integer'Image (T.Line) & ":" & Integer'Image (T.Col));
         end if;
         B.Append
           (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1, Op => Op,
                         Ctx => To_Unbounded_String (Tag), Path => To_Unbounded_String (Set),
                         Id => 0, Look => <>, Code => Null_Unbounded_String));
      end Context_Consequence;

      --  where Pat first stands in S outside quotes, 0 if it does not
      function Find_Outside (S : String; Pat : String) return Natural is
         Quoted  : Boolean := False;
         Escaped : Boolean := False;     --  the character after a `\` in a string
      begin
         if S'Length < Pat'Length then
            return 0;
         end if;
         for K in S'First .. S'Last - Pat'Length + 1 loop
            if Escaped then
               Escaped := False;
            elsif Quoted and then S (K) = '\' then
               Escaped := True;
            elsif S (K) = '"' then
               Quoted := not Quoted;
            elsif not Quoted and then S (K .. K + Pat'Length - 1) = Pat then
               return K;
            end if;
         end loop;
         return 0;
      end Find_Outside;

      function Name_Char (C : Character) return Boolean is
        (C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-');

      function Tag_Bound (Tag : String) return Boolean is
        (Tag /= "" and then (for some E of B =>
           E.Kind = Block and then E.Op = B_As and then To_String (E.Ctx) = Tag));

      --  the attribute of a fact is a context of its own, keyed by the name
      procedure Add_Context (Name : String) is
      begin
         if not (for some C of Context_Words => To_String (C) = Name) then
            Context_Words.Append (To_Unbounded_String (Name));
         end if;
         Facts_Seen := True;
      end Add_Context;

      --  a consequence as an error shows it: a block is not repeated
      function Shown_Text (Item : String) return String is
         R        : Unbounded_String;
         In_Block : Boolean := False;
      begin
         for C of Item loop
            if C = ASCII.SOH then
               In_Block := True;
               Append (R, """""""...""""""");
            elsif C = ASCII.STX then
               In_Block := False;
            elsif not In_Block then
               Append (R, C);
            end if;
         end loop;
         return To_String (R);
      end Shown_Text;

      --  `tag.attr`: the tag kept in this alternative, and an attribute name
      procedure Check_Fact_Ref (Ref : String; Item : String; Prefix : String := "") is
         D     : constant Natural := Find_Outside (Ref, ".");
         At_It : constant String := (if Prefix = "" then Where else Prefix);
      begin
         if D = 0 or else D = Ref'First or else D = Ref'Last
           or else not (for all Ch of Ref (D + 1 .. Ref'Last) => Name_Char (Ch))
         then
            Fail (At_It & "`=> " & Item & "`: `" & Ref & "` is not `tag.attribute`");
         end if;
         if not Tag_Bound (Ref (Ref'First .. D - 1)) then
            Fail (At_It & "`=> " & Item & "`: no `as " & Ref (Ref'First .. D - 1)
                  & "` stands earlier in this alternative");
         end if;
         Add_Context (Ref (D + 1 .. Ref'Last));
      end Check_Fact_Ref;

      --  The bytes a string written in "..." stands for, with C's escapes
      function Unescape (S : String) return String is
         R : Unbounded_String;
         K : Natural := S'First;
         function Hex (C : Character) return Natural is
           (case C is
              when '0' .. '9' => Character'Pos (C) - Character'Pos ('0'),
              when 'a' .. 'f' => Character'Pos (C) - Character'Pos ('a') + 10,
              when others     => Character'Pos (C) - Character'Pos ('A') + 10);
      begin
         while K <= S'Last loop
            if S (K) /= '\' or else K = S'Last then
               Append (R, S (K));
               K := K + 1;
            else
               K := K + 1;
               case S (K) is
                  when '0' .. '7' =>
                     declare
                        V : Natural := 0;
                        E : constant Natural := Natural'Min (S'Last, K + 2);
                     begin
                        while K <= E and then S (K) in '0' .. '7' loop
                           V := V * 8 + Hex (S (K));
                           K := K + 1;
                        end loop;
                        Append (R, Character'Val (V mod 256));
                     end;
                  when 'x' =>
                     declare
                        V : Natural := 0;
                     begin
                        K := K + 1;
                        while K <= S'Last and then S (K) in '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' loop
                           V := (V * 16 + Hex (S (K))) mod 256;
                           K := K + 1;
                        end loop;
                        Append (R, Character'Val (V));
                     end;
                  when others =>
                     Append (R, (case S (K) is
                                   when 'n' => ASCII.LF,  when 't' => ASCII.HT,  when 'r' => ASCII.CR,
                                   when 'a' => ASCII.BEL, when 'b' => ASCII.BS,  when 'f' => ASCII.FF,
                                   when 'v' => ASCII.VT,  when others => S (K)));
                     K := K + 1;
               end case;
            end if;
         end loop;
         return To_String (R);
      end Unescape;

      --  A template (CONTEXTS.md section 30): strings, tags the alternative kept, `tag.attribute` facts
      --  and `function(tag)` calls of the grammar's own code, side by side, taken apart.
      function Parse_Template (T : String; Item : String; Prefix : String) return Part_Vectors.Vector is
         Parts : Part_Vectors.Vector;
         K     : Natural := T'First;
         procedure Add (Kind : Part_Kind; Text : String; Arg : String := "") is
         begin
            Parts.Append (Template_Part'(Kind => Kind, Text => To_Unbounded_String (Text), Arg => To_Unbounded_String (Arg),
                                         others => <>));
         end Add;
      begin
         while K <= T'Last loop
            if T (K) in ' ' | ASCII.HT then
               K := K + 1;
            elsif T (K) = ASCII.SOH then
               declare
                  E : Natural := K + 1;
               begin
                  while E <= T'Last and then T (E) /= ASCII.STX loop
                     E := E + 1;
                  end loop;
                  if E > T'Last or else E = K + 1 or else not (for all C of T (K + 1 .. E - 1) => C in '0' .. '9') then
                     Fail (Prefix & "`=> " & Item & "`: a control character in the template");
                  end if;
                  for Raw of Blocks (Positive'Value (T (K + 1 .. E - 1))) loop
                     if Raw.Kind = Part_Lit then
                        Parts.Append (Raw);
                     else
                        declare
                           Inner : constant String := Trim_Blanks (To_String (Raw.Text));
                           Shown : constant String := "%{" & Inner & "}";
                           At_It : constant String := Integer'Image (Raw.Line) & ": ";
                           One   : constant Part_Vectors.Vector := Parse_Template (Inner, Shown, At_It);
                        begin
                           if Natural (One.Length) /= 1 or else One.First_Element.Kind = Part_Lit then
                              Fail (At_It & "`" & Shown & "`: a splice is a tag, `tag.attribute` or `function(tag)`");
                           end if;
                           Parts.Append (Template_Part'(Kind => One.First_Element.Kind, Text => One.First_Element.Text,
                                                        Arg => One.First_Element.Arg, Indent => Raw.Indent,
                                                        Standalone => Raw.Standalone, Newline => Raw.Newline,
                                                        Line => Raw.Line));
                        end;
                     end if;
                  end loop;
                  K := E + 1;
               end;
            elsif T (K) = '"' then
               K := K + 1;
               declare
                  S : constant Natural := K;
               begin
                  while K <= T'Last and then T (K) /= '"' loop
                     if T (K) = '\' then
                        K := K + 1;
                     end if;
                     K := K + 1;
                  end loop;
                  if K > T'Last then
                     Fail (Prefix & "`=> " & Item & "`: a string in the template is not closed");
                  end if;
                  Add (Part_Lit, Unescape (T (S .. K - 1)));
                  K := K + 1;
               end;
            else
               declare
                  S : constant Natural := K;
               begin
                  while K <= T'Last and then (Name_Char (T (K)) or else T (K) = '.') loop
                     K := K + 1;
                  end loop;
                  if K = S then
                     Fail (Prefix & "`=> " & Item & "`: a template is strings, tags kept with `as`, "
                           & "`tag.attribute` facts and `function(tag)` calls, side by side");
                  end if;
                  if K <= T'Last and then T (K) = '(' then
                     declare
                        E : Natural := K + 1;
                     begin
                        while E <= T'Last and then T (E) /= ')' loop
                           E := E + 1;
                        end loop;
                        if E > T'Last then
                           Fail (Prefix & "`=> " & Item & "`: `" & T (S .. K - 1) & "(` is not closed");
                        end if;
                        --  one tag, or several, with commas: `copy_text(N, R)`
                        declare
                           A    : constant String := T (K + 1 .. E - 1);
                           B    : Natural := A'First;
                           Args : Unbounded_String;
                        begin
                           for Q in A'First .. A'Last + 1 loop
                              if Q > A'Last or else A (Q) = ',' then
                                 if Q > B and then Length (Args) > 0 then
                                    Append (Args, ",");
                                 end if;
                                 Append (Args, Trim_Blanks (A (B .. Q - 1)));
                                 if Trim_Blanks (A (B .. Q - 1)) = "" then
                                    Fail (Prefix & "`=> " & Item & "`: `" & T (S .. K - 1)
                                          & "(...)` takes tags kept earlier in this alternative with `as`");
                                 end if;
                                 B := Q + 1;
                              end if;
                           end loop;
                           Add (Part_Call, T (S .. K - 1), To_String (Args));
                        end;
                        K := E + 1;
                     end;
                  else
                     declare
                        W : constant String := T (S .. K - 1);
                        D : constant Natural := Find_Outside (W, ".");
                     begin
                        if D > 0 then
                           if D = W'First or else D = W'Last
                             or else not (for all Ch of W (D + 1 .. W'Last) => Name_Char (Ch))
                           then
                              Fail (Prefix & "`=> " & Item & "`: `" & W & "` is not `tag.attribute`");
                           end if;
                           Add (Part_Fact, W (W'First .. D - 1), W (D + 1 .. W'Last));
                        else
                           Add (Part_Tag, W);
                        end if;
                     end;
                  end if;
               end;
            end if;
         end loop;
         return Parts;
      end Parse_Template;

      --  every tag a template names is one the alternative kept
      procedure Check_Parts (Parts : Part_Vectors.Vector; Item : String) is
      begin
         for Part of Parts loop
            declare
               At_It : constant String := (if Part.Line = 0 then Where else Integer'Image (Part.Line) & ": ");
            begin
            case Part.Kind is
               when Part_Lit | Part_Param =>
                  null;
               when Part_Tag =>
                  if not Tag_Bound (To_String (Part.Text)) then
                     Fail (At_It & "`=> " & Item & "`: no `as " & To_String (Part.Text)
                           & "` stands earlier in this alternative");
                  end if;
               when Part_Fact =>
                  Check_Fact_Ref (To_String (Part.Text) & "." & To_String (Part.Arg), Item, At_It);
               when Part_Call =>
                  declare
                     A : constant String := To_String (Part.Arg);
                     B : Natural := A'First;
                  begin
                     for Q in A'First .. A'Last + 1 loop
                        if Q > A'Last or else A (Q) = ',' then
                           if not Tag_Bound (A (B .. Q - 1)) then
                              Fail (At_It & "`=> " & Item & "`: `" & To_String (Part.Text)
                                    & "(...)` takes tags kept earlier in this alternative with `as`");
                           end if;
                           B := Q + 1;
                        end if;
                     end loop;
                  end;
            end case;
            end;
         end loop;
      end Check_Parts;

      function Checked_Template (T : String; Item : String) return Part_Vectors.Vector is
         Parts : constant Part_Vectors.Vector := Parse_Template (T, Shown_Text (Item), Where);
      begin
         Check_Parts (Parts, Shown_Text (Item));
         return Parts;
      end Checked_Template;

      --  A template for the backends that read it as one line (Rust, Zig, Ada): its blocks written as strings and tags.
      --  What that cannot say (a standalone splice) is refused for them (HBNF_Compilable.Check_Consequences).
      function One_Line_Form (T : String; Parts : Part_Vectors.Vector) return String is
         R : Unbounded_String;
      begin
         if (for all C of T => C /= ASCII.SOH) then
            return T;
         end if;
         for Part of Parts loop
            case Part.Kind is
               when Part_Lit =>
                  Append (R, '"');
                  for C of To_String (Part.Text) loop
                     case C is
                        when '\' => Append (R, "\\");
                        when '"' => Append (R, "\""");
                        when ASCII.LF => Append (R, "\n");
                        when ASCII.HT => Append (R, "\t");
                        when ASCII.CR => Append (R, "\r");
                        when others => Append (R, C);
                     end case;
                  end loop;
                  Append (R, '"');
               when Part_Tag | Part_Param =>
                  Append (R, Part.Text);
               when Part_Fact =>
                  Append (R, To_String (Part.Text) & "." & To_String (Part.Arg));
               when Part_Call =>
                  Append (R, To_String (Part.Text) & "(" & To_String (Part.Arg) & ")");
            end case;
            Append (R, ' ');
         end loop;
         return Trim_Blanks (To_String (R));
      end One_Line_Form;

      --  `tag.attr += K` / `-= K`: add a numeric delta to the `attr` counter of the name kept as tag
      procedure Fact_Inc_Consequence (Item : String; Sign : Integer; At_Op : Natural) is
         L   : constant String := Trim_Blanks (Item (Item'First .. At_Op - 1));
         R   : constant String := Trim_Blanks (Item (At_Op + 2 .. Item'Last));
         Neg : Boolean := Sign < 0;
         Idx : Natural := R'First;
      begin
         Check_Fact_Ref (L, Item);
         if R'Length > 0 and then R (Idx) in '+' | '-' then
            if R (Idx) = '-' then
               Neg := not Neg;
            end if;
            Idx := Idx + 1;
         end if;
         if Idx > R'Last or else not (for all Ch of R (Idx .. R'Last) => Ch in '0' .. '9') then
            Fail (Where & "`=> " & Item & "`: counter delta must be an integer constant");
         end if;
         declare
            D     : constant Natural := Find_Outside (L, ".");
            Digits_Str : constant String := R (Idx .. R'Last);
            Zero  : constant Boolean := (for all Ch of Digits_Str => Ch = '0');
            Delta_Str : constant String :=
              (if Zero then "0"
               elsif Neg then "-" & Digits_Str
               else Digits_Str);
         begin
            B.Append
              (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1, Op => B_Fact_Inc,
                            Ctx => To_Unbounded_String (L (L'First .. D - 1)),
                            Path => To_Unbounded_String (L (D + 1 .. L'Last)),
                            Id => 0, Look => <>,
                            Code => To_Unbounded_String (Delta_Str)));
         end;
      end Fact_Inc_Consequence;

      --  `tag.attr = tag2`: the text kept as tag2 is a fact about the name kept as tag
      procedure Fact_Consequence (Item : String; Eq : Natural) is
         L : constant String := Trim_Blanks (Item (Item'First .. Eq - 1));
         R : constant String := Trim_Blanks (Item (Eq + 1 .. Item'Last));
      begin
         Check_Fact_Ref (L, Item);
         if not Tag_Bound (R) then
            Fail (Where & "`=> " & Item & "`: no `as " & R & "` stands earlier in this alternative");
         end if;
         declare
            D : constant Natural := Find_Outside (L, ".");
         begin
            B.Append
              (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1, Op => B_Fact,
                            Ctx => To_Unbounded_String (L (L'First .. D - 1)),
                            Path => To_Unbounded_String (L (D + 1 .. L'Last)),
                            Id => 0, Look => <>, Code => To_Unbounded_String (R)));
         end;
      end Fact_Consequence;

      --  `template [with tag.attr = tag2]`: the match is replaced by the template and read again; with a
      --  `with`, the names in `tag.attr` (comma-separated) are replaced in it by the arguments in `tag2`
      procedure Reread_Consequence (Full : String) is
         --  `hiding tag`: the text the template makes is a place where the name kept as tag is not read again by a test
         --  `x not in hidden` (the macro that is being expanded is not expanded in its own expansion)
         H : constant Natural := Find_Outside (Full, " hiding ");
         Item : constant String := (if H = 0 then Full else Trim_Blanks (Full (Full'First .. H - 1)));
         Hide : constant String := (if H = 0 then "" else Trim_Blanks (Full (H + 8 .. Full'Last)));
         W : constant Natural := Find_Outside (Item, " with ");
         Template : constant String :=
           Trim_Blanks (if W = 0 then Item else Item (Item'First .. W - 1));
         With_Part : constant String :=
           (if W = 0 then "" else Trim_Blanks (Item (W + 6 .. Item'Last)));
         Parts : Part_Vectors.Vector;
      begin
         if Hide /= "" and then not Tag_Bound (Hide) then
            Fail (Where & "`=> " & Full & "`: no `as " & Hide & "` stands earlier in this alternative");
         end if;
         Parts := Checked_Template (Template, Item);
         if With_Part /= "" then
            declare
               E : constant Natural := Find_Outside (With_Part, "=");
            begin
               if E = 0 then
                  Fail (Where & "`=> " & Item & "`: `with` takes `tag.attribute = tag`");
               end if;
               Check_Fact_Ref (Trim_Blanks (With_Part (With_Part'First .. E - 1)), Item);
               if not Tag_Bound (Trim_Blanks (With_Part (E + 1 .. With_Part'Last))) then
                  Fail (Where & "`=> " & Item & "`: no `as "
                        & Trim_Blanks (With_Part (E + 1 .. With_Part'Last))
                        & "` stands earlier in this alternative");
               end if;
            end;
         end if;
         Reread_Seen := True;
         if To_String (T.Text) = ">" then
            Rewind_Seen := True;
         else
            Continue_Seen := True;
         end if;
         B.Append
           (new Element'(Kind => Block, Parts => Parts, Min => 1, Max => 1, Op => B_Reread,
                         Ctx => To_Unbounded_String (Hide), Path => To_Unbounded_String (With_Part),
                         Id => (if To_String (T.Text) = ">" then 1 else 0), Look => <>,
                         Code => To_Unbounded_String (One_Line_Form (Template, Parts))));
      end Reread_Consequence;

      --  `->> template`: the tree of the rule is as if the template, parsed by the rule itself, had matched.
      --  `-> template` (Yield): the rule yields the text of the template, and nothing reads it.
      procedure Tree_Consequence (Item : String) is
         Arrow : constant String := (if Yield then "->" else "->>");
         Parts : Part_Vectors.Vector;
      begin
         if Group_Depth > 0 then
            Fail (Where & "`" & Arrow & " " & Item & "`: `" & Arrow & "` stands at the end of a rule's own alternative, "
                  & "not inside a group or an option");
         end if;
         Parts := Parse_Template (Item, Shown_Text (Item), Where);
         if Yield then
            for Part of Parts loop
               if Part.Kind = Part_Tag and then not Tag_Bound (To_String (Part.Text))
                 and then Index (P.Params, " " & To_String (Part.Text) & " ") > 0
               then
                  Part.Kind := Part_Param;
               end if;
            end loop;
         end if;
         Check_Parts (Parts, Shown_Text (Item));
         Reread_Seen := True;     --  the buffer of a template is the runtime of a rewrite (templates/c_reread.tmpl)
         if Yield then
            Yield_Seen := True;
         else
            Tree_Seen := True;
         end if;
         B.Append
           (new Element'(Kind => Block, Parts => Parts, Min => 1, Max => 1, Op => (if Yield then B_Yield else B_Tree),
                         Ctx => Null_Unbounded_String, Path => Null_Unbounded_String,
                         Id => 0, Look => <>, Code => To_Unbounded_String (One_Line_Form (Item, Parts))));
      end Tree_Consequence;

      procedure One (Item : String) is
      begin
         if Item'Length >= 10 and then Item (Item'First .. Item'First + 7) = "grammar("
           and then Item (Item'Last) = ')'
         then
            Grammar_Switch (Item);
            return;
         end if;
         if Find_Outside (Item, " with ") = 0 then
            declare
               Plus  : constant Natural := Find_Outside (Item, "+=");
               Minus : constant Natural := Find_Outside (Item, "-=");
               Eq    : constant Natural := Find_Outside (Item, "=");
            begin
               if Plus > 0 then
                  if Find_Outside (Trim_Blanks (Item (Item'First .. Plus - 1)), ".") > 0 then
                     Fact_Inc_Consequence (Item, +1, Plus);
                  else
                     Context_Consequence (Item, B_Add, Plus);
                  end if;
                  return;
               elsif Minus > 0 then
                  if Find_Outside (Trim_Blanks (Item (Item'First .. Minus - 1)), ".") > 0 then
                     Fact_Inc_Consequence (Item, -1, Minus);
                  else
                     Context_Consequence (Item, B_Remove, Minus);
                  end if;
                  return;
               elsif Eq > 0 then
                  Fact_Consequence (Item, Eq);
                  return;
               end if;
            end;
         end if;
         Reread_Consequence (Item);
      end One;
   begin
      Next (P);
      if Cur (P).Kind /= T_Raw and then Tree then
         Fail (Where & (if Yield then "`->` takes a template, the text the rule yields, as `a = b -> c`"
                        else "`->>` takes a template: the tree is as if it had matched, as `a = b ->> c`"));
      elsif Cur (P).Kind /= T_Raw then
         Fail (Where & "`=>` takes the consequences of a match: `grammar(name)`, `set += tag`, "
               & "`set -= tag`, separated by commas");
      end if;
      declare
         Raw   : constant String := To_String (Cur (P).Text);
         Start : Natural := Raw'First;
         Depth : Natural := 0;
         Quoted : Boolean := False;
         Escaped : Boolean := False;
      begin
         Next (P);
         if Tree then
            Tree_Consequence (Trim_Blanks (Raw));
            return;
         end if;
         for K in Raw'Range loop
            declare
               C : constant Character := Raw (K);
            begin
               if Escaped then
                  Escaped := False;
               elsif Quoted and then C = '\' then
                  Escaped := True;
               elsif Quoted then
                  Quoted := C /= '"';
               elsif C = '"' then
                  Quoted := True;
               elsif C = '(' then
                  Depth := Depth + 1;
               elsif C = ')' and then Depth > 0 then
                  Depth := Depth - 1;
               elsif C = ',' and then Depth = 0 then
                  One (Trim_Blanks (Raw (Start .. K - 1)));
                  Start := K + 1;
               end if;
            end;
         end loop;
         One (Trim_Blanks (Raw (Start .. Raw'Last)));
      end;
   end Append_Switch;

   --  An alternation: concatenation *( "|" concatenation ), flattened
   --  with Alt separator elements, used for a group/bracket's inside and a
   --  rule's whole RHS; the caller checks the terminating token.
   function Parse_Alternation (P : in out Parser)
     return Element_Vectors.Vector is
      V : Element_Vectors.Vector;

      --  One alternative, and its `%label name` if it has one.
      function Branch return Element_Vectors.Vector is
         B : Element_Vectors.Vector := Parse_Pattern (P);
      begin
         if Cur (P).Kind = T_Arrow then
            Append_Switch (P, B);
         elsif Cur (P).Kind = T_Tree then
            Append_Switch (P, B, Tree => True);
         elsif Cur (P).Kind = T_Yield then
            Append_Switch (P, B, Tree => True, Yield => True);
         end if;
         if Cur (P).Kind = T_Pct and then To_String (Cur (P).Text) = "label"
         then
            declare
               T : constant Token := Cur (P);
            begin
               Next (P);
               if Cur (P).Kind /= T_Name then
                  raise Parse_Error with
                    Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                    & ": `%label` takes a name for the alternative: "
                    & "`... %label assign`";
               end if;
               if B.Is_Empty then
                  raise Parse_Error with
                    Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                    & ": `%label " & To_String (Cur (P).Text)
                    & "` labels an alternative, and this one is empty";
               end if;
               Set_Label (B.First_Element, To_String (Cur (P).Text));
               Next (P);
            end;
         end if;
         return B;
      end Branch;
   begin
      Append_All (V, Branch);
      loop
         --  A newline before `|` is a continuation, not the end of the rule:
         --  allow a multi-line alternation (`x = a` newline `/ b`).  Peek
         --  past the newline run and commit only if the next token is `|`.
         declare
            Pos : Positive := P.Pos;
         begin
            while P.Toks (Pos).Kind in T_Newline | T_Comment loop
               Pos := Pos + 1;
            end loop;
            exit when P.Toks (Pos).Kind not in T_Bar | T_Slash;
            P.Pos := Pos;
         end;
         declare
            T : constant Token := Cur (P);
            A : constant Element_Access :=
              new Element'(Kind => Alt, Min => 1, Max => 1,
                           Guard => 0, Union => T.Kind = T_Slash);
         begin
            if A.Union then
               Union_Sites.Append (Here (T.Line, T.Col, "/", A));
            else
               Pipe_Sites.Append (Here (T.Line, T.Col, "|", A));
            end if;
            Next (P);
            Element_Vectors.Append (V, A);
         end;
         Append_All (V, Branch);
      end loop;
      return V;
   end Parse_Alternation;

   --  The text of a file, for `%grammar`.
   function Read_Text (Path : String) return String is
      F   : Ada.Text_IO.File_Type;
      Buf : Unbounded_String;
   begin
      Ada.Text_IO.Open (F, Ada.Text_IO.In_File, Path);
      while not Ada.Text_IO.End_Of_File (F) loop
         Append (Buf, Ada.Text_IO.Get_Line (F));
         Append (Buf, ASCII.LF);
      end loop;
      Ada.Text_IO.Close (F);
      return To_String (Buf);
   end Read_Text;

   --  Where `%grammar "path"` finds its file: `~/x` in the home directory, an
   --  absolute path as it is, anything else beside the file that names it.
   function Grammar_Path (Given : String) return String is
      Cur : constant String := To_String (Current_File);
      Dir : Unbounded_String;
   begin
      if Given'Length >= 2 and then Given (Given'First .. Given'First + 1) = "~/"
      then
         return Ada.Environment_Variables.Value ("HOME", "")
           & Given (Given'First + 1 .. Given'Last);
      elsif Given'Length > 0 and then Given (Given'First) = '/' then
         return Given;
      end if;
      for K in reverse Cur'Range loop
         if Cur (K) = '/' then
            Dir := To_Unbounded_String (Cur (Cur'First .. K));
            exit;
         end if;
      end loop;
      return To_String (Dir) & Given;
   end Grammar_Path;

   --  What follows a rule's `=`: a pattern, or `%grammar "file"`, a pattern
   --  kept in a file of its own (a section of a literate grammar): the file
   --  holds the rule's body, as the rest of this line would.
   function Parse_Body (P : in out Parser) return Element_Vectors.Vector is
   begin
      --  `A - B`, the whole of a rule: A except what B matches (ISO 14977).
      if Cur (P).Kind = T_Name
        and then P.Toks (P.Pos + 1).Kind = T_Dash
        and then P.Toks (P.Pos + 2).Kind in T_Name | T_String
        and then P.Toks (P.Pos + 3).Kind in T_Newline | T_EOF | T_Comment
      then
         declare
            V : Element_Vectors.Vector;
         begin
            Pending_Except_A := Cur (P).Text;
            Pending_Except_B := P.Toks (P.Pos + 2).Text;
            Pending_Except_Is_Lit := P.Toks (P.Pos + 2).Kind = T_String;
            Pending_Except_Lit := (if Pending_Except_Is_Lit then P.Toks (P.Pos + 2).Text else Null_Unbounded_String);
            V.Append
              (new Element'(Kind => Name, Min => 1, Max => 1,
                            Name => Cur (P).Text, Fold => File_Fold_Names, Args => Null_Unbounded_String));
            Next (P);
            Next (P);
            Next (P);
            return V;
         end;
      end if;
      if Cur (P).Kind = T_Pct and then To_String (Cur (P).Text) = "grammar" then
         if P.Toks (P.Pos + 1).Kind /= T_String then
            raise Parse_Error with
              Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
              & ": %grammar takes the file the rule's body is in: "
              & "name = %grammar ""file.hbnf""";
         end if;
         declare
            Given : constant String := To_String (P.Toks (P.Pos + 1).Text);
            Path  : constant String := Grammar_Path (Given);
            Line  : constant Positive := Cur (P).Line;
         begin
            Next (P);
            Next (P);
            declare
               Sub : Parser := (Toks => Lex (Read_Text (Path)), Pos => 1,
                               Hbnf => P.Hbnf, Abnf => P.Abnf, others => <>);
               V   : constant Element_Vectors.Vector := Parse_Alternation (Sub);
            begin
               while Cur (Sub).Kind in T_Newline | T_Comment loop
                  Next (Sub);
               end loop;
               if Cur (Sub).Kind /= T_EOF then
                  raise Parse_Error with
                    Integer'Image (Line) & ": " & Path & ":"
                    & Integer'Image (Cur (Sub).Line) & ": the file is a "
                    & "rule's body (what follows `=`), and this is not part "
                    & "of one; a file of whole rules is `include`d";
               end if;
               return V;
            end;
         exception
            when Ada.Text_IO.Name_Error | Ada.Text_IO.Use_Error =>
               raise Parse_Error with
                 Integer'Image (Line) & ": %grammar """ & Given
                 & """: no such file (looked for " & Path & ")";
         end;
      end if;
      return Parse_Alternation (P);
   end Parse_Body;

   function Same_Element (A, B : Element_Access) return Boolean;

   function Same_Elements (A, B : Element_Vectors.Vector) return Boolean is
     (Natural (A.Length) = Natural (B.Length)
      and then (for all I in 1 .. Natural (A.Length) =>
                  Same_Element (A (I), B (I))));

   function Same_Element (A, B : Element_Access) return Boolean is
     (A.Kind = B.Kind and then A.Min = B.Min and then A.Max = B.Max
      and then (case A.Kind is
                  when Literal => A.Lit = B.Lit and then A.No_Case = B.No_Case,
                  when Name    => A.Name = B.Name and then A.Args = B.Args,
                  when Group   => Same_Elements (A.Items, B.Items),
                  when Char_Range   => A.Lo = B.Lo and then A.Hi = B.Hi,
                  --  a lookahead, `$K` and the other context operations carry no code: what makes
                  --  one the same as another is the operation, the name it works on and what it holds
                  when Block   => A.Op = B.Op and then A.Code = B.Code and then A.Ctx = B.Ctx
                                  and then A.Path = B.Path and then A.Id = B.Id
                                  and then Same_Elements (A.Look, B.Look),
                  when Alt     => True,
                  when Negation => Same_Elements (A.Operand, B.Operand),
                  when Bit_Field => False));

   --  Direct left recursion, `a = a t1 | a t2 | b1 | b2`, becomes the list
   --  `1*( b1 | b2 | t1 | t2 )` with Bases = 2: the first entry is read
   --  from the bases, each later one from the tails.  That is b (t)*, what
   --  the recursion derives, read in a loop instead of by recursion, and
   --  each entry is one step of the recursion, so an operator rule
   --  (`sum = sum "-" n | n`) leaves its entries in left-to-right order
   --  for the caller to fold.  Ordered choice holds among the bases and
   --  among the tails.
   --
   --  Two shapes come out as a plain list, Bases = 0: an empty base
   --  (`config = config entry |`, parse.y's `grammar : /* empty */ |
   --  grammar entry`) gives `*( entry )`, and bases the same as the tails
   --  (`string = string word | word`) give `1*( word )`.
   --
   --  Pattern is left as it is when no branch begins with the rule itself.
   --  Left recursion through another rule, or behind something that can
   --  match nothing, is not rewritten; HBNF_Compilable refuses it.
   procedure Rewrite_Left_Recursion
     (Name    : Unbounded_String;
      Line    : Positive;
      Pattern : in out Element_Vectors.Vector;
      Bases   : out Natural)
   is
      Len        : constant Natural := Natural (Pattern.Length);
      Base_V     : Element_Vectors.Vector;
      Tail_V     : Element_Vectors.Vector;
      N_Base     : Natural := 0;
      N_Tail     : Natural := 0;
      Empty_Base : Boolean := False;
      St         : Positive := 1;

      function Here return String is
        (Integer'Image (Line) & ": " & To_String (Name) & ": ");

      procedure Add (V : in out Element_Vectors.Vector; N : in out Natural;
                     First, Last : Natural) is
      begin
         if N > 0 then
            V.Append (new Element'(Kind => Alt, Min => 1, Max => 1,
                                   Guard => 0, Union => False));
         end if;
         for I in First .. Last loop
            V.Append (Pattern (I));
         end loop;
         N := N + 1;
      end Add;
   begin
      Bases := 0;
      for K in 1 .. Len + 1 loop
         if K > Len or else Pattern (K).Kind = Alt then
            if St > K - 1 then
               Empty_Base := True;
            elsif Pattern (St).Kind = HBNF_Grammar.Name
              and then (Pattern (St).Name = Name
                        or else (Pattern (St).Fold
                                 and then Ada.Characters.Handling.To_Lower
                                            (To_String (Pattern (St).Name))
                                          = Ada.Characters.Handling.To_Lower
                                              (To_String (Name))))
              and then Pattern (St).Min = 1 and then Pattern (St).Max = 1
            then
               if St = K - 1 then
                  raise Parse_Error with
                    Here & "the alternative `" & To_String (Name)
                    & "` is the rule itself, and adds nothing";
               end if;
               --  The alternative keeps its label when its first word goes.
               if Label_Of (Pattern (St)) /= ""
                 and then Label_Of (Pattern (St + 1)) = ""
               then
                  Set_Label (Pattern (St + 1), Label_Of (Pattern (St)));
               end if;
               Add (Tail_V, N_Tail, St + 1, K - 1);
            else
               Add (Base_V, N_Base, St, K - 1);
            end if;
            St := K + 1;
         end if;
      end loop;
      if N_Tail = 0 then
         return;
      end if;
      if N_Base = 0 and then not Empty_Base then
         raise Parse_Error with
           Here & "every alternative begins with `" & To_String (Name)
           & "`, so it can never start; add one that does not (`"
           & To_String (Name) & " = " & To_String (Name) & " x | x`)";
      end if;
      if Empty_Base and then N_Base > 0 then
         raise Parse_Error with
           Here & "an empty alternative beside the other bases; drop it "
           & "and write `[ " & To_String (Name) & " ]` where the rule is "
           & "used";
      end if;
      declare
         Items : Element_Vectors.Vector;
      begin
         if Empty_Base or else Same_Elements (Base_V, Tail_V) then
            Items := Tail_V;
         else
            Items := Base_V;
            Items.Append (new Element'(Kind => Alt, Min => 1, Max => 1,
                                       Guard => 0, Union => False));
            for E of Tail_V loop
               Items.Append (E);
            end loop;
            Bases := N_Base;
         end if;
         Pattern.Clear;
         Pattern.Append
           (new Element'(Kind => Group, Min => (if Empty_Base then 0 else 1),
                         Max => -1, Items => Items));
      end;
   end Rewrite_Left_Recursion;

   function Left_Part (R : Rule; Tails : Boolean)
     return Element_Vectors.Vector is
      V  : Element_Vectors.Vector;
      Br : Positive := 1;
   begin
      for E of R.Pattern (1).Items loop
         if E.Kind = Alt then
            Br := Br + 1;
         end if;
         --  The Alt between the last base and the first tail is in neither.
         if not (E.Kind = Alt and then Br = R.Left_Bases + 1)
           and then (Br > R.Left_Bases) = Tails
         then
            V.Append (E);
         end if;
      end loop;
      return V;
   end Left_Part;

   function Base_Branches (R : Rule) return Element_Vectors.Vector is
     (Left_Part (R, Tails => False));

   function Tail_Branches (R : Rule) return Element_Vectors.Vector is
     (Left_Part (R, Tails => True));

   function Has_No_Case (Rules : Rule_Vectors.Vector) return Boolean is
      function In_Seq (V : Element_Vectors.Vector) return Boolean is
        (for some E of V =>
           (E.Kind = Literal and then E.No_Case)
           or else (E.Kind = Block and then E.Op = B_Same and then E.Id = 2)
           or else (E.Kind = Group and then In_Seq (E.Items)));
   begin
      return (for some R of Rules => In_Seq (R.Pattern));
   end Has_No_Case;

   --  The words of a `keywords { ... }` block, added to Keyword_Words.  A
   --  keyword is what the lexer can intern: letter- or underscore-led, then
   --  letters, digits, `_`, `-` and `.`.
   --  Own: the words this file has listed, for the listed-twice check;
   --  lists from several files merge.
   procedure Add_Keywords (Block : String; Line : Positive;
                           Own : in out Word_Vectors.Vector)
   is
      I : Natural := Block'First;

      procedure Add (W : String) is
         function Word_Char (C : Character) return Boolean is
           (C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' | '.');
      begin
         if not (W (W'First) in 'a' .. 'z' | 'A' .. 'Z' | '_')
           or else (for some C of W => not Word_Char (C))
         then
            raise Parse_Error with
              Integer'Image (Line) & ": keywords: `" & W
              & "` is not a word (a letter or `_`, then letters, digits, "
              & "`_`, `-`, `.`)";
         end if;
         if Own.Contains (To_Unbounded_String (W)) then
            raise Parse_Error with
              Integer'Image (Line) & ": keywords: `" & W & "` listed twice";
         end if;
         Own.Append (To_Unbounded_String (W));
         if not Keyword_Words.Contains (To_Unbounded_String (W)) then
            Keyword_Words.Append (To_Unbounded_String (W));
         end if;
      end Add;
   begin
      while I <= Block'Last loop
         if Block (I) = ';' then
            while I <= Block'Last and then Block (I) /= ASCII.LF loop
               I := I + 1;
            end loop;
         elsif Block (I) in ' ' | ASCII.HT | ASCII.LF | ASCII.CR then
            I := I + 1;
         else
            declare
               J : Natural := I;
            begin
               while J <= Block'Last
                 and then Block (J) not in ' ' | ASCII.HT | ASCII.LF
                                         | ASCII.CR | ';'
               loop
                  J := J + 1;
               end loop;
               Add (Block (I .. J - 1));
               I := J;
            end;
         end if;
      end loop;
   end Add_Keywords;

   --  True when the token K after the current one ends a line: a header
   --  word followed by `=` (or a name and `=`) starts a rule, not a
   --  directive, so a grammar can still name a rule `macros`.
   function Ends_Directive (P : Parser; K : Positive) return Boolean is
     (P.Pos + K > Natural (P.Toks.Length)
      or else P.Toks (P.Pos + K).Kind in T_Newline | T_Comment | T_EOF);

   --  The join with a captured text, `"END-" + $K` (ABNF.md).  When K is kept
   --  from ONE fixed literal that stands in the same sequence before the join
   --  (`"ADD" as K ... [ "END-" + $K ]`: the join may be in a group, an option
   --  or a repetition of that sequence), the join is that literal,
   --  `"END-ADD"`, and the reader makes it here: a backend sees an ordinary
   --  literal, and the capture, unused by then, is dropped.  Any other join is
   --  kept as it is, a `$K` with a prefix, and the backends compare at run time;
   --  that has to stand in the sequence that keeps K, since a group, an option
   --  or a repetition is a sequence of its own at run time, and is refused
   --  here when it does not.
   procedure Resolve_Captures (Rules : in out Rule_Vectors.Vector) is
      package Tag_Maps is new Ada.Containers.Indefinite_Ordered_Maps
        (String, Natural);
      package Tag_Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);

      --  A `x as K` after one fixed literal.
      type Binding is record
         Tag      : Unbounded_String;
         Lit      : Unbounded_String;
         No_Case  : Boolean;
         Owner    : Natural;               --  the Walk that read it
         Elem     : Element_Access;        --  the `as` element
         Resolved : Boolean := False;
      end record;
      package Binding_Vectors is new Ada.Containers.Vectors (Positive, Binding);

      Bindings : Binding_Vectors.Vector;
      Walks    : Natural := 0;
      Rule_Now : Unbounded_String;

      --  Does a `$K` or `=> grammar(K)` of this tag stand in Els, deep?
      function Refers (Els : Element_Vectors.Vector; Tag : String) return Boolean is
        (for some E of Els =>
           (E.Kind = Group and then Refers (E.Items, Tag))
           or else (E.Kind = Block and then E.Op in B_Same | B_Switch
                    and then To_String (E.Ctx) = Tag
                    and then (E.Op = B_Same or else E.Path /= Null_Unbounded_String)));

      procedure Walk (Els : in out Element_Vectors.Vector; Outer : Tag_Maps.Map;
                      Outer_Fold : Tag_Maps.Map := Tag_Maps.Empty_Map) is
         Me    : constant Natural := Walks + 1;
         Fold  : Tag_Maps.Map := Outer_Fold; --  tag -> 1 matched exactly, 2 ignoring case (a literal kept)
         Env   : Tag_Maps.Map := Outer;      --  tag -> index in Bindings
         Bound : Tag_Sets.Set;               --  tags kept in this sequence so far
         First : Natural := 1;               --  where the sequence begins
      begin
         Walks := Me;
         for K in 1 .. Natural (Els.Length) loop
            declare
               E : constant Element_Access := Els (K);
            begin
               case E.Kind is
                  when Alt =>
                     Env := Outer;
                     Fold := Outer_Fold;
                     Bound.Clear;
                     First := K + 1;
                  when Group =>
                     Walk (E.Items, Env, Fold);
                  when Block =>
                     if E.Op = B_As then
                        Bound.Include (To_String (E.Ctx));
                        if K > First and then Els (K - 1).Kind = Literal then
                           Fold.Include (To_String (E.Ctx), (if Els (K - 1).No_Case then 2 else 1));
                        else
                           Fold.Exclude (To_String (E.Ctx));
                        end if;
                        if K > First and then Els (K - 1).Kind = Literal
                          and then Els (K - 1).Min = 1 and then Els (K - 1).Max = 1
                        then
                           Bindings.Append
                             (Binding'(Tag => E.Ctx, Lit => Els (K - 1).Lit,
                                       No_Case => Els (K - 1).No_Case, Owner => Me,
                                       Elem => E, Resolved => False));
                           Env.Include (To_String (E.Ctx), Natural (Bindings.Length));
                        else
                           Env.Exclude (To_String (E.Ctx));
                        end if;
                     elsif E.Op = B_Same and then E.Path = Null_Unbounded_String
                       and then Up_Level (To_String (E.Ctx)) < 0
                       and then Fold.Contains (To_String (E.Ctx))
                     then
                        --  the flag of the literal that was kept
                        E.Id := Fold.Element (To_String (E.Ctx));
                     elsif E.Op = B_Same and then E.Path /= Null_Unbounded_String
                       and then Up_Level (To_String (E.Ctx)) < 0
                     then
                        declare
                           Tag : constant String := To_String (E.Ctx);
                           Hit : constant Boolean := Env.Contains (Tag);
                        begin
                           if Hit
                             and then (E.Id = 2
                                       or else not Bindings (Env.Element (Tag)).No_Case)
                           then
                              declare
                                 B : Binding := Bindings (Env.Element (Tag));
                                 Whole : constant Unbounded_String := E.Path & B.Lit;
                              begin
                                 Els.Replace_Element
                                   (K, new Element'
                                         (Kind => Literal, Min => E.Min, Max => E.Max,
                                          Lit => Whole, Has_Value => False, Value => 0,
                                          No_Case => E.Id = 2));
                                 B.Resolved := True;
                                 Bindings.Replace_Element (Env.Element (Tag), B);
                              end;
                           end if;
                        end;
                     end if;
                  when others =>
                     null;
               end case;
            end;
         end loop;
         --  A capture that only the joins used, and they are literals now.
         for B in reverse 1 .. Natural (Bindings.Length) loop
            declare
               X : constant Binding := Bindings (B);
            begin
               if X.Owner = Me and then X.Resolved
                 and then not Refers (Els, To_String (X.Tag))
               then
                  for I in reverse 1 .. Natural (Els.Length) loop
                     if Els (I) = X.Elem then
                        Els.Delete (I);
                        exit;
                     end if;
                  end loop;
               end if;
            end;
         end loop;
      end Walk;
   begin
      for J in 1 .. Natural (Rules.Length) loop
         Rule_Now := Rules (J).Name;
         Walk (Rules (J).Pattern, Tag_Maps.Empty_Map);
      end loop;
   end Resolve_Captures;

   --  Up references, `$K^` and `$K^R` (ABNF.md, CONTEXTS.md section 25): the
   --  capture K of the nearest enclosing rule that kept it, or of the enclosing
   --  rule R.  An up reference is an implicit parameter, worked out here when the
   --  grammar is read, not a scope the parser keeps.  For every rule that holds
   --  one, and every rule between it and the rule that kept K, the capture is
   --  passed down the call, so a backend sees an ordinary frame of numbers (the
   --  offset and the length of the text, `Up_Slot`), as it does for `%col` and
   --  `x %num j`.  A parameter is a key `K^R` (R empty: the nearest).
   --
   --  Two phases.  Up_Static runs before the hyperrules are expanded: when K is
   --  kept from one fixed literal at every call that passes it down
   --  (`"ADD" as K ... scope-end`), the callee is made a hyperrule of the word
   --  K, `scope-end(K)`, called `scope-end("ADD")`, and Expand_Params does the
   --  rest as it does for a rule written that way.  Up_Dynamic runs after it,
   --  and gives what is left a frame of numbers; it also lets a plain `$K` be
   --  read in a group, an option, a repetition or a lookahead, which are rules
   --  of their own and cannot see the locals of the rule that kept K.
   type Up_Phase is (Up_Static, Up_Dynamic);

   procedure Resolve_Ups (Rules : in out Rule_Vectors.Vector; Phase : Up_Phase) is
      subtype U is Unbounded_String;
      package Tag_Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);
      package Tag_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, String);
      package Name_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, Positive);
      package Set_Vectors is new Ada.Containers.Vectors (Positive, Tag_Sets.Set, Tag_Sets."=");
      package Pos_Vectors is new Ada.Containers.Vectors (Positive, Positive);

      --  A use of a rule inside rule Caller: a Name element.
      type Site is record
         Caller, Callee : Positive;
         Elem    : Element_Access;
         Bound   : Tag_Sets.Set;     --  the tags kept before it, here or in a sequence around it
         Lits    : Tag_Maps.Map;     --  tag -> "i" or "s" and the one literal it keeps; "" if none
         In_Look : Boolean := False;
      end record;
      package Site_Vectors is new Ada.Containers.Vectors (Positive, Site);

      --  A `$K^` or `$K^R` (Own False), or a plain `$K` that stands in a group or a lookahead.
      type Use_Rec is record
         Rule   : Positive;
         Tag    : U;
         Via    : U;
         Own    : Boolean;
         Elem   : Element_Access;
         Holder : Element_Access;    --  the `!` or `&` it stands in, else null
      end record;
      package Use_Vectors is new Ada.Containers.Vectors (Positive, Use_Rec);

      Idx    : Name_Maps.Map;
      Sites  : Site_Vectors.Vector;
      Uses   : Use_Vectors.Vector;
      Framed : Set_Vectors.Vector;     --  per rule: tags whose own capture lives in the frame
      Recv   : Set_Vectors.Vector;     --  per rule: the keys `K^R` it is passed
      Any_Up : Boolean := False;
      Props  : Tag_Maps.Map;           --  tag -> "1" kept exactly, "2" ignoring case, "3" either/unknown

      function Base_Name (S : String) return String is
      begin
         for I in S'Range loop
            if S (I) = '(' then
               return S (S'First .. I - 1);
            end if;
         end loop;
         return S;
      end Base_Name;

      function Quoted (S : String) return String is ("""" & S & """");

      function Key_Tag (K : String) return String is
      begin
         for I in K'Range loop
            if K (I) = '^' then
               return K (K'First .. I - 1);
            end if;
         end loop;
         return K;
      end Key_Tag;

      function Key_Via (K : String) return String is
      begin
         for I in K'Range loop
            if K (I) = '^' then
               return K (I + 1 .. K'Last);
            end if;
         end loop;
         return "";
      end Key_Via;

      function Key_Shown (K : String) return String is ("$" & K);

      --  Is the capture a call at S passes for Key the caller's own?
      function Satisfied (S : Site; Key : String) return Boolean is
        (S.Bound.Contains (Key_Tag (Key))
         and then (Key_Via (Key) = ""
                   or else Base_Name (To_String (Rules (S.Caller).Name)) = Key_Via (Key)));

      --  Walk the sequence Els of rule R.  Seen: the tags kept in sequences
      --  around this one before it; Lits_In: what they keep.
      procedure Collect
        (R : Positive; Els : Element_Vectors.Vector; Seen : Tag_Sets.Set;
         Lits_In : Tag_Maps.Map)
      is
         Here  : Tag_Sets.Set;
         Lits  : Tag_Maps.Map := Lits_In;
         First : Positive := 1;

         function Dom return Tag_Sets.Set is
            S : Tag_Sets.Set := Seen;
         begin
            S.Union (Here);
            return S;
         end Dom;

         procedure Site_Of (E : Element_Access; In_Look : Boolean) is
            B : constant String := Base_Name (To_String (E.Name));
         begin
            if Idx.Contains (B) then
               Sites.Append
                 (Site'(Caller => R, Callee => Idx.Element (B), Elem => E,
                        Bound => Dom, Lits => Lits, In_Look => In_Look));
            end if;
         end Site_Of;
      begin
         for K in 1 .. Natural (Els.Length) loop
            declare
               E : constant Element_Access := Els (K);
            begin
               case E.Kind is
                  when Alt =>
                     Here.Clear;
                     Lits := Lits_In;
                     First := K + 1;
                  when Group =>
                     Collect (R, E.Items, Dom, Lits);
                  when Name =>
                     Site_Of (E, False);
                  when Block =>
                     case E.Op is
                        when B_As =>
                           Here.Include (To_String (E.Ctx));
                           declare
                              P : constant String :=
                                (if K > First and then Els (K - 1).Kind = Literal
                                 then (if Els (K - 1).No_Case then "2" else "1") else "3");
                              T : constant String := To_String (E.Ctx);
                           begin
                              if not Props.Contains (T) then
                                 Props.Include (T, P);
                              elsif Props.Element (T) /= P then
                                 Props.Include (T, "3");
                              end if;
                           end;
                           if K > First and then Els (K - 1).Kind = Literal
                             and then Els (K - 1).Min = 1 and then Els (K - 1).Max = 1
                             and then (for all C of To_String (Els (K - 1).Lit) =>
                                         C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_')
                           then
                              Lits.Include (To_String (E.Ctx),
                                            (if Els (K - 1).No_Case then "i" else "s")
                                            & To_String (Els (K - 1).Lit));
                           else
                              Lits.Include (To_String (E.Ctx), "");
                           end if;
                        when B_Same =>
                           declare
                              Lv  : constant Integer := Up_Level (To_String (E.Ctx));
                              Tag : constant String := Up_Name (To_String (E.Ctx));
                           begin
                              if Lv = 1 then
                                 Any_Up := True;
                                 Uses.Append (Use_Rec'
                                   (Rule => R, Tag => To_Unbounded_String (Tag),
                                    Via => To_Unbounded_String (Up_Via (To_String (E.Ctx))),
                                    Own => False, Elem => E, Holder => null));
                              elsif Lv = -1 and then not Here.Contains (Tag)
                                and then Seen.Contains (Tag)
                              then
                                 --  kept in a sequence around this one: a rule of its own
                                 Uses.Append (Use_Rec'
                                   (Rule => R, Tag => To_Unbounded_String (Tag),
                                    Via => Null_Unbounded_String, Own => True, Elem => E,
                                    Holder => null));
                              elsif Lv = -1 and then not Here.Contains (Tag)
                                and then E.Path /= Null_Unbounded_String
                              then
                                 Fail ("rule `" & Spelled (To_String (Rules (R).Name)) & "`: `"""
                                       & To_String (E.Path) & """ + $" & Tag
                                       & "`: no `x as " & Tag & "` stands earlier in the "
                                       & "sequence it is in, or in one around it; write the "
                                       & "capture before the join");
                              end if;
                           end;
                        when B_Not | B_And | B_Both =>
                           for X of E.Look loop
                              if X.Kind = Name then
                                 Site_Of (X, True);
                              elsif X.Kind = Block and then X.Op = B_Same then
                                 declare
                                    Lv  : constant Integer := Up_Level (To_String (X.Ctx));
                                    Tag : constant String := Up_Name (To_String (X.Ctx));
                                 begin
                                    if Lv = 1 then
                                       Any_Up := True;
                                    end if;
                                    if Lv = 1 or else (Lv = -1 and then Dom.Contains (Tag)) then
                                       Uses.Append (Use_Rec'
                                         (Rule => R, Tag => To_Unbounded_String (Tag),
                                          Via => To_Unbounded_String (Up_Via (To_String (X.Ctx))),
                                          Own => Lv /= 1, Elem => X, Holder => E));
                                    end if;
                                 end;
                              end if;
                           end loop;
                        when B_Inside =>
                           --  `g.rule in $R`: the rule is a call, and the `$R` is read where it stands (no helper rule: nothing is consumed)
                           Site_Of (E.Look.First_Element, True);
                           declare
                              X   : constant Element_Access := E.Look.Last_Element;
                              Lv  : constant Integer := Up_Level (To_String (X.Ctx));
                              Tag : constant String := Up_Name (To_String (X.Ctx));
                           begin
                              if Lv = -1 and then not Here.Contains (Tag) and then not Seen.Contains (Tag) then
                                 Fail ("rule `" & Spelled (To_String (Rules (R).Name)) & "`: `in $" & Tag
                                       & "`: no `x as " & Tag & "` stands earlier in the sequence it is in, or in one around it");
                              elsif Lv = -1 and then not Here.Contains (Tag) then
                                 Uses.Append (Use_Rec'
                                   (Rule => R, Tag => To_Unbounded_String (Tag), Via => Null_Unbounded_String,
                                    Own => True, Elem => X, Holder => null));
                              end if;
                           end;
                        when others =>
                           null;
                     end case;
                  when others =>
                     null;
               end case;
            end;
         end loop;
      end Collect;

      --  Does a `$K` of this tag (not an up reference) or a switch of it stand in Els, deep?
      function Refers (Els : Element_Vectors.Vector; Tag : String) return Boolean is
        (for some E of Els =>
           (E.Kind = Group and then Refers (E.Items, Tag))
           or else (E.Kind = Block and then E.Op in B_Same | B_Switch
                    and then Up_Level (To_String (E.Ctx)) /= 1
                    and then Up_Name (To_String (E.Ctx)) = Tag
                    and then (E.Op = B_Same or else E.Path /= Null_Unbounded_String))
           or else (E.Kind = Block and then E.Op in B_Not | B_And | B_Both | B_Inside and then Refers (E.Look, Tag)));

      function Binds (Els : Element_Vectors.Vector; Tag : String) return Boolean is
        (for some E of Els =>
           (E.Kind = Group and then Binds (E.Items, Tag))
           or else (E.Kind = Block and then E.Op = B_As and then To_String (E.Ctx) = Tag));

      function Slot_Count (S : String) return Natural is
         N : Natural := 0;
      begin
         if S'Length = 0 then
            return 0;
         end if;
         for C of S loop
            if C = ' ' then
               N := N + 1;
            end if;
         end loop;
         return N + 1;
      end Slot_Count;
   begin
      if Phase = Up_Static then
         --  frames of an earlier reading of a grammar (the program reads one twice) are not this one's
         Frame_Table.Clear;
      end if;
      if not Backref_Seen or else Ups_Done (Up_Phase'Pos (Phase) + 1) then
         return;
      end if;
      Ups_Done (Up_Phase'Pos (Phase) + 1) := True;
      for J in 1 .. Natural (Rules.Length) loop
         Idx.Include (Base_Name (To_String (Rules (J).Name)), J);
         Framed.Append (Tag_Sets.Empty_Set);
         Recv.Append (Tag_Sets.Empty_Set);
      end loop;
      for J in 1 .. Natural (Rules.Length) loop
         Collect (J, Rules (J).Pattern, Tag_Sets.Empty_Set, Tag_Maps.Empty_Map);
      end loop;
      --  `$K^` compares as what was kept does: when every `x as K` of the grammar keeps a
      --  literal of one flag, that is the flag (else the file's, which the reader noted)
      for U1 of Uses loop
         if not U1.Own and then U1.Elem.Path = Null_Unbounded_String
           and then Props.Contains (To_String (U1.Tag))
           and then Props.Element (To_String (U1.Tag)) /= "3"
         then
            U1.Elem.Id := Natural'Value (Props.Element (To_String (U1.Tag)));
         end if;
      end loop;
      --  nothing to do unless an up reference stands somewhere, or (the dynamic
      --  phase) a `$K` stands where its capture is not a local
      if Uses.Is_Empty then
         return;
      end if;
      if Phase = Up_Static and then not Any_Up then
         return;
      end if;

      --  What each rule is passed: what it uses, and what the rules it calls need
      --  that it does not keep itself.
      for U1 of Uses loop
         if not U1.Own then
            declare
               Tag : constant String := To_String (U1.Tag);
               Via : constant String := To_String (U1.Via);
               Shown : constant String := "$" & Tag & "^" & Via;
            begin
               if Via /= "" then
                  if not Idx.Contains (Via) then
                     Fail ("rule `" & Spelled (To_String (Rules (U1.Rule).Name)) & "` uses `" & Shown
                           & "`, but no rule is called `" & Via & "`");
                  elsif not Binds (Rules (Idx.Element (Via)).Pattern, Tag) then
                     Fail ("rule `" & Spelled (To_String (Rules (U1.Rule).Name)) & "` uses `" & Shown
                           & "`, but rule `" & Via & "` does not keep " & Tag
                           & " (no `x as " & Tag & "` in it)");
                  end if;
               end if;
               Recv (U1.Rule).Include (Tag & "^" & Via);
            end;
         end if;
      end loop;
      declare
         Changed : Boolean := True;
      begin
         while Changed loop
            Changed := False;
            for S of Sites loop
               declare
                  Keys : constant Tag_Sets.Set := Recv (S.Callee);
               begin
                  for Key of Keys loop
                     if not Satisfied (S, Key) and then not Recv (S.Caller).Contains (Key) then
                        Recv (S.Caller).Include (Key);
                        Changed := True;
                     end if;
                  end loop;
               end;
            end loop;
         end loop;
      end;

      --  Something is passed to the first rule, or to a rule nobody calls: the
      --  path upward ends without the rule that keeps the capture.
      for J in 1 .. Natural (Rules.Length) loop
         for Key of Recv (J) loop
            declare
               Called : constant Boolean :=
                 (for some S of Sites => S.Callee = J and then S.Caller /= J);
               Tag    : constant String := Key_Tag (Key);
               Via    : constant String := Key_Via (Key);
            begin
               if J = 1 or else not Called then
                  --  the chain from J down to a rule that holds the use
                  declare
                     Path : Pos_Vectors.Vector;
                     Cur  : Positive := J;
                  begin
                     Path.Append (J);
                     loop
                        exit when (for some U1 of Uses =>
                                     U1.Rule = Cur and then not U1.Own
                                     and then To_String (U1.Tag) = Tag
                                     and then To_String (U1.Via) = Via);
                        declare
                           Next_R : Natural := 0;
                        begin
                           for S of Sites loop
                              if S.Caller = Cur and then Recv (S.Callee).Contains (Key)
                                and then not Path.Contains (S.Callee)
                                and then not Satisfied (S, Key)
                              then
                                 Next_R := S.Callee;
                                 exit;
                              end if;
                           end loop;
                           exit when Next_R = 0;
                           Path.Append (Next_R);
                           Cur := Next_R;
                        end;
                     end loop;
                     declare
                        Chain : Unbounded_String;
                        Used  : constant String := "$" & Tag & "^" & Via;
                        Who   : constant String :=
                          "rule `" & Spelled (To_String (Rules (Cur).Name)) & "` uses `" & Used & "`, ";
                     begin
                        for P of Path loop
                           Append (Chain, (if Length (Chain) > 0 then " > " else "")
                                   & Spelled (To_String (Rules (P).Name)));
                        end loop;
                        if Natural (Path.Length) > 1 then
                           if Via = "" then
                              Fail (Who & "but is called from `"
                                    & Spelled (To_String (Rules (Path (Path.Last_Index - 1)).Name))
                                    & "`, which does not keep " & Tag & " (the path " & To_String (Chain)
                                    & " has no `x as " & Tag & "` before the call)");
                           else
                              Fail (Who & "but is called from `"
                                    & Spelled (To_String (Rules (Path (Path.Last_Index - 1)).Name))
                                    & "`, and the path " & To_String (Chain) & " does not pass through `"
                                    & Via & "` where it keeps " & Tag);
                           end if;
                        else
                           Fail (Who & "but "
                                 & (if Via = "" then "no rule above it keeps " & Tag & " with `x as " & Tag & "`"
                                    else "it is not called from `" & Via & "`, where " & Tag & " is kept")
                                 & ": "
                                 & (if J = 1 then "it is the first rule, which nothing calls"
                                    else "nothing calls it"));
                        end if;
                     end;
                  end;
               end if;
            end;
         end loop;
      end loop;

      if Phase = Up_Static then
         declare
            Static : Tag_Sets.Set;
            Tags   : Tag_Sets.Set;

            --  Rewrite the joins `"p" + $K^` of a static tag into the join with the
            --  word K.
            procedure Rewrite (Els : in out Element_Vectors.Vector) is
            begin
               for I in 1 .. Natural (Els.Length) loop
                  declare
                     E : constant Element_Access := Els (I);
                  begin
                     if E.Kind = Group then
                        Rewrite (E.Items);
                     elsif E.Kind = Block and then E.Op = B_Same
                       and then Up_Level (To_String (E.Ctx)) = 1
                       and then Static.Contains (Up_Name (To_String (E.Ctx)))
                     then
                        Els.Replace_Element
                          (I, new Element'
                                (Kind => Name, Min => E.Min, Max => E.Max,
                                 Name => To_Unbounded_String
                                           ((if E.Id = 2 then "%i" else "")
                                            & Quoted (To_String (E.Path)) & "+"
                                            & Up_Name (To_String (E.Ctx))),
                                 Fold => False, Args => Null_Unbounded_String));
                     end if;
                  end;
               end loop;
            end Rewrite;

            --  Drop the `x as K` nothing reads now.
            procedure Drop (Els : in out Element_Vectors.Vector; Tag : String) is
               I : Natural := Natural (Els.Length);
            begin
               while I >= 1 loop
                  declare
                     E : constant Element_Access := Els (I);
                  begin
                     if E.Kind = Group then
                        Drop (E.Items, Tag);
                     elsif E.Kind = Block and then E.Op = B_As and then To_String (E.Ctx) = Tag then
                        Els.Delete (I);
                     end if;
                  end;
                  I := I - 1;
               end loop;
            end Drop;
         begin
            for J in 1 .. Natural (Rules.Length) loop
               for Key of Recv (J) loop
                  Tags.Include (Key_Tag (Key));
               end loop;
            end loop;
            for Tag of Tags loop
               declare
                  Ok : Boolean := True;
               begin
                  --  every rule that is passed K is a plain rule and asks for the nearest
                  for J in 1 .. Natural (Rules.Length) loop
                     for Key of Recv (J) loop
                        if Key_Tag (Key) = Tag
                          and then (Key_Via (Key) /= ""
                                    or else (for some C of To_String (Rules (J).Name) => C = '('))
                        then
                           Ok := False;
                        end if;
                     end loop;
                  end loop;
                  --  and only a join reads it
                  for U1 of Uses loop
                     if To_String (U1.Tag) = Tag and then not U1.Own
                       and then (U1.Holder /= null or else U1.Elem.Path = Null_Unbounded_String)
                     then
                        Ok := False;
                     end if;
                  end loop;
                  for S of Sites loop
                     if Recv (S.Callee).Contains (Tag & "^") then
                        if S.In_Look then
                           Ok := False;
                        elsif S.Bound.Contains (Tag) then
                           declare
                              L : constant String :=
                                (if S.Lits.Contains (Tag) then S.Lits.Element (Tag) else "");
                           begin
                              if L'Length = 0 then
                                 Ok := False;
                              elsif L (L'First) = 'i' then
                                 for U1 of Uses loop
                                    if To_String (U1.Tag) = Tag and then not U1.Own
                                      and then U1.Elem.Id /= 2
                                    then
                                       Ok := False;
                                    end if;
                                 end loop;
                              end if;
                           end;
                        end if;
                     end if;
                  end loop;
                  if Ok then
                     Static.Include (Tag);
                  end if;
               end;
            end loop;
            if Static.Is_Empty then
               return;
            end if;
            --  the calls first (they read the callee's name), then the rules
            for S of Sites loop
               declare
                  Args : Unbounded_String;
               begin
                  for Tag of Static loop
                     if Recv (S.Callee).Contains (Tag & "^") then
                        Append (Args, (if Length (Args) > 0 then ", " else "")
                                & (if S.Bound.Contains (Tag)
                                   then Quoted (S.Lits.Element (Tag) (S.Lits.Element (Tag)'First + 1
                                                                      .. S.Lits.Element (Tag)'Last))
                                   else Tag));
                     end if;
                  end loop;
                  if Length (Args) > 0 then
                     S.Elem.Name := To_Unbounded_String
                       (Base_Name (To_String (S.Elem.Name)) & "(" & To_String (Args) & ")");
                  end if;
               end;
            end loop;
            for J in 1 .. Natural (Rules.Length) loop
               declare
                  Params : Unbounded_String;
               begin
                  for Tag of Static loop
                     if Recv (J).Contains (Tag & "^") then
                        Append (Params, (if Length (Params) > 0 then ", " else "") & Tag);
                     end if;
                  end loop;
                  if Length (Params) > 0 then
                     Rules (J).Name := To_Unbounded_String
                       (To_String (Rules (J).Name) & "(" & To_String (Params) & ")");
                  end if;
               end;
               Rewrite (Rules (J).Pattern);
            end loop;
            for J in 1 .. Natural (Rules.Length) loop
               for Tag of Static loop
                  if not Refers (Rules (J).Pattern, Tag) then
                     Drop (Rules (J).Pattern, Tag);
                  end if;
               end loop;
            end loop;
         end;
         return;
      end if;

      --  The dynamic phase.  A plain `$K` read in a rule of its own, a lookahead
      --  over a capture, and the calls that pass a capture down.
      declare
         Anon_Owner : Pos_Vectors.Vector;
         Anon_Rules : Rule_Vectors.Vector;

         procedure Mark_As (Els : in out Element_Vectors.Vector; Tags : Tag_Sets.Set) is
         begin
            for E of Els loop
               if E.Kind = Group then
                  Mark_As (E.Items, Tags);
               elsif E.Kind = Block and then E.Op = B_As and then Tags.Contains (To_String (E.Ctx)) then
                  E.Id := 1;
               end if;
            end loop;
         end Mark_As;
      begin
         for S of Sites loop
            if S.In_Look and then not Recv (S.Callee).Is_Empty then
               Fail ("rule `" & Spelled (To_String (Rules (S.Caller).Name)) & "`: a lookahead over `"
                     & Spelled (To_String (Rules (S.Callee).Name)) & "`, which uses `"
                     & Key_Shown (Recv (S.Callee).First_Element) & "`: write the up reference itself, `!"
                     & Key_Shown (Recv (S.Callee).First_Element) & "`");
            end if;
         end loop;
         for U1 of Uses loop
            declare
               Tag : constant String := To_String (U1.Tag);
            begin
               if U1.Own then
                  U1.Elem.Ctx := To_Unbounded_String ("~" & Tag);
                  Framed (U1.Rule).Include (Tag);
               end if;
               if U1.Holder /= null then
                  declare
                     Name_R : constant String :=
                       Base_Name (To_String (Rules (U1.Rule).Name)) & "_up"
                       & Img (Natural (Anon_Rules.Length) + 1);
                     R : Rule;
                  begin
                     R.Name := To_Unbounded_String (Name_R);
                     R.Pattern.Append (new Element'(U1.Elem.all));
                     R.Whitespace := Rules (U1.Rule).Whitespace;
                     Anon_Rules.Append (R);
                     Anon_Owner.Append (U1.Rule);
                     for I in 1 .. Natural (U1.Holder.Look.Length) loop
                        if U1.Holder.Look (I) = U1.Elem then
                           U1.Holder.Look.Replace_Element
                             (I, new Element'
                                   (Kind => Name, Min => 1, Max => 1,
                                    Name => To_Unbounded_String (Name_R),
                                    Fold => False, Args => Null_Unbounded_String));
                        end if;
                     end loop;
                  end;
               end if;
            end;
         end loop;
         for S of Sites loop
            for Key of Recv (S.Callee) loop
               if Satisfied (S, Key) then
                  Framed (S.Caller).Include (Key_Tag (Key));
               end if;
            end loop;
         end loop;
         --  the frames
         for J in 1 .. Natural (Rules.Length) loop
            if not Recv (J).Is_Empty or else not Framed (J).Is_Empty then
               declare
                  Nm     : constant String := To_String (Rules (J).Name);
                  F      : Frame_Info := Frame_Of (Nm);
                  Hidden : Unbounded_String;
                  Own    : Unbounded_String;
                  Count  : Natural := 0;
               begin
                  for Key of Recv (J) loop
                     Append (Hidden, " " & Up_Slot (Key_Tag (Key), Key_Via (Key), 'p') & " "
                             & Up_Slot (Key_Tag (Key), Key_Via (Key), 'l'));
                     Count := Count + 2;
                  end loop;
                  for Tag of Framed (J) loop
                     Append (Own, " " & Up_Slot (Tag, "~", 'p') & " " & Up_Slot (Tag, "~", 'l'));
                  end loop;
                  if Count > 0 and then Slot_Count (To_String (F.Slots)) > F.Arity then
                     Fail ("rule `" & Spelled (Nm) & "` uses an up reference and also sets numbers "
                           & "with `%col` or `x %num j`; the numbers an up reference passes are "
                           & "put in front of those, which is not built");
                  end if;
                  declare
                     Old : constant String := To_String (F.Slots);
                     Fix : constant String := To_String (Hidden & Own);
                  begin
                     F.Slots := To_Unbounded_String
                       (Old & (if Old'Length = 0 and then Fix'Length > 0
                               then Fix (Fix'First + 1 .. Fix'Last) else Fix));
                  end;
                  F.Arity := F.Arity + Count;
                  Set_Frame (Nm, F);
                  Mark_As (Rules (J).Pattern, Framed (J));
               end;
            end if;
         end loop;
         --  the calls
         for S of Sites loop
            declare
               Extra : Unbounded_String;
            begin
               for Key of Recv (S.Callee) loop
                  declare
                     Via : constant String := (if Satisfied (S, Key) then "~" else Key_Via (Key));
                  begin
                     Append (Extra, (if Length (Extra) > 0 then ", " else "")
                             & Up_Slot (Key_Tag (Key), Via, 'p') & ", "
                             & Up_Slot (Key_Tag (Key), Via, 'l'));
                  end;
               end loop;
               if Length (Extra) > 0 then
                  S.Elem.Args := (if Length (S.Elem.Args) > 0 then S.Elem.Args & ", " else Null_Unbounded_String)
                    & Extra;
               end if;
            end;
         end loop;
         --  the rules of the lookaheads run in the frame of the rule they stand in
         for K in 1 .. Natural (Anon_Rules.Length) loop
            declare
               Owner : constant String := To_String (Rules (Anon_Owner (K)).Name);
               F     : constant Frame_Info := Frame_Of (Owner);
            begin
               Set_Frame (To_String (Anon_Rules (K).Name),
                          (Slots => F.Slots, Arity => F.Arity, Shares => True));
               Rules.Append (Anon_Rules (K));
            end;
         end loop;
      end;
   end Resolve_Ups;

   --  Once every file is read (Parse_File, or Parse on its own):
   --  - a reference from a file with `sensitivity rule-name %i` takes the
   --    spelling of the one rule it names when case is ignored;
   --  - a `/` is accepted where union and ordered choice mean the same:
   --    between alternatives that each match exactly one code point;
   --  - a <prose-val> the parser would use stops generation;
   --  - in a rule that is not a character rule, a single code point (`','`,
   --    `%x2C`) becomes the one-character literal (`","`), which is how the
   --    backends match it until the character model (RFCPLAN.md step 4),
   --    and a range there is refused, since they would drop it.
   --  The checks look only at the rules the parser uses (Reachable), so a
   --  grammar can include an RFC's rules and replace the ones it needs.
   --  Parameterised rules (RFCPLAN.md; METACOMPILERS.md, "W-grammars").  A rule
   --  head with its parameters against the name,
   --
   --      list(X) = X *( "," X )
   --      binary(N in 1..17) = binary(N+1) *( op(N) binary(N+1) )
   --      binary(17) = unary
   --      op(1) = "||"      op(2) = "&&"
   --
   --  is a template; a use `list(expr)`, `binary(1)` is a name that stands for the
   --  rule made from the template by putting the arguments in.  Every distinct
   --  use becomes an ordinary rule when the grammar is read, so a backend never
   --  sees a parameter.  A parameter that is a number ranges over a domain
   --  (`N in 1..17`, or `K in "int" | "string"`), a use outside it is an error
   --  here and not a failed parse, and of the clauses of a name the one that
   --  gives constants for the arguments wins over the general one.  What a
   --  chain of uses may not do is grow: an instance that needs a bigger instance of
   --  itself has no end, and is refused with the chain.
   --
   --  An argument that is none of those, a pattern (`phrases("SIZE" "ERROR")`,
   --  `phrases("EXCEPTION" | "OVERFLOW")`), is everything up to the next comma or
   --  the `)` of the call outside parentheses, brackets and quotes; its
   --  occurrences in the body are the pattern in a group.  The instance is named
   --  from the words of the pattern (`phrases-size_error`).  `"END-" + K` in a
   --  body, K a word parameter, is the one literal `"END-IF"` (Parse_Join).
   --  `strong = marked("**")`: the instance `marked-x42x42` the call made is read nowhere else, so the rule that is only
   --  the call takes its body and its name stays: the type of the node is `strong`, not a name made from the pattern.
   procedure Fold_Pattern_Instances (Rules : in out Rule_Vectors.Vector) is
      Drop : Key_Sets.Set;

      function Refs (V : Element_Vectors.Vector; N : String) return Natural is
         C : Natural := 0;
      begin
         for E of V loop
            case E.Kind is
               when Name =>
                  if To_String (E.Name) = N then
                     C := C + 1;
                  end if;
               when Group =>
                  C := C + Refs (E.Items, N);
               when Block =>
                  C := C + Refs (E.Look, N);
               when Negation =>
                  C := C + Refs (E.Operand, N);
               when Bit_Field =>
                  C := C + Refs (E.F_Alts, N) + (if To_String (E.F_Ref) = N then 1 else 0);
               when others =>
                  null;
            end case;
         end loop;
         return C;
      end Refs;

      function Total_Refs (N : String) return Natural is
         C : Natural := 0;
      begin
         for R of Rules loop
            C := C + Refs (R.Pattern, N);
         end loop;
         return C;
      end Total_Refs;
   begin
      if Pat_Instances.Is_Empty then
         return;
      end if;
      for A in 1 .. Natural (Rules.Length) loop
         declare
            R : constant Rule := Rules (A);
         begin
            if Natural (R.Pattern.Length) = 1 and then R.Pattern (1).Kind = Name
              and then R.Pattern (1).Min = 1 and then R.Pattern (1).Max = 1
              and then R.Pattern (1).Args = Null_Unbounded_String
              and then R.Jet_Code = Null_Unbounded_String and then R.Action_Code = Null_Unbounded_String
              and then R.Left_Bases = 0 and then not Is_Hidden (To_String (R.Name))
              and then Value_Type (To_String (R.Name)) = "" and then Emit_Code (To_String (R.Name)) = ""
            then
               declare
                  IN_Name : constant String := To_String (R.Pattern (1).Name);
                  J       : constant Natural := Index_Of (Rules, IN_Name);
               begin
                  if Pat_Instances.Contains (IN_Name) and then J /= 0 and then J /= A
                    and then not Drop.Contains (IN_Name)
                    and then Total_Refs (IN_Name) = 1
                    and then Rules (J).Jet_Code = Null_Unbounded_String
                    and then Rules (J).Action_Code = Null_Unbounded_String
                    and then Rules (J).Left_Bases = 0 and then not Is_Hidden (IN_Name)
                    and then Value_Type (IN_Name) = "" and then Emit_Code (IN_Name) = ""
                  then
                     Rules (A).Pattern := Rules (J).Pattern;
                     Drop.Include (IN_Name);
                  end if;
               end;
            end if;
         end;
      end loop;
      for K in reverse 1 .. Natural (Rules.Length) loop
         if Drop.Contains (To_String (Rules (K).Name)) then
            Rules.Delete (K);
         end if;
      end loop;
   end Fold_Pattern_Instances;

   procedure Expand_Params (Rules : in out Rule_Vectors.Vector) is
      use Ada.Characters.Handling;

      subtype U is Unbounded_String;
      package Key_Name_Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);
      package Natural_Vectors is new Ada.Containers.Vectors (Positive, Natural);
      type Long_Long_Integer_Array is array (Positive range <>) of Long_Long_Integer;

      --  V_Pat: Text is the pattern as written, white space made single and the
      --  parameters of the rule that passes it put in; Int is 1 when its
      --  literals ignore case.
      type Value_Kind is (V_Int, V_Lit, V_Name, V_Pat);
      type Value is record
         Kind : Value_Kind := V_Name;
         Int  : Long_Long_Integer := 0;
         Text : U;
      end record;
      package Value_Vectors is new Ada.Containers.Vectors (Positive, Value);

      type Domain_Kind is (D_None, D_Range, D_Set);
      package Text_Vectors is new Ada.Containers.Vectors (Positive, U);
      type Interval is record
         Lo, Hi : Long_Long_Integer;
      end record;
      package Interval_Vectors is new Ada.Containers.Vectors (Positive, Interval);

      type Param is record
         Name   : U;
         Domain : Domain_Kind := D_None;
         Spans  : Interval_Vectors.Vector;     --  D_Range: the numbers
         Words  : Text_Vectors.Vector;         --  D_Set: the words
         Runtime  : Boolean := False;         --  `k in 0..`: a number worked out while parsing
         Is_Const : Boolean := False;         --  a clause for one value
         Const    : Value;
         Text     : U;                        --  as written, for messages
      end record;
      package Param_Vectors is new Ada.Containers.Vectors (Positive, Param);

      type Template is record
         Base   : U;
         Params : Param_Vectors.Vector;
         R      : Rule;
         Head   : U;                          --  as written
      end record;
      package Template_Vectors is new Ada.Containers.Vectors (Positive, Template);

      type Binding is record
         Name : U;
         Val  : Value;
      end record;
      package Binding_Vectors is new Ada.Containers.Vectors (Positive, Binding);

      Templates : Template_Vectors.Vector;
      Ordinary  : Rule_Vectors.Vector;
      Instances : Rule_Vectors.Vector;          --  the rules the uses make
      Made      : Index_Maps.Map;               --  instance name -> made
      package Key_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, String);
      Made_Key  : Key_Maps.Map;                 --  instance name -> the use that made it
      Limit     : constant := 20_000;

      --  Whether the literals of a pattern argument ignore case: the use being
      --  read was written under `sensitivity string %i` (Fold_Sites).
      Arg_No_Case : Boolean := False;

      --  The chain of instances being made, for the message of a loop.
      type Frame is record
         Base : U;
         Name : U;
         Size : Natural;
      end record;
      package Frame_Vectors is new Ada.Containers.Vectors (Positive, Frame);
      Stack : Frame_Vectors.Vector;

      function Img (N : Long_Long_Integer) return String is
         T : constant String := Long_Long_Integer'Image (N);
      begin
         return (if T (T'First) = ' ' then T (T'First + 1 .. T'Last) else T);
      end Img;

      procedure Fail (Msg : String) is
      begin
         raise Parse_Error with Msg;
      end Fail;

      function Trim (S : String) return String is
         F : Natural := S'First;
         L : Natural := S'Last;
      begin
         while F <= L and then S (F) in ' ' | ASCII.HT loop
            F := F + 1;
         end loop;
         while L >= F and then S (L) in ' ' | ASCII.HT loop
            L := L - 1;
         end loop;
         return S (F .. L);
      end Trim;

      function Is_Call (S : String) return Boolean is
        (for some C of S => C = '(');

      --  The text before the first `(`, and the text between the outer ones.
      function Base_Of (S : String) return String is
      begin
         for I in S'Range loop
            if S (I) = '(' then
               return S (S'First .. I - 1);
            end if;
         end loop;
         return S;
      end Base_Of;

      function Args_Of (S : String) return String is
         F : Natural := 0;
      begin
         for I in S'Range loop
            if S (I) = '(' then
               F := I;
               exit;
            end if;
         end loop;
         if F = 0 or else S (S'Last) /= ')' then
            return "";
         end if;
         return S (F + 1 .. S'Last - 1);
      end Args_Of;

      --  Split on commas that are not inside parentheses or a string.
      function Split (S : String) return Text_Vectors.Vector is
         R     : Text_Vectors.Vector;
         Start : Natural := S'First;
         Depth : Natural := 0;
         In_Q  : Boolean := False;
         Q     : Character := '"';
      begin
         if Trim (S) = "" then
            return R;
         end if;
         for I in S'Range loop
            if In_Q then
               In_Q := S (I) /= Q;
            elsif S (I) in '"' | ''' then
               In_Q := True;
               Q := S (I);
            else
               if S (I) in '(' | '[' then
                  Depth := Depth + 1;
               elsif S (I) in ')' | ']' then
                  Depth := Depth - 1;
               elsif S (I) = ',' and then Depth = 0 then
                  R.Append (To_Unbounded_String (Trim (S (Start .. I - 1))));
                  Start := I + 1;
               end if;
            end if;
         end loop;
         R.Append (To_Unbounded_String (Trim (S (Start .. S'Last))));
         return R;
      end Split;

      function Slug (S : String) return String is
         R : U;
      begin
         for C of S loop
            if C in 'a' .. 'z' | '0' .. '9' then
               Append (R, C);
            elsif C in 'A' .. 'Z' then
               Append (R, To_Lower (C));
            elsif C in '-' | '_' then
               Append (R, '_');
            else
               Append (R, "x" & Img (Long_Long_Integer (Character'Pos (C))));
            end if;
         end loop;
         return To_String (R);
      end Slug;

      function Text_Of (V : Value) return String is
        (case V.Kind is
            when V_Int  => Img (V.Int),
            when V_Lit  => """" & To_String (V.Text) & """",
            when V_Name | V_Pat => To_String (V.Text));

      --  The name a pattern gives an instance, from its words: `"SIZE" "ERROR"`
      --  is `size_error`, `"A" | "B"` is `a_or_b`, `2*( "Z" )` is `2_star_z`; any
      --  other character is `x` and its code.
      function Pattern_Slug (S : String) return String is
         R   : U;
         Sep : Boolean := False;
         I   : Natural := S'First;

         procedure Word (W : String) is
         begin
            if Sep and then Length (R) > 0 then
               Append (R, '_');
            end if;
            Sep := False;
            Append (R, W);
         end Word;

         function Word_Char (C : Character) return Boolean is
           (C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-');
      begin
         while I <= S'Last loop
            if Word_Char (S (I)) then
               declare
                  J : Natural := I;
               begin
                  while J <= S'Last and then Word_Char (S (J)) loop
                     J := J + 1;
                  end loop;
                  Word (Slug (S (I .. J - 1)));
                  I := J;
               end;
            else
               if S (I) in ' ' | ASCII.HT | '"' | '(' | ')' | '[' | ']' then
                  Sep := True;
               elsif S (I) in '|' | '/' then
                  Word ("or");
               elsif S (I) = '*' then
                  Sep := True;
                  Word ("star");
               else
                  Word ("x" & Img (Long_Long_Integer (Character'Pos (S (I)))));
               end if;
               I := I + 1;
            end if;
         end loop;
         return To_String (R);
      end Pattern_Slug;

      function Part_Of (V : Value) return String is
        (case V.Kind is
            when V_Int  => (if V.Int < 0 then "m" & Img (-V.Int) else Img (V.Int)),
            when V_Lit  => Slug (To_String (V.Text)),
            when V_Name => To_String (V.Text),
            when V_Pat  => Pattern_Slug (To_String (V.Text)));

      function Instance_Name (Base : String; Vals : Value_Vectors.Vector)
        return String
      is
         R : U := To_Unbounded_String (Base);
      begin
         for V of Vals loop
            Append (R, "-" & Part_Of (V));
         end loop;
         return To_String (R);
      end Instance_Name;

      --  As the author writes the use: binary(4), list(item, pair).
      function Call_Text (Base : String; Vals : Value_Vectors.Vector) return String is
         R : U := To_Unbounded_String (Base & "(");
         First : Boolean := True;
      begin
         for V of Vals loop
            if not First then
               Append (R, ", ");
            end if;
            First := False;
            Append (R, Text_Of (V));
         end loop;
         return To_String (R) & ")";
      end Call_Text;

      function Size_Of (Vals : Value_Vectors.Vector) return Natural is
         N : Natural := 0;
      begin
         for V of Vals loop
            if V.Kind /= V_Int then
               N := N + Length (V.Text);
            end if;
         end loop;
         return N;
      end Size_Of;

      ---------------------------------------------------------------------
      --  Heads
      ---------------------------------------------------------------------

      function In_Spans (P : Param; V : Long_Long_Integer) return Boolean is
        (for some S of P.Spans => V >= S.Lo and then V <= S.Hi);

      --  The domain of a parameter: numbers (`1..17`, `4`), words (`"int"`), or
      --  the name of a domain defined with `::=`, joined by `|`.
      procedure Read_Domain
        (D : String; P : in out Param; Head : String; Depth : Natural)
      is
         Start : Natural := D'First;
         In_Q  : Boolean := False;

         procedure Item (S : String) is
            W : constant String := Trim (S);
         begin
            if W = "" then
               Fail ("`" & Head & "`: the domain `" & D & "` has an empty "
                     & "alternative");
            elsif W (W'First) = '"' then
               if W'Length < 2 or else W (W'Last) /= '"' then
                  Fail ("`" & Head & "`: the word " & W & " has no closing `""`");
               end if;
               if P.Domain = D_Range then
                  Fail ("`" & Head & "`: the domain `" & D & "` mixes numbers "
                        & "and words");
               end if;
               P.Domain := D_Set;
               P.Words.Append (To_Unbounded_String (W (W'First + 1 .. W'Last - 1)));
            elsif W (W'First) in '0' .. '9' or else W (W'First) = '-' then
               declare
                  Dots : Natural := 0;
                  Lo, Hi : Long_Long_Integer;
               begin
                  for I in W'First .. W'Last - 1 loop
                     if W (I .. I + 1) = ".." then
                        Dots := I;
                        exit;
                     end if;
                  end loop;
                  if Dots > 0 and then Trim (W (Dots + 2 .. W'Last)) = "" then
                     --  `0..`: any number from 0 up, which no list of rules
                     --  can stand for: the parameter is a number the parser
                     --  works out as it reads.
                     Lo := Long_Long_Integer'Value (Trim (W (W'First .. Dots - 1)));
                     Hi := Long_Long_Integer'Last;
                     P.Runtime := True;
                  elsif Dots > 0 then
                     Lo := Long_Long_Integer'Value (Trim (W (W'First .. Dots - 1)));
                     Hi := Long_Long_Integer'Value (Trim (W (Dots + 2 .. W'Last)));
                  else
                     Lo := Long_Long_Integer'Value (W);
                     Hi := Lo;
                  end if;
                  if Lo > Hi then
                     Fail ("`" & Head & "`: the range `" & W & "` is empty");
                  end if;
                  if P.Domain = D_Set then
                     Fail ("`" & Head & "`: the domain `" & D & "` mixes "
                           & "numbers and words");
                  end if;
                  P.Domain := D_Range;
                  P.Spans.Append (Interval'(Lo, Hi));
               exception
                  when Constraint_Error =>
                     Fail ("`" & Head & "`: `" & W & "` is not a whole "
                           & "number or a range of them, `1..17`");
               end;
            else
               --  a domain by name
               if not Domain_Bodies.Contains (W) then
                  Fail ("`" & Head & "`: `" & W & "` is not a domain; define "
                        & "it with `" & W & " ::= 1..17`, or write the "
                        & "numbers `1..17` or the words `""a"" | ""b""` here");
               end if;
               if Depth >= 8 then
                  Fail ("`" & Head & "`: the domain `" & W & "` names itself, "
                        & "which would be an infinite set; hbnf expands only "
                        & "finite domains");
               end if;
               Domains_Used.Include (W, 1);
               Read_Domain (Domain_Bodies.Element (W), P, Head, Depth + 1);
            end if;
         end Item;
      begin
         for I in D'Range loop
            if D (I) = '"' then
               In_Q := not In_Q;
            elsif not In_Q and then D (I) in '|' | '/' then
               Item (D (Start .. I - 1));
               Start := I + 1;
            end if;
         end loop;
         Item (D (Start .. D'Last));
      end Read_Domain;

      function Parse_Param (Text : String; Head : String) return Param is
         P : Param;
         T : constant String := Trim (Text);
      begin
         P.Text := To_Unbounded_String (T);
         if T = "" then
            Fail ("`" & Head & "`: an empty parameter");
         elsif T (T'First) = '"' then
            P.Is_Const := True;
            P.Const := (V_Lit, 0, To_Unbounded_String (T (T'First + 1 .. T'Last - 1)));
         elsif T (T'First) in '0' .. '9' or else T (T'First) = '-' then
            P.Is_Const := True;
            begin
               P.Const := (V_Int, Long_Long_Integer'Value (T), Null_Unbounded_String);
            exception
               when Constraint_Error =>
                  Fail ("`" & Head & "`: `" & T & "` is not a number");
            end;
         else
            declare
               Sp : Natural := 0;
            begin
               for I in T'Range loop
                  if T (I) in ' ' | ASCII.HT then
                     Sp := I;
                     exit;
                  end if;
               end loop;
               if Sp = 0 then
                  P.Name := To_Unbounded_String (T);
               else
                  P.Name := To_Unbounded_String (T (T'First .. Sp - 1));
                  declare
                     Rest : constant String := Trim (T (Sp + 1 .. T'Last));
                  begin
                     if Rest'Length < 3 or else Rest (Rest'First .. Rest'First + 1) /= "in"
                     then
                        Fail ("`" & Head & "`: after the parameter `"
                              & To_String (P.Name) & "` write `in` and its domain, "
                              & "`" & To_String (P.Name) & " in 1..17` or `"
                              & To_String (P.Name) & " in ""a"" | ""b""`");
                     end if;
                     Read_Domain (Trim (Rest (Rest'First + 2 .. Rest'Last)), P,
                                  Head, 0);
                  end;
               end if;
            end;
         end if;
         return P;
      end Parse_Param;

      ---------------------------------------------------------------------
      --  Values
      ---------------------------------------------------------------------

      function Lookup
        (B : Binding_Vectors.Vector; Name : String; Found : out Boolean)
         return Value
      is
      begin
         for X of B loop
            if To_String (X.Name) = Name then
               Found := True;
               return X.Val;
            end if;
         end loop;
         Found := False;
         return (V_Name, 0, To_Unbounded_String (Name));
      end Lookup;

      procedure Make_Instance
        (Base : String; Vals : Value_Vectors.Vector; Name : out U;
         Via : String);

      --  True when the argument is what Eval reads as a value: a number, a quoted
      --  word, a rule name or a use of a parameterised rule, with `+` and `-`
      --  between them and parentheses around.  Anything else is a pattern.  An
      --  argument that stops short is left to Eval, which says so.
      function Is_Value (S : String) return Boolean is
         Pos : Natural := S'First;

         procedure Skip is
         begin
            while Pos <= S'Last and then S (Pos) in ' ' | ASCII.HT loop
               Pos := Pos + 1;
            end loop;
         end Skip;

         function Expr return Boolean;

         function Term return Boolean is
         begin
            Skip;
            if Pos > S'Last then
               return True;
            elsif S (Pos) = '(' then
               Pos := Pos + 1;
               if not Expr then
                  return False;
               end if;
               Skip;
               if Pos > S'Last or else S (Pos) /= ')' then
                  return False;
               end if;
               Pos := Pos + 1;
               return True;
            elsif S (Pos) = '"' then
               Pos := Pos + 1;
               while Pos <= S'Last and then S (Pos) /= '"' loop
                  Pos := Pos + 1;
               end loop;
               Pos := Pos + 1;
               return True;
            elsif S (Pos) in '0' .. '9' then
               while Pos <= S'Last and then S (Pos) in '0' .. '9' loop
                  Pos := Pos + 1;
               end loop;
               return True;
            elsif S (Pos) in 'a' .. 'z' | 'A' .. 'Z' | '_' then
               while Pos <= S'Last
                 and then S (Pos) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9'
                                     | '_' | '-' | '.'
               loop
                  Pos := Pos + 1;
               end loop;
               if Pos <= S'Last and then S (Pos) = '(' then
                  declare
                     Depth : Natural := 0;
                  begin
                     while Pos <= S'Last loop
                        if S (Pos) = '(' then
                           Depth := Depth + 1;
                        elsif S (Pos) = ')' then
                           Depth := Depth - 1;
                           if Depth = 0 then
                              Pos := Pos + 1;
                              exit;
                           end if;
                        end if;
                        Pos := Pos + 1;
                     end loop;
                  end;
               end if;
               return True;
            end if;
            return False;
         end Term;

         function Expr return Boolean is
         begin
            if not Term then
               return False;
            end if;
            loop
               Skip;
               exit when Pos > S'Last or else S (Pos) not in '+' | '-';
               Pos := Pos + 1;
               if not Term then
                  return False;
               end if;
            end loop;
            return True;
         end Expr;
      begin
         if not Expr then
            return False;
         end if;
         Skip;
         return Pos > S'Last;
      end Is_Value;

      --  Several white space characters outside quotes are one blank, and the
      --  ends have none: the same pattern written two ways is one argument.
      function Squeeze (S : String) return String is
         R    : U;
         In_Q : Boolean := False;
         Q    : Character := '"';
         Gap  : Boolean := False;
      begin
         for C of S loop
            if not In_Q and then C in ' ' | ASCII.HT then
               Gap := Length (R) > 0;
            else
               if Gap then
                  Append (R, ' ');
                  Gap := False;
               end if;
               Append (R, C);
               if In_Q then
                  In_Q := C /= Q;
               elsif C in '"' | ''' then
                  In_Q := True;
                  Q := C;
               end if;
            end if;
         end loop;
         return To_String (R);
      end Squeeze;

      --  The text of a pattern argument with the parameters of the rule that
      --  passes it put in: a number as its digits, a word in quotes, a rule
      --  name, a pattern in parentheses (inside the parentheses of a use, where
      --  names are in expressions and `-` is minus, as it is).
      function Ground (S : String; B : Binding_Vectors.Vector) return String is
         R       : U;
         I       : Natural := S'First;
         Calls   : Natural := 0;
         Is_Use  : Boolean := False;
         function Word_Char (C : Character) return Boolean is
           (C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_');
      begin
         while I <= S'Last loop
            if S (I) in '"' | ''' then
               declare
                  J : Natural := I + 1;
               begin
                  while J <= S'Last and then S (J) /= S (I) loop
                     J := J + 1;
                  end loop;
                  Append (R, S (I .. Natural'Min (J, S'Last)));
                  I := J + 1;
               end;
            elsif S (I) = '%' or else S (I) in '0' .. '9' then
               --  %x41, %d13.10, 3DIGIT: not names
               declare
                  J : Natural := I + 1;
               begin
                  while J <= S'Last and then (Word_Char (S (J)) or else S (J) in '.' | '-')
                  loop
                     J := J + 1;
                  end loop;
                  Append (R, S (I .. J - 1));
                  I := J;
               end;
            elsif S (I) in 'a' .. 'z' | 'A' .. 'Z' | '_' then
               declare
                  J     : Natural := I;
                  Found : Boolean;
               begin
                  while J <= S'Last
                    and then (Word_Char (S (J)) or else (Calls = 0 and then S (J) = '-'))
                  loop
                     J := J + 1;
                  end loop;
                  Is_Use := J <= S'Last and then S (J) = '(';
                  declare
                     V : constant Value := Lookup (B, S (I .. J - 1), Found);
                  begin
                     if not Found or else Is_Use then
                        Append (R, S (I .. J - 1));
                     elsif V.Kind = V_Pat and then Calls = 0 then
                        Append (R, "(" & To_String (V.Text) & ")");
                     else
                        Append (R, Text_Of (V));
                     end if;
                  end;
                  I := J;
               end;
            else
               if S (I) = '(' and then (Is_Use or else Calls > 0) then
                  Calls := Calls + 1;
               elsif S (I) = ')' and then Calls > 0 then
                  Calls := Calls - 1;
               end if;
               Is_Use := False;
               Append (R, S (I));
               I := I + 1;
            end if;
         end loop;
         return To_String (R);
      end Ground;

      --  Read the text of a pattern argument.  No_Case: its literals ignore
      --  case, as the use it is in was written in a file that says so.
      function Parse_Text
        (Text : String; No_Case : Boolean; Where : String)
         return Element_Vectors.Vector
      is
         Saved   : constant Boolean := File_No_Case;
         P       : Parser;
         Result  : Element_Vectors.Vector;
         Stopped : Boolean;
      begin
         File_No_Case := No_Case;
         P.Toks := Lex (Text);
         Result := Parse_Alternation (P);
         File_No_Case := Saved;
         Stopped := Cur (P).Kind /= T_EOF;
         if Stopped then
            Fail (Where & ": the argument `" & Text & "` is not a pattern: a `)` "
                  & "or `]` has no opening one before it");
         end if;
         return Result;
      exception
         when E : Parse_Error =>
            File_No_Case := Saved;
            Fail (Where & ": the argument `" & Text & "` is not a pattern: "
                  & Trim (Ada.Exceptions.Exception_Message (E)));
            return Result;
      end Parse_Text;

      --  `("SIZE" "ERROR")` and `"SIZE" "ERROR"` are one pattern: a pair of
      --  parentheses round all of it is the group the body puts it in anyway.
      function Unwrap (S : String) return String is
         Depth : Natural := 0;
         In_Q  : Boolean := False;
         Q     : Character := '"';
      begin
         if S'Length < 2 or else S (S'First) /= '(' or else S (S'Last) /= ')' then
            return S;
         end if;
         for I in S'Range loop
            if In_Q then
               In_Q := S (I) /= Q;
            elsif S (I) in '"' | ''' then
               In_Q := True;
               Q := S (I);
            elsif S (I) = '(' then
               Depth := Depth + 1;
            elsif S (I) = ')' then
               Depth := Depth - 1;
               if Depth = 0 then
                  return (if I = S'Last then Unwrap (Squeeze (S (S'First + 1 .. S'Last - 1)))
                          else S);
               end if;
            end if;
         end loop;
         return S;
      end Unwrap;

      function Pattern_Value
        (S : String; B : Binding_Vectors.Vector; Where : String) return Value
      is
         T : constant String := Unwrap (Squeeze (Ground (S, B)));
      begin
         if Parse_Text (T, Arg_No_Case, Where).Is_Empty then
            Fail (Where & ": the argument is empty; write a value, a rule name "
                  & "or a pattern");
         end if;
         return (V_Pat, (if Arg_No_Case then 1 else 0), To_Unbounded_String (T));
      end Pattern_Value;

      --  An argument: a number (+ and - over numbers, parentheses), a quoted word,
      --  a rule name, or a use of a parameterised rule; or, when it is none of
      --  those, a pattern (`"SIZE" "ERROR"`, `"A" | "B"`).
      function Eval
        (Text : String; B : Binding_Vectors.Vector; Where : String) return Value
      is
         S : constant String := Trim (Text);
         Pos : Natural := S'First;

         procedure Skip is
         begin
            while Pos <= S'Last and then S (Pos) in ' ' | ASCII.HT loop
               Pos := Pos + 1;
            end loop;
         end Skip;

         function Expr return Value;

         function Term return Value is
            R : Value;
         begin
            Skip;
            if Pos > S'Last then
               Fail (Where & ": the argument `" & S & "` ends too soon");
            elsif S (Pos) = '(' then
               Pos := Pos + 1;
               R := Expr;
               Skip;
               if Pos > S'Last or else S (Pos) /= ')' then
                  Fail (Where & ": the argument `" & S & "` has a `(` "
                        & "with no `)`");
               end if;
               Pos := Pos + 1;
               return R;
            elsif S (Pos) = '"' then
               declare
                  F : constant Natural := Pos + 1;
               begin
                  Pos := F;
                  while Pos <= S'Last and then S (Pos) /= '"' loop
                     Pos := Pos + 1;
                  end loop;
                  if Pos > S'Last then
                     Fail (Where & ": the word in `" & S & "` has no closing `""`");
                  end if;
                  Pos := Pos + 1;
                  return (V_Lit, 0, To_Unbounded_String (S (F .. Pos - 2)));
               end;
            elsif S (Pos) in '0' .. '9' then
               declare
                  F : constant Natural := Pos;
               begin
                  while Pos <= S'Last and then S (Pos) in '0' .. '9' loop
                     Pos := Pos + 1;
                  end loop;
                  return (V_Int, Long_Long_Integer'Value (S (F .. Pos - 1)),
                          Null_Unbounded_String);
               end;
            elsif S (Pos) in 'a' .. 'z' | 'A' .. 'Z' | '_' then
               declare
                  F : constant Natural := Pos;
                  Found : Boolean;
               begin
                  while Pos <= S'Last
                    and then (S (Pos) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9'
                              | '_' | '-' | '.')
                  loop
                     Pos := Pos + 1;
                  end loop;
                  if Pos <= S'Last and then S (Pos) = '(' then
                     --  a use of a parameterised rule inside the argument
                     declare
                        Depth : Natural := 0;
                        Start : constant Natural := F;
                     begin
                        while Pos <= S'Last loop
                           if S (Pos) = '(' then
                              Depth := Depth + 1;
                           elsif S (Pos) = ')' then
                              Depth := Depth - 1;
                              if Depth = 0 then
                                 Pos := Pos + 1;
                                 exit;
                              end if;
                           end if;
                           Pos := Pos + 1;
                        end loop;
                        declare
                           Call : constant String := S (Start .. Pos - 1);
                           Args : constant Text_Vectors.Vector := Split (Args_Of (Call));
                           Vals : Value_Vectors.Vector;
                           Nm   : U;
                        begin
                           for A of Args loop
                              Vals.Append (Eval (To_String (A), B, Where));
                           end loop;
                           Make_Instance (Base_Of (Call), Vals, Nm, Where);
                           return (V_Name, 0, Nm);
                        end;
                     end;
                  end if;
                  declare
                     V : constant Value := Lookup (B, S (F .. Pos - 1), Found);
                  begin
                     return V;
                  end;
               end;
            else
               Fail (Where & ": `" & S (Pos .. S'Last) & "` is not an argument "
                     & "(a number, a quoted word, or a rule)");
               return (V_Name, 0, Null_Unbounded_String);
            end if;
         end Term;

         function Expr return Value is
            L : Value := Term;
         begin
            loop
               Skip;
               exit when Pos > S'Last or else S (Pos) not in '+' | '-';
               declare
                  Op : constant Character := S (Pos);
                  R  : Value;
               begin
                  Pos := Pos + 1;
                  R := Term;
                  if Op = '+' and then L.Kind = V_Lit and then R.Kind = V_Lit then
                     --  the join of two words is one word
                     Append (L.Text, R.Text);
                  else
                     if L.Kind /= V_Int or else R.Kind /= V_Int then
                        Fail (Where & ": `" & S & "`: `" & Op & "` is between "
                              & "numbers"
                              & (if Op = '+' and then (L.Kind = V_Lit or else R.Kind = V_Lit)
                                 then " or between two quoted words (it joins them)"
                                 else "")
                              & ", and `" & Text_Of (L) & "` or `" & Text_Of (R)
                              & "` is not one");
                     end if;
                     L.Int := (if Op = '+' then L.Int + R.Int else L.Int - R.Int);
                  end if;
               end;
            end loop;
            return L;
         end Expr;

         Plain : constant Boolean := Is_Value (S);
         V     : constant Value :=
           (if Plain then Expr else Pattern_Value (S, B, Where));
      begin
         if Plain then
            Skip;
            if Pos <= S'Last then
               Fail (Where & ": `" & S (Pos .. S'Last) & "` follows the "
                     & "argument `" & S (S'First .. Pos - 1) & "` and is not "
                     & "part of it");
            end if;
         end if;
         return V;
      end Eval;

      ---------------------------------------------------------------------
      --  Elements: copy, with the parameters put in and the uses made
      ---------------------------------------------------------------------

      function Subst
        (V : Element_Vectors.Vector; B : Binding_Vectors.Vector;
         In_Rule : String) return Element_Vectors.Vector;

      function Number_Use_Ok
        (Base : String; Vals : Long_Long_Integer_Array) return Boolean;
      function Number_Names_Of (Base : String) return String;

      --  An argument of a rule whose parameters are numbers worked out while
      --  parsing, with the names of this rule's own (compile-time) parameters
      --  replaced by their numbers.
      function Bound_Text (S : String; B : Binding_Vectors.Vector) return String is
         R : U;
         I : Natural := S'First;
      begin
         while I <= S'Last loop
            if S (I) in 'a' .. 'z' | 'A' .. 'Z' | '_' then
               declare
                  J     : Natural := I;
                  Found : Boolean;
               begin
                  while J <= S'Last
                    and then S (J) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_'
                  loop
                     J := J + 1;
                  end loop;
                  declare
                     V : constant Value := Lookup (B, S (I .. J - 1), Found);
                  begin
                     if Found and then V.Kind = V_Int then
                        Append (R, Img (V.Int));
                     else
                        Append (R, S (I .. J - 1));
                     end if;
                  end;
                  I := J;
               end;
            else
               Append (R, S (I));
               I := I + 1;
            end if;
         end loop;
         return To_String (R);
      end Bound_Text;

      --  A name that is a literal join (Parse_Join): a `+` outside quotes and
      --  parentheses.  No rule name has one.
      function Is_Join (T : String) return Boolean is
         In_Q  : Boolean := False;
         Depth : Natural := 0;
      begin
         for C of T loop
            if C = '"' then
               In_Q := not In_Q;
            elsif not In_Q then
               if C = '(' then
                  Depth := Depth + 1;
               elsif C = ')' and then Depth > 0 then
                  Depth := Depth - 1;
               elsif C = '+' and then Depth = 0 then
                  return True;
               end if;
            end if;
         end loop;
         return False;
      end Is_Join;

      --  The literal a join makes once the words of its parameters are known.
      function Join_Literal
        (E : Element_Access; B : Binding_Vectors.Vector; In_Rule : String)
         return Element_Access
      is
         Code   : constant String := To_String (E.Name);
         Fold   : constant Boolean :=
           Code'Length > 2 and then Code (Code'First .. Code'First + 1) = "%i";
         Text   : constant String :=
           (if Fold then Code (Code'First + 2 .. Code'Last) else Code);
         Parts  : Text_Vectors.Vector;
         Shown  : U;                   --  as written, for messages
         Joined : U;
         Start  : Natural := Text'First;
         In_Q   : Boolean := False;
      begin
         for I in Text'Range loop
            if Text (I) = '"' then
               In_Q := not In_Q;
            elsif Text (I) = '+' and then not In_Q then
               Parts.Append (To_Unbounded_String (Text (Start .. I - 1)));
               Start := I + 1;
            end if;
         end loop;
         Parts.Append (To_Unbounded_String (Text (Start .. Text'Last)));
         for Part of Parts loop
            Append (Shown, (if Length (Shown) > 0 then " + " else "") & To_String (Part));
         end loop;
         for Part of Parts loop
            declare
               W     : constant String := To_String (Part);
               Found : Boolean;
               Head  : constant String :=
                 "rule `" & In_Rule & "`: `" & To_String (Shown)
                 & "`: only quoted literals and word parameters can be joined";
            begin
               if W (W'First) = '"' then
                  Append (Joined, W (W'First + 1 .. W'Last - 1));
               else
                  declare
                     V : constant Value := Lookup (B, W, Found);
                  begin
                     if not Found then
                        Fail (Head & ", and `" & W & "` "
                              & (if Slot_Of (In_Rule, W) >= 0
                                 then "is a number the parser works out as it reads, "
                                      & "not a word"
                                 else "is not a parameter of this rule (a parameter "
                                      & "ranges over words, `K in ""IF"" | ""ADD""`, "
                                      & "or is given a quoted word)"));
                     end if;
                     case V.Kind is
                        when V_Lit =>
                           Append (Joined, V.Text);
                        when V_Int =>
                           Fail (Head & ", and `" & W & "` is the number "
                                 & Img (V.Int) & ", not a word");
                        when V_Name =>
                           Fail (Head & ", and `" & W & "` is the rule name `"
                                 & To_String (V.Text) & "`, not a word");
                        when V_Pat =>
                           Fail (Head & ", and `" & W & "` is the pattern `"
                                 & To_String (V.Text) & "`, not a word");
                     end case;
                  end;
               end if;
            end;
         end loop;
         return new Element'
           (Kind => Literal, Min => E.Min, Max => E.Max, Lit => Joined,
            No_Case => Fold and then Has_Letter (Joined),
            Has_Value => False, Value => 0);
      end Join_Literal;

      --  What a lookahead holds is literals, rules and alternatives of those.  A pattern argument
      --  puts a group where its parameter stood (`!( X / "&" )` called with `space / DQUOTE`), so
      --  the group's alternatives are spread over the branches it stands in: `( a / b ) c` is
      --  `a c / b c`.  (The lookahead succeeds if any branch matches, so the kind of `/` is moot.)
      package Branch_Lists is new Ada.Containers.Vectors
        (Index_Type => Positive, Element_Type => Element_Vectors.Vector,
         "=" => Element_Vectors."=");

      function Look_Branches (V : Element_Vectors.Vector) return Branch_Lists.Vector is
         Done : Branch_Lists.Vector;
         Cur  : Branch_Lists.Vector;
      begin
         Cur.Append (Element_Vectors.Empty_Vector);
         for E of V loop
            if E.Kind = Alt then
               for C of Cur loop
                  Done.Append (C);
               end loop;
               Cur.Clear;
               Cur.Append (Element_Vectors.Empty_Vector);
            elsif E.Kind = Group and then E.Min = 1 and then E.Max = 1 then
               declare
                  Inner : constant Branch_Lists.Vector := Look_Branches (E.Items);
                  Next  : Branch_Lists.Vector;
               begin
                  for C of Cur loop
                     for I of Inner loop
                        declare
                           Joined : Element_Vectors.Vector := C;
                        begin
                           Joined.Append (I);
                           Next.Append (Joined);
                        end;
                     end loop;
                  end loop;
                  Cur := Next;
               end;
            else
               for K in 1 .. Natural (Cur.Length) loop
                  declare
                     Grown : Element_Vectors.Vector := Cur (K);
                  begin
                     Grown.Append (E);
                     Cur.Replace_Element (K, Grown);
                  end;
               end loop;
            end if;
         end loop;
         for C of Cur loop
            Done.Append (C);
         end loop;
         return Done;
      end Look_Branches;

      function Flat_Look (V : Element_Vectors.Vector) return Element_Vectors.Vector is
         Result : Element_Vectors.Vector;
         First  : Boolean := True;
      begin
         if not (for some E of V => E.Kind = Group) then
            return V;
         end if;
         for Br of Look_Branches (V) loop
            if not First then
               Result.Append (new Element'(Kind => Alt, Min => 1, Max => 1, Guard => 0,
                                           Union => False));
            end if;
            First := False;
            Result.Append (Br);
         end loop;
         return Result;
      end Flat_Look;

      function Subst_One
        (E : Element_Access; B : Binding_Vectors.Vector; In_Rule : String)
         return Element_Access
      is
      begin
         case E.Kind is
            when Name =>
               declare
                  T : constant String := To_String (E.Name);
                  Found : Boolean;
               begin
                  if Is_Join (T) then
                     return Join_Literal (E, B, In_Rule);
                  end if;
                  if Is_Call (T) and then Frame_Table.Contains (Base_Of (T)) then
                     --  A rule whose parameters are numbers worked out while
                     --  parsing: it is not made in as many copies as there are
                     --  values; the use keeps its arguments for the parser.
                     declare
                        Base : constant String := Base_Of (T);
                        Args : constant Text_Vectors.Vector := Split (Args_Of (T));
                        X    : constant Element_Access := new Element'(E.all);
                        Text : U;
                     begin
                        if Natural (Args.Length) /= Frame_Of (Base).Arity then
                           Fail ("rule `" & In_Rule & "`: `" & T & "`: `" & Base
                                 & "` takes " & Img (Long_Long_Integer (Frame_Of (Base).Arity))
                                 & " argument(s), this gives "
                                 & Img (Long_Long_Integer (Args.Length)));
                        end if;
                        for A of Args loop
                           if Length (Text) > 0 then
                              Append (Text, ", ");
                           end if;
                           Append (Text, Bound_Text (To_String (A), B));
                        end loop;
                        --  numbers written out are checked against the clauses now
                        declare
                           Lits : Long_Long_Integer_Array (1 .. Natural (Args.Length));
                           All_Lit : Boolean := True;
                           K : Natural := 0;
                        begin
                           for A of Args loop
                              K := K + 1;
                              declare
                                 W : constant String := Trim (Bound_Text (To_String (A), B));
                              begin
                                 if W'Length > 0
                                   and then (for all C of W => C in '0' .. '9')
                                 then
                                    Lits (K) := Long_Long_Integer'Value (W);
                                 else
                                    All_Lit := False;
                                 end if;
                              end;
                           end loop;
                           if All_Lit and then not Number_Use_Ok (Base, Lits) then
                              Fail ("rule `" & In_Rule & "`, `" & T & "`: "
                                    & Img (Lits (1)) & " is outside the domain of "
                                    & Number_Names_Of (Base) & " in `" & Base
                                    & "`; no clause of it takes these numbers");
                           end if;
                        end;
                        X.Name := To_Unbounded_String (Base);
                        X.Args := Text;
                        return X;
                     end;
                  elsif Is_Call (T) then
                     declare
                        Args : constant Text_Vectors.Vector := Split (Args_Of (T));
                        Vals : Value_Vectors.Vector;
                        Nm   : U;
                        X    : constant Element_Access := new Element'(E.all);
                     begin
                        Arg_No_Case := (for some S of Fold_Sites => S = E);
                        for A of Args loop
                           Vals.Append (Eval (To_String (A), B, "rule `" & In_Rule & "`, `" & T & "`"));
                        end loop;
                        Make_Instance (Base_Of (T), Vals, Nm, "rule `" & In_Rule & "`, `" & T & "`");
                        X.Name := Nm;
                        return X;
                     end;
                  end if;
                  declare
                     V : constant Value := Lookup (B, T, Found);
                  begin
                     if not Found then
                        return new Element'(E.all);
                     end if;
                     case V.Kind is
                        when V_Name =>
                           declare
                              X : constant Element_Access := new Element'(E.all);
                           begin
                              X.Name := V.Text;
                              return X;
                           end;
                        when V_Lit =>
                           return new Element'
                             (Kind => Literal, Min => E.Min, Max => E.Max,
                              Lit => V.Text,
                              No_Case => Has_Letter (V.Text) and then (for some S of Fold_Sites => S = E),
                              Has_Value => False, Value => 0);
                        when V_Pat =>
                           --  the pattern, in a group, where the parameter stood
                           return new Element'
                             (Kind => Group, Min => E.Min, Max => E.Max,
                              Items => Subst (Parse_Text (To_String (V.Text), V.Int = 1,
                                                          "rule `" & In_Rule & "`"),
                                              Binding_Vectors.Empty_Vector, In_Rule));
                        when V_Int =>
                           Fail ("rule `" & In_Rule & "`: `" & T & "` is the "
                                 & "number " & Img (V.Int) & ", and a number "
                                 & "can be an argument (`op(" & T & ")`) but "
                                 & "not stand where a rule is");
                     end case;
                  end;
               end;
            when Group =>
               declare
                  X : constant Element_Access := new Element'(E.all);
               begin
                  X.Items := Subst (E.Items, B, In_Rule);
                  return X;
               end;
            when Negation =>
               declare
                  X : constant Element_Access := new Element'(E.all);
               begin
                  X.Operand := Subst (E.Operand, B, In_Rule);
                  return X;
               end;
            when Block =>
               declare
                  X : constant Element_Access := new Element'(E.all);
               begin
                  X.Look := Subst (E.Look, B, In_Rule);
                  if E.Op = B_Yield then
                     --  a parameter named by the template, in a rule made for one value: the number, as text
                     for Part of X.Parts loop
                        if Part.Kind = Part_Param then
                           declare
                              Found : Boolean;
                              V     : constant Value := Lookup (B, To_String (Part.Text), Found);
                           begin
                              --  unbound here in a rule that is run: the number is read from its frame
                              if Found then
                                 if V.Kind /= V_Int then
                                    Fail ("rule `" & In_Rule & "`: the `->` template names `" & To_String (Part.Text)
                                          & "`, which is not a number parameter");
                                 end if;
                                 Part := (Kind => Part_Lit,
                                          Text => Part.Indent & Img (V.Int)
                                                  & (if Part.Standalone and then Part.Newline then [1 => ASCII.LF] else ""),
                                          Line => Part.Line, others => <>);
                              end if;
                           end;
                        end if;
                     end loop;
                  end if;
                  if E.Op in B_Not | B_And then
                     X.Look := Flat_Look (X.Look);
                  end if;
                  if E.Op in B_Bind | B_Test | B_Not_Test then
                     --  a context named by a parameter: the value is its name
                     declare
                        Found : Boolean;
                        V     : constant Value := Lookup (B, To_String (E.Ctx), Found);
                     begin
                        if Found then
                           if V.Kind = V_Int then
                              Fail ("rule `" & In_Rule & "`: `" & To_String (E.Ctx)
                                    & "` is a number, and a context is a name");
                           elsif V.Kind = V_Pat then
                              Fail ("rule `" & In_Rule & "`: `" & To_String (E.Ctx)
                                    & "` is the pattern `" & To_String (V.Text)
                                    & "`, and a context is a name: give a plain "
                                    & "name or a quoted word for it");
                           end if;
                           X.Ctx := V.Text;
                        end if;
                     end;
                  end if;
                  return X;
               end;
            when others =>
               return new Element'(E.all);
         end case;
         return null;
      end Subst_One;

      function Subst
        (V : Element_Vectors.Vector; B : Binding_Vectors.Vector;
         In_Rule : String) return Element_Vectors.Vector
      is
         R : Element_Vectors.Vector;
      begin
         for E of V loop
            R.Append (Subst_One (E, B, In_Rule));
         end loop;
         return R;
      end Subst;

      ---------------------------------------------------------------------
      --  Instances
      ---------------------------------------------------------------------

      function Domain_Text (P : Param) return String is
         R : U;
      begin
         case P.Domain is
            when D_None =>
               return "any";
            when D_Set =>
               return "one of the words listed";
            when D_Range =>
               for S of P.Spans loop
                  if Length (R) > 0 then
                     Append (R, ", ");
                  end if;
                  Append (R, Img (S.Lo) & (if S.Hi = S.Lo then ""
                                           else " .. " & Img (S.Hi)));
               end loop;
               return To_String (R);
         end case;
      end Domain_Text;

      function Chain return String is
         R : U;
      begin
         for F of Stack loop
            Append (R, "`" & To_String (F.Name) & "` -> ");
         end loop;
         return To_String (R);
      end Chain;

      procedure Make_Instance
        (Base : String; Vals : Value_Vectors.Vector; Name : out U;
         Via : String)
      is
         Best      : Natural := 0;
         Best_Rank : Integer := -1;
         Arity     : Natural := 0;
         Any       : Boolean := False;
         Why       : U;
         C         : constant String := Call_Text (Base, Vals);
         --  what tells two uses apart: a pattern written under `%i` is not the
         --  same use as the same pattern written without it
         Key       : constant String :=
           (if (for some V of Vals => V.Kind = V_Pat) then "P" else "L") & C
           & (if (for some V of Vals => V.Kind = V_Pat and then V.Int = 1)
              then " %i" else "");

         --  Two patterns can have the same words (`"A_B"` and `"A" "B"`): the
         --  later one is told apart with a number.
         function Unique return String is
            N0 : constant String := Instance_Name (Base, Vals);
            K  : Natural := 1;
         begin
            loop
               declare
                  N : constant String := (if K = 1 then N0 else N0 & "_" & Img (Long_Long_Integer (K)));
               begin
                  if not Made_Key.Contains (N) or else Made_Key.Element (N) = Key
                    or else (Key (Key'First) = 'L'
                             and then Made_Key.Element (N) (Made_Key.Element (N)'First) = 'L')
                  then
                     return N;
                  end if;
                  K := K + 1;
               end;
            end loop;
         end Unique;

         N         : constant String := Unique;
      begin
         Name := To_Unbounded_String (N);
         if Hidden_Bases.Contains (Base) then
            Hidden_Rules.Include (N);
         end if;
         if (for some V of Vals => V.Kind in V_Pat | V_Lit) then
            Pat_Instances.Include (N);
         end if;
         if Phrase_Bases.Contains (Base) then
            Phrase_Bases.Include (N);          --  `phrase phrases`: every instance of the hyperrule skips white space
            Phrase_Used.Include (Base);
         end if;
         for I in 1 .. Natural (Templates.Length) loop
            declare
               T : constant Template := Templates (I);
            begin
               if To_String (T.Base) = Base then
                  Any := True;
                  Arity := Natural (T.Params.Length);
                  if Natural (T.Params.Length) /= Natural (Vals.Length) then
                     Fail (Via & ": `" & Base & "` takes "
                           & Img (Long_Long_Integer (T.Params.Length))
                           & " argument(s), `" & To_String (T.Head) & "`; this "
                           & "gives " & Img (Long_Long_Integer (Vals.Length))
                           & ": " & C);
                  end if;
               end if;
            end;
         end loop;
         if not Any then
            Fail (Via & ": no parameterised rule `" & Base & "` is "
                  & "defined; write `" & Base & "(X) = ...`");
         end if;
         if Made.Contains (N) then
            return;
         end if;
         --  the clause that matches, and of those the one with most constants
         for I in 1 .. Natural (Templates.Length) loop
            declare
               T  : constant Template := Templates (I);
               Ok : Boolean := To_String (T.Base) = Base;
               Rank : Integer := 0;
            begin
               if Ok then
                  for K in 1 .. Arity loop
                     declare
                        P : constant Param := T.Params (K);
                        V : constant Value := Vals (K);
                     begin
                        if P.Is_Const then
                           if V.Kind /= P.Const.Kind or else V.Int /= P.Const.Int
                             or else V.Text /= P.Const.Text
                           then
                              Ok := False;
                           else
                              Rank := Rank + 1;
                           end if;
                        elsif P.Domain = D_Range then
                           if V.Kind /= V_Int then
                              Ok := False;
                              Why := To_Unbounded_String
                                ("`" & Text_Of (V) & "` is not a number, and "
                                 & To_String (P.Name) & " in `"
                                 & To_String (T.Head) & "` is one");
                           elsif not In_Spans (P, V.Int) then
                              Ok := False;
                              Why := To_Unbounded_String
                                (Img (V.Int) & " is outside the domain of "
                                 & To_String (P.Name) & " in `"
                                 & To_String (T.Head) & "` (" & Domain_Text (P)
                                 & ")");
                           end if;
                        elsif P.Domain = D_Set then
                           if V.Kind /= V_Lit
                             or else not (for some W of P.Words => W = V.Text)
                           then
                              Ok := False;
                              Why := To_Unbounded_String
                                ("`" & Text_Of (V) & "` is not one of the words "
                                 & To_String (P.Name) & " in `"
                                 & To_String (T.Head) & "` allows");
                           end if;
                        end if;
                     end;
                  end loop;
                  if Ok and then Rank > Best_Rank then
                     Best := I;
                     Best_Rank := Rank;
                  end if;
               end if;
            end;
         end loop;
         if Best = 0 then
            Fail (Via & ": `" & C & "`: "
                  & (if Why /= Null_Unbounded_String then To_String (Why)
                     else "no clause of `" & Base & "` has these arguments")
                  & ".  " & Chain
                  & "A use of a parameterised rule must be in the domain of its "
                  & "parameters (or have a clause of its own for the value "
                  & "that is outside, one that does not use the next one)");
         end if;
         --  a chain of uses of the same rule must not grow
         for F of Stack loop
            if To_String (F.Base) = Base and then Size_Of (Vals) > F.Size then
               Fail (Via & ": `" & To_String (F.Name) & "` needs `" & C
                     & "`, which is `" & Base & "` with a bigger argument, and "
                     & "that needs a bigger one again: there is no finite set "
                     & "of instances.  " & Chain & "`" & C & "` ...  A "
                     & "parameterised rule may use itself only with an "
                     & "argument that comes from a finite set (a number in a "
                     & "domain, a word from a list, or the same rule)");
            end if;
         end loop;
         if Natural (Made.Length) >= Limit then
            Fail (Via & ": more than" & Integer'Image (Limit) & " instances "
                  & "of parameterised rules are needed; " & Chain & "`" & C & "`");
         end if;
         --  put the arguments in, and make the rule
         declare
            T : constant Template := Templates (Best);
            B : Binding_Vectors.Vector;
            R : Rule := T.R;
         begin
            for K in 1 .. Arity loop
               if not T.Params (K).Is_Const then
                  B.Append (Binding'(Name => T.Params (K).Name, Val => Vals (K)));
               end if;
            end loop;
            Made.Insert (N, 1);
            Made_Key.Insert (N, Key);
            Stack.Append (Frame'(Base => To_Unbounded_String (Base),
                                 Name => To_Unbounded_String (N),
                                 Size => Size_Of (Vals)));
            R.Name := To_Unbounded_String (N);
            declare
               Saved : constant Boolean := Arg_No_Case;
            begin
               R.Pattern := Subst (T.R.Pattern, B, N);
               Arg_No_Case := Saved;
            end;
            Instances.Append (R);
            Stack.Delete_Last;
         end;
      end Make_Instance;

      --  The values each rule made by Make_Number_Rule takes: for each clause, what
      --  each of its parameters must be (a constant, or spans; no spans for a
      --  parameter with no end), so a use with numbers written out is checked as
      --  the grammar is read.
      type Number_Test is record
         Is_Const : Boolean := False;
         Const    : Long_Long_Integer := 0;
         Open     : Boolean := True;        --  anything
         Spans    : Interval_Vectors.Vector;
      end record;
      package Test_Vectors is new Ada.Containers.Vectors (Positive, Number_Test);
      package Clause_Vectors is new Ada.Containers.Vectors
        (Positive, Test_Vectors.Vector, Test_Vectors."=");
      package Clause_Maps is new Ada.Containers.Indefinite_Ordered_Maps
        (String, Clause_Vectors.Vector, "<", Clause_Vectors."=");
      Number_Clauses : Clause_Maps.Map;
      package Name_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, String);
      Number_Names : Name_Maps.Map;      --  the slots of each, as written

      --  What a clause with one number parameter takes, and what it calls: kept
      --  until every such rule is known, then each call is checked against the
      --  clauses of what it calls.
      type Pending is record
         Param : U;
         Eff   : Interval_Vectors.Vector;     --  the numbers the clause is chosen for
         Text  : Element_Vectors.Vector;
         Base  : U;
      end record;
      package Pending_Vectors is new Ada.Containers.Vectors (Positive, Pending);
      Pendings : Pending_Vectors.Vector;

      function Test_Holds (T : Number_Test; V : Long_Long_Integer) return Boolean is
        (T.Open
         or else (if T.Is_Const then V = T.Const
                  else (for some S of T.Spans => V >= S.Lo and then V <= S.Hi)));

      procedure Make_Number_Rule
        (Base : String; Clauses : Template_Vectors.Vector)
      is
         A     : constant Natural := Natural (Clauses.First_Element.Params.Length);
         Names : array (1 .. A) of U;
         Order : Natural_Vectors.Vector;
         Rule0 : constant Rule := Clauses.First_Element.R;
         Pat   : Element_Vectors.Vector;
         Seen_Incs : Text_Vectors.Vector;
         Infos : Clause_Vectors.Vector;
         Slots : U;
         Rank  : array (1 .. Natural (Clauses.Length)) of Natural := [others => 0];
         Reached_All : Boolean := False;

         function Inc (T : Template) return String is
            Parts : Text_Vectors.Vector;
            R     : U;
         begin
            for K in 1 .. A loop
               declare
                  P : constant Param := T.Params (K);
                  Sl : constant String := "$" & Img (Long_Long_Integer (K - 1));
               begin
                  if P.Is_Const then
                     Parts.Append (To_Unbounded_String
                       ("(eq " & Sl & " " & Img (P.Const.Int) & ")"));
                  elsif P.Runtime then
                     null;     --  an open end: the number is not checked
                  else
                     declare
                        Any : U;
                        N   : Natural := 0;
                     begin
                        for Sp of P.Spans loop
                           N := N + 1;
                           Append (Any, (if N > 1 then " " else "")
                             & (if Sp.Hi = Long_Long_Integer'Last
                                then "(ge " & Sl & " " & Img (Sp.Lo) & ")"
                                else "(and (ge " & Sl & " " & Img (Sp.Lo)
                                     & ") (le " & Sl & " " & Img (Sp.Hi) & "))"));
                        end loop;
                        Parts.Append (To_Unbounded_String
                          (if N = 1 then To_String (Any) else "(or " & To_String (Any) & ")"));
                     end;
                  end if;
               end;
            end loop;
            if Parts.Is_Empty then
               return "";
            elsif Natural (Parts.Length) = 1 then
               return To_String (Parts.First_Element);
            end if;
            for X of Parts loop
               Append (R, " " & To_String (X));
            end loop;
            return "(and" & To_String (R) & ")";
         end Inc;

         function Info_Of (T : Template) return Test_Vectors.Vector is
            V : Test_Vectors.Vector;
         begin
            for P of T.Params loop
               declare
                  X : Number_Test;
               begin
                  if P.Is_Const then
                     X := (Is_Const => True, Const => P.Const.Int, Open => False, Spans => <>);
                  elsif P.Runtime then
                     X := (Is_Const => False, Const => 0, Open => True, Spans => <>);
                  else
                     X := (Is_Const => False, Const => 0, Open => False, Spans => P.Spans);
                  end if;
                  V.Append (X);
               end;
            end loop;
            return V;
         end Info_Of;
      begin
         --  the same name for the same place in every general clause
         for K in 1 .. A loop
            for T of Clauses loop
               if not T.Params (K).Is_Const then
                  if Names (K) = Null_Unbounded_String then
                     Names (K) := T.Params (K).Name;
                  elsif Names (K) /= T.Params (K).Name then
                     Fail ("`" & To_String (T.Head) & "`: the clauses of `" & Base
                           & "` name the parameter `" & To_String (Names (K))
                           & "` and `" & To_String (T.Params (K).Name)
                           & "`; give it one name");
                  end if;
               end if;
            end loop;
            if Names (K) = Null_Unbounded_String then
               Names (K) := To_Unbounded_String ("p" & Img (Long_Long_Integer (K)));
            end if;
            if K > 1 then
               Append (Slots, " ");
            end if;
            Append (Slots, Names (K));
         end loop;
         --  the clause with the most constants first; of equal ones, the first written
         for I in 1 .. Natural (Clauses.Length) loop
            for P of Clauses (I).Params loop
               if P.Is_Const then
                  Rank (I) := Rank (I) + 1;
               end if;
            end loop;
         end loop;
         for R_Level in reverse 0 .. A loop
            for I in 1 .. Natural (Clauses.Length) loop
               if Rank (I) = R_Level then
                  Order.Append (I);
               end if;
            end loop;
         end loop;
         for Idx of Order loop
            declare
               T    : constant Template := Clauses (Idx);
               Mine : constant String := Inc (T);
               Not_Earlier : U;
               Guard : U;
            begin
               if not Reached_All then
                  --  not what a clause before it takes
                  for E of Seen_Incs loop
                     Append (Not_Earlier, " " & To_String (E));
                  end loop;
                  if Length (Not_Earlier) > 0 then
                     Guard := To_Unbounded_String
                       (if Mine = ""
                        then "(not (or" & To_String (Not_Earlier) & "))"
                        else "(and " & Mine & " (not (or" & To_String (Not_Earlier) & ")))");
                  else
                     Guard := To_Unbounded_String (Mine);
                  end if;
                  if Mine = "" then
                     Reached_All := True;   --  takes everything the rest would
                  else
                     Seen_Incs.Append (To_Unbounded_String (Mine));
                  end if;
                  Infos.Append (Info_Of (T));
                  if not Pat.Is_Empty then
                     Pat.Append (new Element'(Kind => Alt, Min => 1, Max => 1,
                                              Guard => 0, Union => False));
                  end if;
                  --  a parameter named by a `->` template is read from the frame
                  for E of T.R.Pattern loop
                     if E.Kind = Block and then E.Op = B_Yield then
                        for Part of E.Parts loop
                           if Part.Kind = Part_Param then
                              for K in 1 .. A loop
                                 if Names (K) = Part.Text then
                                    Part.Arg := To_Unbounded_String (Img (Long_Long_Integer (K - 1)));
                                 end if;
                              end loop;
                           end if;
                        end loop;
                     end if;
                  end loop;
                  if Guard = Null_Unbounded_String then
                     for E of T.R.Pattern loop
                        Pat.Append (E);
                     end loop;
                  else
                     Pat.Append (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1,
                                              Op => B_Guard, Ctx => Guard,
                                              Path => <>, Id => 0, Look => <>,
                                              Code => <>));
                     Pat.Append (new Element'(Kind => Group, Min => 1, Max => 1,
                                              Items => T.R.Pattern));
                  end if;
               end if;
            end;
         end loop;
         declare
            X : Rule := Rule0;
         begin
            X.Name := To_Unbounded_String (Base);
            X.Pattern := Pat;
            Ordinary.Append (X);
         end;
         Frame_Table.Include
           (Base, (Slots => Slots, Arity => A, Shares => False));
         Number_Clauses.Include (Base, Infos);
         Number_Names.Include (Base, To_String (Slots));
         --  with one parameter: the numbers each clause is chosen for
         if A = 1 then
            declare
               Taken : Interval_Vectors.Vector;     --  by clauses before it
            begin
               for Idx of Order loop
                  declare
                     T    : constant Template := Clauses (Idx);
                     P    : constant Param := T.Params (1);
                     Eff  : Interval_Vectors.Vector;
                  begin
                     if P.Is_Const then
                        Taken.Append (Interval'(P.Const.Int, P.Const.Int));
                        Eff.Append (Interval'(P.Const.Int, P.Const.Int));
                     elsif not P.Runtime then
                        for Sp of P.Spans loop
                           --  the span without the points before-hand clauses took
                           declare
                              Cur : Interval_Vectors.Vector;
                           begin
                              Cur.Append (Sp);
                              for Tk of Taken loop
                                 declare
                                    Next : Interval_Vectors.Vector;
                                 begin
                                    for C of Cur loop
                                       if Tk.Hi < C.Lo or else Tk.Lo > C.Hi then
                                          Next.Append (C);
                                       else
                                          if Tk.Lo > C.Lo then
                                             Next.Append (Interval'(C.Lo, Tk.Lo - 1));
                                          end if;
                                          if Tk.Hi < C.Hi then
                                             Next.Append (Interval'(Tk.Hi + 1, C.Hi));
                                          end if;
                                       end if;
                                    end loop;
                                    Cur := Next;
                                 end;
                              end loop;
                              for C of Cur loop
                                 Eff.Append (C);
                              end loop;
                           end;
                        end loop;
                        for Sp of P.Spans loop
                           Taken.Append (Sp);
                        end loop;
                     end if;
                     if not P.Runtime then
                        Pendings.Append
                          (Pending'(Param => P.Name, Eff => Eff,
                                    Text => T.R.Pattern,
                                    Base => To_Unbounded_String (Base)));
                     end if;
                  end;
               end loop;
            end;
         end if;
      end Make_Number_Rule;

      function Number_Names_Of (Base : String) return String is
        (if Number_Names.Contains (Base) then Number_Names.Element (Base) else "");

      --  Is a use of Base with these numbers written out in some clause?
      function Number_Use_Ok
        (Base : String; Vals : Long_Long_Integer_Array) return Boolean is
      begin
         if not Number_Clauses.Contains (Base) then
            return True;
         end if;
         for Cl of Number_Clauses.Element (Base) loop
            if (for all K in Vals'Range => Test_Holds (Cl (K), Vals (K))) then
               return True;
            end if;
         end loop;
         return False;
      end Number_Use_Ok;
      --  Does every number a clause can pass on lie in the clauses of the rule it
      --  calls?  Of a use like `binary(n + 1)` in a clause chosen for n in 1 .. 3.
      procedure Check_Number_Calls is
         procedure Walk (Pn : Pending; V : Element_Vectors.Vector) is
         begin
            for E of V loop
               if E.Kind = Group then
                  Walk (Pn, E.Items);
               elsif E.Kind = Name and then Is_Call (To_String (E.Name)) then
                  declare
                     T    : constant String := To_String (E.Name);
                     Callee : constant String := Base_Of (T);
                     Arg  : constant String := Trim (Args_Of (T));
                     Param : constant String := To_String (Pn.Param);
                     Delta_V : Long_Long_Integer := 0;
                     Lit   : Boolean := False;
                     Ok    : Boolean := True;
                     P     : Natural := Arg'First;
                  begin
                     if Number_Clauses.Contains (Callee)
                       and then Natural (Number_Clauses.Element (Callee).First_Element.Length) = 1
                       and then Natural (Split (Args_Of (T)).Length) = 1
                     then
                        --  the argument: a number, the parameter, or the parameter
                        --  plus or minus a number
                        if Arg'Length > 0 and then (for all C of Arg => C in '0' .. '9') then
                           Lit := True;
                           Delta_V := Long_Long_Integer'Value (Arg);
                        elsif Arg'Length >= Param'Length
                          and then Arg (Arg'First .. Arg'First + Param'Length - 1) = Param
                        then
                           P := Arg'First + Param'Length;
                           while P <= Arg'Last and then Arg (P) = ' ' loop
                              P := P + 1;
                           end loop;
                           if P > Arg'Last then
                              Delta_V := 0;
                           elsif Arg (P) in '+' | '-' then
                              declare
                                 Sign : constant Long_Long_Integer :=
                                   (if Arg (P) = '+' then 1 else -1);
                                 Q : Natural := P + 1;
                              begin
                                 while Q <= Arg'Last and then Arg (Q) = ' ' loop
                                    Q := Q + 1;
                                 end loop;
                                 if Q <= Arg'Last and then (for all C of Arg (Q .. Arg'Last) => C in '0' .. '9') then
                                    Delta_V := Sign * Long_Long_Integer'Value (Arg (Q .. Arg'Last));
                                 else
                                    Ok := False;       --  another form: not looked at
                                 end if;
                              end;
                           else
                              Ok := False;
                           end if;
                        else
                           Ok := False;
                        end if;
                        if Ok then
                           declare
                              Callee_Clauses : constant Clause_Vectors.Vector :=
                                Number_Clauses.Element (Callee);
                              Open_Callee : constant Boolean :=
                                (for some Cl of Callee_Clauses => Cl.First_Element.Open);
                              Ranges : constant Interval_Vectors.Vector :=
                                (if Lit then Interval_Vectors.To_Vector (Interval'(Delta_V, Delta_V), 1)
                                 else Pn.Eff);
                           begin
                              if not Open_Callee then
                                 for R of Ranges loop
                                    for V0 in R.Lo .. Long_Long_Integer'Min (R.Hi, R.Lo + 100_000) loop
                                       declare
                                          X : constant Long_Long_Integer :=
                                            (if Lit then V0 else V0 + Delta_V);
                                       begin
                                          if not (for some Cl of Callee_Clauses =>
                                                    Test_Holds (Cl.First_Element, X))
                                          then
                                             Fail ("rule `" & To_String (Pn.Base) & "`, `" & T
                                                   & "`: " & Img (X) & " is outside the domain of "
                                                   & Number_Names.Element (Callee)
                                                   & " in `" & Callee & "`, and a clause that "
                                                   & "calls it with that number is chosen for "
                                                   & Param);
                                          end if;
                                       end;
                                       exit when Lit;
                                    end loop;
                                 end loop;
                              end if;
                           end;
                        end if;
                     end if;
                  end;
               end if;
            end loop;
         end Walk;
      begin
         for Pn of Pendings loop
            Walk (Pn, Pn.Text);
         end loop;
      end Check_Number_Calls;
   begin
      --  the templates, and the rules that are not
      for R of Rules loop
         if Is_Call (To_String (R.Name)) then
            declare
               H     : constant String := To_String (R.Name);
               T     : Template;
            begin
               T.Base := To_Unbounded_String (Base_Of (H));
               T.Head := To_Unbounded_String (H);
               T.R := R;
               for A of Split (Args_Of (H)) loop
                  T.Params.Append (Parse_Param (To_String (A), H));
               end loop;
               if T.Params.Is_Empty then
                  Fail ("`" & H & "`: a parameterised rule has at least one "
                        & "parameter");
               end if;
               --  the same names for the same place in every clause
               for Other of Templates loop
                  if Other.Base = T.Base
                    and then Natural (Other.Params.Length) /= Natural (T.Params.Length)
                  then
                     Fail ("`" & H & "` and `" & To_String (Other.Head)
                           & "` take different numbers of arguments");
                  end if;
               end loop;
               Templates.Append (T);
            end;
         else
            Ordinary.Append (R);
         end if;
      end loop;
      --  A rule whose parameters are all numbers is one rule, run in a frame of
      --  them, however many values the parameters take; its clauses are
      --  alternatives that each begin with a test of the numbers.
      declare
         Kept : Template_Vectors.Vector;
         Done : Key_Name_Sets.Set;

         function Is_Number_Param (P : Param) return Boolean is
           ((P.Is_Const and then P.Const.Kind = V_Int)
            or else (not P.Is_Const and then P.Domain = D_Range));
      begin
         for T0 of Templates loop
            declare
               Base : constant String := To_String (T0.Base);
               Mine : Template_Vectors.Vector;
               Eligible : Boolean := True;
            begin
               if Done.Contains (Base) then
                  null;
               else
                  Done.Insert (Base);
                  for T of Templates loop
                     if T.Base = T0.Base then
                        Mine.Append (T);
                        if not (for all P of T.Params => Is_Number_Param (P)) then
                           Eligible := False;
                        end if;
                     end if;
                  end loop;
                  if (for some T of Mine => (for some P of T.Params => P.Runtime))
                    and then not Eligible
                  then
                     Fail ("`" & To_String (T0.Head) & "`: a parameter that is a "
                           & "number worked out while parsing (`k in 0..`) goes "
                           & "with numbers; the other parameters of `" & Base
                           & "` are not");
                  end if;
                  declare
                     Open : constant Boolean :=
                       (for some T of Mine => (for some P of T.Params => P.Runtime));
                     --  a table: a few values, and a clause for particular ones
                     Small_Table : Boolean := False;
                  begin
                     if Eligible and then not Open then
                        declare
                           Has_Const : constant Boolean :=
                             (for some T of Mine => (for some P of T.Params => P.Is_Const));
                           Size : Long_Long_Integer := 1;
                        begin
                           for T of Mine loop
                              declare
                                 This : Long_Long_Integer := 1;
                              begin
                                 for P of T.Params loop
                                    if not P.Is_Const then
                                       declare
                                          Span_Total : Long_Long_Integer := 0;
                                       begin
                                          for Sp of P.Spans loop
                                             Span_Total := Span_Total + (Sp.Hi - Sp.Lo + 1);
                                          end loop;
                                          This := This * Long_Long_Integer'Max (1, Span_Total);
                                       end;
                                    end if;
                                 end loop;
                                 Size := Long_Long_Integer'Max (Size, This);
                              end;
                           end loop;
                           Small_Table := Has_Const and then Size <= 16;
                        end;
                     end if;
                     if not Eligible
                       or else (Params_Mode_Now = Expand)
                       or else (Params_Mode_Now = Auto and then Small_Table)
                     then
                        if Open then
                           Fail ("`" & To_String (T0.Head) & "`: `k in 0..` cannot be "
                                 & "expanded into a rule for each value");
                        end if;
                        for T of Mine loop
                           Kept.Append (T);
                        end loop;
                     else
                        Make_Number_Rule (Base, Mine);
                     end if;
                  end;
               end if;
            end;
         end loop;
         Templates := Kept;
         Check_Number_Calls;
      end;
      declare
         C : Domain_Maps.Cursor := Domain_Bodies.First;
      begin
         --  A domain nothing names is most likely a BNF rule in a file that does
         --  not say it is BNF.
         while Domain_Maps.Has_Element (C) loop
            declare
               N : constant String := Domain_Maps.Key (C);
            begin
               if not Domains_Used.Contains (N) then
                  Warn_Once ("domain:" & N, "",
                             "`" & N & " ::= " & Domain_Maps.Element (C)
                             & "` defines a domain, which no parameter uses "
                             & "(in hbnf `::=` is a metarule, `=` a rule).  If "
                             & "this was BNF, begin the file with the line "
                             & "`dialect bnf`");
               end if;
            end;
            Domain_Maps.Next (C);
         end loop;
      end;
      if Templates.Is_Empty and then Frame_Table.Is_Empty then
         --  a use with nothing to expand is still a mistake worth naming
         for R of Rules loop
            declare
               procedure Look (V : Element_Vectors.Vector) is
               begin
                  for E of V loop
                     if E.Kind = Name and then Is_Call (To_String (E.Name)) then
                        Fail ("rule `" & To_String (R.Name) & "`: `"
                              & To_String (E.Name) & "`: no parameterised rule `"
                              & Base_Of (To_String (E.Name)) & "` is defined; write `"
                              & Base_Of (To_String (E.Name)) & "(X) = ...`");
                     elsif E.Kind = Name and then Is_Join (To_String (E.Name)) then
                        --  a join with a name has a parameter to join; here
                        --  there are none, and Join_Literal says so
                        if Join_Literal (E, Binding_Vectors.Empty_Vector,
                                         To_String (R.Name)) = null
                        then
                           null;
                        end if;
                     elsif E.Kind = Group then
                        Look (E.Items);
                     end if;
                  end loop;
               end Look;
            begin
               Look (R.Pattern);
            end;
         end loop;
         return;
      end if;
      --  the uses in the rules that are not templates
      declare
         Plain : constant Rule_Vectors.Vector := Ordinary;
         Empty : Binding_Vectors.Vector;
      begin
         Ordinary.Clear;
         for R of Plain loop
            declare
               X : Rule := R;
            begin
               X.Pattern := Subst (R.Pattern, Empty, To_String (R.Name));
               Ordinary.Append (X);
            end;
         end loop;
      end;
      for R of Instances loop
         Ordinary.Append (R);
      end loop;
      Rules := Ordinary;
      --  The names `%col` and `%num` set join the numbers of the frame of the
      --  rule they stand in.
      for R of Rules loop
         declare
            F : Frame_Info := Frame_Of (To_String (R.Name));

            procedure Collect (V : Element_Vectors.Vector) is
            begin
               for E of V loop
                  if E.Kind = Block and then E.Op in B_Col | B_Num then
                     if Slot_Of (To_String (R.Name), To_String (E.Ctx)) < 0 then
                        if Length (F.Slots) > 0 then
                           Append (F.Slots, " ");
                        end if;
                        Append (F.Slots, E.Ctx);
                        Set_Frame (To_String (R.Name), F);
                     end if;
                  elsif E.Kind = Group then
                     Collect (E.Items);
                  end if;
               end loop;
            end Collect;
         begin
            if Length (F.Slots) > 0 and then not F.Shares then
               Collect (R.Pattern);
            end if;
         end;
      end loop;
      --  Every number a rule uses is one of its frame, and every use of a rule
      --  with a frame gives it its arguments.
      for R of Rules loop
         declare
            Owner : constant String := To_String (R.Name);

            --  Do the names in Expr all belong to the frame?
            procedure Names_In (Expr, Where : String) is
               I : Natural := Expr'First;
            begin
               while I <= Expr'Last loop
                  if Expr (I) in 'a' .. 'z' | 'A' .. 'Z' | '_' then
                     declare
                        J : Natural := I;
                     begin
                        while J <= Expr'Last
                          and then Expr (J) in 'a' .. 'z' | 'A' .. 'Z'
                                              | '0' .. '9' | '_'
                        loop
                           J := J + 1;
                        end loop;
                        if Slot_Of (Owner, Expr (I .. J - 1)) < 0 then
                           Fail ("rule `" & Owner & "`, " & Where & ": `"
                                 & Expr (I .. J - 1) & "` is not a number of "
                                 & "this rule: its parameters are ("
                                 & (if Length (Frame_Of (Owner).Slots) = 0
                                    then "none"
                                    else To_String (Frame_Of (Owner).Slots))
                                 & "), and `%col j` and `x %num j` add more");
                        end if;
                        I := J;
                     end;
                  else
                     I := I + 1;
                  end if;
               end loop;
            end Names_In;

            procedure Walk (V : Element_Vectors.Vector) is
            begin
               for E of V loop
                  if E.Kind = Name then
                     declare
                        C : constant Frame_Info := Frame_Of (To_String (E.Name));
                     begin
                        if Length (C.Slots) > 0 and then not C.Shares then
                           if Length (E.Args) = 0 and then C.Arity > 0 then
                              Fail ("rule `" & Owner & "`: `" & To_String (E.Name)
                                    & "` has parameters that are numbers; use it "
                                    & "with its arguments, `" & To_String (E.Name)
                                    & "(...)`");
                           end if;
                           Names_In (To_String (E.Args),
                                     "`" & To_String (E.Name) & "(" & To_String (E.Args) & ")`");
                        end if;
                     end;
                  elsif E.Kind = Block and then E.Op = B_Spaces then
                     Names_In (To_String (E.Ctx), "`%spaces`");
                  elsif E.Kind = Group then
                     Walk (E.Items);
                  end if;
               end loop;
            end Walk;
         begin
            Walk (R.Pattern);
         end;
      end loop;
   end Expand_Params;

   --  After the hyperrules are expanded, every context a rule names is one that was declared; one that is
   --  not was neither a context nor a parameter.
   procedure Check_Contexts (Rules : Rule_Vectors.Vector) is
      procedure Look (V : Element_Vectors.Vector) is
      begin
         for E of V loop
            case E.Kind is
               when Group => Look (E.Items);
               when Negation => Look (E.Operand);
               when Block =>
                  Look (E.Look);
                  if E.Op in B_Bind | B_Test | B_Not_Test
                    and then To_String (E.Ctx) /= "hidden"     --  the built-in one: the names a rewrite hides where it made text
                    and then not (for some C of Context_Words => C = E.Ctx)
                  then
                     raise Parse_Error with
                       (if Ctx_Pending.Contains (To_String (E.Ctx))
                        then Ctx_Pending.Element (To_String (E.Ctx))
                        else Ctx_Pending.First_Element)
                       & ": `" & To_String (E.Ctx) & "` is not a context; declare "
                       & "it first with `context " & To_String (E.Ctx) & "`";
                  end if;
               when others => null;
            end case;
         end loop;
      end Look;
   begin
      if Ctx_Pending.Is_Empty then
         return;
      end if;
      for R of Rules loop
         Look (R.Pattern);
      end loop;
   end Check_Contexts;

   --  A rule that holds text and bit fields in one sequence
   --  (`req = "GET " len:8 payload:[len] %d13.10`) is read as runs: each run of
   --  bit fields, and each run of text, becomes a hidden rule `<owner>_<n>` of
   --  its own, and the owner becomes a sequence naming them, which is the form
   --  the two kinds already call each other in.  A name that refers to a rule
   --  belongs to the run before it.
   procedure Split_Mixed (Rules : in out Rule_Vectors.Vector) is
      type Run_Kind is (Neutral, Bit, Text);

      function Has_Bit (V : Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            if E.Kind = Bit_Field
              or else (E.Kind = Group and then Has_Bit (E.Items))
            then
               return True;
            end if;
         end loop;
         return False;
      end Has_Bit;

      function Has_Text (V : Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            case E.Kind is
               when Literal | Char_Range | Negation =>
                  return True;
               when Name =>
                  if Is_Core_Name (To_String (E.Name)) then
                     return True;
                  end if;
               when Group =>
                  if Has_Text (E.Items) then
                     return True;
                  end if;
               when others =>
                  null;
            end case;
         end loop;
         return False;
      end Has_Text;

      function Kind_Of (E : Element_Access; Owner : String) return Run_Kind is
      begin
         case E.Kind is
            when Bit_Field =>
               return Bit;
            when Literal | Char_Range | Negation =>
               return Text;
            when Name =>
               return (if Is_Core_Name (To_String (E.Name)) then Text
                       else Neutral);
            when Group =>
               if Has_Bit (E.Items) and then Has_Text (E.Items) then
                  raise Parse_Error with
                    "rule `" & Owner & "`: text and bit fields inside one "
                    & "group are not read together yet; split the group into "
                    & "rules of text and rules of bit fields";
               end if;
               return (if Has_Bit (E.Items) then Bit
                       elsif Has_Text (E.Items) then Text else Neutral);
            when others =>
               return Neutral;
         end case;
      end Kind_Of;

      Result : Rule_Vectors.Vector;
   begin
      for R of Rules loop
         if R.Jet_Code /= Null_Unbounded_String
           or else not (Has_Bit (R.Pattern) and then Has_Text (R.Pattern))
         then
            Result.Append (R);
         else
            declare
               Owner       : constant String := To_String (R.Name);
               P           : constant Element_Vectors.Vector := R.Pattern;
               Hidden      : Rule_Vectors.Vector;
               New_Pattern : Element_Vectors.Vector;
               Count       : Natural := 0;

               --  P (First .. Last) is one alternative.
               procedure Branch (First, Last : Natural) is
                  Kinds : array (First .. Last) of Run_Kind :=
                    [others => Neutral];
                  Prev  : Run_Kind := Neutral;
                  Runs  : Natural := 0;
                  Start : Natural := First;
               begin
                  for K in First .. Last loop
                     Kinds (K) := Kind_Of (P (K), Owner);
                  end loop;
                  --  A name follows the run before it; one that opens the
                  --  alternative takes the kind of the first element that has
                  --  one.
                  for K in First .. Last loop
                     if Kinds (K) = Neutral then
                        if Prev /= Neutral then
                           Kinds (K) := Prev;
                        else
                           for J in K + 1 .. Last loop
                              if Kinds (J) /= Neutral then
                                 Kinds (K) := Kinds (J);
                                 exit;
                              end if;
                           end loop;
                        end if;
                     end if;
                     Prev := Kinds (K);
                  end loop;
                  for K in First .. Last loop
                     if K = First or else Kinds (K) /= Kinds (K - 1) then
                        Runs := Runs + 1;
                     end if;
                  end loop;
                  --  Fields that end inside an octet, then text.
                  declare
                     Off : Integer := 0;
                  begin
                     for K in First .. Last loop
                        if Kinds (K) = Bit then
                           if P (K).Kind = Bit_Field
                             and then P (K).F_Kind in HBNF_Wire.S_Bits
                                                    | HBNF_Wire.S_Const
                             and then Off >= 0
                           then
                              Off := (Off + P (K).F_Bits) mod 8;
                           elsif P (K).Kind /= Name then
                              Off := -1;
                           end if;
                        elsif Kinds (K) = Text and then Off > 0 then
                           HBNF_Wire.Note_Shift (Owner, Off);
                           exit;
                        end if;
                     end loop;
                  end;
                  if Runs <= 1 then
                     for K in First .. Last loop
                        New_Pattern.Append (P (K));
                     end loop;
                     return;
                  end if;
                  for K in First .. Last + 1 loop
                     if K = Last + 1 or else (K > First
                                              and then Kinds (K) /= Kinds (K - 1))
                     then
                        Count := Count + 1;
                        declare
                           H   : constant Unbounded_String :=
                             To_Unbounded_String (Owner & "_" & Img (Count));
                           Run : Element_Vectors.Vector;
                        begin
                           for J in Start .. K - 1 loop
                              Run.Append (P (J));
                           end loop;
                           Hidden.Append
                             (Rule'(Name             => H,
                                    Pattern          => Run,
                                    Leading_Comment  => Null_Unbounded_String,
                                    Trailing_Comment => Null_Unbounded_String,
                                    Jet_Code         => Null_Unbounded_String,
                                    Action_Code      => Null_Unbounded_String,
                                    Left_Bases       => 0,
                                    Whitespace       => R.Whitespace));
                           New_Pattern.Append
                             (new Element'(Kind => Name, Min => 1, Max => 1,
                                           Name => H, Fold => False, Args => Null_Unbounded_String));
                        end;
                        Start := K;
                     end if;
                  end loop;
               end Branch;

               First : Natural := 1;
            begin
               for K in 1 .. Natural (P.Length) + 1 loop
                  if K > Natural (P.Length) or else P (K).Kind = Alt then
                     Branch (First, K - 1);
                     if K <= Natural (P.Length) then
                        New_Pattern.Append (P (K));
                     end if;
                     First := K + 1;
                  end if;
               end loop;
               Result.Append
                 (Rule'(Name             => R.Name,
                        Pattern          => New_Pattern,
                        Leading_Comment  => R.Leading_Comment,
                        Trailing_Comment => R.Trailing_Comment,
                        Jet_Code         => R.Jet_Code,
                        Action_Code      => R.Action_Code,
                        Left_Bases       => R.Left_Bases,
                        Whitespace       => R.Whitespace));
               for H of Hidden loop
                  Result.Append (H);
               end loop;
            end;
         end if;
      end loop;
      Rules := Result;
   end Split_Mixed;

   --  The rules that hold bit fields are not the text backends' business.  A
   --  rule is a bit rule when it holds a Bit_Field; those are set aside here, in
   --  the order written, before Finish's text analyses.  A rule that only names
   --  a bit rule stays a text rule: its reference is the call across.
   procedure Split_Wire (Rules : in out Rule_Vectors.Vector) is
      Is_Wire : array (1 .. Natural (Rules.Length)) of Boolean :=
        [others => False];

      function Mentions_Wire (V : Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            case E.Kind is
               when Bit_Field =>
                  return True;
               when Name =>
                  null;
               when Group =>
                  if Mentions_Wire (E.Items) then
                     return True;
                  end if;
               when others =>
                  null;
            end case;
         end loop;
         return False;
      end Mentions_Wire;

      Changed : Boolean := True;
      Text    : Rule_Vectors.Vector;
   begin
      --  --root=: the named rule goes first, a rule of bit fields too (it is then the root of the
      --  bit layer, which reads the first one it holds)
      if Root_Rule /= Null_Unbounded_String then
         for K in 2 .. Natural (Rules.Length) loop
            if Rules (K).Name = Root_Rule then
               declare
                  R : constant Rule := Rules (K);
               begin
                  Rules.Delete (K);
                  Rules.Insert (1, R);
               end;
               exit;
            end if;
         end loop;
      end if;
      while Changed loop
         Changed := False;
         for K in Is_Wire'Range loop
            if not Is_Wire (K) and then Mentions_Wire (Rules (K).Pattern) then
               Is_Wire (K) := True;
               Changed := True;
            end if;
         end loop;
      end loop;
      if Is_Wire'Length > 0 and then Is_Wire (1) then
         Wire_Root_Flag := True;
      end if;
      for K in Is_Wire'Range loop
         if Is_Wire (K) then
            Wire_Store.Append (Rules (K));
         else
            Text.Append (Rules (K));
         end if;
      end loop;
      Rules := Text;
   end Split_Wire;

   --  `"foo"@7` in an enum: give every literal of the rule its number, as C
   --  does (an alternative without one is the one before plus 1, the first is
   --  0), and refuse a number anywhere that is not an enum.
   procedure Assign_Enum_Values (Rules : Rule_Vectors.Vector) is

      function Has_Value_Inside (V : Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            if E.Kind = Literal and then E.Has_Value then
               return True;
            elsif E.Kind = Group and then Has_Value_Inside (E.Items) then
               return True;
            end if;
         end loop;
         return False;
      end Has_Value_Inside;

      function Plain (E : Element_Access) return Boolean is
        (E.Kind = Literal and then E.Min = 1 and then E.Max = 1
         and then not E.No_Case);
   begin
      for R of Rules loop
         declare
            Name : constant String := To_String (R.Name);
            Bs   : constant HBNF_Lookahead.Bounds_Vectors.Vector :=
              HBNF_Lookahead.Branches (R.Pattern);
            Any  : Boolean := False;
            V    : Long_Long_Integer := -1;
            Seen : Key_Sets.Set;
         begin
            for E of R.Pattern loop
               if E.Kind = Literal and then E.Has_Value then
                  Any := True;
               end if;
            end loop;
            if not Any then
               for E of R.Pattern loop
                  if E.Kind = Group and then Has_Value_Inside (E.Items) then
                     raise Parse_Error with
                       "rule `" & Name & "`: a number after a literal "
                       & "(`""foo""@7`) gives an enum value, and only a rule "
                       & "whose alternatives are all plain literals is an "
                       & "enum; this one has the number inside a group";
                  end if;
               end loop;
            else
               for B of Bs loop
                  if B.First /= B.Last or else not Plain (R.Pattern (B.First))
                  then
                     raise Parse_Error with
                       "rule `" & Name & "`: a number after a literal "
                       & "(`""foo""@7`) gives an enum value, and only a rule "
                       & "whose alternatives are all plain literals is an "
                       & "enum, as `proto = ""icmp""@1 | ""tcp""@6`.  "
                       & "Here an alternative is something else.";
                  end if;
                  declare
                     E : constant Element_Access := R.Pattern (B.First);
                  begin
                     V := (if E.Has_Value then Long_Long_Integer (E.Value)
                           else V + 1);
                     if V > 2_147_483_647 then
                        raise Parse_Error with
                          "rule `" & Name & "`: the value " & V'Image
                          & " of `""" & To_String (E.Lit) & """` does not fit "
                          & "an enum constant (31 bits)";
                     end if;
                     if Seen.Contains (V'Image) then
                        raise Parse_Error with
                          "rule `" & Name & "`: two literals have the value"
                          & V'Image & ", so a value could not be written "
                          & "back as the one that was read; give one of them "
                          & "another number";
                     end if;
                     Seen.Include (V'Image);
                     Enum_Ranks.Include
                       (Name & ASCII.NUL & To_String (E.Lit), Natural (V));
                  end;
               end loop;
            end if;
         end;
      end loop;
   end Assign_Enum_Values;

   function Choices_Ok
     (Rules : Rule_Vectors.Vector; Els : Element_Vectors.Vector; Depth : Natural;
      Parting : Boolean := False) return Boolean;

   --  The rules Memo_Rule answers for.
   Read_Again : Name_Sets.Set;

   --  Two alternatives that, after what they begin with in common (which is read once), can both begin by reading the same
   --  rule, and that rule leads back to this one.  A failure of the first makes the second read it again, at every level of the
   --  nesting: the time doubles with each level.  Every such rule is noted (Memo_Rule), and --lint says the first of each pair.
   procedure Note_Repeated_Prefix (Rules : Rule_Vectors.Vector; Look : HBNF_Lookahead.Analysis) is
      N : constant Natural := Natural (Rules.Length);

      type Rule_Set is array (1 .. N) of Boolean;
      type Rule_Sets is array (1 .. N) of Rule_Set;
      type Sets_Access is access Rule_Sets;

      Refers : constant Sets_Access := new Rule_Sets'(others => [others => False]);   --  rule -> the rules it leads to
      Starts : constant Sets_Access := new Rule_Sets'(others => [others => False]);   --  rule -> the rules it can begin by reading

      function Index_Of (Name : Unbounded_String) return Natural is
      begin
         for J in 1 .. N loop
            if Rules (J).Name = Name then
               return J;
            end if;
         end loop;
         return 0;
      end Index_Of;

      procedure Note_Refers (From : Positive; V : Element_Vectors.Vector) is
      begin
         for E of V loop
            if E.Kind = Name and then Index_Of (E.Name) > 0 then
               Refers (From) (Index_Of (E.Name)) := True;
            elsif E.Kind = Group then
               Note_Refers (From, E.Items);
            end if;
         end loop;
      end Note_Refers;

      --  Add to Set the rules that V (First .. Last) can begin by reading
      procedure Note_Starts (V : Element_Vectors.Vector; First, Last : Natural; Set : in out Rule_Set) is
      begin
         for K in First .. Last loop
            declare
               E : constant Element_Access := V (K);
            begin
               if E.Kind = Name then
                  declare
                     J : constant Natural := Index_Of (E.Name);
                  begin
                     if J > 0 then
                        Set (J) := True;
                        for M in 1 .. N loop
                           Set (M) := Set (M) or Starts (J) (M);
                        end loop;
                     end if;
                  end;
               elsif E.Kind = Group then
                  for B of HBNF_Lookahead.Branches (E.Items) loop
                     Note_Starts (E.Items, B.First, B.Last, Set);
                  end loop;
               end if;
               exit when E.Kind /= Block and then not HBNF_Lookahead.El_Nullable (Rules, Look.Nullable, E);
            end;
         end loop;
      end Note_Starts;

      Changed : Boolean := True;
   begin
      for J in 1 .. N loop
         Note_Refers (J, Rules (J).Pattern);
      end loop;
      for M in 1 .. N loop          --  Warshall: every rule a rule leads to
         for J in 1 .. N loop
            if Refers (J) (M) then
               for K in 1 .. N loop
                  Refers (J) (K) := Refers (J) (K) or Refers (M) (K);
               end loop;
            end if;
         end loop;
      end loop;
      while Changed loop
         Changed := False;
         for J in 1 .. N loop
            declare
               Set : Rule_Set := Starts (J);
            begin
               for B of HBNF_Lookahead.Branches (Rules (J).Pattern) loop
                  Note_Starts (Rules (J).Pattern, B.First, B.Last, Set);
               end loop;
               if Set /= Starts (J) then
                  Starts (J) := Set;
                  Changed := True;
               end if;
            end;
         end loop;
      end loop;

      for J in 1 .. N loop
         declare
            V    : constant Element_Vectors.Vector := Rules (J).Pattern;
            Brs  : constant HBNF_Lookahead.Bounds_Vectors.Vector := HBNF_Lookahead.Branches (V);
            Nm   : constant String := To_String (Rules (J).Name);
            Said : Boolean;
         begin
            for A in 1 .. Natural (Brs.Length) loop
               for B in A + 1 .. Natural (Brs.Length) loop
                  declare
                     I      : Natural := Brs (A).First;
                     K      : Natural := Brs (B).First;
                     SA, SB : Rule_Set := [others => False];
                  begin
                     while I <= Brs (A).Last and then K <= Brs (B).Last and then Same_Element (V (I), V (K)) loop
                        I := I + 1;
                        K := K + 1;
                     end loop;
                     Note_Starts (V, I, Brs (A).Last, SA);
                     Note_Starts (V, K, Brs (B).Last, SB);
                     Said := False;
                     for R in 1 .. N loop
                        if SA (R) and then SB (R) and then Refers (R) (J) then
                           Read_Again.Include (To_String (Rules (R).Name));
                           if Lint_On and then not Said then
                           Said := True;
                           declare
                              Rn : constant String := To_String (Rules (R).Name);
                           begin
                              Lint (Nm & ":repeated-prefix", "`" & Nm & "`: alternatives" & A'Image & " and" & B'Image
                                    & " can both begin by reading `" & Rn & "`, which leads back to `" & Nm
                                    & "`; when the first fails it is read again, and nesting multiplies that");
                           end;
                           end if;
                        end if;
                     end loop;
                  end;
               end loop;
            end loop;
         end;
      end loop;
   end Note_Repeated_Prefix;

   --  Is what V matches decided by the place alone?  Only literals, names, groups and the blocks that look at the text.
   function Place_Decides (V : Element_Vectors.Vector) return Boolean is
     (for all E of V =>
        (case E.Kind is
            when Literal | Name | Char_Range | Alt => True,
            when Group     => Place_Decides (E.Items),
            when Negation  => Place_Decides (E.Operand),
            when Block     => E.Op in B_Not | B_And | B_Bol | B_Eol,
            when Bit_Field => False));

   procedure Finish (Rules : in out Rule_Vectors.Vector) is
      use Ada.Characters.Handling;

      By_Name : Index_Maps.Map;   --  exact name -> place
      Folded  : Index_Maps.Map;   --  lower-case name -> place (0: several)

      procedure Resolve (V : Element_Vectors.Vector; In_Rule : String) is
      begin
         for E of V loop
            if E.Kind = Name and then E.Fold then
               declare
                  C : constant Index_Maps.Cursor :=
                    Folded.Find (To_Lower (To_String (E.Name)));
               begin
                  if Index_Maps.Has_Element (C) then
                     if Index_Maps.Element (C) = 0 then
                        raise Parse_Error with
                          "rule `" & In_Rule & "`: `" & To_String (E.Name)
                          & "` names more than one rule when case is "
                          & "ignored (`sensitivity rule-name %i`)";
                     end if;
                     E.Name := Rules (Index_Maps.Element (C)).Name;
                  end if;
               end;
            elsif E.Kind = Group then
               Resolve (E.Items, In_Rule);
            end if;
         end loop;
      end Resolve;

      --  True when E matches exactly one code point: a range, or a rule
      --  whose every alternative is one element that does.
      function One_Point (E : Element_Access; Depth : Natural)
        return Boolean
      is
      begin
         if E.Min /= 1 or else E.Max /= 1 or else Depth = 0 then
            return False;
         elsif E.Kind = Char_Range then
            return True;
         elsif E.Kind = Literal then
            --  ABNF writes a one-character class as "0" / "1" as often as %x30
            --  / %x31: a string of one code point is one, in UTF-8 as in ASCII.
            declare
               S : constant String := To_String (E.Lit);
               B : constant Natural :=
                 (if S'Length = 0 then 0 else Character'Pos (S (S'First)));
            begin
               return S'Length = 1
                 or else (S'Length = 2 and then B in 16#C0# .. 16#DF#)
                 or else (S'Length = 3 and then B in 16#E0# .. 16#EF#)
                 or else (S'Length = 4 and then B in 16#F0# .. 16#F7#);
            end;
         elsif E.Kind /= Name
           or else not By_Name.Contains (To_String (E.Name))
         then
            return False;
         end if;
         declare
            R : constant Rule := Rules (By_Name (To_String (E.Name)));
            N : Natural := 0;   --  elements in the current alternative
         begin
            if R.Jet_Code /= Null_Unbounded_String or else R.Pattern.Is_Empty
            then
               return False;
            end if;
            for X of R.Pattern loop
               if X.Kind = Alt then
                  if N /= 1 then
                     return False;
                  end if;
                  N := 0;
               else
                  N := N + 1;
                  if N > 1 or else not One_Point (X, Depth - 1) then
                     return False;
                  end if;
               end if;
            end loop;
            return N = 1;
         end;
      end One_Point;

      Problems : Unbounded_String;

      procedure Report (Msg : String) is
      begin
         if Problems /= Null_Unbounded_String then
            Append (Problems, ASCII.LF);
         end if;
         Append (Problems, Msg);
      end Report;

      procedure Report (S : Site; Msg : String) is
      begin
         Report (Pointed (S, Msg));
      end Report;

      --  A separated run written the other way round, `*n( A S ) A` (the
      --  RFC 3986 `IPv6address` has `*1( h16 ":" ) h16`), is `A *n( S A )`: the
      --  same strings, one `A` first and then `S A` as often as before.  The
      --  first form takes an `A S` greedily and cannot give it back when the
      --  `A` after it is what the text needed; the second has nothing to give
      --  back.  Write it the second way, so the author need not.
      procedure Rewrite_Separated (V : in out Element_Vectors.Vector) is
         Bs : constant HBNF_Lookahead.Bounds_Vectors.Vector :=
           HBNF_Lookahead.Branches (V);

         --  An `%emit` runs where it is written, so a repeated part that holds one is left as
         --  written; the overlap is then reported, and the author writes the shared part first.
         function Holds_Emit (Items : Element_Vectors.Vector) return Boolean is
         begin
            for E of Items loop
               if (E.Kind = Block and then E.Op = B_Emit)
                 or else (E.Kind = Group and then Holds_Emit (E.Items))
               then
                  return True;
               end if;
            end loop;
            return False;
         end Holds_Emit;
      begin
         for B of Bs loop
            for P in B.First .. B.Last loop
               if V (P).Kind = Group then
                  Rewrite_Separated (V (P).Items);
               end if;
               if P < B.Last and then V (P).Kind = Group
                 and then V (P).Min /= V (P).Max
                 and then Natural (V (P).Items.Length) >= 2
                 and then not (for some E of V (P).Items => E.Kind = Alt)
                 and then not Holds_Emit (V (P).Items)
                 and then V (P).Items (1).Min = 1 and then V (P).Items (1).Max = 1
                 and then V (P + 1).Min = 1 and then V (P + 1).Max = 1
                 and then Same_Element (V (P).Items (1), V (P + 1))
               then
                  declare
                     Old   : constant Element_Access := V (P);
                     Fresh : constant Element_Access :=
                       new Element'(Kind => Group, Min => Old.Min,
                                    Max => Old.Max,
                                    Items => Element_Vectors.Empty_Vector);
                  begin
                     for I in 2 .. Natural (Old.Items.Length) loop
                        Fresh.Items.Append (Old.Items (I));
                     end loop;
                     Fresh.Items.Append (V (P + 1));
                     V.Replace_Element (P, V (P + 1));
                     V.Replace_Element (P + 1, Fresh);
                  end;
               end if;
            end loop;
         end loop;
      end Rewrite_Separated;

      --  `/` is ABNF's union, and a parser that chooses in order and commits
      --  accepts the same language only where no alternative can take input a
      --  later one needed.  Alternatives that are each one code point are a
      --  set, and so is a union in a character rule (its scanner takes the
      --  longest branch).  Elsewhere HBNF_Lookahead looks for an order of the
      --  alternatives that works (longest first, the one that can match
      --  nothing last) and the reader writes the choice in that order, so the
      --  grammar need not be.  Only a union that needs backtracking (two
      --  alternatives that match the same text, `IPv4address / reg-name`) is
      --  refused, naming the two.  Follow_Here is what comes after the choice.
      type Analysis_Access is access HBNF_Lookahead.Analysis;
      Look : Analysis_Access;   --  made once the rules are all in

      procedure Check_Unions
        (V           : in out Element_Vectors.Vector;
         Owner       : Natural;
         Follow_Here : HBNF_Lookahead.Cp_Set;
         Char_Rule   : Boolean)
      is
         use HBNF_Lookahead;
         Union : Element_Access := null;
         N     : Natural := 0;
         Fits  : Boolean := True;
      begin
         for E of V loop
            if E.Kind = Alt then
               if E.Union and then Union = null then
                  Union := E;
               end if;
               Fits := Fits and then N = 1;
               N := 0;
            else
               N := N + 1;
               Fits := Fits and then One_Point (E, 32);
            end if;
         end loop;
         Fits := Fits and then N = 1;

         --  A union of plain words (a word list: the 2048 of BIP-39) needs no
         --  search.  Longest first puts every word before the words that begin
         --  it; that is the same language wherever no word's rest, after a
         --  shorter word in the set, can begin what follows the choice (then
         --  ABNF would take the shorter and go on, and the search below says
         --  what to do).  The general search is quadratic and recursive; this
         --  is a sort.
         if Union /= null and then not Fits and then not Char_Rule
           and then not HBNF_Lookahead.Has_Any (Follow_Here)
         then
            declare
               Bs    : constant HBNF_Lookahead.Bounds_Vectors.Vector :=
                 HBNF_Lookahead.Branches (V);
               Words : Key_Sets.Set;
               Pure  : Boolean := Natural (Bs.Length) > 1;

               function Word (K : Positive) return String is
                 (To_String (V (Bs (K).First).Lit));

               function In_Follow (Cp : Natural) return Boolean is
                 (for some R in 1 .. HBNF_Lookahead.Range_Count (Follow_Here)
                  => Cp in HBNF_Lookahead.Range_Lo (Follow_Here, R)
                           .. HBNF_Lookahead.Range_Hi (Follow_Here, R));

               --  The code point that starts at S (I), or 16#10FFFF#+1 when
               --  S (I) is not the start of one.
               function Cp_At (S : String; I : Positive) return Natural is
                  B : constant Natural := Character'Pos (S (I));
               begin
                  if B < 16#80# then
                     return B;
                  elsif B in 16#80# .. 16#BF# then
                     return 16#110000#;
                  elsif B in 16#C0# .. 16#DF# and then I + 1 <= S'Last then
                     return (B - 16#C0#) * 64
                       + (Character'Pos (S (I + 1)) - 16#80#);
                  elsif B in 16#E0# .. 16#EF# and then I + 2 <= S'Last then
                     return ((B - 16#E0#) * 64
                             + (Character'Pos (S (I + 1)) - 16#80#)) * 64
                       + (Character'Pos (S (I + 2)) - 16#80#);
                  elsif B >= 16#F0# and then I + 3 <= S'Last then
                     return (((B - 16#F0#) * 64
                              + (Character'Pos (S (I + 1)) - 16#80#)) * 64
                             + (Character'Pos (S (I + 2)) - 16#80#)) * 64
                       + (Character'Pos (S (I + 3)) - 16#80#);
                  end if;
                  return 16#110000#;
               end Cp_At;
            begin
               for K in 1 .. Natural (Bs.Length) loop
                  if Bs (K).First /= Bs (K).Last
                    or else V (Bs (K).First).Kind /= Literal
                    or else V (Bs (K).First).Min /= 1
                    or else V (Bs (K).First).Max /= 1
                    or else V (Bs (K).First).No_Case
                    or else Words.Contains (Word (K))
                  then
                     Pure := False;
                     exit;
                  end if;
                  Words.Include (Word (K));
               end loop;
               if Pure then
                  for K in 1 .. Natural (Bs.Length) loop
                     declare
                        W : constant String := Word (K);
                     begin
                        for L in W'First .. W'Last - 1 loop
                           if Words.Contains (W (W'First .. L))
                             and then Cp_At (W, L + 1) < 16#110000#
                             and then In_Follow (Cp_At (W, L + 1))
                           then
                              Pure := False;
                              exit;
                           end if;
                        end loop;
                     end;
                     exit when not Pure;
                  end loop;
               end if;
               if Pure then
                  declare
                     Order : Order_Vectors.Vector;
                     Done  : array (1 .. Natural (Bs.Length)) of Boolean :=
                       [others => False];
                     Longest : Natural := 0;
                  begin
                     for K in 1 .. Natural (Bs.Length) loop
                        Longest := Natural'Max (Longest, Word (K)'Length);
                     end loop;
                     --  A stable counting sort by length, longest first.
                     for Len in reverse 0 .. Longest loop
                        for K in 1 .. Natural (Bs.Length) loop
                           if Word (K)'Length = Len then
                              Order.Append (K);
                              Done (K) := True;
                           end if;
                        end loop;
                     end loop;
                     if (for some K in 1 .. Natural (Order.Length) =>
                           Order (K) /= K)
                     then
                        declare
                           Reordered : Element_Vectors.Vector;
                        begin
                           for K of Order loop
                              if not Reordered.Is_Empty then
                                 Reordered.Append (Union);
                              end if;
                              Reordered.Append (V (Bs (K).First));
                              if not Enum_Ranks.Contains
                                       (To_String (Rules (Owner).Name)
                                        & ASCII.NUL & Word (K))
                              then
                                 Enum_Ranks.Include
                                   (To_String (Rules (Owner).Name) & ASCII.NUL
                                    & Word (K), K - 1);
                              end if;
                           end loop;
                           V := Reordered;
                        end;
                     end if;
                     Fits := True;   --  decided: no search needed
                  end;
               end if;
            end;
         end if;

         --  --lint: an ordered choice whose alternatives a union would take in the order written as well
         --  (none takes input a later one needs) can be written `/`, which leaves their order free.
         if Lint_On and then Union = null and then not Fits and then not Char_Rule
           and then (for some E of V => E.Kind = Alt)
           and then not (for some E of V => E.Kind = Block)
           and then not HBNF_Lookahead.Has_Any (Follow_Here)
         then
            declare
               Ok      : Boolean;
               Message : Unbounded_String;
               Order   : Order_Vectors.Vector;
               Pipe    : Element_Access := null;
            begin
               for E of V loop
                  if E.Kind = Alt then
                     Pipe := E;
                     exit;
                  end if;
               end loop;
               Check_Choice
                 (Look.all, Rules, Owner, V, Follow_Here, Ok, Message, Order);
               if Ok and then (for all K in 1 .. Natural (Order.Length) => Order (K) = K) then
                  for S of Pipe_Sites loop
                     if S.Alt = Pipe then
                        Lint
                          (To_String (S.File) & ":" & Img (S.Line) & ":" & Img (S.Col),
                           Pointed (S, "`|` is ordered choice, and here no alternative takes input a later "
                             & "one needs, so `/` (the union) means the same and leaves their order free"));
                        exit;
                     end if;
                  end loop;
               end if;
            end;
         end if;

         if Union /= null and then not Fits and then not Char_Rule then
            declare
               Ok      : Boolean;
               Message : Unbounded_String;
               Order   : Order_Vectors.Vector;
               Bs      : constant Bounds_Vectors.Vector :=
                 HBNF_Lookahead.Branches (V);
            begin
               Check_Choice
                 (Look.all, Rules, Owner, V, Follow_Here, Ok, Message, Order);
               if not Ok then
                  for S of Union_Sites loop
                     if S.Alt = Union then
                        if HBNF_Lookahead.Has_Any (Follow_Here) then
                           --  What follows is not known (a scanner, a core
                           --  type): no guard can be written.
                           Report
                             (S, "`" & To_String (S.Text) & "` is ABNF's "
                              & "union, and here hbnf cannot compile it"
                              & ASCII.LF
                              & "  ABNF tries every alternative and goes back "
                              & "if what follows does not fit.  hbnf chooses "
                              & "once and does not go back, so it writes a "
                              & "union as an ordered choice in whatever order "
                              & "gives the same language; here no order does: "
                              & To_String (Message));
                        else
                           --  First match wins, as RFC 3986 section 3.2.2
                           --  settles `host`: the first alternative that
                           --  matches and is followed by something that can
                           --  follow the choice.
                           declare
                              G : Guard_Set;
                              K : Positive;
                           begin
                              for R in 1 .. HBNF_Lookahead.Range_Count
                                             (Follow_Here)
                              loop
                                 G.Ranges.Append
                                   (Guard_Range'
                                      (Lo => HBNF_Lookahead.Range_Lo
                                               (Follow_Here, R),
                                       Hi => HBNF_Lookahead.Range_Hi
                                               (Follow_Here, R)));
                              end loop;
                              G.Eoi := HBNF_Lookahead.Has_Eoi (Follow_Here);
                              Guards.Append (G);
                              K := Positive (Guards.Length);
                              for E of V loop
                                 if E.Kind = Alt then
                                    E.Guard := K;
                                 end if;
                              end loop;
                           end;
                           Warn
                             ((if S.File = Null_Unbounded_String then ""
                               else To_String (S.File) & ":")
                              & Img (S.Line) & ":" & Img (S.Col),
                              "`" & To_String (S.Text) & "` is ABNF's union, "
                              & "and here it needs backtracking: "
                              & To_String (Message) & ASCII.LF
                              & "  hbnf takes the first alternative that "
                              & "matches and is followed by something that "
                              & "can follow the choice (first match wins, as "
                              & "RFC 3986 section 3.2.2 settles `host`).  "
                              & "Where ABNF's backtracking would choose "
                              & "differently, write `|` with the one to "
                              & "prefer first, or change an alternative so "
                              & "that it cannot match what another does");
                        end if;
                        exit;
                     end if;
                  end loop;
               elsif (for some K in 1 .. Natural (Order.Length) =>
                        Order (K) /= K)
               then
                  declare
                     Reordered : Element_Vectors.Vector;
                  begin
                     for K of Order loop
                        if not Reordered.Is_Empty then
                           Reordered.Append (Union);
                        end if;
                        for I in Bs (K).First .. Bs (K).Last loop
                           Reordered.Append (V (I));
                        end loop;
                     end loop;
                     V := Reordered;
                  end;
               end if;
            end;
         end if;
         --  Now the groups, each followed by what follows it here.
         declare
            Bs : constant Bounds_Vectors.Vector := HBNF_Lookahead.Branches (V);
         begin
            for B of Bs loop
               for P in B.First .. B.Last loop
                  if V (P).Kind = Group then
                     Check_Unions
                       (V (P).Items, Owner,
                        Follow_After (Look.all, Rules, V, B, P, Follow_Here),
                        Char_Rule);
                  end if;
               end loop;
            end loop;
         end;
      end Check_Unions;

      --  A regular expression, `r"..."`, is read in a rule of characters, where
      --  nothing is skipped and a letter is a character.  In a phrase rule a
      --  literal is a keyword matched as a whole word, which a regex is not.
      procedure Check_Regex (V : Element_Vectors.Vector; Owner : String) is

         function Holds (Items : Element_Vectors.Vector; E : Element_Access)
           return Boolean is
         begin
            for X of Items loop
               if X = E or else (X.Kind = Group and then Holds (X.Items, E))
               then
                  return True;
               end if;
            end loop;
            return False;
         end Holds;
      begin
         if Regex_Sites.Is_Empty
           or else Is_Char_Rule (Rules, Owner)
         then
            return;
         end if;
         for S of Regex_Sites loop
            if Holds (V, S.Alt) then
               Report
                 (S, "r""" & To_String (S.Text) & """ is in the phrase rule `"
                  & Owner & "`" & ASCII.LF
                  & "  A regular expression is read in a rule of characters. "
                  & " In a phrase rule a literal is a keyword matched as a "
                  & "whole word, which a regex is not.  Write `name = r"""
                  & To_String (S.Text) & """` as a rule of its own and use "
                  & "`name` here");
            end if;
         end loop;
      end Check_Regex;

      --  A repetition (`*x`, `[ x ]`, `1*4x`) is read greedily: as many as
      --  match, and none given back.  ABNF gives one back if what follows
      --  needed it, so where what follows can begin the way one more
      --  repetition does, the same text can parse differently.  Say so,
      --  and how to write it.
      --  Cont is what follows V's group in the sequences around it.
      --  A repetition whose group begins with a guard `!x`, where what follows the repetition
      --  begins with the same `x` (names or literals, each once), takes nothing at a place where
      --  what follows can start: x holds there, and the guard stops the repetition.  Nothing is
      --  taken that ABNF would have given back (`*( !end line ) end`), so there is nothing to say.
      function Guard_Covers
        (E : Element_Access; Rest : Element_Vectors.Vector) return Boolean is
      begin
         if E.Kind /= Group or else E.Items.Is_Empty then
            return False;
         end if;
         declare
            G : constant Element_Access := E.Items.First_Element;
         begin
            if G.Kind /= Block or else G.Op /= B_Not or else G.Look.Is_Empty
              or else Natural (G.Look.Length) > Natural (Rest.Length)
            then
               return False;
            end if;
            for I in 0 .. Natural (G.Look.Length) - 1 loop
               declare
                  L : constant Element_Access := G.Look (G.Look.First_Index + I);
                  R : constant Element_Access := Rest (Rest.First_Index + I);
               begin
                  if L.Kind /= R.Kind or else L.Min /= 1 or else L.Max /= 1
                    or else R.Min /= 1 or else R.Max /= 1
                  then
                     return False;
                  end if;
                  case L.Kind is
                     when Name =>
                        if L.Name /= R.Name or else L.Args /= R.Args then
                           return False;
                        end if;
                     when Literal =>
                        if L.Lit /= R.Lit or else L.No_Case /= R.No_Case then
                           return False;
                        end if;
                     when others =>
                        return False;
                  end case;
               end;
            end loop;
            return True;
         end;
      end Guard_Covers;

      procedure Check_Greedy
        (V : Element_Vectors.Vector; Owner : Natural;
         Cont : Element_Vectors.Vector) is
      begin
         for B of HBNF_Lookahead.Branches (V) loop
            for P in B.First .. B.Last loop
               declare
                  E    : constant Element_Access := V (P);
                  Rest : Element_Vectors.Vector;
                  Cut  : Boolean := False;
               begin
                  --  `$K` repeats a text the grammar does not know: what follows it is not
                  --  what a repetition could meet, so the look stops there
                  for I in P + 1 .. B.Last loop
                     exit when Cut;
                     if V (I).Kind = Block and then V (I).Op = B_Same then
                        Cut := True;
                     else
                        Rest.Append (V (I));
                     end if;
                  end loop;
                  if not Cut then
                     for X of Cont loop
                        exit when Cut;
                        if X.Kind = Block and then X.Op = B_Same then
                           Cut := True;
                        else
                           Rest.Append (X);
                        end if;
                     end loop;
                  end if;
                  if E.Kind = Group then
                     Check_Greedy (E.Items, Owner, Rest);
                  end if;
                  if E.Min /= E.Max and then not Rest.Is_Empty
                    and then not Guard_Covers (E, Rest)
                  then
                     for S of Greedy_Sites loop
                        if S.Alt = E then
                           declare
                              Found : Boolean;
                              Text  : Unbounded_String;
                           begin
                              HBNF_Lookahead.Greedy_Overlap
                                (Rules, Owner, E, Rest, 1,
                                 Natural (Rest.Length), Found, Text);
                              if Found and then S.Text /= Null_Unbounded_String
                              then
                                 Report
                                   (S, "r""" & To_String (S.Text)
                                    & """ can fail on text it looks as if it "
                                    & "matches: a repetition in a regular "
                                    & "expression takes every one that "
                                    & "matches and gives none back (it is "
                                    & "possessive, not backtracking), and "
                                    & "what follows it can begin the way one "
                                    & "more repetition does (text such as `"
                                    & To_String (Text) & "`)" & ASCII.LF
                                    & "  `r""a*a""` can never match: the "
                                    & "repetition takes every `a`.  Write "
                                    & "what is shared once before the "
                                    & "repetition: `a+` for `a*a`");
                              elsif Found then
                                 Report
                                   (S, "this repetition is matched greedily, "
                                    & "unlike ABNF's" & ASCII.LF
                                    & "  ABNF gives a repetition back if "
                                    & "what follows needs it.  hbnf takes as "
                                    & "many as match and keeps them.  What "
                                    & "follows here can begin the way one "
                                    & "more repetition does (text such as `"
                                    & To_String (Text) & "`), so text ABNF "
                                    & "accepts can be refused.  Write the "
                                    & "part they share before the repetition: "
                                    & "`[ *( x "","" ) x ]` is "
                                    & "`[ x *( "","" x ) ]`");
                              end if;
                           end;
                           exit;
                        end if;
                     end loop;
                  end if;
               end;
            end loop;
         end loop;
      end Check_Greedy;



      --  A `<...>` that names a rule written in the file is that rule:
      --  `<pchar>` is `pchar`.  One that names none stays what it was, a rule
      --  not written yet, which Check_Prose reports.
      --  Direct RIGHT (tail) recursion, `r = b | t r` or `r = t r | b`, is read as a loop, as direct left
      --  recursion is (Rewrite_Left_Recursion): the generated parser then holds no stack level for each step,
      --  and a rule of text becomes a scanner.  Each form is the PEG meaning of the recursion (ordered choice,
      --  nothing backtracked into once a rule has matched), so the same text is read and the same is refused:
      --    F1  r = b | t r        =>  *( !b t ) b       each level tries b first, and a failed t fails every
      --                                                 level above, as the loop's `b` after the last t does;
      --                                                 b a plain sequence of names and literals, t not nullable,
      --                                                 only where the backend takes a lookahead (Scan_Look)
      --    F2  r = b s r | b      =>  b *( s b )        r = b [ s r ], and a step that fails is given back
      --                           =>  1*( b )           when s is empty (`xs = x xs | x`); b not nullable
      --    F3  r = t r | b        =>  *( t ) b          when what t and b can begin with has nothing in common
      --                                                 (so b is never the way out of a failed step); neither
      --                                                 nullable (`unary = "-" unary | primary`)
      --  Only a rule of exactly one base and one tail, with no parameters, action, jet, block or label, whose
      --  only mention of itself is the last element of the tail, is read so; any other stays recursive.  The
      --  rule's node then holds a LIST of the repeated step and the base, as a left-recursive rule's does
      --  (--no-tail-loop keeps the recursion and its nested node).
      procedure Right_Recursion_To_Loops is
         type Ana_Access is access HBNF_Lookahead.Analysis;
         Ana : Ana_Access := null;

         function Copy_All (V : Element_Vectors.Vector) return Element_Vectors.Vector;
         function Copy (E : Element_Access) return Element_Access is
            C : constant Element_Access := new Element'(E.all);
         begin
            case C.Kind is
               when Group => C.Items := Copy_All (E.Items);
               when Block => C.Look := Copy_All (E.Look);
               when others => null;
            end case;
            return C;
         end Copy;
         function Copy_All (V : Element_Vectors.Vector) return Element_Vectors.Vector is
            R : Element_Vectors.Vector;
         begin
            for E of V loop
               R.Append (Copy (E));
            end loop;
            return R;
         end Copy_All;

         --  How often the rule is named in V, however deep; and whether V holds anything the loop could change
         --  the meaning of (a block, a bit field, a guard, a parameter, a label)
         function Count_Self (V : Element_Vectors.Vector; Nm : Unbounded_String) return Natural is
            N : Natural := 0;
         begin
            for E of V loop
               case E.Kind is
                  when Name  => if E.Name = Nm then N := N + 1; end if;
                  when Group => N := N + Count_Self (E.Items, Nm);
                  when Block => N := N + Count_Self (E.Look, Nm);
                  when others => null;
               end case;
            end loop;
            return N;
         end Count_Self;
         function Unsafe (V : Element_Vectors.Vector) return Boolean is
           (for some E of V =>
              E.Kind in Block | Bit_Field
              or else (E.Kind = Alt and then E.Guard /= 0)
              or else (E.Kind = Name and then Length (E.Args) > 0)
              or else (E.Kind = Group and then Unsafe (E.Items))
              or else Label_Of (E) /= "");

         function Plain_Sequence (V : Element_Vectors.Vector) return Boolean is
           (not V.Is_Empty and then
              (for all E of V => E.Kind in Name | Literal and then E.Min = 1 and then E.Max = 1));

         function Analysis_Of return Ana_Access is
         begin
            if Ana = null then
               Ana := new HBNF_Lookahead.Analysis'(HBNF_Lookahead.Analyze (Rules));
            end if;
            return Ana;
         end Analysis_Of;

         function Nullable (V : Element_Vectors.Vector) return Boolean is
           (HBNF_Lookahead.Seq_Nullable
              (Rules, Analysis_Of.Nullable, V, 1, Natural (V.Length)));

         procedure First_Of_Seq (V : Element_Vectors.Vector; Set : out HBNF_Lookahead.Cp_Set) is
            Null_Seq : Boolean;
         begin
            HBNF_Lookahead.Branch_First
              (Analysis_Of.all, Rules, V, (First => 1, Last => Natural (V.Length)), Set, Null_Seq);
         end First_Of_Seq;

         function Starts_With (T, B : Element_Vectors.Vector) return Boolean is
           (Natural (T.Length) >= Natural (B.Length)
            and then (for all I in 0 .. Natural (B.Length) - 1 =>
                        Same_Element (T (T.First_Index + I), B (B.First_Index + I))));
         --  F3 with more than two alternatives: `r = t1 r | t2 r | b1 | b2` is `*( t1 | t2 ) ( b1 | b2 )` when what a step begins
         --  with is not what any other alternative can begin with, so that backing out of a step never let another one match.
         --  Empty New_Pat: the rule is not of that shape.
         function Many_Branches
           (R : Rule; Brs : HBNF_Lookahead.Bounds_Vectors.Vector) return Element_Vectors.Vector
         is
            V                    : Element_Vectors.Vector renames R.Pattern;
            Steps, Bases, Result : Element_Vectors.Vector;
            N_Steps, N_Bases     : Natural := 0;
            Firsts               : array (1 .. Natural (Brs.Length)) of HBNF_Lookahead.Cp_Set;
            Is_Step              : array (1 .. Natural (Brs.Length)) of Boolean := [others => False];

            --  Br without its last Drop elements, as the next alternative of To
            procedure Add (To : in out Element_Vectors.Vector; Count : in out Natural; Br : HBNF_Lookahead.Bounds; Drop : Natural) is
            begin
               if Count > 0 then
                  To.Append (Copy (V (Br.First - 1)));   --  the `|` before it
               end if;
               for K in Br.First .. Br.Last - Drop loop
                  To.Append (Copy (V (K)));
               end loop;
               Count := Count + 1;
            end Add;
         begin
            for I in Firsts'Range loop
               declare
                  Br   : constant HBNF_Lookahead.Bounds := Brs (I);
                  Part : Element_Vectors.Vector;
               begin
                  if Br.Last < Br.First then
                     return Element_Vectors.Empty_Vector;
                  end if;
                  Is_Step (I) := Br.Last > Br.First and then V (Br.Last).Kind = Name and then V (Br.Last).Name = R.Name
                    and then V (Br.Last).Min = 1 and then V (Br.Last).Max = 1;
                  for K in Br.First .. Br.Last - (if Is_Step (I) then 1 else 0) loop
                     Part.Append (V (K));
                  end loop;
                  if Count_Self (Part, R.Name) > 0 or else Nullable (Part) then
                     return Element_Vectors.Empty_Vector;
                  end if;
                  First_Of_Seq (Part, Firsts (I));
                  if Is_Step (I) then
                     Add (Steps, N_Steps, Br, 1);
                  else
                     Add (Bases, N_Bases, Br, 0);
                  end if;
               end;
            end loop;
            if N_Steps = 0 or else N_Bases = 0 then
               return Element_Vectors.Empty_Vector;
            end if;
            for I in Firsts'Range loop
               for K in Firsts'Range loop
                  if I /= K and then Is_Step (I)
                    and then not HBNF_Lookahead.Is_Empty (HBNF_Lookahead.Meet (Firsts (I), Firsts (K)))
                  then
                     return Element_Vectors.Empty_Vector;
                  end if;
               end loop;
            end loop;
            Result.Append (new Element'(Kind => Group, Min => 0, Max => -1, Items => Steps));
            if N_Bases = 1 then
               Result.Append_Vector (Bases);
            else
               Result.Append (new Element'(Kind => Group, Min => 1, Max => 1, Items => Bases));
            end if;
            return Result;
         end Many_Branches;

      begin
         if not Tail_Loop then
            return;
         end if;
         for J in 1 .. Natural (Rules.Length) loop
            declare
               R   : Rule := Rules (J);
               V   : constant Element_Vectors.Vector := R.Pattern;
               Brs : constant HBNF_Lookahead.Bounds_Vectors.Vector := HBNF_Lookahead.Branches (V);
            begin
               if R.Left_Bases = 0 and then Natural (Brs.Length) > 2
                 and then R.Jet_Code = Null_Unbounded_String and then R.Action_Code = Null_Unbounded_String
                 and then Index (R.Name, "(") = 0 and then not Unsafe (V) and then Count_Self (V, R.Name) > 0
               then
                  declare
                     New_Pat : constant Element_Vectors.Vector := Many_Branches (R, Brs);
                  begin
                     if not New_Pat.Is_Empty then
                        R.Pattern := New_Pat;
                        Rules.Replace_Element (J, R);
                        if Lint_On then
                           Lint (To_String (R.Name) & ":tail-loop", "`" & To_String (R.Name)
                                 & "` is right recursive: read as a loop (form F3; --no-tail-loop keeps the recursion)");
                        end if;
                     end if;
                  end;
               elsif R.Left_Bases = 0 and then Natural (Brs.Length) = 2
                 and then R.Jet_Code = Null_Unbounded_String and then R.Action_Code = Null_Unbounded_String
                 and then Index (R.Name, "(") = 0 and then not Unsafe (V) and then Count_Self (V, R.Name) = 1
               then
                  declare
                     Tail_First : constant Boolean :=
                       Brs (1).Last > Brs (1).First and then V (Brs (1).Last).Kind = Name
                       and then V (Brs (1).Last).Name = R.Name;
                     TB   : constant HBNF_Lookahead.Bounds := Brs (if Tail_First then 1 else 2);
                     BB   : constant HBNF_Lookahead.Bounds := Brs (if Tail_First then 2 else 1);
                     Self : constant Boolean := TB.Last > TB.First and then V (TB.Last).Kind = Name
                       and then V (TB.Last).Name = R.Name and then V (TB.Last).Min = 1 and then V (TB.Last).Max = 1;
                     T, B, New_Pat : Element_Vectors.Vector;
                     Form : Natural := 0;
                  begin
                     if Self and then BB.Last >= BB.First then
                        for K in TB.First .. TB.Last - 1 loop
                           T.Append (V (K));
                        end loop;
                        for K in BB.First .. BB.Last loop
                           B.Append (V (K));
                        end loop;
                        if not Tail_First then
                           --  F1: the base first, then the tail
                           if Scan_Look and then Plain_Sequence (B) and then not T.Is_Empty and then not Nullable (T) then
                              Form := 1;
                              declare
                                 Items : Element_Vectors.Vector;
                              begin
                                 Items.Append
                                   (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1, Op => B_Not, Ctx => <>,
                                                 Path => <>, Id => 0, Look => Copy_All (B), Code => <>));
                                 Items.Append_Vector (Copy_All (T));
                                 New_Pat.Append (new Element'(Kind => Group, Min => 0, Max => -1, Items => Items));
                                 New_Pat.Append_Vector (Copy_All (B));
                              end;
                           end if;
                        elsif Starts_With (T, B) then
                           --  F2: the tail begins with the base
                           if not Nullable (B) then
                              Form := 2;
                              declare
                                 Items : Element_Vectors.Vector;
                              begin
                                 if Natural (T.Length) = Natural (B.Length) then
                                    New_Pat.Append
                                      (new Element'(Kind => Group, Min => 1, Max => -1, Items => Copy_All (B)));
                                 else
                                    for K in T.First_Index + Natural (B.Length) .. T.Last_Index loop
                                       Items.Append (Copy (T (K)));
                                    end loop;
                                    Items.Append_Vector (Copy_All (B));
                                    New_Pat.Append_Vector (Copy_All (B));
                                    New_Pat.Append (new Element'(Kind => Group, Min => 0, Max => -1, Items => Items));
                                 end if;
                              end;
                           end if;
                        elsif not T.Is_Empty and then not Nullable (T) and then not Nullable (B) then
                           --  F3: nothing in common between what t and b begin with
                           declare
                              FT, FB : HBNF_Lookahead.Cp_Set;
                           begin
                              First_Of_Seq (T, FT);
                              First_Of_Seq (B, FB);
                              if HBNF_Lookahead.Is_Empty (HBNF_Lookahead.Meet (FT, FB)) then
                                 Form := 3;
                                 New_Pat.Append (new Element'(Kind => Group, Min => 0, Max => -1, Items => Copy_All (T)));
                                 New_Pat.Append_Vector (Copy_All (B));
                              end if;
                           end;
                        end if;
                        if Form /= 0 then
                           R.Pattern := New_Pat;
                           Rules.Replace_Element (J, R);
                           if Lint_On then
                              Lint (To_String (R.Name) & ":tail-loop",
                                    "`" & To_String (R.Name) & "` is right recursive: read as a loop (form F"
                                    & Natural'Image (Form) (2 .. Natural'Image (Form)'Last)
                                    & "; --no-tail-loop keeps the recursion)");
                           end if;
                        end if;
                     end if;
                  end;
               end if;
            end;
         end loop;
      end Right_Recursion_To_Loops;

      procedure Resolve_Brackets (V : Element_Vectors.Vector) is
      begin
         for E of V loop
            if E.Kind = Name and then Length (E.Name) > 0
              and then Slice (E.Name, 1, 1) = "<"
            then
               declare
                  S  : constant String := To_String (E.Name);
                  N  : constant Positive :=
                    Positive'Value (S (S'First + 1 .. S'Last - 1));
                  Id : constant String :=
                    Prose_Id (To_String (Prose_Sites (N).Text));
               begin
                  if Id /= "" and then By_Name.Contains (Id) then
                     E.Name := To_Unbounded_String (Id);
                     if not Bnf_Spellings.Contains (Id) then
                        Bnf_Spellings.Insert
                          (Id, "<" & To_String (Prose_Sites (N).Text) & ">");
                     end if;
                  end if;
               end;
            elsif E.Kind = Group then
               Resolve_Brackets (E.Items);
            end if;
         end loop;
      end Resolve_Brackets;

      --  The message for a rule written between brackets that nothing
      --  defines: T is what is between them, Max the repetition in front of
      --  it, Only whether it is the whole of the rule it is in.
      function Not_Written
        (T : String; Max : Integer; Only : Boolean; In_Rule : String)
         return String
      is
         Last : Natural := 0;
      begin
         while Last < T'Length
           and then (T (T'First + Last) in 'a' .. 'z' | 'A' .. 'Z'
                     | '0' .. '9' | '-')
         loop
            Last := Last + 1;
         end loop;
         declare
            --  A rule name: the whole description, or its first word before
            --  a comma (`<host, see ...>`); not the start of a sentence
            --  (`<to be written>`).
            Guess : constant String :=
              (if Last > 0
                 and then (Last = T'Length or else T (T'First + Last) = ',')
               then T (T'First .. T'First + Last - 1) else "");
         begin
            return
              "not written yet, in `" & In_Rule & "`: <" & T & ">"
              & ASCII.LF
              & "  `<...>` names a rule, as Backus and Naur write a "
              & "nonterminal (ABNF also uses it to describe a rule in "
              & "words), and no rule of that name is written.  Write it: `<"
              & T & "> = ...` at the start of a line, or `" & Prose_Id (T)
              & " = ...`."
              & (if Max = 0 then
                   ASCII.LF & "  `0<" & T & ">` repeats a description zero "
                   & "times, which is to say it matches nothing: write it `0"
                   & Guess & "`, or leave it out"
                 elsif Guess = In_Rule then
                   ASCII.LF & "  This says `" & In_Rule & "` is defined "
                   & "elsewhere, and this rule has the same name: `include` "
                   & "the file that defines it and delete this line.  (A "
                   & "later `=` replaces an earlier one, so keeping it would "
                   & "replace the real rule with nothing.)"
                 elsif Guess'Length > 0 then
                   ASCII.LF & "  This probably means the rule `" & Guess
                   & "`, defined elsewhere: "
                   & (if Only then "write `" & In_Rule & " = " & Guess & "`"
                      else "write `" & Guess & "` here")
                   & ", and `include` the file that defines it"
                 else "");
         end;
      end Not_Written;

      procedure Check_Prose (V : Element_Vectors.Vector; In_Rule : String) is
      begin
         for E of V loop
            if E.Kind = Name and then Length (E.Name) > 0
              and then Slice (E.Name, 1, 1) = "<"
            then
               declare
                  S : constant String := To_String (E.Name);
                  N : constant Positive :=
                    Positive'Value (S (S'First + 1 .. S'Last - 1));
               begin
                  Report
                    (Prose_Sites (N),
                     Not_Written
                       (To_String (Prose_Sites (N).Text), E.Max,
                        Natural (V.Length) = 1 and then V.First_Element = E
                        and then E.Min = 1 and then E.Max = 1,
                        In_Rule));
               end;
            elsif E.Kind = Group then
               Check_Prose (E.Items, In_Rule);
            end if;
         end loop;
      end Check_Prose;

      --  A name nothing defines.  Backus and Naur write a terminal bare, and
      --  ABNF a rule bare, so a bare word may be either; hbnf says a terminal
      --  is quoted, and only a rule is a bare name.  One written between
      --  brackets is a rule not written yet.
      Told_Tokens : String_Lists.Vector;   --  declared tokens already said

      procedure Check_Undefined (V : Element_Vectors.Vector; In_Rule : String)
      is
      begin
         for E of V loop
            if E.Kind = Name and then Length (E.Name) > 0
              and then Slice (E.Name, 1, 1) /= "<"
              and then not By_Name.Contains (To_String (E.Name))
              and then not Is_Core_Name (To_String (E.Name))
              and then not Is_Wire_Rule (To_String (E.Name))
            then
               declare
                  Sited : Boolean := False;
               begin
                  for S of Prose_Sites loop
                     if S.Alt = E then
                        Sited := True;
                        Report
                          (S, Not_Written
                                (To_String (S.Text), E.Max,
                                 Natural (V.Length) = 1
                                 and then V.First_Element = E
                                 and then E.Min = 1 and then E.Max = 1,
                                 In_Rule));
                        exit;
                     end if;
                  end loop;
                  if not Sited then
                     for T of Declared_Tokens loop
                        if T.Name = E.Name then
                           Sited := True;
                           if not (for some X of Told_Tokens => X = E.Name)
                           then
                              Told_Tokens.Append (E.Name);
                           Report
                             ("in rule `" & In_Rule & "`: `"
                              & To_String (E.Name) & "` is declared `%token` "
                              & "(line" & Natural'Image (T.Line) & ") but "
                              & "nothing defines it" & ASCII.LF
                              & "  yacc leaves a token to its lexer.  hbnf "
                              & "reads characters, so a token is a rule: "
                              & (if T.Spelling /= Null_Unbounded_String then
                                   "the standard spells it `"
                                   & To_String (T.Spelling) & "`, so write `"
                                   & To_String (E.Name) & " = """
                                   & To_String (T.Spelling) & """`"
                                 else
                                   "this one is a class of text, so write `"
                                   & To_String (E.Name) & " = ...` as a rule "
                                   & "of characters, for example `NAME = "
                                   & "ALPHA *( ALPHA / DIGIT / ""_"" )`"));
                           end if;
                           exit;
                        end if;
                     end loop;
                  end if;
                  if not Sited then
                     Report ("in rule `" & In_Rule & "`: `" & To_String (E.Name)
                             & "` is not defined as a rule" & ASCII.LF
                             & "  Backus-Naur form writes a terminal bare, `"
                             & To_String (E.Name) & "`; hbnf writes it in "
                             & "quotes, `""" & To_String (E.Name) & """`, and "
                             & "a bare name is a rule.  If it is a rule, "
                             & "write `" & To_String (E.Name) & " = ...`");
                  end if;
               end;
            elsif E.Kind = Group then
               Check_Undefined (E.Items, In_Rule);
            end if;
         end loop;
      end Check_Undefined;
   begin
      --  --root=: the named rule goes first, which is what makes it the root.
      --  Every later step (the checks, the lifting, the emitters) then sees
      --  the grammar as that rule's, and what it does not reach is dropped.
      if Root_Rule /= Null_Unbounded_String then
         declare
            J : Natural := 0;
         begin
            for K in 1 .. Natural (Rules.Length) loop
               if To_String (Rules (K).Name) = To_String (Root_Rule) then
                  J := K;
                  exit;
               end if;
            end loop;
            if J = 0 then
               --  a rule of bit fields is in the bit layer's store, and was put first there
               declare
                  Is_Bit_Rule : constant Boolean :=
                    (for some W of Wire_Store => W.Name = Root_Rule);
               begin
                  if not Is_Bit_Rule then
                     raise Parse_Error with
                       "root " & To_String (Root_Rule) & " (the `root` directive or --root=): the schema has no rule"
                       & " of that name";
                  end if;
               end;
            end if;
            if J > 1 then
               declare
                  R : constant Rule := Rules (J);
               begin
                  Rules.Delete (J);
                  Rules.Insert (1, R);
               end;
            end if;
         end;
      end if;

      --  `~x`: every negation becomes a reference to a rule of the ranges the
      --  complement of x covers, before anything else looks at the rules.  x
      --  matches one code point (a class), so its complement is a set of
      --  ranges, and a rule of ranges is a character rule like any other: the
      --  scanners, the lookahead and the four backends need no new case.
      declare
         type Pair is record
            Lo, Hi : Natural;
         end record;
         package Pair_Vectors is new Ada.Containers.Vectors (Positive, Pair);
         Max_Cp : constant := 16#10FFFF#;
         Made   : Rule_Vectors.Vector;

         function Hex (C : Natural) return String is
            D : constant String := "0123456789ABCDEF";
         begin
            if C < 16 then
               return [D (C + 1)];
            end if;
            return Hex (C / 16) & D (C mod 16 + 1);
         end Hex;

         function Find_Rule (N : String) return Natural is
         begin
            for K in 1 .. Natural (Rules.Length) loop
               if To_String (Rules (K).Name) = N then
                  return K;
               end if;
            end loop;
            return 0;
         end Find_Rule;

         --  Does the string hold exactly one UTF-8 code point?
         function One_Cp (S : String) return Boolean is
            B : constant Natural :=
              (if S'Length = 0 then 0 else Character'Pos (S (S'First)));
         begin
            return S'Length = 1
              or else (S'Length = 2 and then B in 16#C0# .. 16#DF#)
              or else (S'Length = 3 and then B in 16#E0# .. 16#EF#)
              or else (S'Length = 4 and then B in 16#F0# .. 16#F7#);
         end One_Cp;

         function Code_Point (S : String) return Natural is
            function B (K : Natural) return Natural is
              (Character'Pos (S (S'First + K)));
         begin
            if B (0) < 16#80# then
               return B (0);
            elsif B (0) < 16#E0# then
               return (B (0) - 16#C0#) * 64 + B (1) mod 64;
            elsif B (0) < 16#F0# then
               return (B (0) - 16#E0#) * 4096 + (B (1) mod 64) * 64
                      + B (2) mod 64;
            else
               return (B (0) - 16#F0#) * 262144 + (B (1) mod 64) * 4096
                      + (B (2) mod 64) * 64 + B (3) mod 64;
            end if;
         end Code_Point;

         procedure Refuse (Owner, Why : String) is
         begin
            raise Parse_Error with
              "in rule `" & Owner & "`: " & Why & ASCII.LF
              & "  `~x` is one code point that is not in x, and `*~x` a run of "
              & "them; x is a class: a one-character string, a range, a rule "
              & "of those, or alternatives of those";
         end Refuse;

         procedure Add_Cp (Acc : in out Pair_Vectors.Vector; Lo, Hi : Natural) is
         begin
            Acc.Append (Pair'(Lo => Lo, Hi => Hi));
         end Add_Cp;

         procedure Add (Owner : String; E : Element_Access;
                        Acc : in out Pair_Vectors.Vector; Depth : Natural);

         procedure Add_Branches (Owner : String; Els : Element_Vectors.Vector;
                                 Acc : in out Pair_Vectors.Vector;
                                 Depth : Natural) is
            In_Branch : Natural := 0;
            Pending   : Element_Access;
         begin
            for E of Els loop
               if E.Kind = Alt then
                  if In_Branch /= 1 then
                     Refuse (Owner, "an alternative of the class is not one "
                             & "character");
                  end if;
                  Add (Owner, Pending, Acc, Depth);
                  In_Branch := 0;
               else
                  In_Branch := In_Branch + 1;
                  Pending := E;
               end if;
            end loop;
            if In_Branch /= 1 then
               Refuse (Owner, "an alternative of the class is not one "
                       & "character");
            end if;
            Add (Owner, Pending, Acc, Depth);
         end Add_Branches;

         function Normalized (Acc : Pair_Vectors.Vector)
           return Pair_Vectors.Vector is
            Sorted : Pair_Vectors.Vector := Acc;
            Result : Pair_Vectors.Vector;
         begin
            for I in 1 .. Natural (Sorted.Length) loop
               for J in 1 .. Natural (Sorted.Length) - I loop
                  if Sorted (J + 1).Lo < Sorted (J).Lo then
                     declare
                        T : constant Pair := Sorted (J);
                     begin
                        Sorted.Replace_Element (J, Sorted (J + 1));
                        Sorted.Replace_Element (J + 1, T);
                     end;
                  end if;
               end loop;
            end loop;
            for P of Sorted loop
               if not Result.Is_Empty
                 and then P.Lo <= Result.Last_Element.Hi + 1
               then
                  if P.Hi > Result.Last_Element.Hi then
                     Result.Replace_Element
                       (Result.Last_Index,
                        Pair'(Lo => Result.Last_Element.Lo, Hi => P.Hi));
                  end if;
               else
                  Result.Append (P);
               end if;
            end loop;
            return Result;
         end Normalized;

         function Complement (Acc : Pair_Vectors.Vector)
           return Pair_Vectors.Vector is
            Set    : constant Pair_Vectors.Vector := Normalized (Acc);
            Result : Pair_Vectors.Vector;
            Next   : Natural := 0;
         begin
            for P of Set loop
               if P.Lo > Next then
                  Result.Append (Pair'(Lo => Next, Hi => P.Lo - 1));
               end if;
               Next := P.Hi + 1;
            end loop;
            if Next <= Max_Cp then
               Result.Append (Pair'(Lo => Next, Hi => Max_Cp));
            end if;
            return Result;
         end Complement;

         procedure Add (Owner : String; E : Element_Access;
                        Acc : in out Pair_Vectors.Vector; Depth : Natural) is
         begin
            if Depth = 0 then
               Refuse (Owner, "a class refers to itself");
            elsif E.Min /= 1 or else E.Max /= 1 then
               Refuse (Owner, "the class repeats something");
            end if;
            case E.Kind is
               when Char_Range =>
                  Add_Cp (Acc, E.Lo, E.Hi);
               when Literal =>
                  declare
                     L : constant String := To_String (E.Lit);
                  begin
                     if not One_Cp (L) then
                        Refuse (Owner, "`""" & L & """` is more than one "
                                & "character");
                     end if;
                     declare
                        C : constant Natural := Code_Point (L);
                     begin
                        Add_Cp (Acc, C, C);
                        if E.No_Case and then C in 65 .. 90 then
                           Add_Cp (Acc, C + 32, C + 32);
                        elsif E.No_Case and then C in 97 .. 122 then
                           Add_Cp (Acc, C - 32, C - 32);
                        end if;
                     end;
                  end;
               when Group =>
                  Add_Branches (Owner, E.Items, Acc, Depth - 1);
               when Bit_Field =>
                  null;     --  a rule with bit fields never reaches here (Split_Wire)
               when Negation =>
                  declare
                     Inner : Pair_Vectors.Vector;
                  begin
                     Add_Branches (Owner, E.Operand, Inner, Depth - 1);
                     for P of Complement (Inner) loop
                        Acc.Append (P);
                     end loop;
                  end;
               when Name =>
                  declare
                     N : constant String := To_String (E.Name);
                     J : constant Natural := Find_Rule (N);
                  begin
                     if Is_Core_Name (N) then
                        Refuse (Owner, "`" & N & "` is a built-in type, not "
                                & "a class of one character");
                     elsif J = 0 then
                        Refuse (Owner, "`" & N & "` is not defined");
                     elsif Rules (J).Jet_Code /= Null_Unbounded_String then
                        Refuse (Owner, "`" & N & "` is code, and its "
                                & "characters are not known");
                     end if;
                     Add_Branches (Owner, Rules (J).Pattern, Acc, Depth - 1);
                  end;
               when others =>
                  Refuse (Owner, "that is not a class of characters");
            end case;
         end Add;

         --  The rule of the complement's ranges, made once per set.
         function Rule_For (Owner : String; Ranges : Pair_Vectors.Vector)
           return String is
            Name : Unbounded_String := To_Unbounded_String ("not-x");
            Pat  : Element_Vectors.Vector;
         begin
            if Ranges.Is_Empty then
               Refuse (Owner, "the class is every character, so its "
                       & "complement matches nothing");
            end if;
            for K in 1 .. Natural (Ranges.Length) loop
               if K > 1 then
                  Append (Name, "_");
                  Pat.Append (new Element'(Kind => Alt, Min => 1, Max => 1,
                                           Guard => 0, Union => False));
               end if;
               Append (Name, Hex (Ranges (K).Lo));
               if Ranges (K).Hi /= Ranges (K).Lo then
                  Append (Name, "-" & Hex (Ranges (K).Hi));
               end if;
               Pat.Append (new Element'(Kind => Char_Range, Min => 1, Max => 1,
                                        Lo => Ranges (K).Lo,
                                        Hi => Ranges (K).Hi));
            end loop;
            if Find_Rule (To_String (Name)) = 0
              and then not (for some R of Made => R.Name = Name)
            then
               Made.Append
                 (Rule'(Name => Name, Pattern => Pat,
                        Leading_Comment => Null_Unbounded_String,
                        Trailing_Comment => Null_Unbounded_String,
                        Jet_Code => Null_Unbounded_String,
                        Action_Code => Null_Unbounded_String,
                        Left_Bases => 0,
                        Whitespace => Null_Unbounded_String));
            end if;
            return To_String (Name);
         end Rule_For;

         procedure Walk (Owner : String; V : in out Element_Vectors.Vector) is
         begin
            for I in 1 .. Natural (V.Length) loop
               declare
                  E : constant Element_Access := V (I);
               begin
                  if E.Kind = Negation then
                     declare
                        Set : Pair_Vectors.Vector;
                     begin
                        Add_Branches (Owner, E.Operand, Set, 20);
                        V.Replace_Element
                          (I, new Element'
                                (Kind => Name, Min => E.Min, Max => E.Max,
                                 Name => To_Unbounded_String
                                           (Rule_For (Owner, Complement (Set))),
                                 Fold => False, Args => Null_Unbounded_String));
                     end;
                  elsif E.Kind = Group then
                     Walk (Owner, E.Items);
                  end if;
               end;
            end loop;
         end Walk;
      begin
         for J in 1 .. Natural (Rules.Length) loop
            declare
               Pat : Element_Vectors.Vector := Rules (J).Pattern;
            begin
               Walk (To_String (Rules (J).Name), Pat);
               Rules (J).Pattern := Pat;
            end;
         end loop;
         for R of Made loop
            Rules.Append (R);
         end loop;
      end;

      --  Do keywords exist here?  (See Keywords_Apply.)  Said first: whether a
      --  rule is a character rule depends on it.
      Words_Used := Names_A_Word (Rules);

      --  The built-in lexical scanner actions: the classic word/int/str scanners and the
      --  default whitespace, as hand-written `%scan{}` code a grammar
      --  (obconf) may override.  A grammar that defines its own rule keeps
      --  it; `Reachable` drops an injected scanner action nothing references.
      declare
         procedure Inject_Jet (Name, Code : String) is
            Present : Boolean := False;
         begin
            for R of Rules loop
               if To_String (R.Name) = Name then
                  Present := True;
                  exit;
               end if;
            end loop;
            if not Present then
               Rules.Append
                 (Rule'(Name            => To_Unbounded_String (Name),
                        Pattern         => Element_Vectors.Empty_Vector,
                        Leading_Comment => Null_Unbounded_String,
                        Trailing_Comment => Null_Unbounded_String,
                        Jet_Code        => To_Unbounded_String (Code),
                        Action_Code     => Null_Unbounded_String,
                        Left_Bases      => 0,
                        Whitespace      => Null_Unbounded_String));
            end if;
         end Inject_Jet;
      begin
         Inject_Jet ("word",
           "size_t i = pos;" & ASCII.LF &
           "if (i >= len" & ASCII.LF &
           "    || !((s[i] >= 'a' && s[i] <= 'z')" & ASCII.LF &
           "         || (s[i] >= 'A' && s[i] <= 'Z')" & ASCII.LF &
           "         || s[i] == '_' || s[i] == '-'))" & ASCII.LF &
           "    return 0;" & ASCII.LF &
           "i++;" & ASCII.LF &
           "while (i < len" & ASCII.LF &
           "       && ((s[i] >= 'a' && s[i] <= 'z')" & ASCII.LF &
           "           || (s[i] >= 'A' && s[i] <= 'Z')" & ASCII.LF &
           "           || (s[i] >= '0' && s[i] <= '9')" & ASCII.LF &
           "           || s[i] == '_' || s[i] == '-'" & ASCII.LF &
           "           || s[i] == '.'))" & ASCII.LF &
           "    i++;" & ASCII.LF &
           "return i - pos;");
         Inject_Jet ("int",
           "size_t i = pos, start;" & ASCII.LF &
           "if (i < len && s[i] == '-' && i + 1 < len" & ASCII.LF &
           "    && s[i + 1] >= '0' && s[i + 1] <= '9')" & ASCII.LF &
           "    i++;" & ASCII.LF &
           "start = i;" & ASCII.LF &
           "while (i < len && s[i] >= '0' && s[i] <= '9')" & ASCII.LF &
           "    i++;" & ASCII.LF &
           "return i > start ? i - pos : 0;");
         Inject_Jet ("str",
           "size_t i;" & ASCII.LF &
           "if (pos >= len || s[pos] != '""')" & ASCII.LF &
           "    return 0;" & ASCII.LF &
           "i = pos + 1;" & ASCII.LF &
           "while (i < len && s[i] != '""') {" & ASCII.LF &
           "    if (s[i] == '\\' && i + 1 < len)" & ASCII.LF &
           "        i++;" & ASCII.LF &
           "    i++;" & ASCII.LF &
           "}" & ASCII.LF &
           "if (i >= len || s[i] != '""')" & ASCII.LF &
           "    return 0;" & ASCII.LF &
           "return i + 1 - pos;");
         Inject_Jet ("ws",
           "if (pos < len) {" & ASCII.LF &
           "    char c = s[pos];" & ASCII.LF &
           "    if (c == ' ' || c == '\t' || c == '\r'" & ASCII.LF &
           "        || c == '\n')" & ASCII.LF &
           "        return 1;" & ASCII.LF &
           "}" & ASCII.LF &
           "return 0;");
      end;

      --  An RFC may define a rule with the name of one of hbnf's built-in
      --  types (RFC 5322 defines `atom` and `word` as structures).  In hbnf
      --  such a name reads as a value, in every backend, so the reader gives
      --  the rule another name, `atom-rule`, here and everywhere it is
      --  referred to, and says so.
      declare
         procedure Rename_In
           (V : Element_Vectors.Vector; Old : String; Fresh : Unbounded_String)
         is
         begin
            for E of V loop
               if E.Kind = Name and then To_String (E.Name) = Old then
                  E.Name := Fresh;
               elsif E.Kind = Group then
                  Rename_In (E.Items, Old, Fresh);
               end if;
            end loop;
         end Rename_In;
      begin
         for J in 1 .. Natural (Rules.Length) loop
            declare
               Old : constant String := To_String (Rules (J).Name);
            begin
               --  Exactly a built-in's name, and not a scanner (a character rule
               --  stands in for the built-in; a structure or a rule of only
               --  literals cannot); or the same name in another case (yacc's
               --  `WORD` token): the generated code makes one name of the two.
               if Rules (J).Jet_Code = Null_Unbounded_String
                 and then
                   ((Is_Core_Name (Old)
                     and then not Is_Char_Rule (Rules, Old)
                     and then not Rules (J).Pattern.Is_Empty)
                    --  `flag` and `bool` are values (yes or no) that a rule of text cannot stand in for, as one of `word`, `int` or
                    --  `str` can: a rule of the grammar with such a name was never read, the built-in was (section 26, item 36)
                    or else ((Old = "flag" or else Old = "bool") and then not Rules (J).Pattern.Is_Empty)
                    or else (Old /= To_Lower (Old)
                             and then Is_Core_Name (To_Lower (Old))
                             --  A dialect's prefix already keeps `WORD`
                             --  and `word` apart.
                             and then Flag_Dialect = Null_Unbounded_String
                             and then File_Dialect = Null_Unbounded_String))
               then
                  declare
                     Fresh : constant Unbounded_String :=
                       To_Unbounded_String (Old & "-rule");
                  begin
                     for K in 1 .. Natural (Rules.Length) loop
                        Rename_In (Rules (K).Pattern, Old, Fresh);
                     end loop;
                     declare
                        R : Rule := Rules (J);
                     begin
                        R.Name := Fresh;
                        Rules.Replace_Element (J, R);
                     end;
                     if not Bnf_Spellings.Contains (To_String (Fresh)) then
                        Bnf_Spellings.Insert (To_String (Fresh), Old);
                     end if;
                     Warn_Once
                       ("core-name:" & Old, "",
                        "the rule `" & Old & "` has the name of a built-in "
                        & "type, which hbnf reads as one value in every "
                        & "backend, so here it is called `" & To_String (Fresh)
                        & "` (in the tree too) wherever the grammar refers to "
                        & "it");
                  end;
               end if;
            end;
         end loop;
      end;

      --  A `word` that was renamed and is more than text (it builds a structure) reads no keywords: unless `word` or `atom` is
      --  still named, the grammar is one without them.
      if (for some R of Rules => To_String (R.Name) = "word-rule")
        and then not Is_Char_Rule (Rules, "word-rule")
      then
         Words_Used := Names_A_Word (Rules);
      end if;

      --  A notation whose names are case-sensitive (yacc's: `name` the rule, `NAME` the token)
      --  may use two names that differ only in case; here they would be one name, and so
      --  would the identifiers of the generated code.  The reader gives the one with more
      --  capitals (the token) another name, `NAME-token`, here and everywhere it is used,
      --  and says so.
      if Flag_Dialect /= Null_Unbounded_String
        or else File_Dialect /= Null_Unbounded_String
      then
         declare
            procedure Rename_In
              (V : Element_Vectors.Vector; Old : String; Fresh : Unbounded_String)
            is
            begin
               for E of V loop
                  if E.Kind = Name and then To_String (E.Name) = Old then
                     E.Name := Fresh;
                  elsif E.Kind = Group then
                     Rename_In (E.Items, Old, Fresh);
                  end if;
               end loop;
            end Rename_In;

            function Capitals (S : String) return Natural is
               N : Natural := 0;
            begin
               for C of S loop
                  if C in 'A' .. 'Z' then
                     N := N + 1;
                  end if;
               end loop;
               return N;
            end Capitals;
         begin
            for J in 1 .. Natural (Rules.Length) loop
               for K in 1 .. Natural (Rules.Length) loop
                  declare
                     A : constant String := To_String (Rules (J).Name);
                     B : constant String := To_String (Rules (K).Name);
                  begin
                     if J /= K and then A /= B
                       and then To_Lower (A) = To_Lower (B)
                       and then Capitals (A) > Capitals (B)
                     then
                        declare
                           Fresh : constant Unbounded_String :=
                             To_Unbounded_String (A & "-token");
                           R : Rule := Rules (J);
                        begin
                           for X in 1 .. Natural (Rules.Length) loop
                              Rename_In (Rules (X).Pattern, A, Fresh);
                           end loop;
                           R.Name := Fresh;
                           Rules.Replace_Element (J, R);
                           if not Bnf_Spellings.Contains (To_String (Fresh)) then
                              Bnf_Spellings.Insert (To_String (Fresh), A);
                           end if;
                           Warn_Once
                             ("case-name:" & A, "",
                              "`" & A & "` and `" & B & "` differ only in case, and "
                              & "hbnf's names ignore case, so here `" & A
                              & "` is called `" & To_String (Fresh) & "` (in the tree "
                              & "too) wherever the grammar refers to it");
                        end;
                     end if;
                  end;
               end loop;
            end loop;
         end;
      end if;

      for J in 1 .. Natural (Rules.Length) loop
         declare
            K : constant String := To_Lower (To_String (Rules (J).Name));
         begin
            By_Name.Include (To_String (Rules (J).Name), J);
            if Folded.Contains (K) then
               Folded.Replace (K, 0);
            else
               Folded.Insert (K, J);
            end if;
         end;
      end loop;
      for R of Rules loop
         Resolve_Brackets (R.Pattern);
      end loop;
      for R of Rules loop
         Resolve (R.Pattern, To_String (R.Name));
      end loop;
      for J in 1 .. Natural (Rules.Length) loop
         declare
            Pat : Element_Vectors.Vector := Rules (J).Pattern;
         begin
            Rewrite_Separated (Pat);
            declare
               R : Rule := Rules (J);
            begin
               R.Pattern := Pat;
               Rules.Replace_Element (J, R);
            end;
         end;
      end loop;
      Right_Recursion_To_Loops;
      Assign_Enum_Values (Rules);
      Look := new HBNF_Lookahead.Analysis'(HBNF_Lookahead.Analyze (Rules));
      Read_Again.Clear;
      Note_Repeated_Prefix (Rules, Look.all);
      if Backref_Seen or else not (for all R of Rules => Place_Decides (R.Pattern)) then
         Read_Again.Clear;
      end if;
      declare
         Used  : constant Rule_Vectors.Vector := Reachable (Rules);
         Lower : Index_Maps.Map;

         --  Is some name in a rule the parser uses defined nowhere?
         function Undefined_In (V : Element_Vectors.Vector) return Boolean is
           (for some E of V =>
              (E.Kind = Name and then Length (E.Name) > 0
               and then Slice (E.Name, 1, 1) /= "<"
               and then not By_Name.Contains (To_String (E.Name))
               and then not Is_Core_Name (To_String (E.Name))
               and then not Is_Wire_Rule (To_String (E.Name)))
              or else (E.Kind = Group and then Undefined_In (E.Items)));

         Any_Undefined : constant Boolean :=
           (for some R of Used => Undefined_In (R.Pattern));
      begin
         for J in 1 .. Natural (Used.Length) loop
            declare
               At_Rule : constant Natural :=
                 By_Name (To_String (Used (J).Name));
               Pat     : Element_Vectors.Vector := Rules (At_Rule).Pattern;
            begin
               --  A name nothing defines matches anything as far as a union
               --  can tell, so while one is missing the unions are left alone;
               --  the missing name is what is reported.
               if not Any_Undefined then
                  Check_Unions
                    (Pat, At_Rule, Look.Follow (At_Rule),
                     Is_Char_Rule (Rules, To_String (Used (J).Name)));
                  if not Element_Vectors."=" (Pat, Rules (At_Rule).Pattern)
                  then
                     declare
                        R : Rule := Rules (At_Rule);
                     begin
                        R.Pattern := Pat;
                        Rules.Replace_Element (At_Rule, R);
                     end;
                  end if;
               end if;
            end;
            --  Only where nothing is skipped between elements: with `ws`
            --  skipped as well, what text can follow what is not decided here.
            if Rules (By_Name (To_String (Used (J).Name))).Whitespace
              = Null_Unbounded_String
            then
               Check_Greedy
                 (Rules (By_Name (To_String (Used (J).Name))).Pattern,
                  By_Name (To_String (Used (J).Name)),
                  Element_Vectors.Empty_Vector);
            end if;
            --  An exception with a phrase on one side parses that side as a
            --  rule; a built-in type has no rule to parse.
            if Excepts.Contains (To_String (Used (J).Name))
              and then not Except_Is_Token (Rules, To_String (Used (J).Name))
            then
               declare
                  X : constant String := To_String (Used (J).Name);
               begin
                  for Side in 1 .. 2 loop
                     declare
                        Op : constant String :=
                          (if Side = 1 then Except_Bases.Element (X)
                           else Excepts.Element (X));
                     begin
                        if Is_Core_Name (Op) then
                           Report ("in rule `" & X & "`: `" & Op & "` is a "
                                   & "built-in type, and `"
                                   & Except_Bases.Element (X) & " - "
                                   & Excepts.Element (X) & "` has a phrase "
                                   & "(a rule that skips whitespace, or is "
                                   & "code) on the other side" & ASCII.LF
                                   & "  In `a - b` that has a phrase on a "
                                   & "side, both sides are parsed as rules: "
                                   & "give the built-in a rule of its own, "
                                   & "`w = " & Op & "`, and write `w`");
                        end if;
                     end;
                  end loop;
               end;
            end if;
            Check_Regex (Used (J).Pattern, To_String (Used (J).Name));
            Check_Prose (Used (J).Pattern, To_String (Used (J).Name));
            Check_Undefined (Used (J).Pattern, To_String (Used (J).Name));
            --  `str`, `atom`, `word`, `int`, `bool`, `flag`, `uN` and `iN` are
            --  the built-in types: a reference to one is a scalar, in every
            --  backend.  A character rule of that name is a scanner for the
            --  same scalar and is the way to widen one (obconf does), but a
            --  rule that builds a struct under such a name would be read as the
            --  scalar in some places and as the struct in others.
            if Is_Core_Name (To_String (Used (J).Name))
              and then Used (J).Jet_Code = Null_Unbounded_String
              and then not Is_Char_Rule (Rules, To_String (Used (J).Name))
              and then (for some E of Used (J).Pattern =>
                          E.Kind = Name or else E.Kind = Group)
            then
               Report ("rule `" & To_String (Used (J).Name) & "` has the name "
                       & "of a built-in type" & ASCII.LF
                       & "  In an RFC, `" & To_String (Used (J).Name)
                       & "` is an ordinary rule, and may build a structure "
                       & "(RFC 5322: `atom = [CFWS] 1*atext [CFWS]`).  In "
                       & "hbnf `str`, `atom`, `word`, `int`, `bool`, `flag` "
                       & "and the sized `u8`..`i64` are built-in types "
                       & "that read as one value, so a rule with such a name "
                       & "cannot be a structure.  Give the rule another name, "
                       & "`" & To_String (Used (J).Name) & "-rule`, and use "
                       & "that name wherever the grammar refers to it");
            end if;
            --  ABNF's rule names ignore case, and so do the identifiers
            --  the backends make of them (TOK_DIGIT, Digit): two rules
            --  whose names differ only in case would be one name there.
            declare
               K : constant String := To_Lower (To_String (Used (J).Name));
            begin
               if Lower.Contains (K)
                 --  A dialect's prefix keeps a rule `WORD` apart from the
                 --  built-in `word`, which has none.
                 and then not ((Flag_Dialect /= Null_Unbounded_String
                                or else File_Dialect /= Null_Unbounded_String)
                               and then
                                 (Is_Core_Name (To_String (Used (J).Name))
                                  or else Is_Core_Name
                                    (To_String (Used (Lower (K)).Name))))
               then
                  Report ("rules `" & To_String (Used (Lower (K)).Name)
                          & "` and `" & To_String (Used (J).Name)
                          & "` differ only in case; ABNF reads them as one "
                          & "name, and so would the generated code");
               else
                  Lower.Include (K, J);
               end if;
            end;
         end loop;
      end;
      --  Single code points in the other rules, now the checks are done.
      declare
         Used : Path_Sets.Set;
         --  The whitespace rule and what it reaches are scanned, so a code point
         --  written in them stays a code point: as a literal, a letter would be a
         --  keyword (`"$" ( %x53 | %x73 )` is not `"$" ( "S" | "s" )`).
         Scanned : constant Path_Sets.Set := Ws_Reach (Rules);

         --  A character rule, as HBNF_Compilable.Is_Char_Rule decides: a
         --  sequence/alternation of ranges, plain literals and references
         --  to other character rules (repetition allowed).  Its Char_Range
         --  terminals stay ranges; a single code point elsewhere becomes a
         --  literal.
         function Is_Char (N : String; Depth : Natural) return Boolean is
            --  A character class: every branch matches one code point, with
            --  no repetition.  Repetition is valid only over a class.
            function Is_Class (N : String; Depth : Natural) return Boolean is
            begin
               if Depth = 0 or else not By_Name.Contains (N) then
                  return False;
               end if;
               declare
                  R : constant Rule := Rules (By_Name (N));
               begin
                  if R.Jet_Code /= Null_Unbounded_String
                    or else R.Pattern.Is_Empty
                  then
                     return False;
                  end if;
                  declare
                     In_Branch : Natural := 0;
                  begin
                     for E of R.Pattern loop
                        if E.Kind = Alt then
                           In_Branch := 0;
                        else
                           if E.Min /= 1 or else E.Max /= 1 then
                              return False;   --  a class has no repetition
                           end if;
                           In_Branch := In_Branch + 1;
                           if In_Branch > 1 then
                              return False;   --  more than one code point
                           end if;
                           case E.Kind is
                              when Char_Range =>
                                 null;
                              when Literal =>
                                 if E.No_Case
                                   or else To_String (E.Lit)'Length /= 1
                                 then
                                    return False;
                                 end if;
                              when Name =>
                                 if not Is_Class
                                   (To_String (E.Name), Depth - 1)
                                 then
                                    return False;
                                 end if;
                              when others =>
                                 return False;
                           end case;
                        end if;
                     end loop;
                     return In_Branch = 1;
                  end;
               end;
            end Is_Class;
         begin
            if Depth = 0 or else not By_Name.Contains (N) then
               return False;
            end if;
            declare
               R : constant Rule := Rules (By_Name (N));
            begin
               if R.Jet_Code /= Null_Unbounded_String or else R.Pattern.Is_Empty
               then
                  return False;
               end if;
               declare
                  Has_Anchor : Boolean := False;
               begin
                  for E of R.Pattern loop
                     case E.Kind is
                        when Char_Range =>
                           Has_Anchor := True;
                        when Alt =>
                           null;
                        when Literal =>
                           --  A repeated literal is a run of that one code
                           --  point; a longer one stays a list.
                           if (E.Min /= 1 or else E.Max /= 1)
                             and then To_String (E.Lit)'Length /= 1
                           then
                              return False;
                           end if;
                        when Name =>
                           if not Is_Char (To_String (E.Name), Depth - 1) then
                              return False;
                           end if;
                           Has_Anchor := True;
                           --  A repeated reference is a run of a character
                           --  class; a longer sequence stays a list.
                           if (E.Min /= 1 or else E.Max /= 1)
                             and then not Is_Class
                               (To_String (E.Name), Depth - 1)
                           then
                              return False;
                           end if;
                        when others =>
                           return False;
                     end case;
                  end loop;
                  return Has_Anchor;
               end;
            end;
         end Is_Char;

         function UTF8 (C : Natural) return String is
            function B (X : Natural) return Character is (Character'Val (X));
         begin
            if C < 16#80# then
               return [1 => B (C)];
            elsif C < 16#800# then
               return [B (16#C0# + C / 64), B (16#80# + C mod 64)];
            elsif C < 16#10000# then
               return [B (16#E0# + C / 4096), B (16#80# + (C / 64) mod 64),
                       B (16#80# + C mod 64)];
            else
               return [B (16#F0# + C / 262144),
                       B (16#80# + (C / 4096) mod 64),
                       B (16#80# + (C / 64) mod 64), B (16#80# + C mod 64)];
            end if;
         end UTF8;

         function Hex (C : Natural) return String is
            D : constant String := "0123456789ABCDEF";
         begin
            if C < 16 then
               return [D (C + 1)];
            end if;
            return Hex (C / 16) & D (C mod 16 + 1);
         end Hex;

         Lifted_Ranges : Rule_Vectors.Vector;

         --  Keep_Points: a single code point stays a range (a rule that is scanned).
         procedure Literalize (V : in out Element_Vectors.Vector;
                               In_Rule : String; Is_Used : Boolean;
                               Keep_Points : Boolean) is
         begin
            for I in 1 .. Natural (V.Length) loop
               declare
                  E : constant Element_Access := V (I);
               begin
                  if E.Kind = Char_Range then
                     if E.Lo = E.Hi then
                        --  (a scanned rule keeps its code points; see Keep_Points)
                        if not Keep_Points then
                           V.Replace_Element
                             (I, new Element'(Kind => Literal, Min => E.Min,
                                              Max => E.Max,
                                              Has_Value => False, Value => 0,
                                              Lit => To_Unbounded_String
                                                       (UTF8 (E.Lo)),
                                              No_Case => False));
                        end if;
                     elsif Is_Used then
                        --  A range in a rule that also names other rules is
                        --  not matched there; it is a rule of its own, and
                        --  the reader writes that rule: `dtext = %x21-5A /
                        --  obs-dtext` is `dtext = dtext-x21-5A / obs-dtext`
                        --  with `dtext-x21-5A = %x21-5A`.
                        declare
                           Fresh : constant String :=
                             In_Rule & "-x" & Hex (E.Lo) & "-" & Hex (E.Hi);
                        begin
                           if not By_Name.Contains (Fresh)
                             and then not (for some R of Lifted_Ranges =>
                                             To_String (R.Name) = Fresh)
                           then
                              declare
                                 Pat : Element_Vectors.Vector;
                              begin
                                 Pat.Append
                                   (new Element'(Kind => Char_Range, Min => 1,
                                                 Max => 1, Lo => E.Lo,
                                                 Hi => E.Hi));
                                 Lifted_Ranges.Append
                                   (Rule'(Name => To_Unbounded_String (Fresh),
                                          Pattern => Pat,
                                          Leading_Comment => Null_Unbounded_String,
                                          Trailing_Comment => Null_Unbounded_String,
                                          Jet_Code => Null_Unbounded_String,
                                          Action_Code => Null_Unbounded_String,
                                          Left_Bases => 0,
                                          Whitespace => Null_Unbounded_String));
                              end;
                           end if;
                           V.Replace_Element
                             (I, new Element'(Kind => Name, Min => E.Min,
                                              Max => E.Max,
                                              Name => To_Unbounded_String (Fresh),
                                              Fold => False, Args => Null_Unbounded_String));
                        end;
                     end if;
                  elsif E.Kind = Group then
                     Literalize (E.Items, In_Rule, Is_Used, Keep_Points);
                  end if;
               end;
            end loop;
         end Literalize;
      begin
         for R of Reachable (Rules) loop
            Used.Include (To_String (R.Name));
         end loop;
         for J in 1 .. Natural (Rules.Length) loop
            declare
               N : constant String := To_String (Rules (J).Name);
            begin
               --  A rule that is only text is one token, scanned, whatever its shape: with keywords in the
               --  grammar a letter written as a literal would make it a phrase that matches a whole word
               --  (`exponent = ( %x45 | %x65 )` beside a `word`), so its code points stay.
               if not Is_Char (N, 32) then
                  Literalize (Rules (J).Pattern, N, Used.Contains (N),
                              Scanned.Contains (N)
                              or else (Keywords_Apply and then Is_Char_Rule (Rules, N)));
               end if;
            end;
         end loop;
         for R of Lifted_Ranges loop
            Rules.Append (R);
            By_Name.Include (To_String (R.Name), Natural (Rules.Length));
         end loop;
      end;
      if Problems /= Null_Unbounded_String then
         Fail (To_String (Problems));
      end if;


      --  A hidden rule is matched and keeps nothing: a text rule is scanned, one that builds structure is read into a
      --  scratch value that is dropped (CONTEXTS section 26, item 4).
      for R of Rules loop
         if Is_Hidden (To_String (R.Name)) then
            if R.Name = Rules (1).Name then
               raise Parse_Error with
                 "`" & To_String (R.Name) & "` is hidden, and it is the rule the "
                 & "grammar starts from: the tree would be empty";
            end if;
         end if;
      end loop;
      for N of Hidden_Bases loop
         if Index_Of (Rules, N) = 0
           and then not (for some R of Rules =>
                           (To_String (R.Name)'Length > N'Length
                            and then To_String (R.Name)
                                       (1 .. N'Length + 1) = N & "_"))
         then
            Warn_Once ("hidden:" & N, "",
                       "`hidden " & N & "` names no rule in this grammar");
         end if;
      end loop;

      --  A rule that is only text except for a lookahead is read a character at a time:
      --  the lookahead keeps it from being one token, so the parser makes a tree node
      --  for each piece instead of scanning the whole run.  Say so where the author
      --  can still change it.
      declare
         function Has_Block (Els : Element_Vectors.Vector) return Boolean is
         begin
            for E of Els loop
               if (E.Kind = Block and then E.Op in B_Not | B_And | B_Both and then not E.Look.Is_Empty)
                 or else (E.Kind = Group and then Has_Block (E.Items))
               then
                  return True;
               end if;
            end loop;
            return False;
         end Has_Block;

         --  Only a rule that repeats text costs a node per piece.
         function Repeats (Els : Element_Vectors.Vector) return Boolean is
         begin
            for E of Els loop
               if E.Kind in Name | Literal | Char_Range | Group
                 and then (E.Min /= 1 or else E.Max /= 1)
               then
                  return True;
               end if;
               if E.Kind = Group and then Repeats (E.Items) then
                  return True;
               end if;
            end loop;
            return False;
         end Repeats;

         function Text_Shaped (Els : Element_Vectors.Vector) return Boolean is
         begin
            for E of Els loop
               case E.Kind is
                  when Literal | Char_Range | Alt =>
                     null;
                  when Block =>
                     if E.Op not in B_Not | B_And | B_Both or else E.Look.Is_Empty then
                        return False;     --  a test or %spaces, not text
                     end if;
                  when Group =>
                     if not Text_Shaped (E.Items) then
                        return False;
                     end if;
                  when Name =>
                     if E.Args /= Null_Unbounded_String
                       or else not (Is_Core_Name (To_String (E.Name))
                                    or else Is_Char_Rule (Rules, To_String (E.Name)))
                     then
                        return False;
                     end if;
                  when others =>
                     return False;
               end case;
            end loop;
            return True;
         end Text_Shaped;
      begin
         for R of Rules loop
            if R.Jet_Code = Null_Unbounded_String
              and then R.Whitespace = Null_Unbounded_String
              and then Has_Block (R.Pattern)
              and then Repeats (R.Pattern)
              and then Text_Shaped (R.Pattern)
              and then not Is_Char_Rule (Rules, To_String (R.Name))
            then
               if Choices_Ok (Rules, R.Pattern, 20) then
                  Warn_Once ("text-lookahead:" & To_String (R.Name), "",
                             "`" & To_String (R.Name) & "` is only text, but its lookahead "
                             & "(`&` or `!`) keeps it from being one token, so it is read a "
                             & "character at a time and builds a tree node for each.  "
                             & "Write the character it looks at as part of the rule "
                             & "(`"":"" safe` for `"":"" &safe`) to make it a token");
               else
                  --  the choices overlap, and that is what stops it: a scanner takes the longest alternative that matches, the
                  --  parser the first, and they differ where one alternative can begin like another (`"a" | "ab"`)
                  Warn_Once ("text-lookahead:" & To_String (R.Name), "",
                             "`" & To_String (R.Name) & "` is only text, but its lookahead "
                             & "(`&` or `!`) keeps it from being one token, because two of its "
                             & "alternatives can begin the same way (`""a"" | ""ab""`: the parser takes the "
                             & "first that matches, a scanner the longest), so it is read a character "
                             & "at a time and builds a tree node for each.  Make the alternatives "
                             & "differ at their first character, or take the lookahead out"
                             & (if Pat_Instances.Contains (To_String (R.Name))
                                then " (it is made by a use of a parameterised rule with a literal or a pattern as its argument: "
                                     & "the argument holds the alternatives)"
                                else ""));
               end if;
            end if;
         end loop;
      end;
   end Finish;

   --  `name =/ alternatives` (RFC 5234 §3.3): add alternatives to the
   --  definition that stands, which may be in another file, joined with
   --  `/`, ABNF's union.  P is at the name.  The rule keeps its comments
   --  and action, and left recursion is read again over the whole.  In a
   --  file with `sensitivity rule-name %i` the name is found whatever its
   --  case.
   procedure Extend (P     : in out Parser;
                     Rules : in out Rule_Vectors.Vector;
                     Index : in out Index_Maps.Map;
                     Name  : Unbounded_String;
                     Line  : Positive)
   is
      use Ada.Characters.Handling;
      Op  : constant Token := P.Toks (P.Pos + 1);
      Where_Op : constant String :=
        Integer'Image (Op.Line) & ":" & Integer'Image (Op.Col) & ": ";
      Key : Unbounded_String := Name;
   begin
      if File_Fold_Names and then not Standing.Contains (To_String (Name))
      then
         declare
            Hits : Natural := 0;
         begin
            for C in Standing.Iterate loop
               if To_Lower (Standing_Maps.Key (C))
                  = To_Lower (To_String (Name))
               then
                  Hits := Hits + 1;
                  Key := To_Unbounded_String (Standing_Maps.Key (C));
               end if;
            end loop;
            if Hits > 1 then
               raise Parse_Error with
                 Where_Op & "`" & To_String (Name) & "` names more than one "
                 & "rule when case is ignored";
            end if;
         end;
      end if;
      if not Standing.Contains (To_String (Key)) then
         raise Parse_Error with
           Where_Op & "`=/` adds alternatives to `" & To_String (Name)
           & "`, which no `=` before it defines";
      end if;
      Next (P);
      Next (P);   --  the `=/`
      declare
         Old     : constant Standing_Rule := Standing (To_String (Key));
         Sep     : constant Element_Access :=
           new Element'(Kind => Alt, Min => 1, Max => 1, Guard => 0, Union => True);
         Raw     : Element_Vectors.Vector := Old.Raw;
         Pattern : Element_Vectors.Vector;
         Bases   : Natural;
         R       : Rule := Old.R;
      begin
         if Old.R.Jet_Code /= Null_Unbounded_String then
            raise Parse_Error with
              Where_Op & "`" & To_String (Key) & "` is a jet; `=/` cannot add "
              & "alternatives to it";
         end if;
         if Cur (P).Kind = T_Code
           or else (Cur (P).Kind = T_Pct
                    and then To_String (Cur (P).Text) in "scan" | "action")
         then
            raise Parse_Error with
              Where_Op & "`=/` takes alternatives; a jet or an action goes "
              & "with the `=` definition";
         end if;
         Union_Sites.Append (Here (Op.Line, Op.Col, "=/", Sep));
         Raw.Append (Sep);
         Note_Wire (P, To_String (Key));
         Append_All (Raw, Parse_Alternation (P));
         if Cur (P).Kind in T_Code | T_Pct then
            --  Parse_Alternation stops at a %action or a code block.
            raise Parse_Error with
              Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
              & ": an action goes with the `=` definition, or in "
              & "`action " & To_String (Key) & " { }`";
         end if;
         if Cur (P).Kind = T_Comment then
            Next (P);
         end if;
         Pattern := Raw;
         Rewrite_Left_Recursion (R.Name, Line, Pattern, Bases);
         R.Pattern := Pattern;
         R.Left_Bases := Bases;
         Define (Rules, Index, R);
         Standing.Include
           (To_String (Key), Standing_Rule'(R => R, Raw => Raw));
      end;
   end Extend;

   --  The rules a file defines (names without parameters), from its tokens: a
   --  name that starts a rule and is followed by `=`, `:=` or `=/`.
   function Token_Defs (Toks : Token_Vectors.Vector) return Path_Sets.Set is
      R : Path_Sets.Set;
      N : constant Natural := Natural (Toks.Length);
   begin
      for K in 1 .. N - 1 loop
         if Toks (K).Kind = T_Name
           and then (Toks (K + 1).Kind in T_Eq | T_Eq_Slash
                     or else (Toks (K + 1).Kind = T_Name
                              and then To_String (Toks (K + 1).Text) = "::"))
           and then (K = 1
                     or else Toks (K - 1).Kind in T_Newline | T_Comment | T_Code
                     or else (Toks (K - 1).Kind = T_Name
                              and then To_String (Toks (K - 1).Text) = "hidden"))
         then
            declare
               T    : constant String := To_String (Toks (K).Text);
               Stop : Natural := T'First;
            begin
               while Stop <= T'Last and then T (Stop) /= '(' loop
                  Stop := Stop + 1;
               end loop;
               if not (for some C of T (T'First .. Stop - 1) => C = '.') then
                  R.Include (T (T'First .. Stop - 1));
               end if;
            end;
         end if;
      end loop;
      return R;
   end Token_Defs;

   --  The names in Toks that mean a rule of a scope, made what the rest of the
   --  generator reads: in a file read under `include "f" as x`, a name that
   --  the scope defines (or that an enclosing scope does, the innermost first)
   --  becomes `x--name`, and any other name stays, so it is the including
   --  grammar's.  `x.name` and `a.b.name`, written anywhere, are the rule
   --  `name` of that scope, which must exist.
   function Scoped (In_Toks : Token_Vectors.Vector) return Token_Vectors.Vector is
      Toks : Token_Vectors.Vector := In_Toks;
      N    : constant Natural := Natural (Toks.Length);

      Any : Boolean := not Scope_Stack.Is_Empty;

      procedure Note_Spelling (Mangled, Prefix, Base : String) is
      begin
         if not Bnf_Spellings.Contains (Mangled) then
            Bnf_Spellings.Insert
              (Mangled,
               Dotted (Prefix) & "."
               & (if Bnf_Spellings.Contains (Base) then Bnf_Spellings.Element (Base)
                  else Base));
         end if;
      end Note_Spelling;

      --  Where the scope named by the segments (outermost first) is, among
      --  the scopes the open file includes (a file sees no scope of the grammar
      --  that includes it): its mangled prefix, "" if there is none.
      function Find_Scope (Path : String) return String is
         C : constant String :=
           (if Scope_Stack.Is_Empty then Path
            else To_String (Scope_Stack.Last_Element.Prefix) & Scope_Sep & Path);
      begin
         return (if Scope_Defs.Contains (C) then C else "");
      end Find_Scope;

      --  `^.name` (Path, as written, may have `^.` in front and `scope.` before the name): the
      --  rule it is, in the grammar that includes the one being read, as the name the rest of
      --  the reader uses.  A scope of the tree out, strictly: a name the including grammar does
      --  not define is an error, and the root grammar has nothing out of it.
      function Up_Target (T : Token; Path : String) return String is
         Where : constant String :=
           Integer'Image (T.Line) & ":" & Integer'Image (T.Col) & ": `" & Path & "`: ";
         Here_Scope : constant String :=
           (if Scope_Stack.Is_Empty then "" else To_String (Scope_Stack.Last_Element.Prefix));
         Cur   : Unbounded_String := To_Unbounded_String (Here_Scope);
         I     : Natural := Path'First;
         N     : Natural := 0;
      begin
         if Scope_Stack.Is_Empty then
            Fail (Where & "`^` goes out of an included grammar into the grammar that includes it, "
                  & "and this grammar is not included `as` anything");
         end if;
         while I < Path'Last and then Path (I) = '^' and then Path (I + 1) = '.' loop
            declare
               S   : constant String := To_String (Cur);
               Cut : Natural := 0;
            begin
               N := N + 1;
               if S = "" then
                  Fail (Where & "goes " & Img (N) & " level(s) out, and the grammar `"
                        & Dotted (Here_Scope) & "` is included only "
                        & Img (N - 1) & " level(s) deep: the root grammar has nothing out of it");
               end if;
               for J in reverse S'First .. S'Last - 1 loop
                  if S (J .. J + 1) = Scope_Sep then
                     Cut := J;
                     exit;
                  end if;
               end loop;
               Cur := To_Unbounded_String (if Cut = 0 then "" else S (S'First .. Cut - 1));
               I := I + 2;
            end;
         end loop;
         declare
            Rest  : constant String := Path (I .. Path'Last);
            Last_Dot : Natural := 0;
            Out_Of : constant String :=
              (if To_String (Cur) = "" then "the root grammar" else "the grammar `" & Dotted (To_String (Cur)) & "`");
         begin
            for J in reverse Rest'Range loop
               if Rest (J) = '.' then
                  Last_Dot := J;
                  exit;
               end if;
            end loop;
            if Last_Dot = 0 then
               --  a rule of the grammar itself
               if To_String (Cur) = "" then
                  Up_Root_Refs.Append
                    (Up_Root_Ref'(Base => To_Unbounded_String (Rest),
                                  Scope => To_Unbounded_String (Here_Scope),
                                  Written => To_Unbounded_String (Path),
                                  Where => To_Unbounded_String
                                    (To_String (Current_File) & ":" & Img (T.Line))));
                  return Rest;
               end if;
               if not Scope_Defs.Contains (To_String (Cur))
                 or else not Scope_Defs.Element (To_String (Cur)).Contains (Rest)
               then
                  Fail (Where & Out_Of & ", which includes the grammar `" & Dotted (Here_Scope)
                        & "`, defines no rule `" & Rest & "`");
               end if;
               Note_Spelling (To_String (Cur) & Scope_Sep & Rest, To_String (Cur), Rest);
               return To_String (Cur) & Scope_Sep & Rest;
            end if;
            declare
               Key : Unbounded_String := Cur;
               Base : constant String := Rest (Last_Dot + 1 .. Rest'Last);
            begin
               if Length (Key) > 0 then
                  Append (Key, Scope_Sep);
               end if;
               for J in Rest'First .. Last_Dot - 1 loop
                  Append (Key, (if Rest (J) = '.' then Scope_Sep else (1 => Rest (J))));
               end loop;
               if not Scope_Defs.Contains (To_String (Key)) then
                  Fail (Where & "no grammar is included `as " & Rest (Rest'First .. Last_Dot - 1)
                        & "` in " & Out_Of);
               end if;
               if not Scope_Defs.Element (To_String (Key)).Contains (Base) then
                  Fail (Where & "the grammar `" & Dotted (To_String (Key)) & "` defines no rule `"
                        & Base & "`");
               end if;
               Note_Spelling (To_String (Key) & Scope_Sep & Base, To_String (Key), Base);
               return To_String (Key) & Scope_Sep & Base;
            end;
         end;
      end Up_Target;

      --  The `^.name` paths inside the arguments of a call (`f(^.x)`), resolved as the head is.
      function Up_Args (T : Token; S : String) return String is
         R : Unbounded_String;
         I : Natural := S'First;
         In_Q : Boolean := False;
         Q : Character := '"';
      begin
         if (for all C of S => C /= '^') then
            return S;
         end if;
         while I <= S'Last loop
            if In_Q then
               In_Q := S (I) /= Q;
               Append (R, S (I));
               I := I + 1;
            elsif S (I) in '"' | ''' then
               In_Q := True;
               Q := S (I);
               Append (R, S (I));
               I := I + 1;
            elsif S (I) = '^' and then I < S'Last and then S (I + 1) = '.'
              and then (I = S'First or else S (I - 1) not in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' | '.')
            then
               declare
                  J : Natural := I;
               begin
                  while J < S'Last and then S (J) = '^' and then S (J + 1) = '.' loop
                     J := J + 2;
                  end loop;
                  while J <= S'Last and then (Name_Char_Ok (S (J))
                    or else (S (J) = '.' and then J < S'Last and then Name_Start_Char (S (J + 1)))) loop
                     J := J + 1;
                  end loop;
                  Append (R, Up_Target (T, S (I .. J - 1)));
                  I := J;
               end;
            else
               Append (R, S (I));
               I := I + 1;
            end if;
         end loop;
         return To_String (R);
      end Up_Args;

      function Split_Call (T : String) return Natural is
         --  The index of the `(` that starts a call's arguments, T'Last + 1 if none.
      begin
         for I in T'Range loop
            if T (I) = '(' then
               return I;
            end if;
         end loop;
         return T'Last + 1;
      end Split_Call;
   begin
      if not Any then
         Any := (for some T of Toks => T.Kind = T_Name
                   and then (for some C of To_String (T.Text) => C = '.'));
         if not Any then
            return In_Toks;
         end if;
      end if;
      for K in 1 .. N loop
         declare
            T     : constant Token := Toks (K);
            Text  : constant String := To_String (T.Text);
            Stop  : constant Natural := Split_Call (Text);
            Head  : constant String := Text (Text'First .. Stop - 1);
            Rest  : constant String := Text (Stop .. Text'Last);
            Is_Head : constant Boolean :=
              T.Kind = T_Name and then K < N
              and then (Toks (K + 1).Kind in T_Eq | T_Eq_Slash)
              and then (K = 1 or else Toks (K - 1).Kind in T_Newline | T_Comment | T_Code
                        or else (Toks (K - 1).Kind = T_Name
                                 and then To_String (Toks (K - 1).Text) = "hidden"));
            --  Names that are not rules: after a `%` word (`as tag`, `$tag`, `?
            --  types`), after `context`, the pieces of `%bind ctx += path`, and
            --  a width's field (`len:8`).
            Not_A_Rule : constant Boolean :=
              (K > 1 and then
                ((Toks (K - 1).Kind = T_Pct
                  and then To_String (Toks (K - 1).Text) not in "not" | "and")
                 or else (Toks (K - 1).Kind = T_Name
                          and then To_String (Toks (K - 1).Text) = "context")
                 or else (K > 2 and then Toks (K - 2).Kind = T_Pct
                          and then To_String (Toks (K - 2).Text) = "bind"
                          and then Toks (K - 1).Kind = T_Name)))
              or else (K < N and then Toks (K + 1).Kind = T_Colon
                       and then Toks (K + 1).Line = T.Line
                       and then Toks (K + 1).Col = T.Col + Length (T.Text));
         begin
            if T.Kind = T_Name and then not Not_A_Rule then
               if Head'Length >= 2 and then Head (Head'First) = '^' and then Head (Head'First + 1) = '.' then
                  if Is_Head then
                     Fail (Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                       & ": `" & Head & "`: `^.rule` names a rule of the grammar that includes this "
                       & "one; a rule is defined by its plain name");
                  end if;
                  Toks.Replace_Element
                    (K, Token'(T.Kind, T.Line, T.Col,
                               To_Unbounded_String (Up_Target (T, Head) & Up_Args (T, Rest))));
               elsif (for some C of Head => C = '.') then
                  --  scope.rule
                  if Is_Head then
                     Fail (Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                       & ": `" & Head & "`: a rule's name has no dot; a dot "
                       & "means a scope, `x.rule` being the rule `rule` of the "
                       & "grammar included `as x`.  To have a dot in a name, "
                       & "write the name in angle brackets: `<" & Head & ">`");
                  end if;
                  declare
                     Last_Dot : Natural := Head'Last;
                     Scope_Path, Mangled_Path : Unbounded_String;
                  begin
                     while Head (Last_Dot) /= '.' loop
                        Last_Dot := Last_Dot - 1;
                     end loop;
                     for I in Head'First .. Last_Dot - 1 loop
                        if Head (I) = '.' then
                           Append (Mangled_Path, Scope_Sep);
                        else
                           Append (Mangled_Path, Head (I));
                        end if;
                     end loop;
                     Scope_Path := Mangled_Path;
                     declare
                        Base  : constant String := Head (Last_Dot + 1 .. Head'Last);
                        Where : constant String :=
                          Find_Scope (To_String (Scope_Path));
                        Shown : constant String :=
                          Head (Head'First .. Last_Dot - 1);
                     begin
                        if Where = "" then
                           declare
                              Known : Sorted_Names.Set;
                              List  : Unbounded_String;
                           begin
                              for C in Scope_Defs.Iterate loop
                                 Known.Include (Dotted (Defs_Maps.Key (C)));
                              end loop;
                              for S of Known loop
                                 if List /= Null_Unbounded_String then
                                    Append (List, ", ");
                                 end if;
                                 Append (List, S);
                              end loop;
                              Fail (Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                                & ": `" & Head & "`: no grammar is included "
                                & "`as " & Shown & "` (a rule of an included "
                                & "grammar is written `scope.rule`, the scope "
                                & "being the name after `as` in `include ""file"" "
                                & "as scope`); "
                                & (if Known.Is_Empty
                                   then "no grammar is included `as` anything here"
                                   else "the grammars included `as` here are: "
                                        & To_String (List)));
                           end;
                        end if;
                        if not Scope_Defs.Element (Where).Contains (Base) then
                           declare
                              Known : Sorted_Names.Set;
                              List  : Unbounded_String;
                           begin
                              for D of Scope_Defs.Element (Where) loop
                                 Known.Include (D);
                              end loop;
                              for S of Known loop
                                 if List /= Null_Unbounded_String then
                                    Append (List, ", ");
                                 end if;
                                 Append (List, S);
                              end loop;
                              Fail (Integer'Image (T.Line) & ":" & Integer'Image (T.Col)
                                & ": `" & Head & "`: the grammar `"
                                & Dotted (Where) & "` defines no rule `" & Base
                                & "`; it defines: "
                                & (if Known.Is_Empty then "(no rules)"
                                   else To_String (List)));
                           end;
                        end if;
                        Note_Spelling (Where & Scope_Sep & Base, Where, Base);
                        Toks.Replace_Element
                          (K, Token'(T.Kind, T.Line, T.Col,
                                     To_Unbounded_String
                                       (Where & Scope_Sep & Base & Rest)));
                     end;
                  end;
               else
                  for I in Natural'Max (1, Natural (Scope_Stack.Length)) .. Natural (Scope_Stack.Length) loop
                     declare
                        Pre : constant String := To_String (Scope_Stack (I).Prefix);
                     begin
                        if Scope_Defs.Contains (Pre)
                          and then Scope_Defs.Element (Pre).Contains (Head)
                        then
                           Note_Spelling (Pre & Scope_Sep & Head, Pre, Head);
                           if Is_Head and then not Rule_Where.Contains (Pre & Scope_Sep & Head) then
                              Rule_Where.Insert
                                (Pre & Scope_Sep & Head,
                                 To_String (Current_File) & ":" & Img (T.Line));
                           end if;
                           Toks.Replace_Element
                             (K, Token'(T.Kind, T.Line, T.Col,
                                        To_Unbounded_String
                                          (Pre & Scope_Sep & Head & Rest)));
                           exit;
                        end if;
                     end;
                  end loop;
               end if;
            elsif T.Kind = T_Prose and then not Scope_Stack.Is_Empty
              and then Plain_Words (Text) and then Prose_Id (Text) /= ""
            then
               --  `<select>`, a reference in BNF: the same name as `select`.
               declare
                  Id : constant String := Prose_Id (Text);
               begin
                  for I in Natural'Max (1, Natural (Scope_Stack.Length)) .. Natural (Scope_Stack.Length) loop
                     declare
                        Pre : constant String := To_String (Scope_Stack (I).Prefix);
                     begin
                        if Scope_Defs.Contains (Pre)
                          and then Scope_Defs.Element (Pre).Contains (Id)
                        then
                           Note_Spelling (Pre & Scope_Sep & Id, Pre, Id);
                           Toks.Replace_Element
                             (K, Token'(T.Kind, T.Line, T.Col,
                                        To_Unbounded_String (Pre & Scope_Sep & Id)));
                           exit;
                        end if;
                     end;
                  end loop;
               end;
            end if;
         end;
      end loop;
      return Toks;
   end Scoped;

   --  A rule of a scope sees the rules of its own file and of the files that
   --  file includes (all in the scope), the scopes below it by `x.rule`, and
   --  the built-in names: nothing of the grammar that includes it.  Scoped
   --  turned the names it could find into the scope's; a name left plain in
   --  such a rule is defined nowhere the rule can see.
   procedure Check_Scope_Names (Rules : Rule_Vectors.Vector) is

      function Scope_Of (Name : String) return String is
         Best : Unbounded_String;
      begin
         for C in Scope_Defs.Iterate loop
            declare
               K : constant String := Defs_Maps.Key (C);
            begin
               if Name'Length > K'Length + Scope_Sep'Length
                 and then Name (Name'First .. Name'First + K'Length - 1) = K
                 and then Name (Name'First + K'Length ..
                                Name'First + K'Length + Scope_Sep'Length - 1) = Scope_Sep
                 and then Length (Best) < K'Length
               then
                  Best := To_Unbounded_String (K);
               end if;
            end;
         end loop;
         return To_String (Best);
      end Scope_Of;

      procedure Check (Owner, Scope : String; V : Element_Vectors.Vector);

      --  A hyperrule's parameter stands in its body as a name (`sym(S) := S blank`): it is no rule of the grammar, so it is
      --  not looked for in one (CONTEXTS section 26, item 27).  The owner is spelled with its head, `js--sym(S)` or
      --  `f(N in 0.., K)`.
      function Is_Param_Of (Owner, B : String) return Boolean is
         Open : Natural := Owner'First;
         Pos  : Natural;
      begin
         while Open <= Owner'Last and then Owner (Open) /= '(' loop
            Open := Open + 1;
         end loop;
         if Open > Owner'Last or else Owner (Owner'Last) /= ')' then
            return False;
         end if;
         Pos := Open + 1;
         while Pos < Owner'Last loop
            declare
               Start : Natural := Pos;
               Stop  : Natural;
            begin
               while Start < Owner'Last and then Owner (Start) = ' ' loop
                  Start := Start + 1;
               end loop;
               Stop := Start;
               while Stop < Owner'Last and then Owner (Stop) not in ',' | ' ' | ')' loop
                  Stop := Stop + 1;
               end loop;
               if Stop > Start and then Owner (Start .. Stop - 1) = B then
                  return True;
               end if;
               --  to the next parameter
               Pos := Stop;
               while Pos < Owner'Last and then Owner (Pos) /= ',' loop
                  Pos := Pos + 1;
               end loop;
               Pos := Pos + 1;
            end;
         end loop;
         return False;
      end Is_Param_Of;

      procedure Check_Name (Owner, Scope, Nm : String) is
         Stop : Natural := Nm'First;
      begin
         while Stop <= Nm'Last and then Nm (Stop) /= '(' loop
            Stop := Stop + 1;
         end loop;
         declare
            B : constant String := Nm (Nm'First .. Stop - 1);
         begin
            --  A name with a quote or a plus in it is a pattern, not a rule (`K + "S"`, `"x" + K`, `%iK + "S"`): its words
            --  are parameters and literals, looked up when the rule is used (CONTEXTS section 26, item 38).
            if B = "" or else B (B'First) = '<' or else Is_Core_Name (B)
              or else (for some C of B => C in '"' | '+')
              or else B = "ws" or else Scope_Of (B) /= ""
              or else (for some R of Up_Root_Refs => To_String (R.Base) = B and then To_String (R.Scope) = Scope)
              or else Is_Param_Of (Owner, B)
            then
               return;
            end if;
            Fail ((if Rule_Where.Contains (Owner) then Rule_Where.Element (Owner) & ": " else "")
                  & "rule `" & B & "` is not defined in grammar `" & Dotted (Scope)
                  & "` (it is used by `" & Spelled (Owner) & "`).  A grammar sees "
                  & "only its own rules, those of the files it includes, and the "
                  & "built-in names, never the including grammar's: `include` the file "
                  & "that defines `" & B & "` in the file of `" & Dotted (Scope) & "`");
         end;
      end Check_Name;

      procedure Check (Owner, Scope : String; V : Element_Vectors.Vector) is
      begin
         for E of V loop
            case E.Kind is
               when Name =>
                  Check_Name (Owner, Scope, To_String (E.Name));
               when Group =>
                  Check (Owner, Scope, E.Items);
               when Block =>
                  Check (Owner, Scope, E.Look);
               when Bit_Field =>
                  if E.F_Ref /= Null_Unbounded_String then
                     Check_Name (Owner, Scope, To_String (E.F_Ref));
                  end if;
                  Check (Owner, Scope, E.F_Alts);
               when others =>
                  null;
            end case;
         end loop;
      end Check;
   begin
      --  `^.name` written in a grammar whose including grammar is the root: the root defines it
      for U of Up_Root_Refs loop
         if not (for some R of Rules =>
                   To_String (R.Name) = To_String (U.Base)
                   or else (To_String (R.Name)'Length > Length (U.Base)
                            and then To_String (R.Name) (1 .. Length (U.Base)) = To_String (U.Base)
                            and then To_String (R.Name) (Length (U.Base) + 1) = '('))
         then
            Fail (To_String (U.Where) & ": `" & To_String (U.Written) & "`: the root grammar, which includes `"
                  & Dotted (To_String (U.Scope)) & "`, defines no rule `" & To_String (U.Base) & "`");
         end if;
      end loop;
      if Scope_Defs.Is_Empty then
         return;
      end if;
      for R of Rules loop
         declare
            Nm : constant String := To_String (R.Name);
            Sc : constant String := Scope_Of (Nm);
         begin
            if Sc /= "" then
               Check (Nm, Sc, R.Pattern);
            end if;
         end;
      end loop;
   end Check_Scope_Names;

  

   --  The grammars of a parser that switches: 0 is the including grammar, 1 ..
   --  Switch_Count the scopes (`include "f" as x`) in name order.
   function Uses_Switch return Boolean is (Switch_Seen);
   Ws_Hooks : array (1 .. 16) of Unbounded_String;
   Ws_Hooked : Natural := 0;
   function Ws_Hook_Count return Natural is (Ws_Hooked);
   function Ws_Hook (I : Positive) return String is (To_String (Ws_Hooks (I)));
   function Uses_Facts return Boolean is (Facts_Seen);
   function Uses_Scopes return Boolean is (Scopes_Seen);
   function Uses_Reread return Boolean is (Reread_Seen);
   function Memo_Rule (Rule_Name : String) return Boolean is (Read_Again.Contains (Rule_Name));
   function Memo_Any return Boolean is (not Read_Again.Is_Empty);
   function Uses_Rewind return Boolean is (Rewind_Seen);
   function Uses_Continue return Boolean is (Continue_Seen);
   function Uses_Tree return Boolean is (Tree_Seen);
   function Nested_Rewrite_Rule return String is (To_String (Nested_Tree));

   function Scope_Keys return Sorted_Names.Set is
      R : Sorted_Names.Set;
   begin
      for C in Scope_Defs.Iterate loop
         R.Include (Defs_Maps.Key (C));
      end loop;
      return R;
   end Scope_Keys;

   function Switch_Count return Natural is (Natural (Scope_Keys.Length));

   function Switch_Prefix (K : Positive) return String is
      N : Natural := 0;
   begin
      for S of Scope_Keys loop
         N := N + 1;
         if N = K then
            return S;
         end if;
      end loop;
      return "";
   end Switch_Prefix;

   function Switch_Dotted (K : Positive) return String is (Dotted (Switch_Prefix (K)));

   function Switch_Index (Prefix : String) return Natural is
      N : Natural := 0;
   begin
      for S of Scope_Keys loop
         N := N + 1;
         if S = Prefix then
            return N;
         end if;
      end loop;
      return 0;
   end Switch_Index;

   function Is_Switch_Target (K : Positive) return Boolean is
     (Switch_Seen and then (Tag_Switch or else Switch_Static.Contains (Switch_Prefix (K))));

   function Grammar_Of (Rule_Name : String) return Natural is
      Best : Natural := 0;
      Len  : Natural := 0;
      N    : Natural := 0;
   begin
      for S of Scope_Keys loop
         N := N + 1;
         if Rule_Name'Length > S'Length + Scope_Sep'Length
           and then Rule_Name (Rule_Name'First .. Rule_Name'First + S'Length - 1) = S
           and then Rule_Name (Rule_Name'First + S'Length
                               .. Rule_Name'First + S'Length + Scope_Sep'Length - 1) = Scope_Sep
           and then S'Length > Len
         then
            Best := N;
            Len := S'Length;
         end if;
      end loop;
      return Best;
   end Grammar_Of;

   function Ws_Of (Rules : Rule_Vectors.Vector; K : Natural) return String is
   begin
      for R of Rules loop
         if Grammar_Of (To_String (R.Name)) = K and then R.Whitespace /= Null_Unbounded_String then
            return To_String (R.Whitespace);
         end if;
      end loop;
      return "";
   end Ws_Of;

   function Switch_Ws (Rules : Rule_Vectors.Vector; Gx : Natural) return String is (Ws_Of (Rules, Gx));

   function Is_Switch_Ws (Rules : Rule_Vectors.Vector; Name : String) return Boolean is
   begin
      if not Switch_Seen then
         return False;
      end if;
      for R of Rules loop
         if R.Whitespace /= Null_Unbounded_String and then To_String (R.Whitespace) = Name then
            return True;
         end if;
      end loop;
      return False;
   end Is_Switch_Ws;

   function Hook_Restores (S, Pat, Open, Close : String) return String is
      R : Unbounded_String;
      I : Natural := S'First;
      function Is_Id (C : Character) return Boolean is
        (C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_');
   begin
      while I <= S'Last loop
         if I + Pat'Length <= S'Last and then S (I .. I + Pat'Length - 1) = Pat
           and then (I = S'First or else not Is_Id (S (I - 1)))
         then
            declare
               J : Natural := I + Pat'Length;
            begin
               while J <= S'Last and then Is_Id (S (J)) loop
                  J := J + 1;
               end loop;
               if J < S'Last and then S (J) = '.' and then Is_Id (S (J + 1)) then
                  J := J + 1;
                  while J <= S'Last and then Is_Id (S (J)) loop
                     J := J + 1;
                  end loop;
               end if;
               if J > I + Pat'Length and then J <= S'Last and then S (J) = ';'
                 and then S (I + Pat'Length) not in '0' .. '9'
               then
                  Append (R, Open & S (I + Pat'Length .. J - 1) & Close);
                  I := J + 1;
               else
                  Append (R, S (I));
                  I := I + 1;
               end if;
            end;
         else
            Append (R, S (I));
            I := I + 1;
         end if;
      end loop;
      return To_String (R);
   end Hook_Restores;

   --  A rule that stands for one scalar: `name = word`, `number = int`.
   function Scalar_Alias (Rules : Rule_Vectors.Vector; Nm : String) return String is
      J : constant Natural := Index_Of (Rules, Nm);
   begin
      if J = 0 then
         return "";
      end if;
      declare
         P : constant Element_Vectors.Vector := Rules (J).Pattern;
      begin
         if Natural (P.Length) = 1 and then P.First_Element.Kind = Name
           and then P.First_Element.Min = 1 and then P.First_Element.Max = 1
           and then Is_Core_Name (To_String (P.First_Element.Name))
         then
            return To_String (P.First_Element.Name);
         end if;
      end;
      return "";
   end Scalar_Alias;

   --  A switch target is a dialect of the including grammar: while it is current, its
   --  white space replaces the including grammar's.  This version replaces nothing else: a
   --  rule it defines under the name of one the including grammar has is refused (token
   --  rules are the next step, phrase rules need a typed variant), and so is a reference to
   --  one of its rules from the including grammar when the white space differs (its rules
   --  skip with their own, the current grammar's would be wrong for them).  A switch
   --  alternative must consume text, or going back could not tell it from not having been.
   --  The same text of a rule, the scope's prefix aside: a file a scope includes (ascii.hbnf)
   --  is read for the scope as it is for the including grammar, and is no override.
   function Same_Els (A, B : Element_Vectors.Vector; Pre : String) return Boolean is
   begin
      if Natural (A.Length) /= Natural (B.Length) then
         return False;
      end if;
      for I in 1 .. Natural (A.Length) loop
         declare
            X : constant Element_Access := A (I);
            Y : constant Element_Access := B (I);
         begin
            if X.Kind /= Y.Kind or else X.Min /= Y.Min or else X.Max /= Y.Max then
               return False;
            end if;
            case X.Kind is
               when Literal =>
                  if X.Lit /= Y.Lit or else X.No_Case /= Y.No_Case then
                     return False;
                  end if;
               when Name =>
                  declare
                     NB : constant String := To_String (Y.Name);
                  begin
                     if X.Args /= Y.Args
                       or else To_String (X.Name) /=
                         (if NB'Length > Pre'Length + Scope_Sep'Length
                            and then NB (NB'First .. NB'First + Pre'Length + Scope_Sep'Length - 1)
                                     = Pre & Scope_Sep
                          then NB (NB'First + Pre'Length + Scope_Sep'Length .. NB'Last) else NB)
                     then
                        return False;
                     end if;
                  end;
               when Group =>
                  if not Same_Els (X.Items, Y.Items, Pre) then
                     return False;
                  end if;
               when Negation =>
                  if not Same_Els (X.Operand, Y.Operand, Pre) then
                     return False;
                  end if;
               when Char_Range =>
                  if X.Lo /= Y.Lo or else X.Hi /= Y.Hi then
                     return False;
                  end if;
               when Alt =>
                  if X.Union /= Y.Union then
                     return False;
                  end if;
               when others =>
                  return False;
            end case;
         end;
      end loop;
      return True;
   end Same_Els;

   --  A rule of a grammar the parser switches to that stands for one of the including grammar's (the same name under the scope, a
   --  different text): while that grammar is in force the one replaces the other.  The white space rule and a rule the scope reads
   --  from a file the including grammar reads too are not that.
   function Is_Blanks_Element (Owner : Rule; E : Element_Access) return Boolean is
     (E.Kind = Name and then Owner.Whitespace /= Null_Unbounded_String
      and then E.Name = Owner.Whitespace);

   function Is_Blanks_Capture (Rules : Rule_Vectors.Vector; K : String) return Boolean is

      function In_Items (Owner : Rule; Items : Element_Vectors.Vector) return Boolean is
      begin
         for I in Items.First_Index .. Items.Last_Index loop
            if Items (I).Kind = Group and then In_Items (Owner, Items (I).Items) then
               return True;
            elsif Items (I).Kind = Block and then Items (I).Op = B_As
              and then To_String (Items (I).Ctx) = K
              and then I > Items.First_Index
              and then Is_Blanks_Element (Owner, Items (I - 1))
            then
               return True;
            end if;
         end loop;
         return False;
      end In_Items;

   begin
      for R of Rules loop
         if R.Whitespace /= Null_Unbounded_String and then In_Items (R, R.Pattern) then
            return True;
         end if;
      end loop;
      return False;
   end Is_Blanks_Capture;

   function Is_Token_Override (Rules : Rule_Vectors.Vector; Full : String) return Boolean is
      K : constant Natural := Grammar_Of (Full);
   begin
      if K = 0 or else not Is_Switch_Target (K) then
         return False;
      end if;
      declare
         Pre  : constant String := Switch_Prefix (K);
         Base : constant String :=
           (if Full'Length > Pre'Length + Scope_Sep'Length then Full (Full'First + Pre'Length + Scope_Sep'Length .. Full'Last) else "");
         J    : constant Natural := (if Base = "" then 0 else Index_Of (Rules, Base));
         I    : constant Natural := Index_Of (Rules, Full);
         Ws   : Unbounded_String;
      begin
         if J = 0 or else I = 0 or else Is_Core_Name (Base) then
            return False;
         end if;
         for R of Rules loop
            if Grammar_Of (To_String (R.Name)) = 0 and then R.Whitespace /= Null_Unbounded_String then
               Ws := R.Whitespace;
               exit;
            end if;
         end loop;
         return Base /= To_String (Ws)
           and then not (Rules (J).Jet_Code = Rules (I).Jet_Code and then Same_Els (Rules (J).Pattern, Rules (I).Pattern, Pre));
      end;
   end Is_Token_Override;

   procedure Check_Switch_Targets (Rules : in out Rule_Vectors.Vector) is
      Ws : Unbounded_String;

      --  A phrase rule of the including grammar that a grammar the parser switches to replaces by one of its own: made into a choice
      --  of the two (and of the others, if several grammars replace it), one for each grammar in force
      type Variant is record
         Host  : Unbounded_String;     --  the rule of the including grammar
         Guest : Unbounded_String;     --  the replacing rule (full name)
         Pre   : Unbounded_String;     --  the grammar it belongs to (its prefix)
      end record;
      package Variant_Vectors is new Ada.Containers.Vectors (Positive, Variant);
      Variants : Variant_Vectors.Vector;


      --  Does a name of the pattern say Name (deep)?
      function Names_Rule (V : Element_Vectors.Vector; Nm : String) return Boolean is
        (for some E of V =>
           (E.Kind = HBNF_Grammar.Name and then To_String (E.Name) = Nm)
           or else (E.Kind = Group and then Names_Rule (E.Items, Nm))
           or else (E.Kind = Negation and then Names_Rule (E.Operand, Nm))
           or else (E.Kind = Block and then Names_Rule (E.Look, Nm)));

      Nullable : constant HBNF_Lookahead.Flags := HBNF_Lookahead.Nullable_Set (Rules);

      procedure Walk (Owner : String; V : Element_Vectors.Vector) is
         First : Positive := 1;
      begin
         for K in 1 .. Natural (V.Length) loop
            declare
               E : constant Element_Access := V (K);
            begin
               case E.Kind is
                  when Alt =>
                     First := K + 1;
                  when Group =>
                     Walk (Owner, E.Items);
                  when Block =>
                     if E.Op = B_Switch
                       and then HBNF_Lookahead.Seq_Nullable (Rules, Nullable, V, First, K - 1)
                     then
                        Fail ("an alternative of `" & Spelled (Owner) & "` switches grammar "
                              & "(`=> grammar(" & (if E.Path = Null_Unbounded_String
                                                   then (if E.Ctx = Null_Unbounded_String then "^" else Dotted (To_String (E.Ctx)))
                                                   else To_String (E.Ctx)) & ")`) but can "
                              & "match no text: the switch has to follow something it "
                              & "consumes, or a guess given back could not undo it");
                     end if;
                  when others =>
                     null;
               end case;
            end;
         end loop;
      end Walk;

      procedure Refer (Owner : String; V : Element_Vectors.Vector) is
      begin
         for E of V loop
            case E.Kind is
               when Name =>
                  declare
                     N : constant String := To_String (E.Name);
                     K : constant Natural := Grammar_Of (N);
                  begin
                     if K /= 0 and then Is_Switch_Target (K)
                       and then Ws_Of (Rules, K) /= To_String (Ws)
                     then
                        Fail ("`" & Spelled (Owner) & "` refers to `" & Spelled (N) & "`, a rule of "
                              & "the grammar `" & Dotted (Switch_Prefix (K)) & "`, which the parser "
                              & "switches to and which skips white space differently: its rules "
                              & "are reached by the switch, not by `" & Dotted (Switch_Prefix (K))
                              & ".rule` (that is not built for a grammar with its own white space)");
                     end if;
                  end;
               when Group =>
                  Refer (Owner, E.Items);
               when others =>
                  null;
            end case;
         end loop;
      end Refer;
   begin
      if not Switch_Seen then
         return;
      end if;
      for R of Rules loop
         if Grammar_Of (To_String (R.Name)) = 0 and then R.Whitespace /= Null_Unbounded_String then
            Ws := R.Whitespace;
            exit;
         end if;
      end loop;
      for R of Rules loop
         declare
            Full : constant String := To_String (R.Name);
            K    : constant Natural := Grammar_Of (Full);
         begin
            Walk (Full, R.Pattern);
            if K = 0 then
               Refer (Full, R.Pattern);
            elsif Is_Switch_Target (K) then
               declare
                  Pre  : constant String := Switch_Prefix (K);
                  Base : constant String := Full (Full'First + Pre'Length + Scope_Sep'Length .. Full'Last);
               begin
                  if Is_Core_Name (Base)
                    and then not (Index_Of (Rules, Base) /= 0
                                  and then Rules (Index_Of (Rules, Base)).Jet_Code = R.Jet_Code
                                  and then Same_Els (Rules (Index_Of (Rules, Base)).Pattern, R.Pattern, Pre))
                  then
                     --  `int`, `word`, `str` and the like of the including grammar are built in: a rule of a grammar the parser
                     --  switches to under one of those names is its own, and does not stand in for the built-in one
                     for H of Rules loop
                        if Grammar_Of (To_String (H.Name)) = 0 and then Names_Rule (H.Pattern, Base) then
                           Fail ("`" & Dotted (Full) & "` is defined, and the including grammar reads `" & Base & "`, a built-in "
                                 & "type, in `" & Spelled (To_String (H.Name)) & "`: while `" & Dotted (Pre) & "` is current "
                                 & "the built-in one would still be read, not this one.  A grammar a parser switches to replaces "
                                 & "white space and token rules only so far (not the built-in types): rename `" & Dotted (Full)
                                 & "`, or define `" & Base & "` in the including grammar");
                        end if;
                     end loop;
                  end if;
                  if Index_Of (Rules, Base) /= 0 and then Base /= To_String (Ws)
                    and then not Is_Core_Name (Base)
                    and then not (Rules (Index_Of (Rules, Base)).Jet_Code = R.Jet_Code
                                  and then Same_Els (Rules (Index_Of (Rules, Base)).Pattern,
                                                     R.Pattern, Pre))
                  then
                     --  A token rule (a rule of characters) may be replaced by another: the value is the matched text either way.  The
                     --  host's phrase rules call it through its parser, which looks at the grammar in force; a rule of characters that
                     --  names it would have to be scanned without one, so that is refused.
                     if Is_Char_Rule (Rules, Base) and then Is_Char_Rule (Rules, Full)
                       and then R.Jet_Code = Rules (Index_Of (Rules, Base)).Jet_Code
                     then
                        for H of Rules loop
                           if Grammar_Of (To_String (H.Name)) = 0 and then Is_Char_Rule (Rules, To_String (H.Name))
                             and then Names_Rule (H.Pattern, Base)
                           then
                              Fail ("`" & Dotted (Full) & "` replaces `" & Base & "` while `" & Dotted (Pre)
                                    & "` is current, but `" & Spelled (To_String (H.Name)) & "`, a rule of characters, names `"
                                    & Base & "`: it is scanned without knowing the grammar in force, so a token rule that "
                                    & "another token rule is built from cannot be replaced; rename `" & Dotted (Full) & "`");
                           end if;
                        end loop;
                     elsif not Is_Char_Rule (Rules, Base) and then not Is_Char_Rule (Rules, Full)
                       and then R.Jet_Code = Null_Unbounded_String
                       and then Rules (Index_Of (Rules, Base)).Jet_Code = Null_Unbounded_String
                       and then not R.Pattern.Is_Empty and then not Rules (Index_Of (Rules, Base)).Pattern.Is_Empty
                     then
                        --  a phrase rule replaced by a phrase rule: a choice of the two, read below
                        Variants.Append (Variant'(Host => To_Unbounded_String (Base), Guest => R.Name, Pre => To_Unbounded_String (Pre)));
                     else
                        Fail ("`" & Dotted (Full) & "` is defined, and the including grammar has a "
                              & "rule `" & Base & "` too: while `" & Dotted (Pre) & "` is current "
                              & "it would replace it.  A grammar a parser switches to replaces "
                              & "white space, token rules (rules of characters) and phrase rules, each by one of the same "
                              & "kind: rename `" & Dotted (Full) & "`");
                     end if;
                  end if;
               end;
            end if;
         end;
      end loop;
      --  Each phrase rule replaced by a switch target becomes a choice: the rule of the including grammar when none of the grammars
      --  replacing it is current, else the one of the current grammar.  A node of the tree holds either.
      declare
         Done : Name_Sets.Set;
      begin
         for V of Variants loop
            declare
               Host : constant String := To_String (V.Host);
            begin
               if not Done.Contains (Host) then
                  Done.Include (Host);
                  declare
                     J     : constant Natural := Index_Of (Rules, Host);
                     Old   : constant Rule := Rules (J);
                     Own   : constant String := Host & "-host";
                     Ctx_L : Unbounded_String;
                     Body_P : Element_Vectors.Vector;
                     Fresh : Rule := Old;

                     function Guard (Ctxt : String; Neg : Boolean) return Element_Access is
                       (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1, Op => B_Grammar_Is, Ctx => To_Unbounded_String (Ctxt),
                                     Path => (if Neg then To_Unbounded_String ("not") else Null_Unbounded_String),
                                     Id => 0, Look => <>, Code => Null_Unbounded_String));
                     function Ref (N : String) return Element_Access is
                       (new Element'(Kind => Name, Min => 1, Max => 1, Name => To_Unbounded_String (N),
                                     Fold => False, Args => Null_Unbounded_String));
                  begin
                     if Index_Of (Rules, Own) /= 0 then
                        Fail ("`" & Spelled (Host) & "` is replaced by a switch target, and `" & Own & "` is a rule already: rename it");
                     end if;
                     for W of Variants loop
                        if W.Host = V.Host then
                           if Ctx_L /= Null_Unbounded_String then
                              Append (Ctx_L, ",");
                           end if;
                           Append (Ctx_L, W.Pre);
                        end if;
                     end loop;
                     Body_P.Append (Guard (To_String (Ctx_L), True));
                     Body_P.Append (Ref (Own));
                     for W of Variants loop
                        if W.Host = V.Host then
                           Body_P.Append (new Element'(Kind => Alt, Min => 1, Max => 1, Guard => 0, Union => False));
                           Body_P.Append (Guard (To_String (W.Pre), False));
                           Body_P.Append (Ref (To_String (W.Guest)));
                        end if;
                     end loop;
                     Fresh.Name := To_Unbounded_String (Own);
                     Fresh.Leading_Comment := Null_Unbounded_String;
                     Fresh.Trailing_Comment := Null_Unbounded_String;
                     Fresh.Pattern := Old.Pattern;
                     Rules.Replace_Element
                       (J, (Name => Old.Name, Pattern => Body_P, Leading_Comment => Old.Leading_Comment,
                            Trailing_Comment => Old.Trailing_Comment, Whitespace => Old.Whitespace, others => <>));
                     Rules.Append (Fresh);
                  end;
               end if;
            end;
         end loop;
      end;
   end Check_Switch_Targets;

   --  A `->` or `->>` with a tag over something that a `->` or `->>` rewrites: the tag holds the rewritten text, so the
   --  parser keeps each rewrite of the matched text, as a fact of a context of its own that is undone with the match like any.
   procedure Find_Nested_Rewrites (Rules : Rule_Vectors.Vector) is
      Reaches : array (1 .. Natural (Rules.Length)) of Boolean := [others => False];

      function Index_Of (Name : Unbounded_String) return Natural is
      begin
         for I in Reaches'Range loop
            if Rules (I).Name = Name then
               return I;
            end if;
         end loop;
         return 0;
      end Index_Of;

      --  whether what E matches can hold a rewrite
      function Rewrites (E : Element_Access) return Boolean is
      begin
         if E.Kind = Name then
            declare
               J : constant Natural := Index_Of (E.Name);
            begin
               return J > 0 and then Reaches (J);
            end;
         elsif E.Kind = Group then
            return (for some X of E.Items =>
                      (X.Kind = Block and then X.Op in B_Tree | B_Yield) or else Rewrites (X));
         end if;
         return False;
      end Rewrites;

      Changed : Boolean := True;
   begin
      if not (Tree_Seen or Yield_Seen) then
         return;
      end if;
      while Changed loop
         Changed := False;
         for I in Reaches'Range loop
            if not Reaches (I)
              and then (for some E of Rules (I).Pattern => (E.Kind = Block and then E.Op in B_Tree | B_Yield) or else Rewrites (E))
            then
               Reaches (I) := True;
               Changed := True;
            end if;
         end loop;
      end loop;
      for I in Reaches'Range loop
         declare
            Tags_A_Rewrite : Boolean := False;     --  in the alternative being walked
            Before         : Element_Access;
         begin
            for E of Rules (I).Pattern loop
               if E.Kind = Alt then
                  Tags_A_Rewrite := False;
               elsif E.Kind = Block and then E.Op = B_As and then Before /= null and then Rewrites (Before) then
                  Tags_A_Rewrite := True;
               elsif E.Kind = Block and then E.Op in B_Tree | B_Yield and then Tags_A_Rewrite
                 and then Nested_Tree = Null_Unbounded_String
               then
                  Nested_Tree := Rules (I).Name;
               end if;
               Before := E;
            end loop;
         end;
      end loop;
      if Nested_Tree /= Null_Unbounded_String then
         Context_Words.Append (To_Unbounded_String ("hbnf_rewritten"));
         Facts_Seen := True;
      end if;
   end Find_Nested_Rewrites;

   function Parse (Text : String) return Rule_Vectors.Vector is
      P     : Parser := (Toks => Scoped (Lex (Text)), Pos => 1, others => <>);
      Rules : Rule_Vectors.Vector;
      Index : Index_Maps.Map;
      Name  : Unbounded_String;
      Name_Line : Positive := 1;
      Jet_Tag   : Unbounded_String := Null_Unbounded_String;   --  c, rust, zig, ada
      --  This file's own: its `language` (C when it has none) and the line
      --  that set it, its header code blocks, and the keywords it lists.
      File_Lang : Unbounded_String := To_Unbounded_String ("C");
      Lang_Line : Natural := 0;
      Head_Code : Word_Vectors.Vector;
      Late_Code : Word_Vectors.Vector;   --  after the file's last `include`: its epilogue
      Own_Words : Word_Vectors.Vector;
      --  The lines that set this file's `sensitivity`, per axis (0: none).
      Names_Line   : Natural := 0;
      Strings_Line : Natural := 0;
   begin
      P.Hbnf := Last_Lex_Hbnf;
      P.Abnf := Last_Lex_Abnf;
      --  The names of fields' value sets (`ethertype:16`, `proto:u8`): a rule
      --  of that name is a rule of bit fields even when it holds only
      --  constants, `ethertype = 0x0800 | 0x0806`.
      for K in 1 .. Natural (P.Toks.Length) loop
         if P.Toks (K).Kind = T_Colon then
            if K > 1 and then P.Toks (K - 1).Kind = T_Name then
               P.Wire_Names.Include (To_String (P.Toks (K - 1).Text));
            end if;
            if K < Natural (P.Toks.Length) and then P.Toks (K + 1).Kind = T_Name
            then
               P.Wire_Names.Include (To_String (P.Toks (K + 1).Text));
            end if;
         end if;
      end loop;
      if File_Depth = 0 then
         Reset;
      end if;
      First_Rule_Line := 0;
      First_Defined := Null_Unbounded_String;
      File_No_Case := Abnf_Mode;
      File_Fold_Names := False;
      --  `ws` (the classic blanks) is the default until a `whitespace`
      --  directive names another rule; the C emitter generates a built-in
      --  `ws` scanner when the grammar does not define one of its own.
      --  Under `--abnf` nothing is skipped, as in RFC 5234.
      File_Whitespace :=
        (if Abnf_Mode then Null_Unbounded_String
         else To_Unbounded_String ("ws"));
      File_Charset_Name := Null_Unbounded_String;
      Current_Source := To_Unbounded_String (Text);
      Line_Starts.Clear;
      Line_Starts.Append (Text'First);
      for I in Text'Range loop
         if Text (I) = ASCII.LF then
            Line_Starts.Append (I + 1);
         end if;
      end loop;
      --  Header: an optional `{ ... }` preamble and/or `language X`, each
      --  preceded by blank lines and `;` comment lines (which are discarded
      --  as header material).  Lookahead keeps a leading comment block that
      --  belongs to the first rule instead.
      declare
         Mark : Natural;
      begin
         Mark := P.Pos;
         while Cur (P).Kind in T_Newline | T_Comment loop
            Next (P);
         end loop;
         if Cur (P).Kind = T_Code
           or else (Cur (P).Kind = T_Pct
                    and then To_String (Cur (P).Text) in "token" | "start" | "")
           or else (Cur (P).Kind = T_Name
                    and then (To_String (Cur (P).Text) = "language"
                              or else To_String (Cur (P).Text) = "prefix"
                              or else To_String (Cur (P).Text) = "rollback"
                              or else To_String (Cur (P).Text) = "layout"
                              or else To_String (Cur (P).Text) = "layout_ops"
                              or else To_String (Cur (P).Text) = "flat"
                              or else To_String (Cur (P).Text) = "statements"
                              or else To_String (Cur (P).Text) = "context"
                              or else To_String (Cur (P).Text) = "macros"
                              or else To_String (Cur (P).Text) = "includes"
                              or else To_String (Cur (P).Text) = "sensitivity"
                              or else To_String (Cur (P).Text) = "charset"
                              or else To_String (Cur (P).Text) = "dialect"
                              or else To_String (Cur (P).Text) = "whitespace"
                              or else To_String (Cur (P).Text) = "keywords"
                              or else (To_String (Cur (P).Text) = "root"
                                       and then P.Pos + 1 <= Natural (P.Toks.Length)
                                       and then P.Toks (P.Pos + 1).Kind = T_Name)
                              or else (To_String (Cur (P).Text) in "hidden" | "phrase"
                                       and then P.Pos + 2 <= Natural (P.Toks.Length)
                                       and then P.Toks (P.Pos + 1).Kind = T_Name
                                       and then P.Toks (P.Pos + 2).Kind
                                                  not in T_Eq | T_Eq_Slash)))
         then
            P.Pos := Mark;
            loop
               while Cur (P).Kind in T_Newline | T_Comment loop
                  Next (P);
               end loop;
               if Cur (P).Kind = T_Code then
                  if Epilogue_After_Line > 0 and then Cur (P).Line > Epilogue_After_Line then
                     Late_Code.Append (Cur (P).Text);
                  else
                     Head_Code.Append (Cur (P).Text);
                  end if;
                  Next (P);
               elsif Cur (P).Kind = T_Pct
                 and then To_String (Cur (P).Text) = "token"
               then
                  --  yacc's `%token NAME ...`: names the parser's lexer is
                  --  to supply.  hbnf reads characters, so each is a rule;
                  --  the declaration is remembered so that a name nothing
                  --  defines can be told how to be.  POSIX writes each
                  --  token's spelling in a comment under the line
                  --  (`/* '&&' '||' */`), which is taken for the message.
                  declare
                     First_Of_Line : constant Natural :=
                       Natural (Declared_Tokens.Length) + 1;
                     Line_No       : constant Positive := Cur (P).Line;
                  begin
                     Next (P);
                     while Cur (P).Kind = T_Name
                       and then Cur (P).Line = Line_No
                     loop
                        Declared_Tokens.Append
                          (Declared_Token'
                             (Name     => Cur (P).Text,
                              Spelling => Null_Unbounded_String,
                              Line     => Cur (P).Line));
                        Next (P);
                     end loop;
                     if Cur (P).Kind = T_Newline
                       and then P.Toks (P.Pos + 1).Kind = T_Comment
                     then
                        declare
                           C   : constant String :=
                             To_String (P.Toks (P.Pos + 1).Text);
                           N   : Natural := 0;
                           K   : Natural := C'First;
                           All_Quoted : Boolean := True;
                           Words : String_Lists.Vector;
                        begin
                           while K <= C'Last loop
                              if C (K) = ''' then
                                 declare
                                    E : Natural := K + 1;
                                 begin
                                    while E <= C'Last and then C (E) /= ''' loop
                                       E := E + 1;
                                    end loop;
                                    exit when E > C'Last;
                                    Words.Append
                                      (To_Unbounded_String (C (K + 1 .. E - 1)));
                                    N := N + 1;
                                    K := E + 1;
                                 end;
                              elsif C (K) in ' ' | ASCII.HT then
                                 K := K + 1;
                              else
                                 All_Quoted := False;
                                 exit;
                              end if;
                           end loop;
                           if All_Quoted
                             and then N = Natural (Declared_Tokens.Length)
                                           - First_Of_Line + 1
                           then
                              for W in 1 .. N loop
                                 Declared_Tokens.Reference
                                   (First_Of_Line + W - 1).Spelling :=
                                   Words (W);
                              end loop;
                              Next (P);
                              Next (P);
                           end if;
                        end;
                     end if;
                  end;
               elsif Cur (P).Kind = T_Pct
                 and then To_String (Cur (P).Text) = "start"
               then
                  --  yacc's `%start NAME`: the rule the grammar starts from.
                  --  `--root=` still wins.
                  Next (P);
                  if Cur (P).Kind /= T_Name then
                     raise Parse_Error with
                       Integer'Image (Cur (P).Line) & ":"
                       & Integer'Image (Cur (P).Col)
                       & ": %start takes the name of the rule to start from";
                  end if;
                  if Root_Rule = Null_Unbounded_String then
                     Root_Rule := Cur (P).Text;
                  end if;
                  Next (P);
               elsif Cur (P).Kind = T_Pct and then Cur (P).Text = Null_Unbounded_String
                 and then P.Toks (P.Pos + 1).Kind = T_Pct
                 and then P.Toks (P.Pos + 1).Text = Null_Unbounded_String
               then
                  --  yacc's `%%`, which ends the declarations: nothing to do.
                  Next (P);
                  Next (P);
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "language"
               then
                  Next (P);
                  if Cur (P).Kind /= T_Name then
                     raise Parse_Error with
                       Integer'Image (Cur (P).Line) & ":" &
                       Integer'Image (Cur (P).Col) &
                       ": expected a language name (C, Rust, Zig, or Ada)";
                  end if;
                  --  Per file: the language of this file's code blocks.
                  if Lang_Line /= 0 and then Cur (P).Text /= File_Lang then
                     raise Parse_Error with
                       Integer'Image (Cur (P).Line) & ": `language` is "
                       & To_String (File_Lang) & " already (line"
                       & Integer'Image (Lang_Line) & "); a file's code "
                       & "blocks are in one language";
                  end if;
                  File_Lang := Cur (P).Text;
                  Lang_Line := Cur (P).Line;
                  Next (P);
               elsif Cur (P).Kind = T_Name
                 and then P.Toks (P.Pos + 1).Kind = T_Meta
               then
                  declare
                     N : constant String := To_String (Cur (P).Text);
                  begin
                     if Domain_Bodies.Contains (N) then
                        raise Parse_Error with
                          Integer'Image (Cur (P).Line) & ": 1: the domain `" & N
                          & "` is defined twice";
                     end if;
                     --  What follows `::=` is numbers, words and other domains
                     --  joined by `|`; anything else is a rule written for a
                     --  notation that uses `::=` as `=` does.
                     declare
                        B   : constant String := To_String (P.Toks (P.Pos + 1).Text);
                        Pos : Natural := B'First;
                        Ok  : Boolean := True;
                        In_Q : Boolean := False;
                        Item_Start : Boolean := True;
                     begin
                        while Pos <= B'Last loop
                           declare
                              C : constant Character := B (Pos);
                           begin
                              if C = '"' then
                                 In_Q := not In_Q;
                              elsif not In_Q then
                                 if C in '|' | '/' then
                                    Item_Start := True;
                                 elsif C in ' ' | ASCII.HT then
                                    null;
                                 else
                                    if Item_Start
                                      and then C not in '0' .. '9' | '-' | '"'
                                        | 'a' .. 'z' | 'A' .. 'Z' | '_'
                                    then
                                       Ok := False;
                                    elsif C in '<' | '>' | '(' | ')' | '[' | ']'
                                      | '*' | '%' | '{' | '}' | '~' | '!' | '&'
                                    then
                                       Ok := False;
                                    end if;
                                    Item_Start := False;
                                 end if;
                              end if;
                           end;
                           Pos := Pos + 1;
                        end loop;
                        if not Ok or else In_Q then
                           raise Parse_Error with
                             Integer'Image (Cur (P).Line) & ": 1: `" & N
                             & " ::=` defines a domain in hbnf (numbers, "
                             & "words, other domains), and this is not one.  "
                             & "For BNF, where `::=` defines a rule, begin "
                             & "the file with the line `dialect bnf`";
                        end if;
                     end;
                     Domain_Bodies.Insert (N, To_String (P.Toks (P.Pos + 1).Text));
                  end;
                  Next (P);
                  Next (P);
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "dialect"
               then
                  --  `dialect bnf | ebnf | abnf | ybnf | hbnf`: the notation
                  --  this file is written in, one notation read in its
                  --  dialects.  The lexer has read abnf and ebnf already (a
                  --  backslash, a `;`, a `{`); here `abnf` also says nothing
                  --  is skipped between a rule's elements and a string is
                  --  case-insensitive, which later directives may still
                  --  change.  The others change nothing more: their
                  --  spellings are read in every file.
                  Next (P);
                  if Cur (P).Kind /= T_Name
                    or else To_String (Cur (P).Text)
                            not in "bnf" | "ebnf" | "abnf" | "ybnf" | "hbnf"
                  then
                     raise Parse_Error with
                       Integer'Image (Cur (P).Line) & ":"
                       & Integer'Image (Cur (P).Col)
                       & ": `dialect` takes `bnf`, `ebnf` (ISO 14977), "
                       & "`abnf` (RFC 5234), `ybnf` (yacc and bison) or "
                       & "`hbnf` (this notation, the default)";
                  end if;
                  if File_Dialect = Null_Unbounded_String then
                     File_Dialect := Cur (P).Text;
                  end if;
                  if To_String (Cur (P).Text) = "abnf" then
                     File_No_Case := True;
                     File_Whitespace := Null_Unbounded_String;
                  end if;
                  Next (P);
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "sensitivity"
               then
                  --  Per file: `sensitivity [rule-name | string] %i | %s`.
                  --  %i makes rule references (`digit` finds `DIGIT`),
                  --  bare literals (`"HTTP"` matches `http`), or both,
                  --  ignore case; %s, the default, does not.  A literal's
                  --  own %i or %s wins.
                  declare
                     At_Line : constant Positive := Cur (P).Line;
                     Axis    : Unbounded_String := To_Unbounded_String ("");
                  begin
                     Next (P);
                     if Cur (P).Kind = T_Name then
                        Axis := Cur (P).Text;
                        if To_String (Axis) not in "rule-name" | "string" then
                           raise Parse_Error with
                             Integer'Image (Cur (P).Line) & ":"
                             & Integer'Image (Cur (P).Col)
                             & ": `sensitivity` takes `rule-name`, `string` "
                             & "or neither, then %i or %s";
                        end if;
                        Next (P);
                     end if;
                     if Cur (P).Kind /= T_Pct
                       or else Ada.Characters.Handling.To_Lower
                                 (To_String (Cur (P).Text)) not in "i" | "s"
                     then
                        raise Parse_Error with
                          Integer'Image (Cur (P).Line) & ":"
                          & Integer'Image (Cur (P).Col)
                          & ": expected %i or %s after `sensitivity`";
                     end if;
                     declare
                        No_Case : constant Boolean :=
                          Ada.Characters.Handling.To_Lower
                            (To_String (Cur (P).Text)) = "i";

                        procedure Set (V : in out Boolean;
                                       Set_At : in out Natural;
                                       What : String) is
                        begin
                           if Set_At /= 0 and then V /= No_Case then
                              raise Parse_Error with
                                Integer'Image (At_Line) & ": `sensitivity"
                                & What & "` is set otherwise already (line"
                                & Integer'Image (Set_At) & ")";
                           end if;
                           V := No_Case;
                           Set_At := At_Line;
                        end Set;
                     begin
                        if To_String (Axis) /= "string" then
                           Set (File_Fold_Names, Names_Line, " rule-name");
                        end if;
                        if To_String (Axis) /= "rule-name" then
                           Set (File_No_Case, Strings_Line, " string");
                        end if;
                     end;
                     Next (P);
                  end;
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "flat"
                 and then P.Pos + 1 <= Natural (P.Toks.Length)
                 and then P.Toks (P.Pos + 1).Kind = T_Name
               then
                  --  `flat ikey mapent`: under `layout tape` these rules keep their children and
                  --  write no node of their own.  The tree is as it was.
                  Next (P);
                  while Cur (P).Kind = T_Name loop
                     declare
                        Fl : constant String := To_String (Cur (P).Text);
                        Stop : Natural := Fl'First;
                     begin
                        while Stop <= Fl'Last and then Fl (Stop) /= '(' loop
                           Stop := Stop + 1;
                        end loop;
                        Flat_Bases.Include (Fl (Fl'First .. Stop - 1));
                     end;
                     Next (P);
                  end loop;
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "hidden"
                 and then P.Pos + 1 <= Natural (P.Toks.Length)
                 and then P.Toks (P.Pos + 1).Kind = T_Name
                 and then not (P.Pos + 2 <= Natural (P.Toks.Length)
                               and then P.Toks (P.Pos + 2).Kind in T_Eq | T_Eq_Slash)
               then
                  --  `hidden nl gap sep`: these rules are matched and keep nothing
                  --  in the tree.  Each is hidden, with every instance of it if it
                  --  is a hyperrule.
                  Next (P);
                  while Cur (P).Kind = T_Name loop
                     declare
                        Hd : constant String := To_String (Cur (P).Text);
                        Stop : Natural := Hd'First;
                     begin
                        while Stop <= Hd'Last and then Hd (Stop) /= '(' loop
                           Stop := Stop + 1;
                        end loop;
                        Hidden_Bases.Include (Hd (Hd'First .. Stop - 1));
                     end;
                     Next (P);
                  end loop;
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "phrase"
                 and then P.Pos + 1 <= Natural (P.Toks.Length)
                 and then P.Toks (P.Pos + 1).Kind = T_Name
                 and then not (P.Pos + 2 <= Natural (P.Toks.Length)
                               and then P.Toks (P.Pos + 2).Kind in T_Eq | T_Eq_Slash)
               then
                  --  `phrase ver range`: these rules skip white space between their parts, though they hold only text
                  Next (P);
                  while Cur (P).Kind = T_Name loop
                     declare
                        Ph : constant String := To_String (Cur (P).Text);
                     begin
                        Phrase_Bases.Include (Ph);
                        if not Phrase_At.Contains (Ph) then
                           Phrase_At.Insert (Ph, Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col));
                        end if;
                     end;
                     Next (P);
                  end loop;
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "whitespace"
                 and then Ends_Directive (P, 2)
               then
                  --  `whitespace ws`, per file: phrase rules in this file skip
                  --  the char rule ws between their elements; char rules never
                  --  do.  RFC grammars that write their whitespace explicitly say
                  --  `whitespace none`, since the default is `ws`.
                  Next (P);
                  if Cur (P).Kind /= T_Name then
                     raise Parse_Error with
                       Integer'Image (Cur (P).Line) & ":" &
                       Integer'Image (Cur (P).Col) &
                       ": expected a char-rule name after `whitespace`";
                  end if;
                  --  `whitespace none`: this file's phrase rules skip nothing,
                  --  as an RFC's ABNF reads: where a space counts, it is written.
                  File_Whitespace :=
                    (if To_String (Cur (P).Text) = "none"
                     then Null_Unbounded_String else Cur (P).Text);
                  Next (P);
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "charset"
                 and then P.Toks (P.Pos + 1).Kind = T_String
               then
                  --  `charset "Shift_JIS"`: the whole input is written in this code page; the parser reads it as UTF-8 after the
                  --  generated code has converted it (iconv(3); ASCII, UTF-8 and ISO-8859-1 need nothing)
                  Next (P);
                  declare
                     Nm : constant String := To_String (Cur (P).Text);
                  begin
                     if Nm'Length = 0
                       or else not (for all C of Nm => C in 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '_' | '.' | ':')
                     then
                        raise Parse_Error with
                          Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                          & ": `charset` takes the name of a code page in quotes: `charset ""Shift_JIS""`, `charset ""CP037""`";
                     end if;
                     File_Charset_Name := Cur (P).Text;
                  end;
                  Next (P);
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "root"
                 and then P.Pos + 1 <= Natural (P.Toks.Length)
                 and then P.Toks (P.Pos + 1).Kind = T_Name
               then
                  --  `root NAME`: the rule to start from when it is not the first one.  Of the file that hbnf is given only: a
                  --  file that includes this one has its own start.  --root= wins.
                  Next (P);
                  if File_Depth = 1 and then Root_Rule = Null_Unbounded_String then
                     Root_Rule := Cur (P).Text;
                  end if;
                  Next (P);
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "prefix"
               then
                  --  `prefix "pf_"`: put in front of every generated type
                  --  and struct tag, keeping them out of the system's names.
                  --  `prefix none`: generated identifiers keep the rules'
                  --  names (no `bnf_` or dialect prefix).
                  Next (P);
                  if Cur (P).Kind = T_Name
                    and then To_String (Cur (P).Text) = "none"
                  then
                     No_Name_Prefix := True;
                     Next (P);
                  else
                     if Cur (P).Kind /= T_String
                       or else not Valid_Prefix (To_String (Cur (P).Text))
                     then
                        raise Parse_Error with
                          Integer'Image (Cur (P).Line) & ":" &
                          Integer'Image (Cur (P).Col) &
                          ": expected a quoted C identifier prefix or `none` "
                          & "after `prefix`";
                     end if;
                     --  --prefix= wins over it (Set_Type_Prefix).
                     Set_Directive (Type_Prefix_Code, "prefix",
                                    To_String (Cur (P).Text), Cur (P).Line);
                     Next (P);
                  end if;
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "layout"
               then
                  --  `layout tape`: the parser writes a flat tape, not the tree (RFCPLAN.md step 17);
                  --  `layout ast` is what it does without.  --layout= wins over the directive.
                  Next (P);
                  if Cur (P).Kind /= T_Name then
                     raise Parse_Error with
                       Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                       & ": expected the name of a layout after `layout`: `ast`, `tape`, or a "
                       & "directory layouts/NAME (layout.hbnf)";
                  end if;
                  if not Layout_Given then
                     Layout_Text := Cur (P).Text;
                  end if;
                  Next (P);
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "rollback"
               then
                  --  `rollback { tape_n }`: the state the grammar's `%emit` blocks change, as C
                  --  lvalues separated by commas.  An emit is undone by putting these back to
                  --  what they were, so a part that is tried and given up costs one store each,
                  --  as dropping what is on a Forth stack does.
                  Next (P);
                  if Cur (P).Kind /= T_Code then
                     raise Parse_Error with
                       Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                       & ": expected a code block after `rollback`, the state that an "
                       & "%emit changes: `rollback { tape_n }`";
                  end if;
                  if Length (Rollback_Text) > 0 then
                     Append (Rollback_Text, ",");
                  end if;
                  Append (Rollback_Text, Cur (P).Text);
                  Next (P);
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "layout_ops"
               then
                  --  `layout_ops { head { … } entry { … } … }`: the raw C for each list operation.  The block is re-lexed to read the
                  --  `op { … }` pairs; each op is optional.
                  Next (P);
                  if Cur (P).Kind /= T_Code then
                     raise Parse_Error with
                       Integer'Image (Cur (P).Line) & ":" &
                       Integer'Image (Cur (P).Col) &
                       ": expected a code block after `layout_ops`";
                  end if;
                  declare
                     Tks : constant Token_Vectors.Vector :=
                       Lex (To_String (Cur (P).Text));
                     J   : Natural := 1;
                  begin
                     while J <= Natural (Tks.Length) loop
                        while J <= Natural (Tks.Length)
                          and then Tks (J).Kind in T_Newline | T_Comment
                        loop
                           J := J + 1;
                        end loop;
                        exit when J > Natural (Tks.Length)
                          or else Tks (J).Kind = T_EOF;
                        if Tks (J).Kind /= T_Name then
                           raise Parse_Error with
                             "layout_ops: expected an operation name (head, "
                             & "entry, init, append, foreach, first, next, "
                             & "relink)";
                        end if;
                        declare
                           Op : constant String := To_String (Tks (J).Text);
                        begin
                           J := J + 1;
                           if J > Natural (Tks.Length)
                             or else Tks (J).Kind /= T_Code
                           then
                              raise Parse_Error with
                                "layout_ops: expected a code block after `"
                                & Op & "`";
                           end if;
                           Set_List_Override
                             (Op, To_String (Tks (J).Text), Cur (P).Line);
                           J := J + 1;
                        end;
                     end loop;
                  end;
                  Next (P);
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "keywords"
                 and then P.Pos + 1 <= Natural (P.Toks.Length)
                 and then P.Toks (P.Pos + 1).Kind = T_Code
               then
                  --  `keywords { all any anchor ... }`: the reserved words,
                  --  as parse.y's lookup() table has them, separated by
                  --  blanks; `;` starts a comment to the end of the line.
                  Next (P);
                  Add_Keywords (To_String (Cur (P).Text), Cur (P).Line,
                                Own_Words);
                  Next (P);
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "context"
               then
                  --  `context types templates`: names of contexts.
                  declare
                     At_Line : constant Positive := Cur (P).Line;
                  begin
                     Next (P);
                     if Cur (P).Kind /= T_Name or else Cur (P).Line /= At_Line
                     then
                        raise Parse_Error with
                          Integer'Image (At_Line) & ": `context` takes the "
                          & "names of the contexts: `context types`";
                     end if;
                     while Cur (P).Kind = T_Name and then Cur (P).Line = At_Line
                     loop
                        Context_Words.Append (Cur (P).Text);
                        Next (P);
                     end loop;
                  end;
               elsif Cur (P).Kind = T_Name
                 and then To_String (Cur (P).Text) = "statements"
                 and then Ends_Directive (P, 1)
               then
                  --  `statements`: the root list's entries are read one
                  --  statement at a time (C backend).
                  Statements_On := True;
                  Next (P);
               elsif Cur (P).Kind = T_Name
                 and then (To_String (Cur (P).Text) = "macros"
                           or else To_String (Cur (P).Text) = "includes")
                 and then Ends_Directive (P, 2)
               then
                  --  `macros varset` / `includes include`: the rule whose
                  --  statements define a macro / include a file.
                  declare
                     D : constant String := To_String (Cur (P).Text);
                  begin
                     Next (P);
                     if Cur (P).Kind /= T_Name then
                        raise Parse_Error with
                          Integer'Image (Cur (P).Line) & ":" &
                          Integer'Image (Cur (P).Col) &
                          ": expected "
                          & "a rule name"
                          & " after `" & D & "`";
                     end if;
                     if D = "macros" then
                        Set_Directive (Macros_Name, D,
                                       To_String (Cur (P).Text), Cur (P).Line);
                     else
                        Set_Directive (Includes_Name, D,
                                       To_String (Cur (P).Text), Cur (P).Line);
                     end if;
                     Next (P);
                  end;
               else
                  exit;
               end if;
            end loop;
         else
            P.Pos := Mark;
         end if;
      end;
      Schema_Language := File_Lang;
      for C of Head_Code loop
         Preamble_Pieces.Append (Code_Piece'(Lang => File_Lang, Code => C));
      end loop;
      for C of Late_Code loop
         Epilogue_Pieces.Append (Code_Piece'(Lang => File_Lang, Code => C));
      end loop;

      loop
         while Cur (P).Kind = T_Newline loop
            Next (P);
         end loop;
         exit when Cur (P).Kind = T_EOF;

         declare
            Leading  : Unbounded_String := Null_Unbounded_String;
            Trailing : Unbounded_String := Null_Unbounded_String;
         begin
            --  A leading comment block: `;` comment lines before the rule.
            --  Blank lines between them do not break the block.
            loop
               while Cur (P).Kind = T_Newline loop
                  Next (P);
               end loop;
               exit when Cur (P).Kind /= T_Comment;
               if Leading /= Null_Unbounded_String then
                  Append (Leading, ASCII.LF);
               end if;
               Append (Leading, Cur (P).Text);
               Next (P);
            end loop;

            --  Epilogue: a raw code block after the rules.
            if Cur (P).Kind = T_Code then
               Epilogue_Pieces.Append
                 (Code_Piece'(Lang => File_Lang, Code => Cur (P).Text));
               Next (P);
               exit;
            end if;
            exit when Cur (P).Kind = T_EOF;

            --  `action name { code }`: an action for a rule defined here
            --  or in an included file.  A binding file uses it to keep a
            --  daemon's actions (and its C headers) out of the grammar.
            if Cur (P).Kind = T_Name
              and then To_String (Cur (P).Text) = "action"
              and then P.Pos + 2 <= Natural (P.Toks.Length)
              and then P.Toks (P.Pos + 1).Kind = T_Name
              and then P.Toks (P.Pos + 2).Kind = T_Code
            then
               Pending_Actions.Append
                 (Attach'(Name => P.Toks (P.Pos + 1).Text,
                          Code => P.Toks (P.Pos + 2).Text,
                          File => Current_File,
                          Line => Cur (P).Line));
               Next (P);
               Next (P);
               Next (P);
               if Cur (P).Kind = T_Comment then
                  Next (P);
               end if;
               goto Next_Item;
            end if;

            --  `phrase ver range` between the rules, as before them: these rules skip white space between their parts
            if Cur (P).Kind = T_Name and then To_String (Cur (P).Text) = "phrase"
              and then P.Pos + 1 <= Natural (P.Toks.Length)
              and then P.Toks (P.Pos + 1).Kind = T_Name
              and then not (P.Pos + 2 <= Natural (P.Toks.Length)
                            and then P.Toks (P.Pos + 2).Kind in T_Eq | T_Eq_Slash)
            then
               Next (P);
               while Cur (P).Kind = T_Name loop
                  declare
                     Ph : constant String := To_String (Cur (P).Text);
                  begin
                     Phrase_Bases.Include (Ph);
                     if not Phrase_At.Contains (Ph) then
                        Phrase_At.Insert (Ph, Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col));
                     end if;
                  end;
                  Next (P);
               end loop;
               if Cur (P).Kind = T_Comment then
                  Next (P);
               end if;
               goto Next_Item;
            end if;

            --  `name =`: a rule's head is its name alone, as in RFC 5234.
            --  Anything else before the `=` is a mistake worth naming: a
            --  C type (hbnf once read `char[IFNAMSIZ] ifname =`; a
            --  binding's %action now converts the value into the daemon's
            --  type), or a line of elements that is not a rule (a rule
            --  goes on to an indented line, or one that starts with `|`).
            --  `hidden nl = ...`: the rule keeps nothing in the tree (see the
            --  `hidden` directive).
            if Cur (P).Kind = T_Name and then To_String (Cur (P).Text) = "hidden"
              and then P.Pos + 2 <= Natural (P.Toks.Length)
              and then P.Toks (P.Pos + 1).Kind = T_Name
              and then P.Toks (P.Pos + 2).Kind in T_Eq | T_Eq_Slash
            then
               declare
                  Hd   : constant String := To_String (P.Toks (P.Pos + 1).Text);
                  Stop : Natural := Hd'First;
               begin
                  while Stop <= Hd'Last and then Hd (Stop) /= '(' loop
                     Stop := Stop + 1;
                  end loop;
                  Hidden_Bases.Include (Hd (Hd'First .. Stop - 1));
               end;
               Next (P);
            end if;

            --  `name :: type = ...`: the rule has a value of that C type.  The type is the words
            --  and `*`s up to the `=`, or one `{ }` block; it is taken out of the token stream
            --  here, so the rest of the head reads as `name =`.
            if Cur (P).Kind = T_Name
              and then P.Pos + 2 <= Natural (P.Toks.Length)
              and then P.Toks (P.Pos + 1).Kind = T_Name
              and then To_String (P.Toks (P.Pos + 1).Text) = "::"
            then
               declare
                  Nm   : constant String := To_String (Cur (P).Text);
                  Stop : Natural := Nm'First;
                  K    : Positive := P.Pos + 2;
                  Ty   : Unbounded_String;
               begin
                  while Stop <= Nm'Last and then Nm (Stop) /= '(' loop
                     Stop := Stop + 1;
                  end loop;
                  while P.Toks (K).Kind not in T_Eq | T_Eq_Slash | T_Newline | T_EOF loop
                     case P.Toks (K).Kind is
                        when T_Name | T_Code =>
                           if Ty /= Null_Unbounded_String then
                              Append (Ty, " ");
                           end if;
                           Append (Ty, P.Toks (K).Text);
                        when T_Star =>
                           Append (Ty, "*");
                        when others =>
                           raise Parse_Error with
                             Integer'Image (P.Toks (K).Line) & ":" & Integer'Image (P.Toks (K).Col)
                             & ": expected the C type of the value after `::`";
                     end case;
                     K := K + 1;
                  end loop;
                  if Ty = Null_Unbounded_String or else P.Toks (K).Kind not in T_Eq | T_Eq_Slash then
                     raise Parse_Error with
                       Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                       & ": expected `name :: type =`, the type then the `=`";
                  end if;
                  Value_Types.Include (Nm (Nm'First .. Stop - 1), To_String (Ty));
                  P.Toks.Delete (P.Pos + 1, Ada.Containers.Count_Type (K - (P.Pos + 1)));
               end;
            end if;

            if Cur (P).Kind /= T_Name
              or else P.Toks (P.Pos + 1).Kind not in T_Eq | T_Eq_Slash
            then
               declare
                  K      : Positive := P.Pos;
                  Has_Eq : Boolean := False;
               begin
                  while P.Toks (K).Kind not in T_Newline | T_EOF loop
                     if P.Toks (K).Kind in T_Eq | T_Eq_Slash then
                        Has_Eq := True;
                        exit;
                     end if;
                     K := K + 1;
                  end loop;
                  raise Parse_Error with
                    Integer'Image (Cur (P).Line) & ":" &
                    Integer'Image (Cur (P).Col) & ": expected `name =`"
                    & (if Has_Eq
                       then "; a rule's head is its name alone (a C type "
                            & "before it is not read: an %action converts "
                            & "the value to the daemon's type)"
                       else "; a rule goes on to the next line only when "
                            & "that line is indented or starts with `|`");
               end;
            end if;
            Name := Cur (P).Text;
            Name_Line := Cur (P).Line;
            if First_Rule_Line = 0 then
               First_Rule_Line := Name_Line;
            end if;
            if P.Toks (P.Pos + 1).Kind = T_Eq_Slash then
               Extend (P, Rules, Index, Name, Name_Line);
               goto Next_Item;
            end if;
            if First_Defined = Null_Unbounded_String
              and then not Standing.Contains (To_String (Name))
            then
               First_Defined := Name;
            end if;
            declare
               Op : constant String := To_String (P.Toks (P.Pos + 1).Text);
               Hd : constant String := To_String (Name);
            begin
               if Hd in "bol" | "eol" then
                  raise Parse_Error with
                    Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                    & ": `" & Hd & "` is built in, "
                    & (if Hd = "bol"
                       then "the beginning of a line (the start of the input, or just after a line feed)"
                       else "the end of a line (a line feed, a carriage return or the end of the input follows)")
                    & ", and tests it without consuming anything: a grammar uses it and cannot define it"
                    & ASCII.LF & "  Call your own rule something else";
               elsif Op = "=" and then (for some C of Hd => C = '(') then
                  raise Parse_Error with
                    Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                    & ": `" & Hd & "` has parameters, and a rule with "
                    & "parameters is defined with `:=`, as the ALGOL 68 Report "
                    & "writes a hyperrule: `" & Hd & " := ...`";
               elsif Op = ":=" and then not (for some C of Hd => C = '(') then
                  raise Parse_Error with
                    Integer'Image (Cur (P).Line) & ":" & Integer'Image (Cur (P).Col)
                    & ": `:=` defines a rule with parameters (a hyperrule), "
                    & "and `" & Hd & "` has none; write `" & Hd & " = ...`.  "
                    & "To read BNF, where `:=` or `::=` defines an ordinary "
                    & "rule, begin the file with the line `dialect bnf`";
               end if;
            end;
            Next (P);
            Next (P);   --  the '='
            Note_Wire (P, To_String (Name));

            --  `name = %scan{ code }` is a scanner action, as `name = { code }` is.
            if Cur (P).Kind = T_Pct and then To_String (Cur (P).Text) = "scan"
              and then P.Pos + 1 <= Natural (P.Toks.Length)
              and then P.Toks (P.Pos + 1).Kind = T_Code
            then
               Next (P);
            end if;
            --  `<name> = Rust { code }`: a scanner for one backend.  C, Rust,
            --  Zig and Ada may each be given, as separate lines.
            Jet_Tag := Null_Unbounded_String;
            --  the parameters of `name(K in 0.., X)`: the first word of each, numbers given as constants left out
            P.Params := To_Unbounded_String (" ");
            declare
               H     : constant String := To_String (Name);
               Depth : Natural := 0;
               --  at the start of a parameter, or in its first word
               Start : Boolean := False;
               Word  : Unbounded_String;
            begin
               for C of H loop
                  if Start and then C in 'a' .. 'z' | 'A' .. 'Z' | '_' | '0' .. '9' then
                     Append (Word, C);
                  elsif not (Start and then Length (Word) = 0 and then C = ' ') then
                     Start := False;
                     if Length (Word) > 0 and then Slice (Word, 1, 1) not in "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" then
                        Append (P.Params, Word & " ");
                     end if;
                     Word := Null_Unbounded_String;
                  end if;
                  if C = '(' then
                     Depth := Depth + 1;
                     Start := Depth = 1;
                  elsif C = ')' and then Depth > 0 then
                     Depth := Depth - 1;
                  elsif C = ',' and then Depth = 1 then
                     Start := True;
                  end if;
               end loop;
            end;
            declare
               Tag : Unbounded_String := Null_Unbounded_String;
            begin
               if Cur (P).Kind = T_Name
                 and then P.Pos + 1 <= Natural (P.Toks.Length)
                 and then P.Toks (P.Pos + 1).Kind = T_Code
                 and then Ada.Characters.Handling.To_Lower
                            (To_String (Cur (P).Text))
                          in "c" | "rust" | "zig" | "ada"
               then
                  Tag := To_Unbounded_String
                    (Ada.Characters.Handling.To_Lower
                       (To_String (Cur (P).Text)));
                  Next (P);
               elsif To_String (File_Lang) in "Rust" | "Zig" | "Ada" and then Cur (P).Kind = T_Code then
                  --  untagged code is in the language the file says, and goes to that backend's layout (a file of C code is C's)
                  Tag := To_Unbounded_String (Ada.Characters.Handling.To_Lower (To_String (File_Lang)));
               end if;
               Jet_Tag := Tag;
            end;
            if Cur (P).Kind = T_Code then
               --  A scanner action: `name = { <code> }` — a hand-written scanner.
               if Jet_Tag /= "c" and then Jet_Tag /= Null_Unbounded_String then
                  declare
                     Ent : Jet_Entry :=
                       (if Jets.Contains (To_String (Name))
                        then Jets.Element (To_String (Name)) else (others => <>));
                  begin
                     if Jet_Tag = "rust" then Ent.Rust := Cur (P).Text;
                     elsif Jet_Tag = "zig" then Ent.Zig := Cur (P).Text;
                     else Ent.Ada := Cur (P).Text;
                     end if;
                     Jets.Include (To_String (Name), Ent);
                  end;
               end if;
               Define
                 (Rules, Index,
                  Rule'(Name            => Name,
                        Pattern         => Element_Vectors.Empty_Vector,
                        Leading_Comment => Leading,
                        Trailing_Comment => Trailing,
                        Jet_Code        =>
                          (if Jet_Tag = "c" or else Jet_Tag = Null_Unbounded_String
                           then Cur (P).Text
                           elsif Index.Contains (To_String (Name))
                             and then Rules (Index (To_String (Name))).Jet_Code
                                      /= Null_Unbounded_String
                           then Rules (Index (To_String (Name))).Jet_Code
                           else To_Unbounded_String (No_C_Code)),
                        Action_Code     => Null_Unbounded_String,
                        Left_Bases      => 0,
                        Whitespace      => File_Whitespace));
               Standing.Include
                 (To_String (Name),
                  Standing_Rule'(R   => Rules (Index (To_String (Name))),
                                 Raw => Element_Vectors.Empty_Vector));
               Next (P);
            else
               declare
                  Action  : Unbounded_String := Null_Unbounded_String;
                  Alone   : Boolean;
                  Pattern : Element_Vectors.Vector :=
                    Unwrap_Regex (Parse_Body (P), Alone);
                  Raw     : constant Element_Vectors.Vector := Pattern;
                  Bases   : Natural;
               begin
                  Rewrite_Left_Recursion (Name, Name_Line, Pattern, Bases);
                  --  An action: `name = pattern { code }` — the code
                  --  block after the pattern is run in the bind walk, not
                  --  during parsing.  A trailing comment sits after it.
                  while Cur (P).Kind = T_Pct
                    and then To_String (Cur (P).Text) = "emit"
                    and then P.Toks (P.Pos + 1).Kind = T_Code
                  loop
                     --  `pattern %emit{ code }`: what the bit layer runs when
                     --  it writes the record.
                     Next (P);
                     if (for some E of Pattern => E.Kind = Bit_Field) then
                        Emit_Table.Include (To_String (Name),
                                            To_String (Cur (P).Text));
                     else
                        Pattern.Append
                          (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1,
                                        Op => B_Emit, Ctx => <>, Path => <>, Id => 0,
                                        Look => <>,
                                        Code => Cur (P).Text));
                     end if;
                     Next (P);
                  end loop;
                  if Cur (P).Kind = T_Pct then
                     --  `pattern %action{ code }`, the explicit spelling.
                     --  A %scan after a pattern is not supported yet.
                     if To_String (Cur (P).Text) /= "action"
                       or else P.Toks (P.Pos + 1).Kind /= T_Code
                     then
                        raise Parse_Error with
                          Integer'Image (Cur (P).Line) & ":"
                          & Integer'Image (Cur (P).Col) & ": "
                          & (if To_String (Cur (P).Text) = "scan"
                             then "%scan{ } takes the place of a pattern "
                                  & "(name = %scan{ ... })"
                             else "expected %action{ ... } after the pattern");
                     end if;
                     Next (P);
                  end if;
                  if Cur (P).Kind = T_Code then
                     Action := Cur (P).Text;
                     Next (P);
                  end if;
                  while Cur (P).Kind = T_Pct
                    and then To_String (Cur (P).Text) = "emit"
                    and then P.Toks (P.Pos + 1).Kind = T_Code
                  loop
                     Next (P);
                     if (for some E of Pattern => E.Kind = Bit_Field) then
                        Emit_Table.Include (To_String (Name),
                                            To_String (Cur (P).Text));
                     else
                        Pattern.Append
                          (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1,
                                        Op => B_Emit, Ctx => <>, Path => <>, Id => 0,
                                        Look => <>,
                                        Code => Cur (P).Text));
                     end if;
                     Next (P);
                  end loop;
                  --  A trailing comment sits on the rule's own line, after
                  --  the pattern (Parse_Pattern stops at T_Comment).
                  if Cur (P).Kind = T_Comment then
                     Trailing := Cur (P).Text;
                     Next (P);
                  end if;
                  Define
                    (Rules, Index,
                     Rule'(Name            => Name,
                           Pattern         => Pattern,
                           Leading_Comment => Leading,
                           Trailing_Comment => Trailing,
                           Jet_Code        => Null_Unbounded_String,
                           Action_Code     => Action,
                           Left_Bases      => Bases,
                           Whitespace      =>
                             (if Alone then Null_Unbounded_String
                              else File_Whitespace)));
                  Standing.Include
                    (To_String (Name),
                     Standing_Rule'(R   => Rules (Index (To_String (Name))),
                                    Raw => Raw));
                  if Pending_Except_B /= Null_Unbounded_String and then Pending_Except_Is_Lit then
                     --  `A - "lit"`: the literal is a rule of its own, named for the rule it is the exception of
                     declare
                        LN : constant Unbounded_String := Name & "-except";
                        L  : Element_Vectors.Vector;
                     begin
                        L.Append (new Element'(Kind => Literal, Min => 1, Max => 1, Lit => Pending_Except_Lit,
                                               Has_Value => False, Value => 0,
                                               No_Case => File_No_Case and then Has_Letter (Pending_Except_Lit)));
                        Define (Rules, Index,
                                Rule'(Name => LN, Pattern => L, Leading_Comment => Null_Unbounded_String,
                                      Trailing_Comment => Null_Unbounded_String, Jet_Code => Null_Unbounded_String,
                                      Action_Code => Null_Unbounded_String, Left_Bases => 0,
                                      Whitespace => (if Alone then Null_Unbounded_String else File_Whitespace)));
                        Pending_Except_B := LN;
                     end;
                  end if;
                  Pending_Except_Is_Lit := False;
                  if Pending_Except_B /= Null_Unbounded_String then
                     Excepts.Include (To_String (Name),
                                      To_String (Pending_Except_B));
                     Except_Bases.Include (To_String (Name),
                                           To_String (Pending_Except_A));
                     Pending_Except_B := Null_Unbounded_String;
                  else
                     Excepts.Exclude (To_String (Name));
                     Except_Bases.Exclude (To_String (Name));
                  end if;
               end;
            end if;
         end;
         <<Next_Item>>
      end loop;
      if File_Depth = 0 then
         Resolve_Captures (Rules);
         Resolve_Ups (Rules, Up_Static);
         Expand_Params (Rules);
         Resolve_Ups (Rules, Up_Dynamic);
         Check_Contexts (Rules);
         Split_Mixed (Rules);
         Split_Wire (Rules);
         Finish (Rules);
         Find_Nested_Rewrites (Rules);
      end if;
      return Rules;
   end Parse;

   function Is_File_Layout (Name : String) return Boolean is (Name not in "ast" | "tape" | "");

   procedure Set_Layout_Dir (Dir : String) is
   begin
      Layout_Dir := To_Unbounded_String (Dir);
   end Set_Layout_Dir;

   procedure Expand_Annex_Sugar (Rules : in out Rule_Vectors.Vector);
   procedure Inline_Left_Recursion (Rules : in out Rule_Vectors.Vector);
   procedure Split_Tight_Joins (Rules : in out Rule_Vectors.Vector);
   procedure Apply_Phrase (Rules : in out Rule_Vectors.Vector);

   function Parse_File (Path : String) return Rule_Vectors.Vector is

      function Read_File (P : String) return String is
         F   : Ada.Text_IO.File_Type;
         Buf : Unbounded_String;
      begin
         Ada.Text_IO.Open (F, Ada.Text_IO.In_File, P);
         while not Ada.Text_IO.End_Of_File (F) loop
            Append (Buf, Ada.Text_IO.Get_Line (F));
            Append (Buf, ASCII.LF);
         end loop;
         Ada.Text_IO.Close (F);
         return To_String (Buf);
      end Read_File;

      --  The directory of Path ("" when it has no slash), so nested includes
      --  resolve relative to the including file, not the process cwd.
      function Dir_Of (P : String) return String is
      begin
         for I in reverse P'Range loop
            if P (I) = '/' then
               return P (P'First .. I - 1);
            end if;
         end loop;
         return "";
      end Dir_Of;

      function Join (Dir, Name : String) return String is
      begin
         if Dir = "" or else (Name'Length > 0 and then Name (Name'First) = '/')
         then
            return Name;
         end if;
         return Dir & "/" & Name;
      end Join;

      --  The quoted path if Line is `include "path"` (leading whitespace
      --  tolerated); Null_Unbounded_String otherwise.
      function Include_Target (Line : String) return Unbounded_String is
         I : Natural := Line'First;
         procedure Skip_WS is
         begin
            while I <= Line'Last and then Line (I) in ' ' | ASCII.HT loop
               I := I + 1;
            end loop;
         end Skip_WS;
      begin
         Skip_WS;
         declare
            W : constant String := "include";
         begin
            if I > Line'Last - W'Length + 1
              or else Line (I .. I + W'Length - 1) /= W
            then
               return Null_Unbounded_String;
            end if;
            I := I + W'Length;
         end;
         if I > Line'Last or else Line (I) not in ' ' | ASCII.HT then
            return Null_Unbounded_String;
         end if;
         Skip_WS;
         if I > Line'Last or else Line (I) /= '"' then
            return Null_Unbounded_String;
         end if;
         I := I + 1;
         declare
            S : constant Natural := I;
         begin
            while I <= Line'Last and then Line (I) /= '"' loop
               I := I + 1;
            end loop;
            if I > Line'Last then
               return Null_Unbounded_String;
            end if;
            return To_Unbounded_String (Line (S .. I - 1));
         end;
      end Include_Target;

      --  `include "path" as NAME`: NAME, the scope the file's rules are in;
      --  "" for a plain `include "path"`.
      function Include_Scope (Line : String; Line_No : Positive) return String is
         I : Natural := Line'First;
      begin
         while I <= Line'Last and then Line (I) /= '"' loop
            I := I + 1;
         end loop;
         I := I + 1;
         while I <= Line'Last and then Line (I) /= '"' loop
            I := I + 1;
         end loop;
         I := I + 1;
         while I <= Line'Last and then Line (I) in ' ' | ASCII.HT loop
            I := I + 1;
         end loop;
         if I + 1 > Line'Last or else Line (I .. I + 1) /= "as"
           or else (I + 2 <= Line'Last and then Line (I + 2) not in ' ' | ASCII.HT)
         then
            return "";
         end if;
         I := I + 2;
         while I <= Line'Last and then Line (I) in ' ' | ASCII.HT loop
            I := I + 1;
         end loop;
         declare
            S : constant Natural := I;
         begin
            while I <= Line'Last and then Line (I) not in ' ' | ASCII.HT | ';' loop
               I := I + 1;
            end loop;
            declare
               Name : constant String := Line (S .. I - 1);
            begin
               if Name = "" then
                  Fail (Integer'Image (Line_No) & ": `include ""file"" as` needs the "
                    & "name of the scope: `include ""file"" as sql`, then "
                    & "`sql.rule` reaches a rule of the file");
               end if;
               if (for some C of Name => C = '.') then
                  Fail (Integer'Image (Line_No) & ": `as " & Name & "`: a scope's "
                    & "name has no dot (a dot separates scopes: `a.b.rule`); "
                    & "a scope inside a scope comes from an included file that "
                    & "has its own `include ""file"" as b`");
               end if;
               if not Name_Start_Char (Name (Name'First))
                 or else not (for all C of Name => Name_Char_Ok (C))
                 or else (for some J in Name'First .. Name'Last - 1 =>
                            Name (J .. J + 1) = Scope_Sep)
               then
                  Fail (Integer'Image (Line_No) & ": `as " & Name & "`: a scope's "
                    & "name is letters, digits, `_` and single `-`, starting "
                    & "with a letter");
               end if;
               return Name;
            end;
         end;
      end Include_Scope;

      --  Where a path leads, links resolved, so a file included twice by
      --  different paths is still read once.
      function Resolved (P : String) return String is
        (GNAT.OS_Lib.Normalize_Pathname (P, Resolve_Links => True));

      --  The file of a layout, read as an include would be (once), its settings weak so that a later
      --  file, or the grammar's own, may change them.
      procedure Include_Layout (Name : String; Acc : in out Rule_Vectors.Vector;
                                Acc_Index : in out Index_Maps.Map) is
         Path : constant String := To_String (Layout_Dir) & "/" & Name & "/layout.hbnf";
      begin
         if To_String (Layout_Dir) = "" or else not Ada.Directories.Exists (Path) then
            raise Parse_Error with
              "layout `" & Name & "`: no file " & Name & "/layout.hbnf in the layouts directory"
              & (if To_String (Layout_Dir) = "" then "" else " (" & To_String (Layout_Dir) & ")")
              & "; the layouts are ast, tape, and those files";
         end if;
         if not Seen_Files.Contains (Seen_Key (Resolved (Path), Scope_Prefix)) then
            In_Layout := In_Layout + 1;
            for R of Parse_File (Path) loop
               Define (Acc, Acc_Index, R);
            end loop;
            In_Layout := In_Layout - 1;
         end if;
      end Include_Layout;

      --  `layout NAME` on a line, for a NAME that is a file: the name, else "".
      function Layout_Target (Line : String) return String is
         I : Natural := Line'First;
      begin
         while I <= Line'Last and then Line (I) in ' ' | ASCII.HT loop I := I + 1; end loop;
         if I + 6 > Line'Last or else Line (I .. I + 6) /= "layout " then
            return "";
         end if;
         I := I + 7;
         while I <= Line'Last and then Line (I) in ' ' | ASCII.HT loop I := I + 1; end loop;
         declare
            S : constant Natural := I;
         begin
            while I <= Line'Last and then Line (I) not in ' ' | ASCII.HT | ';' loop I := I + 1; end loop;
            return (if Is_File_Layout (Line (S .. I - 1)) then Line (S .. I - 1) else "");
         end;
      end Layout_Target;

      --  An `include` line: the file it names and the line it is on.
      type Include_Line is record
         Target : Unbounded_String;
         Line   : Positive := 1;
      end record;
      package Include_Vectors is new
        Ada.Containers.Vectors (Positive, Include_Line);

      --  Walk Text (a file in directory Dir) line by line.  An `include`
      --  line reads the file it names into Acc, the first time that file
      --  is included, and is recorded in Incs; every other line is kept
      --  verbatim in Kept.  Of two included files, the later one's rule
      --  overrides the earlier one's.
      procedure Expand (Text : String; Dir : String;
                        Acc : in out Rule_Vectors.Vector;
                        Acc_Index : in out Index_Maps.Map;
                        Incs : in out Include_Vectors.Vector;
                        Kept : in out Unbounded_String)
      is
         Start : Natural := Text'First;
         Line_No : Positive := 1;
      begin
         while Start <= Text'Last loop
            declare
               Stop : Natural := Start;
            begin
               while Stop <= Text'Last and then Text (Stop) /= ASCII.LF loop
                  Stop := Stop + 1;
               end loop;
               declare
                  Line   : constant String := Text (Start .. Stop - 1);
                  Target : constant Unbounded_String := Include_Target (Line);
                  Lay    : constant String := Layout_Target (Line);
               begin
                  if Lay /= "" then
                     --  a `layout NAME` line reads the layout's file, and stays, to be read as a directive
                     Include_Layout (Lay, Acc, Acc_Index);
                     Append (Kept, Line);
                     Append (Kept, ASCII.LF);
                  elsif Target /= Null_Unbounded_String then
                     Incs.Append (Include_Line'(Target, Line_No));
                     declare
                        Sub_Path : constant String :=
                          Join (Dir, To_String (Target));
                        Scope : constant String := Include_Scope (Line, Line_No);
                     begin
                        if not Seen_Files.Contains
                                 (Seen_Key (Resolved (Sub_Path), Child_Prefix (Scope)))
                        then
                           Pending_Scope := To_Unbounded_String (Scope);
                           for R of Parse_File (Sub_Path) loop
                              Define (Acc, Acc_Index, R);
                           end loop;
                        end if;
                     end;
                     --  Keep the line (empty), so errors in the rest of the
                     --  file report the line numbers the author sees.
                     Append (Kept, ASCII.LF);
                  else
                     Append (Kept, Line);
                     Append (Kept, ASCII.LF);
                  end if;
               end;
               Start := Stop + 1;
               Line_No := Line_No + 1;
            end;
         end loop;
      end Expand;

      --  The file's own rules come first, in the order it writes them (so a
      --  scanner action's place among the scanner actions is where it is written).  Its includes
      --  are read before it, so its own rule overrides an included one of
      --  the same name; the remaining included rules append after.  The
      --  root, put first, is the file's first new rule: the first it
      --  defines with `=` that it does not override.  A file with none (a
      --  binding that only adds actions, or fills in an RFC's rules with
      --  overrides and `=/`) keeps the root of what it includes.
      function Override (Local, Included : Rule_Vectors.Vector;
                         First : Unbounded_String)
        return Rule_Vectors.Vector
      is
         Result : Rule_Vectors.Vector := Local;
         Names  : Path_Sets.Set;
         Root   : Natural := 0;
         Want   : constant Unbounded_String :=
           (if First /= Null_Unbounded_String then First
            elsif not Included.Is_Empty then Included.First_Element.Name
            else Null_Unbounded_String);
      begin
         for R of Local loop
            Names.Include (To_String (R.Name));
         end loop;
         for R of Included loop
            if not Names.Contains (To_String (R.Name)) then
               Result.Append (R);
            end if;
         end loop;
         for J in 1 .. Natural (Result.Length) loop
            if Result (J).Name = Want then
               Root := J;
               exit;
            end if;
         end loop;
         if Root > 1 then
            declare
               Top : constant Rule := Result (Root);
            begin
               Result.Delete (Root);
               Result.Prepend (Top);
            end;
         end if;
         return Result;
      end Override;

      --  Attach each pending `action name { code }` to its rule, once every
      --  file is read, so an action goes with the definition that stands.
      procedure Apply_Actions (Result : in out Rule_Vectors.Vector) is
         Hit : Natural;
      begin
         for A of Pending_Actions loop
            Hit := 0;
            for J in 1 .. Natural (Result.Length) loop
               if Result (J).Name = A.Name then
                  Hit := J;
                  exit;
               end if;
            end loop;
            if Hit = 0 then
               raise Parse_Error with
                 To_String (A.File) & ":" & Integer'Image (A.Line)
                 & ": action for `" & To_String (A.Name)
                 & "`, which no rule defines";
            elsif Result (Hit).Action_Code /= Null_Unbounded_String then
               raise Parse_Error with
                 To_String (A.File) & ":" & Integer'Image (A.Line)
                 & ": rule `" & To_String (A.Name)
                 & "` already has an action";
            else
               Result (Hit).Action_Code := A.Code;
            end if;
         end loop;
         Pending_Actions.Clear;
      end Apply_Actions;

      --  The names the file at P defines, and those of the files it includes
      --  without `as` (their rules are in the same scope), added to Into.
      --  Read before the file is parsed, so a rule can use a name that a later
      --  line, or a file included after it, defines.  A file that cannot be
      --  read or lexed is left to the real read, which says why.
      procedure Scan_Defs (P : String; Into : in out Path_Sets.Set;
                           Seen : in out Path_Sets.Set) is
         Key : constant String :=
           (if Ada.Directories.Exists (P) then Resolved (P) else "");
      begin
         if Key = "" or else Seen.Contains (Key) then
            return;
         end if;
         Seen.Include (Key);
         declare
            Text : constant String := Read_File (P);
            Start : Natural := Text'First;
            Line_No : Positive := 1;
         begin
            begin
               for D of Token_Defs (Lex (Text)) loop
                  Into.Include (D);
               end loop;
            exception
               when Parse_Error => null;
            end;
            while Start <= Text'Last loop
               declare
                  Stop : Natural := Start;
               begin
                  while Stop <= Text'Last and then Text (Stop) /= ASCII.LF loop
                     Stop := Stop + 1;
                  end loop;
                  declare
                     Line   : constant String := Text (Start .. Stop - 1);
                     Target : constant Unbounded_String := Include_Target (Line);
                  begin
                     if Target /= Null_Unbounded_String
                       and then Include_Scope (Line, Line_No) = ""
                     then
                        Scan_Defs (Join (Dir_Of (P), To_String (Target)), Into, Seen);
                     end if;
                  end;
                  Start := Stop + 1;
                  Line_No := Line_No + 1;
               end;
            end loop;
         end;
      exception
         when Parse_Error => null;
      end Scan_Defs;

      Own_Scope : constant String := To_String (Pending_Scope);
      Included : Rule_Vectors.Vector;
      Inc_Index : Index_Maps.Map;
      Incs     : Include_Vectors.Vector;
      Local    : Rule_Vectors.Vector;
      Result   : Rule_Vectors.Vector;
      Out_Text : Unbounded_String;
   begin
      if File_Depth = 0 then
         Root_Charset_Name := Null_Unbounded_String;
         Reset;
      end if;
      File_Depth := File_Depth + 1;
      Pending_Scope := Null_Unbounded_String;
      if Own_Scope /= "" then
         --  `include "file" as NAME`: the file's rules are in the scope NAME,
         --  inside the one that includes it.
         declare
            Prefix : constant String := Child_Prefix (Own_Scope);
            Names  : Path_Sets.Set;
            Seen   : Path_Sets.Set;
         begin
            Scan_Defs (Path, Names, Seen);
            if not Scope_Defs.Contains (Prefix) then
               Scope_Defs.Insert (Prefix, Path_Sets.Empty_Set);
            end if;
            for N of Names loop
               Scope_Defs.Reference (Prefix).Include (N);
            end loop;
            Scope_Stack.Append (Scope_Info'(Prefix => To_Unbounded_String (Prefix)));
         end;
      end if;
      Seen_Files.Include (Seen_Key (Resolved (Path), Scope_Prefix));
      --  --layout=NAME, for a file layout, is read before the grammar is
      if File_Depth = 1 and then Layout_Given and then Is_File_Layout (To_String (Layout_Text)) then
         Include_Layout (To_String (Layout_Text), Included, Inc_Index);
      end if;
      Expand (Read_File (Path), Dir_Of (Path), Included, Inc_Index, Incs,
              Out_Text);
      Current_File := To_Unbounded_String (Path);
      Epilogue_After_Line := 0;
      for I of Incs loop
         Epilogue_After_Line := Natural'Max (Epilogue_After_Line, I.Line);
      end loop;
      Local := Parse (To_String (Out_Text));
      if File_Charset_Name /= Null_Unbounded_String then
         if File_Depth = 1 then
            Root_Charset_Name := File_Charset_Name;
         else
            raise Parse_Error with
              Path & ": `charset` is set in an included file; it is set once, in the file the parse starts from (the whole input is read in one code page)";
         end if;
      end if;
      --  An include goes before the file's rules, so that "a later `=`
      --  overrides" holds: the file's own rules come after what it
      --  includes.
      for I of Incs loop
         if First_Rule_Line /= 0 and then I.Line > First_Rule_Line then
            raise Parse_Error with
              Integer'Image (I.Line) & ": include """ & To_String (I.Target)
              & """ after the first rule (line"
              & Integer'Image (First_Rule_Line) & "); includes go before "
              & "the rules, so the file's own rules override what it "
              & "includes";
         end if;
      end loop;
      Result := Override (Local, Included, First_Defined);
      if File_Depth = 1 then
         Expand_Annex_Sugar (Result);
         Check_Scope_Names (Result);
         if not Scope_Defs.Is_Empty then
            declare
               Ws : Unbounded_String;
               By : Unbounded_String;
            begin
               for R of Result loop
                  if R.Whitespace /= Null_Unbounded_String
                    and then not (Grammar_Of (To_String (R.Name)) /= 0
                                  and then Is_Switch_Target (Grammar_Of (To_String (R.Name))))
                  then
                     if Ws = Null_Unbounded_String then
                        Ws := R.Whitespace;
                        By := R.Name;
                     elsif R.Whitespace /= Ws then
                        Fail ("`" & Spelled (To_String (R.Name)) & "` skips white space with `"
                              & Spelled (To_String (R.Whitespace)) & "`, but `"
                              & Spelled (To_String (By)) & "` does so with `"
                              & Spelled (To_String (Ws)) & "`: a generated parser has one "
                              & "white-space rule.  A grammar included `as` a scope either "
                              & "shares the including grammar's (it has no "
                              & "`whitespace` line) or skips none (`whitespace none`, "
                              & "its blanks written out)");
                     end if;
                  end if;
               end loop;
            end;
         end if;
         Inline_Left_Recursion (Result);
         Apply_Actions (Result);
         Resolve_Captures (Result);
         Resolve_Ups (Result, Up_Static);
         Split_Tight_Joins (Result);
         Expand_Params (Result);
         Fold_Pattern_Instances (Result);
         Apply_Phrase (Result);
         Resolve_Ups (Result, Up_Dynamic);
         Check_Contexts (Result);
         Split_Mixed (Result);
         Split_Wire (Result);
         Finish (Result);
         Find_Nested_Rewrites (Result);
         Check_Switch_Targets (Result);
      end if;
      if Own_Scope /= "" then
         Scope_Stack.Delete_Last;
      end if;
      File_Depth := File_Depth - 1;
      return Result;
   exception
      when E : Parse_Error =>
         File_Depth := 0;
         declare
            M : constant String := Error_Message (E);
         begin
            --  Name the file once, at the innermost one: " 3: 7: …"
            --  becomes "grammars/obconf_ntpd.hbnf: 3: 7: …".
            if M'Length > 0 and then M (M'First) = ' ' then
               Fail (Path & ":" & M);
            end if;
            Fail (M);
         end;
      when others =>
         File_Depth := 0;
         raise;
   end Parse_File;

   function Reachable (Rules : Rule_Vectors.Vector) return Rule_Vectors.Vector
   is
      N    : constant Natural := Natural (Rules.Length);
      Seen : array (1 .. N) of Boolean := [others => False];
      --  A bit rule is not in Rules, but the text rules it names are needed.
      Wire_Seen : array (1 .. Natural (Wire_Store.Length)) of Boolean :=
        [others => False];

      procedure Mark (Name : Unbounded_String);

      procedure Walk (V : Element_Vectors.Vector) is
      begin
         for E of V loop
            case E.Kind is
               when Name =>
                  Mark (E.Name);
               when Group =>
                  Walk (E.Items);
               when Block =>
                  Walk (E.Look);       --  a lookahead (!x, &x) scans these
               when Bit_Field =>
                  if E.F_Ref /= Null_Unbounded_String then
                     Mark (E.F_Ref);
                  end if;
                  Walk (E.F_Alts);
               when others =>
                  null;
            end case;
         end loop;
      end Walk;

      procedure Mark (Name : Unbounded_String) is
      begin
         for K in 1 .. Natural (Wire_Store.Length) loop
            if Wire_Store (K).Name = Name then
               if not Wire_Seen (K) then
                  Wire_Seen (K) := True;
                  Walk (Wire_Store (K).Pattern);
               end if;
               return;
            end if;
         end loop;
         for I in 1 .. N loop
            if Rules (I).Name = Name then
               if not Seen (I) then
                  Seen (I) := True;
                  Walk (Rules (I).Pattern);
                  --  An exception's second operand is in no pattern.
                  if Excepts.Contains (To_String (Rules (I).Name)) then
                     Mark (To_Unbounded_String
                             (Excepts.Element (To_String (Rules (I).Name))));
                  end if;
                  --  The file's `whitespace ws` rule is needed too (the
                  --  parser scans it), even though no pattern names it.
                  if Rules (I).Whitespace /= Null_Unbounded_String then
                     Mark (Rules (I).Whitespace);
                     for H in 1 .. Ws_Hooked loop       --  and the rules it named, taken out of it
                        Mark (Ws_Hooks (H));
                     end loop;
                  end if;
               end if;
               return;
            end if;
         end loop;
      end Mark;

      Result : Rule_Vectors.Vector;
   begin
      if N = 0 then
         return Rules;
      end if;
      Mark (Rules (1).Name);
      if Switch_Seen then
         --  the white space of a grammar the parser switches to is scanned by skip_ws
         for I in 1 .. N loop
            if Grammar_Of (To_String (Rules (I).Name)) /= 0
              and then Rules (I).Whitespace /= Null_Unbounded_String
            then
               Mark (Rules (I).Whitespace);
            end if;
         end loop;
      end if;
      if Switch_Seen then
         --  a token rule of a grammar the parser switches to that replaces one of the including grammar's is called through that
         --  rule's parser, which no pattern says: it is kept for as long as the rule it replaces is
         declare
            Changed : Boolean := True;
         begin
            while Changed loop
               Changed := False;
               for I in 1 .. N loop
                  declare
                     Full : constant String := To_String (Rules (I).Name);
                     K    : constant Natural := Grammar_Of (Full);
                  begin
                     if K /= 0 and then not Seen (I) and then Is_Token_Override (Rules, Full) then
                        declare
                           Pre : constant String := Switch_Prefix (K);
                           J   : constant Natural :=
                             (if Full'Length > Pre'Length + Scope_Sep'Length
                              then Index_Of (Rules, Full (Full'First + Pre'Length + Scope_Sep'Length .. Full'Last))
                              else 0);
                        begin
                           if J /= 0 and then Seen (J) then
                              Mark (Rules (I).Name);
                              Changed := True;
                           end if;
                        end;
                     end if;
                  end;
               end loop;
            end loop;
         end;
      end if;
      for I in 1 .. N loop
         if Seen (I) or else Rules (I).Jet_Code /= Null_Unbounded_String then
            Result.Append (Rules (I));
         end if;
      end loop;
      return Result;
   end Reachable;

   --  A name reserved as a core type (`int`, `str`, `word`, `u8`, …).  A char
   --  rule with such a name is a token (the lexer's `int`/`str`/`word`), not a
   --  building block to inline: a rule referencing one is a phrase rule.
   function Int_Bits (Name : String) return Natural is
      Bits : Natural := 0;
   begin
      if Name'Length < 2 or else Name (Name'First) not in 'u' | 'i'
        or else (for some C of Name (Name'First + 1 .. Name'Last) => C not in '0' .. '9')
      then
         return 0;
      end if;
      for C of Name (Name'First + 1 .. Name'Last) loop
         Bits := Natural'Min (1000, Bits * 10 + Character'Pos (C) - Character'Pos ('0'));
      end loop;
      if Bits not in 1 .. 64 then
         raise Parse_Error with "`" & Name & "`: a fixed-width number has 1 to 64 bits";
      end if;
      return Bits;
   end Int_Bits;

   function Is_Core_Name (N : String) return Boolean is
   begin
      if N = "str" or else N = "atom" or else N = "word"
        or else N = "int" or else N = "bool" or else N = "flag"
        or else N = "dec" or else N = "float"
      then
         return True;
      end if;
      return N'Length >= 2
        and then (N (N'First) = 'u' or else N (N'First) = 'i')
        and then (for all K in N'First + 1 .. N'Last => N (K) in '0' .. '9');
   end Is_Core_Name;

   --  True when S holds exactly one UTF-8 code point (a lone ASCII byte or
   --  one 2-4-byte sequence), so a literal can repeat as a run of that one
   --  character rather than a list of it.
   function Single_Code_Point (S : String) return Boolean is
      Len : Natural;
   begin
      if S'Length = 0 then
         return False;
      end if;
      declare
         B : constant Natural := Character'Pos (S (S'First));
      begin
         if B < 16#80# then
            Len := 1;
         elsif B < 16#E0# then
            Len := 2;
         elsif B < 16#F0# then
            Len := 3;
         else
            Len := 4;
         end if;
      end;
      return S'Length = Len;
   end Single_Code_Point;

   --  True when the named rule is a character class: every branch matches
   --  exactly one code point (a Char_Range, a one-code-point literal, or a
   --  reference to another class), with no repetition.  A repeated reference
   --  to a class is a run of one code point (a scanner); over anything
   --  longer it stays a list.
   function Is_Char_Class (Rules : Rule_Vectors.Vector; Nm : String)
      return Boolean is
      function Rec (N : String; Depth : Natural) return Boolean is
         J : Natural := 0;
      begin
         for I in 1 .. Natural (Rules.Length) loop
            if To_String (Rules (I).Name) = N then
               J := I;
               exit;
            end if;
         end loop;
         if J = 0 or else Depth = 0 then
            return False;
         end if;
         declare
            R : constant Rule := Rules (J);
         begin
            if R.Jet_Code /= Null_Unbounded_String
              or else Natural (R.Pattern.Length) = 0
            then
               return False;
            end if;
            declare
               In_Branch : Natural := 0;
            begin
               for E of R.Pattern loop
                  if E.Kind = Alt then
                     In_Branch := 0;
                  else
                     if E.Min /= 1 or else E.Max /= 1 then
                        return False;   --  a class has no repetition
                     end if;
                     In_Branch := In_Branch + 1;
                     if In_Branch > 1 then
                        return False;   --  more than one code point a branch
                     end if;
                     case E.Kind is
                        when Char_Range =>
                           null;
                        when Literal =>
                           --  A case-insensitive letter is still one code point
                           --  an iteration: `A` or `a`.
                           if not Single_Code_Point (To_String (E.Lit)) then
                              return False;
                           end if;
                        when Name =>
                           if not Rec (To_String (E.Name), Depth - 1) then
                              return False;
                           end if;
                        when others =>
                           return False;
                     end case;
                  end if;
               end loop;
               --  The trailing run is a branch too; it must be one code point
               --  (In_Branch is 0 only for an empty pattern, guarded above).
               return In_Branch = 1;
            end;
         end;
      end Rec;
   begin
      return Rec (Nm, 20);
   end Is_Char_Class;

   --  Is Name an operand of an exception rule (`X = A - B`: A or B)?
   function Is_Except_Operand (Name : String) return Boolean is
   begin
      for C in Excepts.Iterate loop
         if Except_Maps.Element (C) = Name
           or else Except_Bases.Element (Except_Maps.Key (C)) = Name
         then
            return True;
         end if;
      end loop;
      return False;
   end Is_Except_Operand;


   --  A rule of characters is scanned: of its alternatives the scanner takes the longest that matches, and
   --  a repetition takes every time that matches.  Parsed (ordered choice) the first alternative that
   --  matches is taken.  The two are the same language where at most one alternative can begin at a
   --  position, which is what Choices_Ok proves, by the bytes each alternative can begin with: every
   --  choice in the rule, in the groups of it and in the rules it names, is between alternatives that
   --  cannot match nothing and whose first bytes (of the UTF-8) are not shared, or between single code
   --  points (which all take one).  A lookahead is a test and not a choice: what it holds is not looked at.
   type Byte_Set is array (0 .. 255) of Boolean;
   type First_Info is record
      Bytes    : Byte_Set := [others => False];
      Nullable : Boolean := False;
   end record;

   function Lead_Byte (Cp : Natural) return Natural is
     (if Cp < 16#80# then Cp
      elsif Cp < 16#800# then 16#C0# + Cp / 64
      elsif Cp < 16#10000# then 16#E0# + Cp / 4096
      else Natural'Min (16#F4#, 16#F0# + Cp / 262144));

   function Choices_Ok
     (Rules : Rule_Vectors.Vector; Els : Element_Vectors.Vector; Depth : Natural;
      Parting : Boolean := False) return Boolean
   is
      --  Parting: two alternatives that share a first byte are accepted when their leading literals part (`"/*"`, `"//"`).
      --  Asked for the whitespace rule and what it reaches only: an empty match of a scanned rule is harmless there, and it is
      --  not for another token that can match nothing and starts with a lookahead (tests/scanlook/dirs.hbnf).
      --  What a sequence of alternatives (Els, split at the Alt elements) can begin with.
      function First_Of_Pat (V : Element_Vectors.Vector; D : Natural) return First_Info;

      function First_Of_El (E : Element_Access; D : Natural) return First_Info is
         R : First_Info;
      begin
         case E.Kind is
            when Char_Range =>
               for B in Lead_Byte (E.Lo) .. Lead_Byte (E.Hi) loop
                  R.Bytes (B) := True;
               end loop;
            when Literal =>
               declare
                  S : constant String := To_String (E.Lit);
               begin
                  if S'Length = 0 then
                     R.Nullable := True;
                  else
                     R.Bytes (Character'Pos (S (S'First))) := True;
                     if E.No_Case then
                        R.Bytes (Character'Pos (Ada.Characters.Handling.To_Lower (S (S'First)))) := True;
                        R.Bytes (Character'Pos (Ada.Characters.Handling.To_Upper (S (S'First)))) := True;
                     end if;
                  end if;
               end;
            when Name =>
               declare
                  J : constant Natural := Index_Of (Rules, To_String (E.Name));
               begin
                  if J = 0 or else D = 0 then
                     R.Bytes := [others => True];
                     R.Nullable := True;
                  else
                     R := First_Of_Pat (Rules (J).Pattern, D - 1);
                  end if;
               end;
            when Group =>
               R := First_Of_Pat (E.Items, D);
            when Block =>
               R.Nullable := True;          --  a test: nothing is taken
            when others =>
               R.Bytes := [others => True];
               R.Nullable := True;
         end case;
         if E.Kind /= Block and then E.Min = 0 then
            R.Nullable := True;
         end if;
         return R;
      end First_Of_El;

      function First_Of_Pat (V : Element_Vectors.Vector; D : Natural) return First_Info is
         R   : First_Info;
         Cur : First_Info;
         Open : Boolean := True;       --  nothing non-empty has come yet in this alternative
      begin
         Cur.Nullable := False;
         for E of V loop
            if E.Kind = Alt then
               for B in Byte_Set'Range loop
                  R.Bytes (B) := R.Bytes (B) or else Cur.Bytes (B);
               end loop;
               R.Nullable := R.Nullable or else Open;
               Cur := (others => <>);
               Open := True;
            elsif Open then
               declare
                  F : constant First_Info := First_Of_El (E, D);
               begin
                  for B in Byte_Set'Range loop
                     Cur.Bytes (B) := Cur.Bytes (B) or else F.Bytes (B);
                  end loop;
                  Open := F.Nullable;
               end;
            end if;
         end loop;
         for B in Byte_Set'Range loop
            R.Bytes (B) := R.Bytes (B) or else Cur.Bytes (B);
         end loop;
         R.Nullable := R.Nullable or else Open;
         return R;
      end First_Of_Pat;

      --  One alternative as a pattern of its own.
      function Alt_Slice (V : Element_Vectors.Vector; From : Natural; To : Natural)
        return Element_Vectors.Vector
      is
         R : Element_Vectors.Vector;
      begin
         for K in From .. To loop
            R.Append (V (K));
         end loop;
         return R;
      end Alt_Slice;

      function One_Point (V : Element_Vectors.Vector; D : Natural) return Boolean;

      --  A rule that is only alternatives of one code point each (a class: `ALPHA`, `name-start`).
      function Class_Rule (N : String; D : Natural) return Boolean is
         J     : constant Natural := Index_Of (Rules, N);
         Start : Natural := 1;
      begin
         if J = 0 or else D = 0 or else Rules (J).Pattern.Is_Empty then
            return False;
         end if;
         declare
            P : constant Element_Vectors.Vector := Rules (J).Pattern;
         begin
            for K in 1 .. Natural (P.Length) + 1 loop
               if K > Natural (P.Length) or else P (K).Kind = Alt then
                  if K = Start or else not One_Point (Alt_Slice (P, Start, K - 1), D) then
                     return False;
                  end if;
                  Start := K + 1;
               end if;
            end loop;
         end;
         return True;
      end Class_Rule;

      function One_Point (V : Element_Vectors.Vector; D : Natural) return Boolean is
        (Natural (V.Length) = 1 and then V (1).Min = 1 and then V (1).Max = 1
         and then (V (1).Kind = Char_Range
                   or else (V (1).Kind = Literal and then Single_Code_Point (To_String (V (1).Lit))
                            and then not V (1).No_Case)
                   or else (V (1).Kind = Name and then Class_Rule (To_String (V (1).Name), D - 1))));

      --  The text an alternative must begin with: its leading literals (a rule it begins with, as that rule's own beginning).
      --  Two alternatives whose texts differ at a byte that both have (`"/*"` and `"//"`: neither is a prefix of the other)
      --  cannot both match at one place, though they share their first byte.
      function Lead_Text (V : Element_Vectors.Vector; D : Natural) return String is
         R : Unbounded_String;
      begin
         if D = 0 then
            return "";
         end if;
         for E of V loop
            if E.Kind = Alt or else E.Min /= 1 or else E.Max /= 1 then
               exit;
            elsif E.Kind = Literal and then not E.No_Case then
               Append (R, E.Lit);
            elsif E.Kind = Name and then E.Args = Null_Unbounded_String then
               declare
                  J : constant Natural := Index_Of (Rules, To_String (E.Name));
               begin
                  if J /= 0 and then (for all X of Rules (J).Pattern => X.Kind /= Alt) then
                     Append (R, Lead_Text (Rules (J).Pattern, D - 1));
                  end if;
               end;
               exit;
            else
               exit;
            end if;
         end loop;
         return To_String (R);
      end Lead_Text;

      function Apart (X, Y : Element_Vectors.Vector) return Boolean is
         A : constant String := Lead_Text (X, 6);
         B : constant String := Lead_Text (Y, 6);
      begin
         for I in 1 .. Natural'Min (A'Length, B'Length) loop
            if A (A'First + I - 1) /= B (B'First + I - 1) then
               return True;
            end if;
         end loop;
         return False;
      end Apart;

      Seen : Path_Sets.Set;

      function Walk (V : Element_Vectors.Vector; D : Natural) return Boolean is
         Alts  : Natural := 1;
         Start : Natural := 1;
         type Slice_Range is record
            From, To : Natural;
         end record;
         package Slice_Vectors is new Ada.Containers.Vectors (Positive, Slice_Range);
         Slices : Slice_Vectors.Vector;
      begin
         if D = 0 then
            return False;
         end if;
         for K in 1 .. Natural (V.Length) + 1 loop
            if K > Natural (V.Length) or else V (K).Kind = Alt then
               Slices.Append (Slice_Range'(From => Start, To => K - 1));
               Start := K + 1;
            end if;
         end loop;
         Alts := Natural (Slices.Length);
         if Alts > 1
           and then not (for all S of Slices => One_Point (Alt_Slice (V, S.From, S.To), 20))
         then
            for A in 1 .. Alts loop
               declare
                  FA : constant First_Info :=
                    First_Of_Pat (Alt_Slice (V, Slices (A).From, Slices (A).To), 20);
               begin
                  if FA.Nullable then
                     return False;
                  end if;
                  for B in A + 1 .. Alts loop
                     declare
                        FB : constant First_Info :=
                          First_Of_Pat (Alt_Slice (V, Slices (B).From, Slices (B).To), 20);
                     begin
                        if (for some X in Byte_Set'Range => FA.Bytes (X) and then FB.Bytes (X))
                          and then not (Parting and then Apart (Alt_Slice (V, Slices (A).From, Slices (A).To),
                                              Alt_Slice (V, Slices (B).From, Slices (B).To)))
                        then
                           return False;
                        end if;
                     end;
                  end loop;
               end;
            end loop;
         end if;
         for E of V loop
            if E.Kind = Group then
               if not Walk (E.Items, D - 1) then
                  return False;
               end if;
            elsif E.Kind = Name then
               declare
                  N : constant String := To_String (E.Name);
                  J : constant Natural := Index_Of (Rules, N);
               begin
                  if J /= 0 and then not Seen.Contains (N) then
                     Seen.Insert (N);
                     if not Walk (Rules (J).Pattern, D - 1) then
                        return False;
                     end if;
                  end if;
               end;
            end if;
         end loop;
         return True;
      end Walk;
   begin
      return Walk (Els, Depth);
   end Choices_Ok;

   --  Is_Char_Rule_Plain and Is_Wide_Rule are one question asked two ways: 0 when Nm is not a
   --  rule of characters, 1 when it is, 2 when it is one only because Scan_Look lets a rule of
   --  characters hold a lookahead anywhere and repeat a group (see Wide_Admitted).
   function Plain_Kind (Rules : Rule_Vectors.Vector; Nm : String) return Natural is
      Key : constant String := Nm & "#" & Natural'Image (Natural (Rules.Length));
      --  Rec of a name at a depth, kept for the call: a rule reached by many
      --  paths (a grammar whose rules refer to the ones below by several
      --  names) is looked at once, not once per path.
      Memo_Yes, Memo_No : Name_Sets.Set;
      Adm_Yes, Adm_No   : Name_Sets.Set;     --  Wide_Admitted, kept the same way
      Wide_Memo_Yes, Wide_Memo_No : Name_Sets.Set;
      Reach      : Path_Sets.Set;     --  Ws_Reach, worked out when a lookahead is first met
      Have_Reach : Boolean := False;

      function Rec_Raw (N : String; Depth : Natural) return Boolean;

      function Rec (N : String; Depth : Natural) return Boolean is
         K : constant String := N & "#" & Natural'Image (Depth);
      begin
         if Phrase_Bases.Contains (N) then
            return False;                   --  declared `phrase`: it skips white space, so no token
         elsif Memo_Yes.Contains (K) then
            return True;
         elsif Memo_No.Contains (K) then
            return False;
         end if;
         declare
            Result : constant Boolean := Rec_Raw (N, Depth);
         begin
            if Result then
               Memo_Yes.Include (K);
            else
               Memo_No.Include (K);
            end if;
            return Result;
         end;
      end Rec;

      function Wide_Admitted (N : String; Depth : Natural) return Boolean;

      --  What the C scanner can read when a rule of characters may hold a lookahead anywhere
      --  and repeat a group (Scan_Look): literals, ranges, alternatives, groups, rules that
      --  are such text, `bol` and `eol`, and `!x` and `&x` over such text.  A letter-led
      --  literal is a keyword where the grammar has them, so it is not text.
      function Wide_Els
        (Els : Element_Vectors.Vector; Owner : String; Depth : Natural) return Boolean;

      function Wide_Rec (N : String; Depth : Natural) return Boolean is
         K : constant String := N & "#" & Natural'Image (Depth);
         J : constant Natural := Index_Of (Rules, N);
      begin
         if Wide_Memo_Yes.Contains (K) then
            return True;
         elsif Wide_Memo_No.Contains (K) or else J = 0 or else Depth = 0 or else Phrase_Bases.Contains (N) then
            return False;
         end if;
         declare
            R : constant Rule := Rules (J);
            Result : constant Boolean :=
              R.Jet_Code = Null_Unbounded_String
              and then Natural (R.Pattern.Length) > 0
              and then not Is_Core_Name (N)
              and then not Excepts.Contains (N)
              and then Length (Frame_Of (N).Slots) = 0     --  (no numbers passed down to it: an up reference, `%col`)
              and then Wide_Els (R.Pattern, N, Depth);
         begin
            if Result then
               Wide_Memo_Yes.Include (K);
            else
               Wide_Memo_No.Include (K);
            end if;
            return Result;
         end;
      end Wide_Rec;

      function Wide_Els
        (Els : Element_Vectors.Vector; Owner : String; Depth : Natural) return Boolean is
      begin
         for E of Els loop
            case E.Kind is
               when Char_Range | Alt | Negation | Bit_Field =>
                  null;
               when Literal =>
                  declare
                     S : constant String := To_String (E.Lit);
                  begin
                     if Keywords_Apply
                       and then S'Length > 0
                       and then (S (S'First) in 'a' .. 'z'
                                 or else S (S'First) in 'A' .. 'Z'
                                 or else (S (S'First) = '_' and then S'Length > 1))
                     then
                        return False;
                     end if;
                  end;
               when Name =>
                  if E.Args /= Null_Unbounded_String
                    or else not (Rec (To_String (E.Name), Depth - 1)
                                 or else Wide_Admitted (To_String (E.Name), Depth - 1)
                                 or else Wide_Rec (To_String (E.Name), Depth - 1))
                  then
                     return False;
                  end if;
               when Group =>
                  if not Wide_Els (E.Items, Owner, Depth) then
                     return False;
                  end if;
               when Block =>
                  if E.Op in B_Bol | B_Eol | B_Col_Test then
                     null;
                  elsif E.Op not in B_Not | B_And or else E.Look.Is_Empty
                    or else not Wide_Els (E.Look, Owner, Depth)
                  then
                     return False;
                  end if;
            end case;
         end loop;
         return True;
      end Wide_Els;

      --  The rules hbnf warns about, in C, are read as text: a rule with a lookahead in it
      --  (`!x` or `&x`, anywhere, in a group too) that repeats something, all text, and no code,
      --  no white space skipped in it.  Only these: a rule with a lookahead and no repetition
      --  stays a phrase rule, as it was.
      function Wide_Admitted (N : String; Depth : Natural) return Boolean is
         K : constant String := N & "#" & Natural'Image (Depth);
         J : constant Natural := Index_Of (Rules, N);

         function Has_Look (Els : Element_Vectors.Vector) return Boolean is
         begin
            for E of Els loop
               if (E.Kind = Block and then E.Op in B_Not | B_And and then not E.Look.Is_Empty)
                 or else (E.Kind = Group and then Has_Look (E.Items))
               then
                  return True;
               end if;
            end loop;
            return False;
         end Has_Look;

         --  A test of the place (`!x`, `&x`, `bol`, `eol`, a column test) in the elements, in a group of them, or in a
         --  rule they name (a rule scanned for white space is read with what it reaches).
         function Look_Below (Els : Element_Vectors.Vector; D : Natural) return Boolean is
         begin
            if D = 0 then
               return False;
            end if;
            for E of Els loop
               if E.Kind = Block
                 and then (E.Op in B_Bol | B_Eol | B_Col_Test
                           or else (E.Op in B_Not | B_And and then not E.Look.Is_Empty))
               then
                  return True;
               elsif E.Kind = Group and then Look_Below (E.Items, D) then
                  return True;
               elsif E.Kind = Name then
                  declare
                     Q : constant Natural := Index_Of (Rules, To_String (E.Name));
                  begin
                     if Q /= 0 and then Look_Below (Rules (Q).Pattern, D - 1) then
                        return True;
                     end if;
                  end;
               end if;
            end loop;
            return False;
         end Look_Below;

         function Repeats (Els : Element_Vectors.Vector) return Boolean is
         begin
            for E of Els loop
               if E.Kind in Name | Literal | Char_Range | Group
                 and then (E.Min /= 1 or else E.Max /= 1)
               then
                  return True;
               end if;
               if E.Kind = Group and then Repeats (E.Items) then
                  return True;
               end if;
            end loop;
            return False;
         end Repeats;
         --  The whitespace rule and the rules it reaches are scanned, never parsed, so they skip no white space whatever
         --  their file says: they are read as text here too.
         function Scanned_Ws return Boolean is
         begin
            if not Have_Reach then
               Reach := Ws_Reach (Rules);
               Have_Reach := True;
            end if;
            return Reach.Contains (N);
         end Scanned_Ws;
      begin
         if not Scan_Look or else J = 0 or else Depth = 0 or else Phrase_Bases.Contains (N) then
            return False;
         elsif Adm_Yes.Contains (K) then
            return True;
         elsif Adm_No.Contains (K) then
            return False;
         end if;
         declare
            R : constant Rule := Rules (J);
            Result : constant Boolean :=
              R.Jet_Code = Null_Unbounded_String
              and then (R.Whitespace = Null_Unbounded_String or else Scanned_Ws)
              and then not Is_Core_Name (N)
              and then not Excepts.Contains (N)
              and then Length (Frame_Of (N).Slots) = 0
              and then ((Has_Look (R.Pattern) and then Repeats (R.Pattern))
                        or else (Scanned_Ws and then Look_Below (R.Pattern, 8)))
              and then Wide_Els (R.Pattern, N, Depth)
              and then Choices_Ok (Rules, R.Pattern, 20, Parting => Scanned_Ws);
         begin
            if Result then
               Adm_Yes.Include (K);
            else
               Adm_No.Include (K);
            end if;
            return Result;
         end;
      end Wide_Admitted;

      --  The elements of a rule's pattern (or of what a lookahead looks at),
      --  Owner being the rule they are in.  The core scanners `int`/`str`/`word`
      --  may repeat a multi-code-point building block (`str`'s `*str_char`); a
      --  repetition over a longer sequence in any other rule stays a list.
      function Els_Plain
        (Els : Element_Vectors.Vector; Owner : String; Depth : Natural;
         Core_Scanner, Need_Anchor : Boolean) return Boolean
      is
         Has_Anchor : Boolean := False;
      begin
         for E of Els loop
            case E.Kind is
               when Char_Range =>
                  Has_Anchor := True;
               when Alt =>
                  null;
               when Literal =>
                  --  A letter/underscore-led literal is a word (a keyword
                  --  or a word matched by text), not a run of code
                  --  points; a rule with one is a phrase rule
                  --  (`rtable = "rtable" int`).  A punctuation or
                  --  digit-led literal (`"-"`, `"0x"`) stays char-level.
                  declare
                     S : constant String := To_String (E.Lit);
                  begin
                     if Keywords_Apply
                       and then S'Length > 0
                       and then (S (S'First) in 'a' .. 'z'
                                 or else S (S'First) in 'A' .. 'Z'
                                 or else (S (S'First) = '_'
                                          and then S'Length > 1))
                     then
                        return False;
                     end if;
                     --  A repeated multi-code-point literal is a list
                     --  (`1*"0x"`); a one-code-point one a run.
                     if not Core_Scanner
                       and then (E.Min /= 1 or else E.Max /= 1)
                       and then not Single_Code_Point (S)
                     then
                        return False;
                     end if;
                  end;
               when Name =>
                  if Is_Core_Name (To_String (E.Name)) then
                     return False;
                  end if;
                  --  An exception (`X = A - B`) is a token scanned by a
                  --  function of its own; a rule that refers to it is a
                  --  phrase rule that calls it, not one whose scanner
                  --  would inline A and lose the exception.
                  if Excepts.Contains (To_String (E.Name)) then
                     return False;
                  end if;
                  if not Rec (To_String (E.Name), Depth - 1) then
                     return False;
                  end if;
                  Has_Anchor := True;
                  if not Core_Scanner
                    and then (E.Min /= 1 or else E.Max /= 1)
                    and then not Is_Char_Class
                      (Rules, To_String (E.Name))
                  then
                     return False;
                  end if;
               when Group =>
                  return False;
               when Block =>
                  --  A character rule is code points; a `%action{ }` in
                  --  one is not char-level.  A lookahead is, in the
                  --  whitespace rule and the rules it reaches: they are
                  --  scanned and not parsed, and the scanner looks at what
                  --  the lookahead names without moving.
                  if E.Op in B_Bol | B_Eol | B_Col_Test then
                     null;     --  a test of the position, scanned anywhere in a rule of characters
                  else
                     if E.Op not in B_Not | B_And or else E.Look.Is_Empty then
                        return False;
                     end if;
                     if not Have_Reach then
                        Reach := Ws_Reach (Rules);
                        Have_Reach := True;
                     end if;
                     if not Reach.Contains (Owner)
                       or else not Els_Plain (E.Look, Owner, Depth, False, False)
                     then
                        return False;
                     end if;
                  end if;
               when Bit_Field =>
                  null;     --  a rule with bit fields never reaches here (Split_Wire)
               when Negation =>
                  null;   --  resolved into a rule of ranges before this runs
            end case;
         end loop;
         return Has_Anchor or else not Need_Anchor;
      end Els_Plain;

      function Rec_Raw (N : String; Depth : Natural) return Boolean is
         J : constant Natural := Index_Of (Rules, N);
      begin
         if J = 0 or else Depth = 0 then
            return False;
         end if;
         declare
            R : constant Rule := Rules (J);
         begin
            if R.Jet_Code /= Null_Unbounded_String
              or else Natural (R.Pattern.Length) = 0
            then
               return False;
            end if;
            return Els_Plain (R.Pattern, N, Depth, Is_Core_Name (N), True);
         end;
      end Rec_Raw;
   begin
      if Phrase_Bases.Contains (Nm) then
         return 0;                 --  declared `phrase`: it skips white space, so it is no token
      elsif Plain_Yes.Contains (Key) then
         return (if Wide_Yes.Contains (Key) then 2 else 1);
      elsif Plain_No.Contains (Key) then
         return 0;
      end if;
      declare
         Old    : constant Boolean := Rec (Nm, 20);
         Result : constant Boolean := Old or else Wide_Admitted (Nm, 20);
      begin
         if Result then
            Plain_Yes.Include (Key);
            if not Old then
               Wide_Yes.Include (Key);
            end if;
         else
            Plain_No.Include (Key);
         end if;
         return (if not Result then 0 elsif Old then 1 else 2);
      end;
   end Plain_Kind;

   function Is_Char_Rule_Plain (Rules : Rule_Vectors.Vector; Nm : String)
      return Boolean is (Plain_Kind (Rules, Nm) /= 0);

   function Is_Wide_Rule (Rules : Rule_Vectors.Vector; Nm : String)
      return Boolean is (Plain_Kind (Rules, Nm) = 2);

   function Except_Of (Rule_Name : String) return String is
      C : constant Except_Maps.Cursor := Excepts.Find (Rule_Name);
   begin
      return (if Except_Maps.Has_Element (C) then Except_Maps.Element (C) else "");
   end Except_Of;

   procedure Set_Tail_Loop (On : Boolean) is
   begin
      Tail_Loop := On;
   end Set_Tail_Loop;

   procedure Set_Scan_Look (On : Boolean) is
   begin
      Scan_Look := On;
   end Set_Scan_Look;

   --  Annex A surface notation (R594): a name that no rule defines and that ends in `-seq`, `-list` or `-opt`, where what is left is a
   --  rule (or is such a name itself), is read as the ISO standards read it, where it stands: `X-seq` is `1*X`, `X-list` is
   --  `X *( "," X )` and `X-opt` is `[ X ]`.  A rule of that name always wins.
   procedure Expand_Annex_Sugar (Rules : in out Rule_Vectors.Vector) is

      function Defined (N : String) return Boolean is
        (Index_Of (Rules, N) /= 0 or else Is_Core_Name (N));

      function Ends (N, Suffix : String) return Boolean is
        (N'Length > Suffix'Length and then N (N'Last - Suffix'Length + 1 .. N'Last) = Suffix);

      function Base (N, Suffix : String) return String is (N (N'First .. N'Last - Suffix'Length));

      function Name_El (N : String) return Element_Access is
        (new Element'(Kind => Name, Min => 1, Max => 1, Name => To_Unbounded_String (N), Fold => False,
                      Args => Null_Unbounded_String));

      function Is_Sugar (N : String) return Boolean;

      --  what a name stands for: the rule itself, or the sugar it spells (new elements each time: they may be used twice)
      function Atom (N : String) return Element_Vectors.Vector;

      function Group_Of (V : Element_Vectors.Vector; Min : Natural; Max : Integer) return Element_Access is
        (new Element'(Kind => Group, Min => Min, Max => Max, Items => V));

      function Expansion (N : String) return Element_Vectors.Vector is
         R : Element_Vectors.Vector;
      begin
         if Ends (N, "-opt") then
            R.Append (Group_Of (Atom (Base (N, "-opt")), 0, 1));
         elsif Ends (N, "-seq") then
            declare
               In_V : constant Element_Vectors.Vector := Atom (Base (N, "-seq"));
            begin
               if Natural (In_V.Length) = 1 and then In_V.First_Element.Kind = Name
                 and then In_V.First_Element.Min = 1 and then In_V.First_Element.Max = 1
               then
                  declare
                     E : constant Element_Access := In_V.First_Element;
                  begin
                     E.Max := -1;
                     R.Append (E);
                  end;
               else
                  R.Append (Group_Of (In_V, 1, -1));
               end if;
            end;
         else
            --  `-list`: X *( "," X )
            declare
               Tail : Element_Vectors.Vector;
            begin
               Tail.Append (new Element'(Kind => Literal, Min => 1, Max => 1, Lit => To_Unbounded_String (","),
                                         No_Case => False, Has_Value => False, Value => 0));
               for E of Atom (Base (N, "-list")) loop
                  Tail.Append (E);
               end loop;
               for E of Atom (Base (N, "-list")) loop
                  R.Append (E);
               end loop;
               R.Append (Group_Of (Tail, 0, -1));
            end;
         end if;
         return R;
      end Expansion;

      function Is_Sugar (N : String) return Boolean is
        (not Defined (N)
         and then ((Ends (N, "-opt") and then (Defined (Base (N, "-opt")) or else Is_Sugar (Base (N, "-opt"))))
                   or else (Ends (N, "-seq") and then (Defined (Base (N, "-seq")) or else Is_Sugar (Base (N, "-seq"))))
                   or else (Ends (N, "-list") and then (Defined (Base (N, "-list")) or else Is_Sugar (Base (N, "-list"))))));

      function Atom (N : String) return Element_Vectors.Vector is
         R : Element_Vectors.Vector;
      begin
         if Defined (N) then
            R.Append (Name_El (N));
            return R;
         end if;
         return Expansion (N);
      end Atom;

      procedure Walk (V : in out Element_Vectors.Vector) is
         New_V : Element_Vectors.Vector;
         Done  : Boolean := False;
      begin
         for E of V loop
            if E.Kind = Name and then E.Args = Null_Unbounded_String and then Is_Sugar (To_String (E.Name)) then
               declare
                  Ex : constant Element_Vectors.Vector := Expansion (To_String (E.Name));
               begin
                  Done := True;
                  if E.Min /= 1 or else E.Max /= 1 then
                     New_V.Append (Group_Of (Ex, E.Min, E.Max));
                  else
                     for X of Ex loop
                        New_V.Append (X);
                     end loop;
                  end if;
               end;
            else
               if E.Kind = Group then
                  declare
                     Items : Element_Vectors.Vector := E.Items;
                  begin
                     Walk (Items);
                     E.Items := Items;
                  end;
               elsif E.Kind = Block and then not E.Look.Is_Empty then
                  declare
                     Look : Element_Vectors.Vector := E.Look;
                  begin
                     Walk (Look);
                     E.Look := Look;
                  end;
               end if;
               New_V.Append (E);
            end if;
         end loop;
         if Done then
            V := New_V;
         end if;
      end Walk;
   begin
      for J in 1 .. Natural (Rules.Length) loop
         if (for some C of To_String (Rules (J).Name) => C = '(') then
            null;                     --  a hyperrule's body is read when it is used
         else
            declare
               Pat : Element_Vectors.Vector := Rules (J).Pattern;
            begin
               Walk (Pat);
               Rules (J).Pattern := Pat;
            end;
         end if;
      end loop;
   end Expand_Annex_Sugar;

   --  Left recursion through another rule (`expr = term "+" word | word`, `term = expr "-" word`): the rules on the left path are
   --  written into the rule where it starts, until the recursion is direct, and Rewrite_Left_Recursion makes the loop of it.  The
   --  language is the same; the rule's tree has no node for a rule written into it (its parts are the rule's own), and hbnf says so.
   procedure Inline_Left_Recursion (Rules : in out Rule_Vectors.Vector) is
      Orig : constant Rule_Vectors.Vector := Rules;     --  the bodies as written: each rule is made direct from these

      type Slice is record
         First, Last : Natural;
      end record;
      package Slice_Vectors is new Ada.Containers.Vectors (Positive, Slice);

      function Plain (R : Rule) return Boolean is
        (R.Jet_Code = Null_Unbounded_String and then R.Action_Code = Null_Unbounded_String
         and then R.Left_Bases = 0
         and then (for all C of To_String (R.Name) => C /= '(') and then not R.Pattern.Is_Empty);

      function Alternatives (V : Element_Vectors.Vector) return Slice_Vectors.Vector is
         R     : Slice_Vectors.Vector;
         First : Natural := 1;
      begin
         for K in 1 .. Natural (V.Length) + 1 loop
            if K > Natural (V.Length) or else V (K).Kind = Alt then
               R.Append (Slice'(First, K - 1));
               First := K + 1;
            end if;
         end loop;
         return R;
      end Alternatives;

      --  the rule an alternative begins with, "" if it begins with anything else
      function Leftmost (V : Element_Vectors.Vector; S : Slice) return String is
        (if S.First <= S.Last and then V (S.First).Kind = Name and then V (S.First).Min = 1
            and then V (S.First).Max = 1 and then V (S.First).Args = Null_Unbounded_String
         then To_String (V (S.First).Name) else "");

      --  does the left path of rule N come back to Target?
      function Reaches (N, Target : String; Seen : in out Key_Sets.Set) return Boolean is
         J : constant Natural := Index_Of (Orig, N);
      begin
         if J = 0 or else Seen.Contains (N) or else not Plain (Orig (J)) then
            return False;
         end if;
         Seen.Include (N);
         for S of Alternatives (Orig (J).Pattern) loop
            declare
               L : constant String := Leftmost (Orig (J).Pattern, S);
            begin
               if L = Target or else (L /= "" and then Reaches (L, Target, Seen)) then
                  return True;
               end if;
            end;
         end loop;
         return False;
      end Reaches;

      function Has_Guard (V : Element_Vectors.Vector) return Boolean is
        (for some E of V => E.Kind = Alt and then E.Guard /= 0);
   begin
      for J in 1 .. Natural (Rules.Length) loop
         declare
            A       : constant String := To_String (Rules (J).Name);
            Changed : Boolean := False;
         begin
            if Plain (Orig (J)) then
               for Round in 1 .. 8 loop
                  declare
                     Pat   : constant Element_Vectors.Vector := Rules (J).Pattern;
                     New_P : Element_Vectors.Vector;
                     Hit   : Boolean := False;
                     First : Boolean := True;
                  begin
                     exit when Has_Guard (Pat) or else Natural (Pat.Length) > 4000;
                     for S of Alternatives (Pat) loop
                        declare
                           L    : constant String := Leftmost (Pat, S);
                           Seen : Key_Sets.Set;
                           K    : constant Natural := (if L = "" or else L = A then 0 else Index_Of (Orig, L));
                        begin
                           if K /= 0 and then Plain (Orig (K)) and then not Has_Guard (Orig (K).Pattern)
                             and then Reaches (L, A, Seen)
                           then
                              --  each alternative of the rule, then the rest of this one
                              Hit := True;
                              Warn_Once ("leftrec:" & A & ":" & L, "",
                                         "`" & A & "` is left recursive through `" & L & "`: `" & L & "` is written into `" & A
                                         & "` where it begins, so that the recursion is direct and a loop; the tree of `" & A
                                         & "` has no node for `" & L & "` (its parts are `" & A & "`'s own)");
                              for T of Alternatives (Orig (K).Pattern) loop
                                 if not First then
                                    New_P.Append (new Element'(Kind => Alt, Min => 1, Max => 1, Guard => 0, Union => False));
                                 end if;
                                 First := False;
                                 for X in T.First .. T.Last loop
                                    New_P.Append (Orig (K).Pattern (X));
                                 end loop;
                                 for X in S.First + 1 .. S.Last loop
                                    New_P.Append (Pat (X));
                                 end loop;
                              end loop;
                           else
                              if not First then
                                 New_P.Append (new Element'(Kind => Alt, Min => 1, Max => 1, Guard => 0, Union => False));
                              end if;
                              First := False;
                              for X in S.First .. S.Last loop
                                 New_P.Append (Pat (X));
                              end loop;
                           end if;
                        end;
                     end loop;
                     exit when not Hit;
                     Rules (J).Pattern := New_P;
                     Changed := True;
                  end;
               end loop;
               if Changed then
                  declare
                     Pat   : Element_Vectors.Vector := Rules (J).Pattern;
                     Bases : Natural;
                  begin
                     Rewrite_Left_Recursion (Rules (J).Name, 1, Pat, Bases);
                     Rules (J).Pattern := Pat;
                     Rules (J).Left_Bases := Bases;
                  end;
               end if;
            end if;
         end;
      end loop;
   end Inline_Left_Recursion;

   --  `IDENT + "(" args ")"`: `a + b` joins a literal or a rule name to the one before it with nothing skipped between them.
   --  A join of words is one literal (Parse_Join) and, with a parameter in it, is settled when the hyperrule is used.  A join with
   --  a rule name in an ordinary rule is a rule of its own that skips no white space, `call-glue = IDENT "("`, and the rule
   --  names it where the join stood.
   procedure Split_Tight_Joins (Rules : in out Rule_Vectors.Vector) is
      Count : constant Natural := Natural (Rules.Length);

      --  A `+` outside quotes and parentheses, and no `(` outside quotes: a join of literals and names, not a call.
      function Is_Glue (T : String) return Boolean is
         In_Q : Boolean := False;
         Plus : Boolean := False;
      begin
         for C of T loop
            if C = '"' then
               In_Q := not In_Q;
            elsif not In_Q then
               if C = '(' or else C = ')' then
                  return False;
               elsif C = '+' then
                  Plus := True;
               end if;
            end if;
         end loop;
         return Plus;
      end Is_Glue;

      procedure Walk (Owner : String; V : in out Element_Vectors.Vector; N : in out Natural; Top : Boolean := False) is
         Whole_Body : constant Boolean := Top and then Natural (V.Length) = 1;
      begin
         for I in 1 .. Natural (V.Length) loop
            declare
               E : constant Element_Access := V (I);
            begin
               if E.Kind = Name and then Is_Glue (To_String (E.Name)) then
                  declare
                     Code  : constant String := To_String (E.Name);
                     Fold  : constant Boolean := Code'Length > 2 and then Code (Code'First .. Code'First + 1) = "%i";
                     Text  : constant String := (if Fold then Code (Code'First + 2 .. Code'Last) else Code);
                     Pat   : Element_Vectors.Vector;
                     Start : Natural := Text'First;
                     In_Q  : Boolean := False;

                     procedure Part (W : String) is
                     begin
                        if W'Length >= 2 and then W (W'First) = '"' then
                           declare
                              L : constant String := W (W'First + 1 .. W'Last - 1);
                           begin
                              Pat.Append (new Element'(Kind => Literal, Min => 1, Max => 1, Lit => To_Unbounded_String (L),
                                                       No_Case => Fold and then Has_Letter (To_Unbounded_String (L)),
                                                       Has_Value => False, Value => 0));
                           end;
                        else
                           Pat.Append (new Element'(Kind => Name, Min => 1, Max => 1, Name => To_Unbounded_String (W),
                                                    Fold => File_Fold_Names, Args => Null_Unbounded_String));
                        end if;
                     end Part;
                  begin
                     for K in Text'Range loop
                        if Text (K) = '"' then
                           In_Q := not In_Q;
                        elsif Text (K) = '+' and then not In_Q then
                           Part (Trim (Text (Start .. K - 1)));
                           Start := K + 1;
                        end if;
                     end loop;
                     Part (Trim (Text (Start .. Text'Last)));
                     declare
                        Fresh : Unbounded_String;
                     begin
                        loop
                           N := N + 1;
                           Fresh := To_Unbounded_String
                             (Owner & "-glue" & (if N = 1 then "" else "-" & Img (N)));
                           exit when Index_Of (Rules, To_String (Fresh)) = 0;
                        end loop;
                        Rules.Append
                          (Rule'(Name => Fresh, Pattern => Pat, Leading_Comment => Null_Unbounded_String,
                                 Trailing_Comment => Null_Unbounded_String, Jet_Code => Null_Unbounded_String,
                                 Action_Code => Null_Unbounded_String, Left_Bases => 0,
                                 Whitespace => Null_Unbounded_String));
                        --  the whole rule is the glued run, and it is only plain text: a token skips nothing already
                        if Whole_Body
                          and then (for all P of Pat =>
                                      (P.Kind = Literal
                                       and then not (Keywords_Apply and then Length (P.Lit) > 0
                                                     and then To_String (P.Lit) (1) in 'a' .. 'z' | 'A' .. 'Z' | '_'))
                                      or else (P.Kind = Name and then Is_Char_Class (Rules, To_String (P.Name))))
                        then
                           Warn_Once ("plus:" & Owner, "",
                                      "`" & Owner & "`: `+` joins nothing here: the rule is only plain text, a token, "
                                      & "which skips no white space between its parts");
                        end if;
                        V.Replace_Element
                          (I, new Element'(Kind => Name, Min => E.Min, Max => E.Max, Name => Fresh,
                                           Fold => False, Args => Null_Unbounded_String));
                     end;
                  end;
               elsif E.Kind = Group then
                  declare
                     Items : Element_Vectors.Vector := E.Items;
                  begin
                     Walk (Owner, Items, N);
                     E.Items := Items;
                  end;
               end if;
            end;
         end loop;
      end Walk;
   begin
      for J in 1 .. Count loop
         declare
            Owner : constant String := To_String (Rules (J).Name);
            Pat   : Element_Vectors.Vector := Rules (J).Pattern;
            N     : Natural := 0;
         begin
            if not (for some C of Owner => C = '(') then
               Walk (Owner, Pat, N, Top => True);
               if N > 0 then
                  Rules (J).Pattern := Pat;
               end if;
            end if;
         end;
      end loop;
   end Split_Tight_Joins;

   --  `phrase NAME` and the plain-text rules with an option or a group (section 26, item 37).  A rule that is only plain
   --  text (literals that are no keywords, ranges, rules that are one code point of a class) is a token: white space is not
   --  skipped inside it.  One with an option, a group or a repetition of a group in it used to be a phrase rule, skipping
   --  white space between its parts, for no reason a reader could see (`DIG "." DIG` refused `1 . 2`, `DIG [ "." DIG ]`
   --  took it); now both are tokens.  `phrase NAME` says a rule skips white space after all.
   procedure Apply_Phrase (Rules : in out Rule_Vectors.Vector) is
      Reach : Path_Sets.Set;
      Have  : Boolean := False;
      Changed : Boolean := False;

      function Reached (N : String) return Boolean is
      begin
         if not Have then
            Reach := Ws_Reach (Rules);
            Have := True;
         end if;
         return Reach.Contains (N);
      end Reached;

      function Plain_Text (Els : Element_Vectors.Vector; Depth : Natural; Has_Group : in out Boolean) return Boolean is
      begin
         if Depth = 0 then
            return False;
         end if;
         for E of Els loop
            case E.Kind is
               when Char_Range | Alt | Negation =>
                  null;
               when Literal =>
                  declare
                     L : constant String := To_String (E.Lit);
                  begin
                     if Keywords_Apply and then L'Length > 0
                       and then (L (L'First) in 'a' .. 'z' | 'A' .. 'Z'
                                 or else (L (L'First) = '_' and then L'Length > 1))
                     then
                        return False;
                     end if;
                  end;
               when Name =>
                  if E.Args /= Null_Unbounded_String or else Is_Core_Name (To_String (E.Name))
                    or else not Is_Char_Class (Rules, To_String (E.Name))
                  then
                     return False;
                  end if;
               when Group =>
                  --  the group of a regular expression is not an option: `top = r"a+" "b"` is refused later, as a phrase rule
                  if (for some S of Regex_Sites => S.Alt = E) then
                     return False;
                  end if;
                  Has_Group := True;
                  if not Plain_Text (E.Items, Depth - 1, Has_Group) then
                     return False;
                  end if;
               when others =>
                  return False;
            end case;
         end loop;
         return True;
      end Plain_Text;

      --  `ws = 1*( blank | comment | directive )`: an alternative that names a rule of the tree is not scanned; it is
      --  taken out, and the parser tries it after each run of the others.
      procedure Split_Whitespace is
         --  A scanner cannot record or rewrite: a rule that does, itself or by what it names, has to be parsed.
         --  (Is_Char_Rule would say so too, but not yet: `~x` is still to be made into ranges.)
         Seen : Name_Sets.Set;
         function Acts (N : String) return Boolean is
            function In_Elements (V : Element_Vectors.Vector) return Boolean is
            begin
               for E of V loop
                  case E.Kind is
                     when Name => if Acts (To_String (E.Name)) then return True; end if;
                     when Group => if In_Elements (E.Items) then return True; end if;
                     when Block =>
                        if E.Op in B_Action | B_Emit | B_Bind | B_Bind_Code | B_Add | B_Remove | B_Fact | B_Fact_Inc
                                   | B_Exit | B_Reread | B_Switch
                        then
                           return True;
                        end if;
                     when others => null;
                  end case;
               end loop;
               return False;
            end In_Elements;
            J : constant Natural := Index_Of (Rules, N);
         begin
            if J = 0 or else Seen.Contains (N) then
               return False;
            end if;
            Seen.Insert (N);
            return Rules (J).Jet_Code = Null_Unbounded_String and then In_Elements (Rules (J).Pattern);
         end Acts;
      begin
         for Using of Rules loop
            if Using.Whitespace /= Null_Unbounded_String then
               declare
                  J : constant Natural := Index_Of (Rules, To_String (Using.Whitespace));
               begin
                  if J /= 0 and then Rules (J).Jet_Code = Null_Unbounded_String
                    and then Natural (Rules (J).Pattern.Length) >= 1
                  then
                     declare
                        Top    : constant Element_Access := Rules (J).Pattern.First_Element;
                        Boxed  : constant Boolean := Natural (Rules (J).Pattern.Length) = 1 and then Top.Kind = Group;
                        From   : constant Element_Vectors.Vector := (if Boxed then Top.Items else Rules (J).Pattern);
                        Kept   : Element_Vectors.Vector;
                        Seg    : Element_Vectors.Vector;
                        Before : constant Natural := Ws_Hooked;
                        procedure Close is
                        begin
                           if Natural (Seg.Length) = 1 and then Seg.First_Element.Kind = Name
                             and then Seg.First_Element.Min = 1 and then Seg.First_Element.Max = 1
                           then
                              declare
                                 N : constant String := To_String (Seg.First_Element.Name);
                              begin
                                 Seen.Clear;
                                 if Acts (N) then
                                    if Ws_Hooked = Ws_Hooks'Last then
                                       Fail ("the white-space rule names more than 16 rules that are parsed");
                                    end if;
                                    Ws_Hooked := Ws_Hooked + 1;
                                    Ws_Hooks (Ws_Hooked) := Seg.First_Element.Name;
                                    Seg.Clear;
                                    return;
                                 end if;
                              end;
                           end if;
                           if not Kept.Is_Empty then
                              Kept.Append (new Element'(Kind => Alt, Min => 1, Max => 1, others => <>));
                           end if;
                           for E of Seg loop
                              Kept.Append (E);
                           end loop;
                           Seg.Clear;
                        end Close;
                     begin
                        for E of From loop
                           if E.Kind = Alt then
                              Close;
                           else
                              Seg.Append (E);
                           end if;
                        end loop;
                        Close;
                        if Ws_Hooked > Before then
                           if Kept.Is_Empty then
                              Fail ("the white-space rule `" & To_String (Using.Whitespace)
                                    & "` needs an alternative of characters beside the rules it names");
                           end if;
                           if Boxed then
                              Top.Items := Kept;
                           else
                              Rules (J).Pattern := Kept;
                           end if;
                        end if;
                     end;
                  end if;
               end;
               exit;
            end if;
         end loop;
      end Split_Whitespace;
   begin
      Ws_Hooked := 0;
      Split_Whitespace;
      --  what `phrase` names must be a rule that skips white space and is parsed
      for N of Phrase_Bases loop
         declare
            J  : constant Natural := Index_Of (Rules, N);
            Where : constant String := (if Phrase_At.Contains (N) then Phrase_At.Element (N) & ": " else "");
         begin
            if J = 0 and then Phrase_Used.Contains (N) then
               null;                              --  a hyperrule: its instances are what skip white space
            elsif J = 0 then
               Fail (Where & "`phrase`: no rule `" & N & "` in this grammar");
            elsif Rules (J).Whitespace = Null_Unbounded_String then
               Fail (Where & "`phrase " & N & "`: this file skips no white space (`whitespace none`), so there is nothing "
                     & "to allow between the parts");
            elsif Reached (N) then
               Fail (Where & "`phrase " & N & "`: the whitespace rule is scanned, never parsed; it cannot be a phrase rule");
            end if;
         end;
      end loop;
      --  a plain-text rule with an option or a group is a token now
      for J in 1 .. Natural (Rules.Length) loop
         declare
            R         : constant Rule := Rules (J);
            Has_Group : Boolean := False;
            N         : constant String := To_String (R.Name);
         begin
            if R.Whitespace /= Null_Unbounded_String and then not Phrase_Bases.Contains (N)
              and then R.Jet_Code = Null_Unbounded_String and then R.Action_Code = Null_Unbounded_String
              and then R.Left_Bases = 0 and then not R.Pattern.Is_Empty
              and then not Reached (N)
              and then Plain_Text (R.Pattern, 20, Has_Group) and then Has_Group
            then
               Rules (J).Whitespace := Null_Unbounded_String;
               Changed := True;
            end if;
         end;
      end loop;
      --  `phrase` on a rule that is a phrase already says nothing: say so
      for N of Phrase_Bases loop
         declare
            Has_Group : Boolean := False;
            J : constant Natural := Index_Of (Rules, N);
         begin
            if J /= 0 and then not (Plain_Text (Rules (J).Pattern, 20, Has_Group)
                                    and then Rules (J).Jet_Code = Null_Unbounded_String)
            then
               Warn_Once ("phrase:" & N, "", "`phrase " & N & "`: `" & N & "` is a phrase rule already");
            end if;
         end;
      end loop;
      if Changed or else not Phrase_Bases.Is_Empty then
         Plain_Yes.Clear;
         Plain_No.Clear;
         Wide_Yes.Clear;
         Text_Yes.Clear;
         Text_No.Clear;
      end if;
   end Apply_Phrase;

   --  Does a rule, or any rule it reaches, skip whitespace between elements?
   function Skips_Whitespace
     (Rules : Rule_Vectors.Vector; Nm : String) return Boolean is
      Seen : Path_Sets.Set;

      function Rec (N : String) return Boolean;

      function Rec_Els
        (Els : Element_Vectors.Vector; Ws : Boolean) return Boolean is
      begin
         for E of Els loop
            --  A phrase rule skips whitespace between the entries of a
            --  repetition as it does between the elements of a sequence.
            if Ws and then E.Kind /= Alt and then E.Max /= 1 then
               return True;
            end if;
            case E.Kind is
               when Name =>
                  if Rec (To_String (E.Name)) then
                     return True;
                  end if;
               when Group =>
                  if (Ws and then Natural (E.Items.Length) > 1)
                    or else Rec_Els (E.Items, Ws)
                  then
                     return True;
                  end if;
               when others =>
                  null;
            end case;
         end loop;
         return False;
      end Rec_Els;

      function Rec (N : String) return Boolean is
         J : constant Natural := Index_Of (Rules, N);
      begin
         --  A rule of characters never skips whitespace, whatever its file
         --  says; its elements are code points of one token.
         if J = 0 or else Is_Core_Name (N) or else Seen.Contains (N)
           or else Is_Char_Rule_Plain (Rules, N)
           --  The whitespace rule is what is skipped; it does not skip.
           or else (for some R of Rules => To_String (R.Whitespace) = N)
         then
            return False;
         end if;
         Seen.Insert (N);
         declare
            Ws : constant Boolean :=
              Rules (J).Whitespace /= Null_Unbounded_String;
         begin
            if Ws and then Natural (Rules (J).Pattern.Length) > 1 then
               return True;
            end if;
            return Rec_Els (Rules (J).Pattern, Ws);
         end;
      end Rec;
   begin
      return Rec (Nm);
   end Skips_Whitespace;

   --  Is Op text hbnf can scan exactly, as one token?
   function Operand_Is_Text
     (Rules : Rule_Vectors.Vector; Op : String) return Boolean is
      J   : constant Natural := Index_Of (Rules, Op);
      D   : HBNF_Lookahead.Dfa_State_Vectors.Vector;
      Ok  : Boolean;
      Why : Unbounded_String;
   begin
      if Is_Core_Name (Op) then
         return True;
      end if;
      if J = 0 or else Rules (J).Jet_Code /= Null_Unbounded_String then
         return False;
      end if;
      if Is_Char_Rule_Plain (Rules, Op) then
         return True;
      end if;
      HBNF_Lookahead.Token_Dfa (Rules, Op, D, Ok, Why);
      return Ok and then not Skips_Whitespace (Rules, Op);
   end Operand_Is_Text;

   function Except_Is_Token
     (Rules : Rule_Vectors.Vector; X : String) return Boolean is
      Key : constant String :=
        X & "#" & Natural'Image (Natural (Rules.Length));
   begin
      if not Excepts.Contains (X) then
         return False;
      end if;
      if Token_Yes.Contains (Key) then
         return True;
      elsif Token_No.Contains (Key) then
         return False;
      end if;
      if Operand_Is_Text (Rules, Except_Bases.Element (X))
        and then Operand_Is_Text (Rules, Excepts.Element (X))
      then
         Token_Yes.Include (Key);
         return True;
      end if;
      Token_No.Include (Key);
      return False;
   end Except_Is_Token;

   function Is_Text_Rule
     (Rules : Rule_Vectors.Vector; Nm : String) return Boolean is
      J : constant Natural := Index_Of (Rules, Nm);

      --  Does the rule, or one it reaches, name a built-in type (a number or a
      --  word is a typed value, not text), or hold a letter-led literal in a
      --  grammar that has keywords (it is matched as a word there, with its
      --  boundary, not as characters)?
      Seen : Path_Sets.Set;

      function Typed (N : String) return Boolean;

      function Typed_Els (Els : Element_Vectors.Vector) return Boolean is
      begin
         for E of Els loop
            case E.Kind is
               when Name =>
                  --  A built-in, or an exception (the automaton would read it
                  --  as its first operand and lose the exception), is not text.
                  --  A rule run in a frame of numbers (or a reference with
                  --  arguments) is not text either: it reads the numbers.
                  if Is_Core_Name (To_String (E.Name))
                    or else Excepts.Contains (To_String (E.Name))
                    or else Length (E.Args) > 0
                    or else Length (Frame_Of (To_String (E.Name)).Slots) > 0
                    or else Phrase_Bases.Contains (To_String (E.Name))     --  skips white space: not text
                    or else Typed (To_String (E.Name))
                  then
                     return True;
                  end if;
               when Literal =>
                  declare
                     L : constant String := To_String (E.Lit);
                  begin
                     if Keywords_Apply and then L'Length > 0
                       and then (L (L'First) in 'a' .. 'z'
                                 or else L (L'First) in 'A' .. 'Z'
                                 or else (L (L'First) = '_'
                                          and then L'Length > 1))
                     then
                        return True;
                     end if;
                  end;
               when Group =>
                  if Typed_Els (E.Items) then
                     return True;
                  end if;
               when Block =>
                  --  A lookahead or a test is not text: the automaton built
                  --  from the rule would drop it, and the rule would match
                  --  what it was written not to.
                  return True;
               when others =>
                  null;
            end case;
         end loop;
         return False;
      end Typed_Els;

      function Typed (N : String) return Boolean is
         K : constant Natural := Index_Of (Rules, N);
      begin
         if K = 0 or else Seen.Contains (N) then
            return False;
         end if;
         Seen.Insert (N);
         return Typed_Els (Rules (K).Pattern);
      end Typed;

      --  An enum (`dir = "in" | "out"`) or a lone literal already has a good
      --  type: the tag, or the string.
      function Literal_Only (Els : Element_Vectors.Vector) return Boolean is
         In_Branch : Natural := 0;
      begin
         for E of Els loop
            if E.Kind = Alt then
               if In_Branch /= 1 then
                  return False;
               end if;
               In_Branch := 0;
            elsif E.Kind = Literal and then E.Min = 1 and then E.Max = 1 then
               In_Branch := In_Branch + 1;
            else
               return False;
            end if;
         end loop;
         return In_Branch = 1;
      end Literal_Only;
      Key    : constant String := Nm & "#" & Natural'Image (Natural (Rules.Length));
      Result : Boolean;
   begin
      if Text_Yes.Contains (Key) then
         return True;
      elsif Text_No.Contains (Key) then
         return False;
      end if;
      Result :=
        J > 0
        and then not Is_Core_Name (Nm)
        and then not Phrase_Bases.Contains (Nm)
        and then not Excepts.Contains (Nm)      --  an exception has its own kind
        and then Length (Frame_Of (Nm).Slots) = 0
        and then not Literal_Only (Rules (J).Pattern)
        and then not Typed (Nm)
        and then Operand_Is_Text (Rules, Nm);
      if Result then
         Text_Yes.Include (Key);
      else
         Text_No.Include (Key);
      end if;
      return Result;
   end Is_Text_Rule;

   --  Is Nm an operand of an exception that is a token?
   function Is_Token_Operand
     (Rules : Rule_Vectors.Vector; Nm : String) return Boolean is
   begin
      for C in Excepts.Iterate loop
         declare
            X : constant String := Except_Maps.Key (C);
         begin
            if (Except_Maps.Element (C) = Nm or else Except_Bases.Element (X) = Nm)
              and then Except_Is_Token (Rules, X)
            then
               return True;
            end if;
         end;
      end loop;
      return False;
   end Is_Token_Operand;

   --  A rule that is only text, or an operand of a token exception, and is not
   --  a scanner already is a token whatever it is made of (groups, nested
   --  repetitions, alternatives of words): its scanner is a deterministic
   --  automaton built from its text, and its value is the text it matched.
   function Is_Enum_Field_Target (Rule_Name : String) return Boolean is (Enum_Targets.Contains (Rule_Name));

   function Is_Dfa_Token (Rules : Rule_Vectors.Vector; Nm : String)
      return Boolean is
      J : constant Natural := Index_Of (Rules, Nm);
   begin
      return (Is_Token_Operand (Rules, Nm) or else Is_Text_Rule (Rules, Nm))
        and then not Is_Core_Name (Nm)
        and then J /= 0
        and then not Phrase_Bases.Contains (Nm)      --  declared `phrase`: it skips white space, so no token
        and then Rules (J).Jet_Code = Null_Unbounded_String
        and then not Is_Char_Rule_Plain (Rules, Nm);
   end Is_Dfa_Token;

   function Is_Char_Rule (Rules : Rule_Vectors.Vector; Nm : String)
      return Boolean is
     ((Excepts.Contains (Nm) and then Except_Is_Token (Rules, Nm))
      or else Is_Dfa_Token (Rules, Nm)
      or else Is_Char_Rule_Plain (Rules, Nm));

   function Is_Char_Token (Rules : Rule_Vectors.Vector; Nm : String)
      return Boolean is
      --  True when a phrase rule's pattern references Nm, at any depth: a
      --  group (a list entry's alternation) may hold the reference, and Lift
      --  keeps a list's group inline rather than giving it a rule of its own.
      function Refers (Els : Element_Vectors.Vector) return Boolean is
      begin
         for E of Els loop
            if E.Kind = Name and then To_String (E.Name) = Nm then
               return True;
            elsif E.Kind = Group and then Refers (E.Items) then
               return True;
            elsif E.Kind = Bit_Field
              and then (To_String (E.F_Ref) = Nm or else Refers (E.F_Alts))
            then
               return True;     --  a bit rule names it: it is read by name
            elsif E.Kind = Block and then Refers (E.Look) then
               return True;     --  a lookahead (!x, &x) scans it
            end if;
         end loop;
         return False;
      end Refers;
   begin
      if Is_Core_Name (Nm) then
         return True;
      end if;
      --  a token rule of a grammar the parser switches to that replaces one of the including grammar's: the rule's parser picks
      --  its scanner when that grammar is in force
      if Switch_Seen and then Is_Token_Override (Rules, Nm) then
         return True;
      end if;
      for R of Wire_Store loop
         if Refers (R.Pattern) then
            return True;
         end if;
      end loop;
      if Natural (Rules.Length) > 0
        and then To_String (Rules (1).Name) = Nm
      then
         return True;
      end if;
      --  The operands of a token exception are scanned by the rule that excepts.
      if Is_Token_Operand (Rules, Nm) then
         return True;
      end if;
      --  A rule that runs its pattern as written (Runs_Emits) is a function that calls what it
      --  names by name, even when its text alone would make it a token: `top :: int = "a" *digit`
      --  calls the rule `digit`.  A rule of characters holds no %emit, so the declared value is
      --  the test (a map lookup: this function is asked about every rule, again and again).
      for R of Rules loop
         if not Is_Char_Rule (Rules, To_String (R.Name))
           or else Value_Type (To_String (R.Name)) /= ""
         then
            if Refers (R.Pattern) then
               return True;
            end if;
         end if;
      end loop;
      return False;
   end Is_Char_Token;

   --  A rule with an `%emit` of its own, or a declared value, is generated as a function that
   --  runs its pattern as written (RFCPLAN.md step 15): no list nodes for its repetitions, no
   --  rule made up for a group, so an emit runs where it is written and sees the whole rule.
   function Runs_Emits (R : Rule) return Boolean is
      function Holds (V : Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            if (E.Kind = Block and then E.Op = B_Emit)
              or else (E.Kind = Group and then Holds (E.Items))
            then
               return True;
            end if;
         end loop;
         return False;
      end Holds;
   begin
      return Value_Type (To_String (R.Name)) /= "" or else Holds (R.Pattern);
   end Runs_Emits;

   --  `layout tape` (RFCPLAN.md step 17): the rules are rewritten to the ones the author would write
   --  with %emit to have the parser write a flat tape, as the tape grammars of corpus/ do by hand.
   --  This is Ada code today (this function), not a file of layouts/; decided direction: layout and
   --  language rewrite grammars, see LANGUAGES.md.
   --  A rule that holds fields is opened where it begins and closed where it ends; a token is one
   --  entry with its text; an enum is one entry with its value; a literal, a hidden rule, a
   --  choice of other rules and a rule that is one other rule write nothing of their own, so a
   --  choice or an alias adds no node.  Every phrase rule yields a value (it is a function and builds
   --  no struct), and the tape is put back to where it was when a form is given up (`rollback`).
   function Tape_Layout (Rules : Rule_Vectors.Vector) return Rule_Vectors.Vector is
      Result : Rule_Vectors.Vector := Rules;
      N      : constant Natural := Natural (Rules.Length);
      type Role is (Nothing, Token, Enum, Num, Opener, Span, Pass);
      Roles  : array (1 .. N) of Role := [others => Nothing];
      Tags   : array (1 .. N) of Natural := [others => 0];
      Tag_Count : Natural := 0;
      Decls  : Unbounded_String;
      Used   : array (1 .. N) of Boolean := [others => False];
      Info   : array (1 .. N) of Boolean := [others => False];   --  the rule writes something

      function Img (X : Natural) return String is
        (Natural'Image (X) (Natural'Image (X)'First + 1 .. Natural'Image (X)'Last));

      --  u8 .. u64 and i8 .. i64, the fixed-width numbers
      function Is_Core_Name (Nm : String) return Boolean is
        (Nm'Length >= 2 and then Nm (Nm'First) in 'u' | 'i'
         and then (for all C of Nm (Nm'First + 1 .. Nm'Last) => C in '0' .. '9'));

      function Find_Rule (Nm : String) return Natural is
      begin
         for I in 1 .. N loop
            if To_String (Rules (I).Name) = Nm then
               return I;
            end if;
         end loop;
         return 0;
      end Find_Rule;

      function C_Id (Nm : String) return String is
         R : String := Nm;
      begin
         for I in R'Range loop
            if R (I) not in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' then
               R (I) := '_';
            end if;
         end loop;
         return R;
      end C_Id;

      --  The branches of a pattern: how many, and whether each is one element of the kind asked.
      function Every_Branch_Is (V : Element_Vectors.Vector; K : Element_Kind) return Boolean is
         Count : Natural := 0;
         Ok    : Boolean := True;
      begin
         for E of V loop
            if E.Kind = Alt then
               if Count /= 1 then Ok := False; end if;
               Count := 0;
            else
               Count := Count + 1;
               if E.Kind /= K or else E.Min /= 1 or else E.Max /= 1 then Ok := False; end if;
            end if;
         end loop;
         return Ok and then Count = 1;
      end Every_Branch_Is;

      function Branch_Count (V : Element_Vectors.Vector) return Natural is
         C : Natural := 1;
      begin
         for E of V loop
            if E.Kind = Alt then C := C + 1; end if;
         end loop;
         return C;
      end Branch_Count;

      function Emit (Code : String) return Element_Access is
        (new Element'(Kind => Block, Parts => <>, Min => 1, Max => 1, Op => B_Emit, Ctx => <>, Path => <>,
                      Id => 0, Look => <>, Code => To_Unbounded_String (Code)));

      function Tag_Of (J : Natural) return String is ("T_" & C_Id (To_String (Rules (J).Name)));

      procedure Mark_Used (V : Element_Vectors.Vector) is
      begin
         for E of V loop
            if E.Kind = Name then
               declare
                  J : constant Natural := Find_Rule (To_String (E.Name));
               begin
                  if J /= 0 then
                     Used (J) := True;
                  end if;
               end;
            elsif E.Kind = Group then
               Mark_Used (E.Items);
            end if;
         end loop;
      end Mark_Used;

      function Rewrite (V : Element_Vectors.Vector) return Element_Vectors.Vector is
         Out_V : Element_Vectors.Vector;
         --  The entry of a name just written, held while a context test or a number that belongs to
         --  that name follows it (`identifier ? types`): the entry goes after them, so that the test
         --  still sits next to the name it asks about.
         Pending : Element_Access := null;
      begin
         for E of V loop
            if Pending /= null and then E.Kind = Block and then E.Op in B_Test | B_Not_Test | B_As | B_Num then
               Out_V.Append (E);
            else
            if Pending /= null then
               Out_V.Append (Pending);
               Pending := null;
            end if;
            case E.Kind is
               when Name =>
                  declare
                     J : constant Natural := Find_Rule (To_String (E.Name));
                     R : constant Role := (if J = 0 then Nothing else Roles (J));
                  begin
                     if R in Token | Enum | Num then
                        declare
                           Code : constant String :=
                             (if R = Token
                              then "tape_text_of (hbnf_x, " & Tag_Of (J) & ", p->pos, hbnf_sn ($@));"
                              elsif R = Num
                              then "tape_put (hbnf_x, TAPE_TAG (" & Tag_Of (J) & ") | ((uint64_t) $@ & 0xFFFFFFFFFFull));"
                              else "tape_put (hbnf_x, TAPE_TAG (" & Tag_Of (J) & ") | (uint64_t) $@);");
                        begin
                           if E.Min = 1 and then E.Max = 1 then
                              Out_V.Append (E);
                              Pending := Emit (Code);
                           else
                              --  a repeated name: the entry belongs to each repetition
                              declare
                                 Once : constant Element_Access := new Element'(E.all);
                                 Items : Element_Vectors.Vector;
                              begin
                                 Once.Min := 1;
                                 Once.Max := 1;
                                 Items.Append (Once);
                                 Items.Append (Emit (Code));
                                 Out_V.Append (new Element'(Kind => Group, Min => E.Min, Max => E.Max,
                                                            Items => Items));
                              end;
                           end if;
                        end;
                     else
                        Out_V.Append (E);
                     end if;
                  end;
               when Group =>
                  declare
                     C : constant Element_Access := new Element'(E.all);
                  begin
                     C.Items := Rewrite (E.Items);
                     Out_V.Append (C);
                  end;
               when others =>
                  Out_V.Append (E);
            end case;
            end if;
         end loop;
         if Pending /= null then
            Out_V.Append (Pending);
         end if;
         return Out_V;
      end Rewrite;

      Openers, Texts : Unbounded_String;
      Names_Tab      : Unbounded_String;
   begin
      for I in 1 .. N loop
         Mark_Used (Rules (I).Pattern);
      end loop;
      Used (1) := True;
      for J in 1 .. N loop
         declare
            R  : Rule renames Rules (J);
            Nm : constant String := To_String (R.Name);
         begin
            if R.Left_Bases > 0 then
               raise Parse_Error with
                 "rule `" & Nm & "`: `layout tape` does not take a left-recursive rule yet";
            elsif Is_Wire_Rule (Nm)
              or else (R.Pattern.Is_Empty and then R.Jet_Code = Null_Unbounded_String)
            then
               Roles (J) := Nothing;
            elsif Nm = "word" then
               Roles (J) := (if Used (J) then Token else Nothing);        --  a bareword: its text
            elsif Nm = "int" then
               Roles (J) := (if Used (J) then Num else Nothing);          --  its value, 40 bits
            elsif Nm in "str" | "atom" | "bool" | "flag" or else Is_Core_Name (Nm) then
               Roles (J) := Nothing;      --  not recorded yet (a `str` is unquoted: its offset is not the text's)
            elsif R.Jet_Code /= Null_Unbounded_String or else Is_Char_Rule (Rules, Nm) then
               --  a token the grammar's phrases name; the rest of the character rules are the
               --  pieces of those, inside their scanners
               Roles (J) := (if Is_Hidden (Nm) or else not Is_Char_Token (Rules, Nm)
                             then Nothing else Token);
            elsif Branch_Count (R.Pattern) = 1 and then Every_Branch_Is (R.Pattern, Literal) then
               Roles (J) := (if Is_Hidden (Nm) then Nothing else Token);   --  `kw = "true"`: its text
            elsif Branch_Count (R.Pattern) >= 2 and then Every_Branch_Is (R.Pattern, Literal) then
               Roles (J) := Enum;
            else
               Roles (J) := Pass;       --  until the fixpoint below says it holds more than one thing
            end if;
         end;
      end loop;

      --  A rule that can only ever hold one node of its own (a choice of other rules, a rule that is
      --  one other thing between punctuation) writes none: its child stands for it.  A rule that
      --  holds several, or a repeated one, or none that writes anything, is a node.  What a rule
      --  holds depends on what the rules it names write, and those on theirs, so this is found by
      --  going round until nothing changes: a rule only ever goes from writing nothing to a node.
      declare
         Changed : Boolean := True;

         --  How many nodes the most that a branch of V can hold: 0, 1, or 2 for two or more or any
         --  number (a repeated part).
         function Count (V : Element_Vectors.Vector) return Natural is
            Best, Here : Natural := 0;

            function Of_Element (E : Element_Access) return Natural is
               C : Natural := 0;
            begin
               case E.Kind is
                  when Name =>
                     declare
                        J : constant Natural := Find_Rule (To_String (E.Name));
                     begin
                        if J /= 0 and then Info (J) then C := 1; end if;
                     end;
                  when Group =>
                     C := Count (E.Items);
                  when others =>
                     C := 0;
               end case;
               if C > 0 and then (E.Max < 0 or else E.Max > 1) then
                  C := 2;
               end if;
               return C;
            end Of_Element;
         begin
            for E of V loop
               if E.Kind = Alt then
                  Best := Natural'Max (Best, Here);
                  Here := 0;
               else
                  Here := Natural'Min (2, Here + Of_Element (E));
               end if;
            end loop;
            return Natural'Max (Best, Here);
         end Count;

         --  Does the pattern consume text of its own, a literal: what a rule matches that nothing
         --  else shows?  A rule of hidden and zero-width parts (a gap, a lookahead) has none.
         function Has_Literal (V : Element_Vectors.Vector) return Boolean is
         begin
            for E of V loop
               if E.Kind = Literal or else (E.Kind = Group and then Has_Literal (E.Items)) then
                  return True;
               end if;
            end loop;
            return False;
         end Has_Literal;
      begin
         for J in 1 .. N loop
            Info (J) := Roles (J) in Token | Enum | Num;
         end loop;
         while Changed loop
            Changed := False;
            for J in 1 .. N loop
               if Roles (J) = Pass then
                  declare
                     C : constant Natural := Count (Rules (J).Pattern);
                  begin
                     if C >= 2 then
                        Roles (J) := Opener;
                        Info (J) := True;
                        Changed := True;
                     elsif C = 1 and then not Info (J) then
                        Info (J) := True;
                        Changed := True;
                     end if;
                  end;
               end if;
            end loop;
            if not Changed then
               --  what still holds nothing that is written is a node of its own if it matched text
               --  (a literal), so that it is seen; with none, there is nothing to see
               for J in 1 .. N loop
                  if Roles (J) = Pass and then not Info (J) and then Has_Literal (Rules (J).Pattern) then
                     Roles (J) := Opener;
                     Info (J) := True;
                     Changed := True;
                  end if;
               end loop;
            end if;
         end loop;
      end;
      --  A rule whose parts that are written are all text, and between whose elements nothing is
      --  skipped, is one entry with the text of the whole match, as a hand-written tape has one for a
      --  scalar that runs over several lines: not a node with a text in it for each line.
      declare
         Changed : Boolean := True;

         function Text_Only (V : Element_Vectors.Vector; Found : in out Boolean) return Boolean is
         begin
            for E of V loop
               if E.Kind = Name then
                  declare
                     J : constant Natural := Find_Rule (To_String (E.Name));
                  begin
                     if J /= 0 then
                        if Roles (J) = Token then
                           Found := True;
                        elsif Info (J) then        --  a text rule inside would write its text twice
                           return False;     --  a value, a number, a node, or a rule standing for one
                        end if;
                     end if;
                  end;
               elsif E.Kind = Group then
                  if not Text_Only (E.Items, Found) then
                     return False;
                  end if;
               end if;
            end loop;
            return True;
         end Text_Only;
      begin
         while Changed loop
            Changed := False;
            for J in 1 .. N loop
               if Roles (J) = Opener and then Rules (J).Whitespace = Null_Unbounded_String then
                  declare
                     Found : Boolean := False;
                  begin
                     if Text_Only (Rules (J).Pattern, Found) and then Found then
                        Roles (J) := Span;
                        Changed := True;
                     end if;
                  end;
               end if;
            end loop;
         end loop;
      end;
      --  a rule the grammar declares `flat` writes no node of its own, whatever it holds
      for J in 1 .. N loop
         if Roles (J) in Opener | Span then
            declare
               Nm : constant String := To_String (Rules (J).Name);
               Stop : Natural := Nm'First;
            begin
               while Stop <= Nm'Last and then Nm (Stop) /= '(' loop
                  Stop := Stop + 1;
               end loop;
               if Flat_Bases.Contains (Nm (Nm'First .. Stop - 1)) then
                  Roles (J) := Pass;
               end if;
            end;
         end if;
      end loop;
      for J in 1 .. N loop
         if Roles (J) in Token | Enum | Num | Opener | Span then
            Tag_Count := Tag_Count + 1;
            Tags (J) := Tag_Count;
         end if;
      end loop;
      if Tag_Count > 255 then
         raise Parse_Error with
           "`layout tape` has " & Img (Tag_Count) & " kinds of node; a tape tag is one byte, 255 at most";
      end if;
      for J in 1 .. N loop
         if Tags (J) > 0 then
            Append (Decls, (if Length (Decls) = 0 then "enum { " else ", ")
                    & Tag_Of (J) & (if Tags (J) = 1 then " = 1" else ""));
            Append (Names_Tab, ", """ & To_String (Rules (J).Name) & """");
            if Roles (J) = Opener then
               Append (Openers, (if Length (Openers) = 0 then "" else " || ") & "(t) == " & Tag_Of (J));
            elsif Roles (J) in Token | Span then
               Append (Texts, (if Length (Texts) = 0 then "" else " || ") & "(t) == " & Tag_Of (J));
            end if;
         end if;
      end loop;
      for J in 1 .. N loop
         declare
            R : Rule := Rules (J);
            Nm : constant String := To_String (R.Name);
            Base : Natural := Nm'First;

            --  The rule an up reference makes of a lookahead's `$K^` (`code_up1`, `block_up2`): it matches
            --  text and writes nothing, so it stays a phrase rule, which a lookahead may look at
            function Up_Helper return Boolean is
               K : Natural := Nm'Last;
            begin
               while K >= Nm'First and then Nm (K) in '0' .. '9' loop
                  K := K - 1;
               end loop;
               return K < Nm'Last and then K >= Nm'First + 2 and then Nm (K - 2 .. K) = "_up";
            end Up_Helper;
         begin
            if Roles (J) in Opener | Span | Pass
              and then not (Roles (J) = Pass and then not Info (J) and then Up_Helper)
            then
               while Base <= Nm'Last and then Nm (Base) /= '(' loop
                  Base := Base + 1;
               end loop;
               if Roles (J) = Span then
                  --  one entry with the text of the whole match
                  Value_Types.Include (Nm (Nm'First .. Base - 1), "uint64_t");
                  declare
                     Inner : constant Element_Access :=
                       new Element'(Kind => Group, Min => 1, Max => 1, Items => R.Pattern);
                     P : Element_Vectors.Vector;
                  begin
                     P.Append (Emit ("$$ = p->pos;"));
                     P.Append (Inner);
                     P.Append (Emit ("tape_text_of (hbnf_x, " & Tag_Of (J) & ", p->pos, p->pos - $$);"));
                     R.Pattern := P;
                  end;
               elsif Roles (J) = Opener then
                  Value_Types.Include (Nm (Nm'First .. Base - 1), "uint64_t");
                  declare
                     Body_Items : constant Element_Vectors.Vector := Rewrite (R.Pattern);
                     Inner : constant Element_Access :=
                       new Element'(Kind => Group, Min => 1, Max => 1, Items => Body_Items);
                     P : Element_Vectors.Vector;
                  begin
                     P.Append (Emit ("$$ = tape_open (hbnf_x, " & Tag_Of (J) & ");"));
                     P.Append (Inner);
                     P.Append (Emit ("tape_close (hbnf_x, $$);"));
                     R.Pattern := P;
                  end;
               else
                  Value_Types.Include (Nm (Nm'First .. Base - 1), "int");
                  R.Pattern := Rewrite (R.Pattern);
               end if;
               Result.Replace_Element (J, R);
            end if;
         end;
      end loop;
      Preamble_Pieces.Append
        (Code_Piece'(Lang => To_Unbounded_String ("C"),
                     Code => To_Unbounded_String
                       (To_String (Decls) & " };" & ASCII.LF
                        & "#define TAPE_IS_OPENER(t) (" & (if Length (Openers) = 0 then "0" else To_String (Openers)) & ")" & ASCII.LF
                        & "#define TAPE_IS_TEXT(t) (" & (if Length (Texts) = 0 then "0" else To_String (Texts)) & ")" & ASCII.LF
                        & "static const char *const tape_tag_names[] __attribute__((unused)) = { """"" & To_String (Names_Tab) & " };" & ASCII.LF
                        --  a grammar with a `->` writes the text of a template into the tape (runtime/hbnf_tape.h)
                        & (if Tree_Seen then "#define HBNF_TAPE_INLINE 1" & ASCII.LF else "")
                        & "#include ""hbnf_tape.h""" & ASCII.LF)));
      if Length (Rollback_Text) = 0 then
         Rollback_Text := To_Unbounded_String ("tape_n");
      end if;
      return Result;
   end Tape_Layout;

   --  The rules the layout asks for: the tape rewrites them; any other layout is a file (its operations,
   --  its prologue and epilogue, read when the grammar was), and the tree is what they leave.
   function Layout_Rules (Rules : Rule_Vectors.Vector) return Rule_Vectors.Vector is
   begin
      if To_String (Layout_Text) = "tape" then
         return Tape_Layout (Rules);
      end if;
      return Rules;
   end Layout_Rules;

   function Lift (Rules : Rule_Vectors.Vector) return Rule_Vectors.Vector is
      Result : Rule_Vectors.Vector := Layout_Rules (Rules);
      Names  : Path_Sets.Set;

      --  An element the backends take inside a sequence as it is.
      function Simple (E : Element_Access) return Boolean is
        (E.Kind = Alt
         or else (E.Kind = Block and then E.Op /= B_Action)
         or else (E.Min = 1 and then E.Max = 1
                  and then (E.Kind in Literal | Name | Char_Range
                            or else (E.Kind = Group
                                     and then (for all X of E.Items =>
                                                 X.Kind /= Alt)))));

      procedure Lift_Rule (J : Positive);

      --  Make every element of V's branches one the backends take inside a
      --  sequence: a plain `( a b )` is spliced in, and an optional, a
      --  repetition or an alternation group becomes a new rule, named
      --  `<rule>_<n>`, that the branch refers to.
      procedure Flatten (V : in out Element_Vectors.Vector; Owner : String;
                         N : in out Natural; Ws : Unbounded_String) is
         Out_V : Element_Vectors.Vector;
         Left  : Natural := 0;     --  members of an `all of ( ... )` still to come: each stays one element
      begin
         for E of V loop
            declare
               Member : constant Boolean := Left > 0;
            begin
            if Member then
               Left := Left - 1;
            end if;
            if E.Kind = Block and then E.Op = B_Any_Order then
               Left := E.Id;
            end if;
            if E.Kind = Block and then E.Op = B_Action then
               --  A block between elements: a rule of its own that matches
               --  nothing and runs the code.  `expr = term "+" %action{ … }
               --  term` then runs the action at its own point in the tree,
               --  and an alternative's own block belongs to the rule lifted
               --  for that alternative.  The rule is empty, so there is
               --  nothing to recurse into.
               declare
                  H : Unbounded_String;
               begin
                  loop
                     N := N + 1;
                     H := To_Unbounded_String (Owner & "_" & Img (N));
                     exit when not Names.Contains (To_String (H));
                  end loop;
                  Names.Include (To_String (H));
                  Result.Append
                    (Rule'(Name             => H,
                           Pattern          => Element_Vectors.Empty_Vector,
                           Leading_Comment  => Null_Unbounded_String,
                           Trailing_Comment => Null_Unbounded_String,
                           Jet_Code         => Null_Unbounded_String,
                           Action_Code      => E.Code,
                           Left_Bases       => 0,
                           Whitespace       => Ws));
                  Out_V.Append
                    (new Element'(Kind => Name, Min => 1, Max => 1,
                                  Name => H, Fold => False, Args => Null_Unbounded_String));
               end;
            elsif Simple (E) and then E.Kind /= Group then
               Out_V.Append (E);
            elsif Simple (E) and then not Member then
               --  `( a b )`: the same as `a b`.  (A member of `all of ( ... )` is a rule of its own: it is taken or left as a whole.)
               declare
                  Inner : Element_Vectors.Vector := E.Items;
               begin
                  Flatten (Inner, Owner, N, Ws);
                  for X of Inner loop
                     Out_V.Append (X);
                  end loop;
               end;
            else
               declare
                  H : Unbounded_String;
                  P : Element_Vectors.Vector;
               begin
                  loop
                     N := N + 1;
                     H := To_Unbounded_String (Owner & "_" & Img (N));
                     exit when not Names.Contains (To_String (H));
                  end loop;
                  Names.Include (To_String (H));
                  --  A rule lifted from a rule that has a frame runs in it.
                  if Length (Frame_Of (Owner).Slots) > 0 then
                     Set_Frame (To_String (H),
                                (Slots  => Frame_Of (Owner).Slots,
                                 Arity  => Frame_Of (Owner).Arity,
                                 Shares => True));
                  end if;
                  if E.Kind = Group and then E.Min = 1 and then E.Max = 1 then
                     --  `( a | b )`: a rule of the alternation.
                     P := E.Items;
                  else
                     --  `[ x ]`, `*x`, `1*( a b )`: a rule that is the
                     --  optional or the list, as a rule of its own is.
                     P.Append (E);
                     --  What repeats or is optional is as hidden as what it repeats.
                     if (E.Kind = Name and then Is_Hidden (To_String (E.Name)))
                       or else (E.Kind = Group and then Natural (E.Items.Length) = 1
                                and then E.Items (1).Kind = Name
                                and then Is_Hidden (To_String (E.Items (1).Name)))
                     then
                        Hidden_Rules.Include (To_String (H));
                     end if;
                  end if;
                  Result.Append
                    (Rule'(Name             => H,
                           Pattern          => P,
                           Leading_Comment  => Null_Unbounded_String,
                           Trailing_Comment => Null_Unbounded_String,
                           Jet_Code         => Null_Unbounded_String,
                           Action_Code      => Null_Unbounded_String,
                           Left_Bases       => 0,
                           Whitespace       => Ws));
                  Lift_Rule (Natural (Result.Length));
                  Out_V.Append
                    (new Element'(Kind => Name, Min => 1, Max => 1,
                                  Name => H, Fold => False, Args => Null_Unbounded_String));
                  --  An alternative that starts with the lifted element keeps
                  --  its %label (the label sits on its first element).
                  if Label_Of (E) /= "" then
                     Set_Label (Out_V.Last_Element, Label_Of (E));
                  end if;
               end;
            end if;
            end;
         end loop;
         V := Out_V;
      end Flatten;

      procedure Lift_Rule (J : Positive) is
         R : Rule := Result (J);
         N : Natural := 0;
      begin
         if R.Jet_Code /= Null_Unbounded_String or else R.Pattern.Is_Empty
           or else Runs_Emits (R)
         then
            return;
         end if;
         --  A char rule is a scanner (compiled by Char_DNF), not lifted: its
         --  repetitions are greedy scanner loops, not lists.
         if Is_Char_Rule (Result, To_String (R.Name)) then
            return;
         end if;
         if Natural (R.Pattern.Length) = 1
           and then R.Pattern (1).Kind = Group
         then
            --  A rule that is one group: a list, an optional or a grouped
            --  alternation, which the backends take whole.  Its branches
            --  are sequences like any other.  The group is copied, so a
            --  pattern the reader shares (left recursion's raw form) is
            --  not changed under it.
            declare
               G : constant Element_Access := new Element'(R.Pattern (1).all);
            begin
               Flatten (G.Items, To_String (R.Name), N, R.Whitespace);
               R.Pattern.Replace_Element (1, G);
            end;
         elsif Natural (R.Pattern.Length) = 1 then
            --  One element: `x = *y` is a list, `x = y` an alias.
            return;
         else
            Flatten (R.Pattern, To_String (R.Name), N, R.Whitespace);
         end if;
         Result.Replace_Element (J, R);
      end Lift_Rule;

      --  `expr = term '+' term` names one rule twice in one alternative.  A
      --  tree field is named after the rule it references and after nothing
      --  else, so the two references would collide on one field — which is
      --  why the backends used to refuse the shape.  The grammar is
      --  well-formed and the case is the canonical expression production, so
      --  instead of refusing it the second and later references become alias
      --  rules: `expr = term '+' term_2` with `term_2 = term`.  The first
      --  reference keeps the bare name, so no field that exists today moves,
      --  and the suffix follows the `<rule>_<n>` convention `Flatten` uses
      --  for the rules it lifts.  The alias resolves to the same type, so
      --  the two fields differ only in name.
      procedure Split_Repeats (J : Positive) is
         R : Rule := Result (J);

         --  How many elements before K in the same alternative (back to the
         --  last Alt, or the start) reference the same rule.  Counted on the
         --  original sequence, since rewriting replaces a reference by its
         --  alias.
         function Earlier (Orig : Element_Vectors.Vector; K : Positive;
                           Nm : Unbounded_String) return Natural is
            C : Natural := 0;
            I : Natural := K - 1;
         begin
            while I >= 1 loop
               exit when Orig (I).Kind = Alt;
               if Orig (I).Kind = Name and then Orig (I).Name = Nm then
                  C := C + 1;
               end if;
               I := I - 1;
            end loop;
            return C;
         end Earlier;

         procedure Walk (V : in out Element_Vectors.Vector) is
            Orig : constant Element_Vectors.Vector := V;
         begin
            for K in 1 .. Natural (Orig.Length) loop
               if Orig (K).Kind = Name then
                  declare
                     Occ : constant Natural := Earlier (Orig, K, Orig (K).Name);
                  begin
                     if Occ > 0 then
                        --  The (Occ + 1)-th reference: `term_2`, `term_3`, …,
                        --  bumped past any rule that already has the name.
                        declare
                           H      : Unbounded_String;
                           Suffix : Natural := Occ + 1;
                           P      : Element_Vectors.Vector;
                        begin
                           loop
                              H := To_Unbounded_String
                                (To_String (Orig (K).Name) & "_"
                                 & Img (Suffix));
                              exit when not Names.Contains (To_String (H));
                              Suffix := Suffix + 1;
                           end loop;
                           Names.Include (To_String (H));
                           if Length (Frame_Of (To_String (R.Name)).Slots) > 0 then
                              Set_Frame (To_String (H),
                                         (Slots  => Frame_Of (To_String (R.Name)).Slots,
                                          Arity  => Frame_Of (To_String (R.Name)).Arity,
                                          Shares => True));
                           end if;
                           P.Append
                             (new Element'(Kind => Name, Min => 1, Max => 1,
                                           Name => Orig (K).Name,
                                           Fold => False, Args => Orig (K).Args));
                           Result.Append
                             (Rule'(Name             => H,
                                    Pattern          => P,
                                    Leading_Comment  => Null_Unbounded_String,
                                    Trailing_Comment => Null_Unbounded_String,
                                    Jet_Code         => Null_Unbounded_String,
                                    Action_Code      => Null_Unbounded_String,
                                    Left_Bases       => 0,
                                    Whitespace       => R.Whitespace));
                           V.Replace_Element
                             (K, new Element'(Kind => Name, Min => 1, Max => 1,
                                              Name => H, Fold => False, Args => Null_Unbounded_String));
                           if Label_Of (Orig (K)) /= "" then
                              Set_Label (V (K), Label_Of (Orig (K)));
                           end if;
                        end;
                     end if;
                  end;
               elsif Orig (K).Kind = Group then
                  --  A group's branches are a scope of their own, and it is
                  --  copied so a shared pattern is not changed under it.
                  declare
                     G : constant Element_Access := new Element'(Orig (K).all);
                  begin
                     Walk (G.Items);
                     V.Replace_Element (K, G);
                     if Label_Of (Orig (K)) /= "" then
                        Set_Label (G, Label_Of (Orig (K)));
                     end if;
                  end;
               end if;
            end loop;
         end Walk;
      begin
         if R.Pattern.Is_Empty
           or else R.Jet_Code /= Null_Unbounded_String
         then
            return;
         end if;
         --  A char rule is a scanner, not a tree: the same character class
         --  twice (`string = DQUOTE *( … ) DQUOTE`) is the normal spelling
         --  and has no fields to collide.
         if Is_Char_Rule (Result, To_String (R.Name)) then
            return;
         end if;
         Walk (R.Pattern);
         Result.Replace_Element (J, R);
      end Split_Repeats;
   begin
      for R of Rules loop
         Names.Include (To_String (R.Name));
      end loop;
      for J in 1 .. Natural (Rules.Length) loop
         Lift_Rule (J);
      end loop;
      --  After lifting, and over the rules it made as well as the ones it
      --  was given, so the elements a lifted rule holds are seen too (the
      --  second `expression` of  1#( expression ":" expression )  is in one).
      declare
         J : Natural := 1;
      begin
         while J <= Natural (Result.Length) loop
            if not Runs_Emits (Result (J)) then
               Split_Repeats (J);
            end if;
            J := J + 1;
         end loop;
      end;
      return Result;
   end Lift;

   function Language return String is (To_String (Schema_Language));

   function Rollback_State return String is (To_String (Rollback_Text));

   procedure Set_Layout (Mode : String) is
   begin
      if Mode = "" then
         raise Parse_Error with "--layout= takes the name of a layout: ast, tape, or a directory of the layouts directory";
      end if;
      Layout_Text := To_Unbounded_String (Mode);
      Layout_Given := True;
   end Set_Layout;

   function Layout return String is (To_String (Layout_Text));

   --  The pieces in language Lang, joined with a newline.
   function Joined (Pieces : Piece_Vectors.Vector; Lang : String)
     return String
   is
      Buf : Unbounded_String;
   begin
      for P of Pieces loop
         if To_String (P.Lang) = Lang then
            if Buf /= Null_Unbounded_String then
               Append (Buf, ASCII.LF);
            end if;
            Append (Buf, P.Code);
         end if;
      end loop;
      return To_String (Buf);
   end Joined;

   function Preamble (Lang : String) return String is
     (Joined (Preamble_Pieces, Lang));

   function Epilogue (Lang : String) return String is
     (Joined (Epilogue_Pieces, Lang));

   function List_Override (Op : String) return String is
   begin
      if Op = "head" then
         return To_String (List_Head_Code);
      elsif Op = "entry" then
         return To_String (List_Entry_Code);
      elsif Op = "init" then
         return To_String (List_Init_Code);
      elsif Op = "append" then
         return To_String (List_Append_Code);
      elsif Op = "foreach" then
         return To_String (List_Foreach_Code);
      elsif Op = "first" then
         return To_String (List_First_Code);
      elsif Op = "next" then
         return To_String (List_Next_Code);
      elsif Op = "relink" then
         return To_String (List_Relink_Code);
      elsif Op = "key" then
         return To_String (List_Key_Code);
      elsif Op = "generate" then
         return To_String (List_Generate_Code);
      end if;
      return "";
   end List_Override;

   function Type_Prefix return String is (To_String (Type_Prefix_Code));

   function Statements return Boolean is (Statements_On);

   function Context_Count return Natural is (Natural (Context_Words.Length));
   function Context_Code return Boolean is (Ctx_Code);
   function Context_Name (K : Positive) return String is
     (To_String (Context_Words (K)));

   function Macros_Rule return String is (To_String (Macros_Name));

   function Includes_Rule return String is (To_String (Includes_Name));

   function Keyword_Table return Word_Vectors.Vector is (Keyword_Words);

   function Keywords_Apply return Boolean is
     (Words_Used or else not Keyword_Words.Is_Empty);

   function Core_Type_Name (Name : String) return Boolean is
     (Name in "str" | "atom" | "word" | "int" | "bool" | "flag"
      or else (Name'Length >= 2 and then Name (Name'First) in 'u' | 'i'
               and then (for all C of Name (Name'First + 1 .. Name'Last) => C in '0' .. '9')));

   function Keyword_Literal (Lit : String) return Boolean is
     (Keywords_Apply
      and then Lit'Length > 0
      and then Lit (Lit'First) in 'a' .. 'z' | 'A' .. 'Z' | '_'
      and then (Lit (Lit'Last) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' | '.'   --  what a word can end in: not `x<`
                or else Character'Pos (Lit (Lit'Last)) > 127)                             --  (a letter or accent of UTF-8)
      and then (Keyword_Table.Is_Empty or else Keyword_Table.Contains (Ada.Strings.Unbounded.To_Unbounded_String (Lit))));

   function Boundary_Literal (Lit : String) return Boolean is
     (not Keywords_Apply
      and then Lit'Length > 1
      and then Lit (Lit'First) in 'a' .. 'z' | 'A' .. 'Z' | '_'
      and then (Lit (Lit'Last) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' or else Character'Pos (Lit (Lit'Last)) > 127));

   function Uses_Boundary (Rules : Rule_Vectors.Vector) return Boolean is

      function Has (V : Element_Vectors.Vector) return Boolean is
      begin
         for E of V loop
            if (E.Kind = Literal and then Boundary_Literal (To_String (E.Lit)))
              or else (E.Kind = Group and then Has (E.Items))
              or else (E.Kind = Block and then Has (E.Look))
            then
               return True;
            end if;
         end loop;
         return False;
      end Has;
   begin
      return (for some R of Rules => R.Whitespace /= Null_Unbounded_String and then Has (R.Pattern));
   end Uses_Boundary;

   function Jet_Body (Name : String; T : Target) return String is
   begin
      if T = C_Target or else not Jets.Contains (Name) then
         return "";
      end if;
      declare
         E : constant Jet_Entry := Jets.Element (Name);
      begin
         return To_String (case T is
                              when Rust_Target => E.Rust,
                              when Zig_Target  => E.Zig,
                              when others      => E.Ada);
      end;
   end Jet_Body;

   function Except_Base (Name : String) return String is
     (if Except_Bases.Contains (Name) then Except_Bases.Element (Name) else "");

   function Except_Operand (Name : String) return String is
     (if Excepts.Contains (Name) then Excepts.Element (Name) else "");

   function Guard_Count return Natural is (Natural (Guards.Length));

   function Guard_Ranges (Id : Positive) return Guard_Range_Array is
      G : constant Guard_Set := Guards (Id);
      R : Guard_Range_Array (1 .. Natural (G.Ranges.Length));
   begin
      for K in R'Range loop
         R (K) := G.Ranges (K);
      end loop;
      return R;
   end Guard_Ranges;

   function Guard_Eoi (Id : Positive) return Boolean is (Guards (Id).Eoi);

   function Spelled (Name : String) return String is
     (if Bnf_Spellings.Contains (Name) then Bnf_Spellings.Element (Name)
      else Name);

   procedure Set_Ebnf (On : Boolean) is
   begin
      Ebnf_Mode := On;
      if On and then Flag_Dialect = Null_Unbounded_String then
         Flag_Dialect := To_Unbounded_String ("ebnf");
      end if;
   end Set_Ebnf;

   procedure Set_Dialect (Name : String) is
   begin
      if Name in "bnf" | "ebnf" | "abnf" | "ybnf" | "hbnf" then
         Flag_Dialect := To_Unbounded_String (Name);
      end if;
      if Name = "abnf" then
         Abnf_Mode := True;
      elsif Name = "ebnf" then
         Ebnf_Mode := True;
         Union_Bar_Mode := True;
      elsif Name in "bnf" | "ybnf" then
         Union_Bar_Mode := True;
      elsif Name /= "hbnf" then
         raise Parse_Error with
           "--dialect= takes bnf, ebnf, abnf, ybnf or hbnf";
      end if;
   end Set_Dialect;

   procedure Set_Abnf (On : Boolean) is
   begin
      Abnf_Mode := On;
      if On and then Flag_Dialect = Null_Unbounded_String then
         Flag_Dialect := To_Unbounded_String ("abnf");
      end if;
   end Set_Abnf;

   --  The names of the generated code (R678 to R684 of decision-register.md; CONTEXTS.md has no section for it): every character of a rule name that is not a letter, a digit,
   --  `_` or `-` becomes `_` (a run of them one `_`; a hyphen is a `_` in every backend already), and a name that needed that, or that is the
   --  same as another when both are folded to one case (the output languages differ in what they fold, and a `_` is dropped by some), gets a global counter as its suffix, in the
   --  order the names first appear: `_1` for the first such name, `_100` for the hundredth.  Then the prefix (`hyper_`) is put on.
   package Mangle_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type => String, Element_Type => String, Hash => Ada.Strings.Hash, Equivalent_Keys => "=");
   Mangled_Names : Mangle_Maps.Map;

   --  A name that needs no counter: letters, digits, `_` and `-` (R684: a hyphen is a plain `_` in the generated code, as it was, so the
   --  native code of a grammar that names `quoted_key` for the rule `quoted-key` goes on working)
   function Is_Plain_Name (S : String) return Boolean is
     (S'Length > 0 and then S (S'First) not in '0' .. '9' | '-'
      and then (for all C of S => C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-'));

   --  S with each run of characters that are not letters, digits or `_` made one `_`
   function Clean_Name (S : String) return String is
      Buf : Unbounded_String;
      Odd : Boolean := False;
   begin
      for C of S loop
         if C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' then
            Append (Buf, C);
            Odd := False;
         elsif not Odd then
            Append (Buf, '_');
            Odd := True;
         end if;
      end loop;
      declare
         R : constant String := To_String (Buf);
      begin
         if R'Length = 0 or else R (R'First) in '0' .. '9' then
            return "n_" & R;
         end if;
         return R;
      end;
   end Clean_Name;

   --  the spelling two names must not share: letters folded to one case and `_` dropped
   function Fold_Key (S : String) return String is
      Buf : Unbounded_String;
   begin
      for C of S loop
         if C /= '_' then
            Append (Buf, Ada.Characters.Handling.To_Lower (C));
         end if;
      end loop;
      return To_String (Buf);
   end Fold_Key;

   procedure Note_Rule_Names (Rules : Rule_Vectors.Vector) is
      package Count_Maps is new Ada.Containers.Indefinite_Hashed_Maps
        (Key_Type => String, Element_Type => Natural, Hash => Ada.Strings.Hash, Equivalent_Keys => "=");
      Folds : Count_Maps.Map;
      Used  : Path_Sets.Set;
      Next  : Natural := 1;
   begin
      Emitted_Rules.Clear;
      Mangled_Names.Clear;
      for R of Rules loop
         Emitted_Rules.Include (To_String (R.Name));
      end loop;
      --  how many names share each folded spelling
      for N of Emitted_Rules loop
         if not Is_Core_Name (N) and then N /= "ws" then
            declare
               K : constant String := Fold_Key (Clean_Name (N));
            begin
               Folds.Include (K, (if Folds.Contains (K) then Folds.Element (K) + 1 else 1));
               if Is_Plain_Name (N) then
                  Used.Include (N);
               end if;
            end;
         end if;
      end loop;
      for R of Rules loop
         declare
            N : constant String := To_String (R.Name);
         begin
            if not Is_Core_Name (N) and then N /= "ws" and then not Mangled_Names.Contains (N)
              and then (not Is_Plain_Name (N) or else Folds.Element (Fold_Key (Clean_Name (N))) > 1)
            then
               loop
                  declare
                     M : constant String := Clean_Name (N) & "_" & Ada.Strings.Fixed.Trim (Natural'Image (Next), Ada.Strings.Both);
                  begin
                     Next := Next + 1;
                     if not Used.Contains (M) and then not Folds.Contains (Fold_Key (M)) then
                        Mangled_Names.Include (N, M);
                        Used.Include (M);
                        exit;
                     end if;
                  end;
               end loop;
            end if;
         end;
      end loop;
   end Note_Rule_Names;

   --  The generated spelling of rule name S before the language's own conventions (case, `_`) and before the prefix
   function Mangled (S : String) return String is
     (if Mangled_Names.Contains (S) then Mangled_Names.Element (S) else S);

   --  `hyper_` is the prefix of hbnf's own dialect (HyperBNF); the other notations keep the prefix of their name, as they had:
   --  `bnf_`, `ebnf_`, `abnf_`, `ybnf_`.  A grammar that names no dialect is HyperBNF.
   function Dialect_Prefix return String is
      D : constant String :=
        (if Flag_Dialect /= Null_Unbounded_String then To_String (Flag_Dialect)
         elsif File_Dialect /= Null_Unbounded_String then To_String (File_Dialect)
         else "hbnf");
   begin
      return (if D = "hbnf" then "hyper_" else D & "_");
   end Dialect_Prefix;

   function Prefixed (S : String) return String is
      M : constant String := Mangled (S);
   begin
      if No_Name_Prefix or else Flag_No_Prefix
        or else Is_Core_Name (S) or else S = "ws"
        or else not Emitted_Rules.Contains (S)
      then
         return M;
      end if;
      --  a grammar's own `prefix "x_"` replaces the prefix (the emitters put it on the types), and `prefix none` takes it off
      if Type_Prefix_Code /= Null_Unbounded_String then
         return M;
      end if;
      return Dialect_Prefix & M;
   end Prefixed;

   function Name_Prefix return String is
   begin
      if No_Name_Prefix or else Flag_No_Prefix then
         return "";
      elsif Type_Prefix_Code /= Null_Unbounded_String then
         return To_String (Type_Prefix_Code);
      end if;
      return Dialect_Prefix;
   end Name_Prefix;

   procedure Set_Root (Name : String) is
   begin
      Root_Rule := To_Unbounded_String (Name);
   end Set_Root;

   procedure Set_Type_Prefix (Prefix : String) is
   begin
      if Prefix = "none" then
         Flag_No_Prefix := True;
         return;
      end if;
      if not Valid_Prefix (Prefix) then
         raise Parse_Error with "--prefix: not a C identifier prefix: " & Prefix;
      end if;
      Type_Prefix_Code := To_Unbounded_String (Prefix);
   end Set_Type_Prefix;

end HBNF_Grammar;
