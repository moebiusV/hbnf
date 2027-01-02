pragma Ada_2022;

with Ada.Calendar;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Interfaces.C;
with Interfaces.C.Strings;
with System;
with HBNF_Template;
with HBNF_Grammar;
with HBNF_Lookahead;
with HBNF_Shape;
with HBNF_Compilable;
with HBNF_Tree_Sitter;
with HBNF_C;
with HBNF_Revision;
with HBNF_IR;
with HBNF_Layout;
with HBNF_Rust;
with HBNF_Zig;
with HBNF_Ada;
with HBNF_Wire.C;
with HBNF_Wire.Lower;
with HBNF_Wire.Rust;
with HBNF_Wire.Zig;
with HBNF_Wire.Ada_Lang;

--  hbnf: read a schema and emit a self-contained parser (declarations +
--  lexer + parser) in the chosen backend language.
--
--    hbnf schema.hbnf --backend=c|rust|zig|ada|tree-sitter [--package=NAME] [--root=RULE] [--abnf] [--idref] [--compare]
--
--  c/rust/zig print one compilable file to stdout; ada prints the parent
--  package spec, then the child package spec+body (split them apart yourself).
--  --abnf reads every file as RFC 5234 reads ABNF: nothing is skipped between
--  a rule's elements and a string is case-insensitive, so an RFC's text
--  compiles as pasted.
--  --root=RULE starts the grammar at that rule instead of the first one, so a
--  collected ABNF (an RFC's appendix) can generate a parser for any of its rules.
--  --idref (C only) adds an id-ref serializer and rebuild side, for a privsep
--  (imsg) consumer: the tree cross-references by id instead of pointer.
--  --compare (C only) appends the deep-compare walk (compare_tree), for
--  byte-identity checks between two parses.
procedure Hbnf is

   use Ada.Strings.Unbounded;

   Started      : constant Ada.Calendar.Time := Ada.Calendar.Clock;
   Timing       : constant Boolean :=
     Ada.Environment_Variables.Exists ("HBNF_TIMING");
   --  HBNF_TIMING=1: say on standard error how long each stage took.
   procedure Lap (What : String) is
      use type Ada.Calendar.Time;
   begin
      if Timing then
         Ada.Text_IO.Put_Line
           (Ada.Text_IO.Standard_Error,
            "hbnf: " & What & " at"
            & Integer'Image (Integer (Float (Ada.Calendar.Clock - Started) * 1000.0))
            & " ms");
      end if;
   end Lap;

   Backend      : Unbounded_String := To_Unbounded_String ("c");
   Ir_Dump      : Boolean := False;
   --  --backend=ir: the grammar is prepared and checked as for C (the IR carries what C does), and the Parser IR is printed in place of the C.
   Package_Name : Unbounded_String := To_Unbounded_String ("Schema");
   Schema_Path  : Unbounded_String;
   Header_File : Unbounded_String;   --  --header=FILE (C)
   Template_Dir : Unbounded_String;
   Layouts_Dir  : Unbounded_String;
   Idref        : Boolean := False;
   Tree_Tools   : Boolean := False;   --  --writer or --ast: they walk the tree
   Compare      : Boolean := False;
   Forks        : Boolean := False;
   Lint         : Boolean := False;   --  --lint given
   Compact      : Boolean := True;
   No_Overlay   : Boolean := False;
   Views        : Boolean := False;   --  --views given
   No_Views     : Boolean := False;   --  --no-views given
   Ts_Conflicts : Unbounded_String;
   Ts_Ordered   : Boolean := False;
   Ts_Scanner   : Unbounded_String;
   Quiet        : Boolean := False;
   Prefix       : Unbounded_String;

   --  The directory the .tmpl templates load from: --templates=DIR, else the
   --  first XDG data dir that holds a hbnf/ subdirectory -- $XDG_DATA_HOME or
   --  ~/.local/share, then each $XDG_DATA_DIRS entry (/usr/local/share and
   --  /usr/share by default).  "" when none is found.
   function Template_Directory return String is
      use type Ada.Directories.File_Kind;

      function Env (Name : String) return String is
      begin
         if Ada.Environment_Variables.Exists (Name) then
            return Ada.Environment_Variables.Value (Name);
         end if;
         return "";
      end Env;

      function Is_Dir (Path : String) return Boolean is
      begin
         return Ada.Directories.Exists (Path)
           and then Ada.Directories.Kind (Path) = Ada.Directories.Directory;
      exception
         when others => return False;
      end Is_Dir;

      Xdg_Home : constant String := Env ("XDG_DATA_HOME");
      Xdg_Dirs : constant String := Env ("XDG_DATA_DIRS");
      Home     : constant String := Env ("HOME");
      Tmpl_Env : constant String := Env ("HBNF_TEMPLATES");
      Data_Home : constant String :=
        (if Xdg_Home /= "" then Xdg_Home
         elsif Home /= "" then Home & "/.local/share" else "");
      Data_Dirs : constant String :=
        (if Xdg_Dirs /= "" then Xdg_Dirs
         else "/usr/local/share:/usr/share");
      Start : Natural := Data_Dirs'First;
   begin
      if Template_Dir /= Null_Unbounded_String then
         return To_String (Template_Dir);
      end if;
      if Tmpl_Env /= "" then
         return Tmpl_Env;
      end if;
      if Data_Home /= "" and then Is_Dir (Data_Home & "/hbnf") then
         return Data_Home & "/hbnf";
      end if;
      for I in Data_Dirs'Range loop
         if I = Data_Dirs'Last or else Data_Dirs (I) = ':' then
            declare
               Last : constant Natural :=
                 (if I = Data_Dirs'Last then Data_Dirs'Last else I - 1);
               D    : constant String := Data_Dirs (Start .. Last);
            begin
               if D /= "" and then Is_Dir (D & "/hbnf") then
                  return D & "/hbnf";
               end if;
            end;
            Start := I + 1;
         end if;
      end loop;
      return "";
   end Template_Directory;

   --  The directory of the layouts (layouts/NAME/layout.hbnf): --layouts=DIR, else $HBNF_LAYOUTS, else
   --  `layouts` beside the template directory (a source tree), else inside it (an installed data directory).
   function Layouts_Directory (Templates : String) return String is
      use type Ada.Directories.File_Kind;
      function Is_Dir (Path : String) return Boolean is
        (Ada.Directories.Exists (Path)
         and then Ada.Directories.Kind (Path) = Ada.Directories.Directory);
   begin
      if Layouts_Dir /= Null_Unbounded_String then
         return To_String (Layouts_Dir);
      elsif Ada.Environment_Variables.Exists ("HBNF_LAYOUTS") then
         return Ada.Environment_Variables.Value ("HBNF_LAYOUTS");
      end if;
      declare
         Parent : constant String :=
           Ada.Directories.Containing_Directory (Ada.Directories.Full_Name (Templates));
      begin
         if Is_Dir (Parent & "/layouts") then
            return Parent & "/layouts";
         end if;
      end;
      return Templates & "/layouts";
   exception
      when others => return Templates & "/layouts";
   end Layouts_Directory;

   Version : constant String := "0.8.0";

   --  The command line is read by the parser hbnf makes of grammars/hbnf-cli.hbnf (cli/hbnf-cli.c, C, linked in): it gives back one string for each
   --  argument, an option as `--name` or `--name=value` and an operand as it stands.
   function Cli_Parse
     (Joined : System.Address; Len : Interfaces.C.size_t; Err : System.Address;
      Err_Len : Interfaces.C.size_t; Arg : access Interfaces.C.size_t) return Interfaces.C.int
     with Import, Convention => C, External_Name => "hbnf_cli_parse";
   function Cli_Count return Interfaces.C.size_t
     with Import, Convention => C, External_Name => "hbnf_cli_count";
   function Cli_Item (I : Interfaces.C.size_t) return Interfaces.C.Strings.chars_ptr
     with Import, Convention => C, External_Name => "hbnf_cli_item";

   procedure Usage is
   begin
      Ada.Text_IO.Put_Line
        ("usage: hbnf <schema.hbnf> --backend=c|rust|zig|ada|tree-sitter|ir [--package=NAME] [--root=RULE] [--dialect=NAME]"
         & " [--abnf] [--ebnf] [--prefix=NAME_]"
         & " [--layout=ast|tape|tailq|rb|NAME] [--layouts=DIR] [--templates=DIR]"
         & " [--idref] [--ast] [--ast-tools] [--paths] [--spans] [--parents] [--writer] [--compare] [--header=FILE]"
         & " [--forks] [--quiet-forks] [--run-params|--expand-params]"
         & " [--no-compact] [--no-views] [--no-factor] [--no-tail-loop] [--no-ladder] [--no-unwind] [--no-overlay] [--unwind] [--overlay] [--lint] [--werror]"
         & " [--ts-conflicts=a,b;c,d] [--ts-ordered] [--ts-scanner=FILE]" & " | hbnf -v | --version");
   end Usage;

   --  --lint: the parser hbnf writes is strict C17, so a GNU form outside its strings and comments is the grammar's own C
   procedure Note_GNU (C : String) is
      I            : Positive := C'First;
      Expr, Typeof : Boolean := False;

      function At_I (Mark : String) return Boolean is
        (I + Mark'Length - 1 <= C'Last and then C (I .. I + Mark'Length - 1) = Mark);
   begin
      while I <= C'Last loop
         if C (I) in '"' | ''' then
            declare
               Quote : constant Character := C (I);
            begin
               I := I + 1;
               while I <= C'Last and then C (I) /= Quote and then C (I) /= ASCII.LF loop
                  I := I + (if C (I) = '\' then 2 else 1);
               end loop;
            end;
         elsif At_I ("/*") then
            while I < C'Last and then not At_I ("*/") loop
               I := I + 1;
            end loop;
         elsif At_I ("//") then
            while I < C'Last and then C (I) /= ASCII.LF loop
               I := I + 1;
            end loop;
         else
            Expr := Expr or else At_I ("({");
            Typeof := Typeof or else At_I ("__typeof__");
         end if;
         I := I + 1;
      end loop;
      if Expr or else Typeof then
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error,
           "hbnf: lint: the grammar's own C uses " & (if Expr then "a statement expression" else "__typeof__")
           & ": the parser is not strict C17 there");
      end if;
   end Note_GNU;

begin
   if Ada.Command_Line.Argument_Count = 0 then
      Usage;
      return;
   end if;

   declare
      use type Interfaces.C.int;
      Joined : Unbounded_String;     --  each argument followed by NUL, so the end of one is never in doubt
      Err    : aliased String (1 .. 512) := (others => Character'Val (0));
      Arg    : aliased Interfaces.C.size_t := 0;
   begin
      for I in 1 .. Ada.Command_Line.Argument_Count loop
         Append (Joined, Ada.Command_Line.Argument (I) & Character'Val (0));
      end loop;
      Append (Joined, Character'Val (0));
      declare
         Text : constant String := To_String (Joined);
      begin
         if Cli_Parse (Text'Address, Interfaces.C.size_t (Text'Length - 1), Err'Address, Err'Length, Arg'Access) /= 0 then
            Ada.Text_IO.Put_Line
              (Ada.Text_IO.Standard_Error,
               "hbnf: argument" & Interfaces.C.size_t'Image (Arg) & ": "
               & Err (1 .. Ada.Strings.Fixed.Index (Err, "" & Character'Val (0)) - 1));
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;
      end;
   end;

   for I in 0 .. Natural (Cli_Count) - 1 loop
      declare
         A : constant String := Interfaces.C.Strings.Value (Cli_Item (Interfaces.C.size_t (I)));
      begin
         if A = "-v" or else A = "--version" then
            Ada.Text_IO.Put_Line
              ("hbnf " & Version & (if HBNF_Revision.Value = "" then "" else " (" & HBNF_Revision.Value & ")"));
            return;
         elsif A = "-h" or else A = "--help" then
            Usage;
            return;
         elsif A'Length >= 10 and then A (1 .. 10) = "--backend=" then
            Backend := To_Unbounded_String (A (11 .. A'Last));
            if To_String (Backend) = "ir" then
               Ir_Dump := True;
               Backend := To_Unbounded_String ("c");
            end if;
         elsif A'Length >= 10 and then A (1 .. 10) = "--package=" then
            Package_Name := To_Unbounded_String (A (11 .. A'Last));
         elsif A'Length >= 7 and then A (1 .. 7) = "--root=" then
            HBNF_Grammar.Set_Root (A (8 .. A'Last));
         elsif A'Length >= 10 and then A (1 .. 10) = "--dialect=" then
            HBNF_Grammar.Set_Dialect (A (11 .. A'Last));
         elsif A = "--abnf" then
            HBNF_Grammar.Set_Abnf (True);
         elsif A = "--ebnf" then
            HBNF_Grammar.Set_Ebnf (True);
         elsif A = "--spans" then
            HBNF_IR.Set_Option ("spans");
         elsif A = "--parents" then
            HBNF_IR.Set_Option ("parents");
         elsif A'Length >= 14 and then A (1 .. 14) = "--ts-conflicts" then
            Ts_Conflicts := To_Unbounded_String
              ((if A'Length > 15 and then A (15) = '=' then A (16 .. A'Last) else ""));
         elsif A = "--ts-ordered" then
            Ts_Ordered := True;
         elsif A'Length >= 13 and then A (1 .. 13) = "--ts-scanner=" then
            Ts_Scanner := To_Unbounded_String (A (14 .. A'Last));
         elsif A = "--expand-params" then
            HBNF_Grammar.Set_Params_Mode (HBNF_Grammar.Expand);
         elsif A = "--run-params" then
            HBNF_Grammar.Set_Params_Mode (HBNF_Grammar.Run);
         elsif A = "--forks" then
            Forks := True;
            HBNF_C.Set_Choice (False);
         elsif A = "--compact" then
            Compact := True;
         elsif A = "--lint" then
            Lint := True;
            HBNF_Grammar.Set_Lint (True);
         elsif A = "--no-tail-loop" then
            HBNF_Grammar.Set_Tail_Loop (False);
         elsif A = "--no-factor" then
            HBNF_Lookahead.Set_Factoring (False);
         elsif A = "--no-ladder" then
            HBNF_C.Set_Ladder (False);
         elsif A = "--no-unwind" then
            HBNF_C.Set_Unwind (False);
         elsif A = "--no-overlay" then
            No_Overlay := True;
            HBNF_C.Set_Overlay (False);
         elsif A'Length > 14 and then A (A'First .. A'First + 13) = "--overlay-min=" then
            HBNF_C.Set_Overlay_Min (Natural'Value (A (A'First + 14 .. A'Last)));
         elsif A = "--overlay" then
            HBNF_C.Set_Overlay (True, Force => True);
         elsif A = "--unwind" then
            HBNF_C.Set_Unwind (True);
         elsif A = "--no-compact" then
            Compact := False;
         elsif A = "--views" then
            Views := True;
         elsif A = "--no-views" then
            No_Views := True;
         elsif A = "--quiet-forks" then
            Quiet := True;
         elsif A = "--paths" then
            HBNF_C.Set_Paths (True);
         elsif A = "--ast-tools" then
            HBNF_IR.Set_Option ("ast-tools");
         elsif A = "--ast" then
            Tree_Tools := True;
            HBNF_IR.Set_Option ("ast");
         elsif A = "--writer" then
            Tree_Tools := True;
            HBNF_IR.Set_Option ("writer");
         elsif A = "--idref" then
            Idref := True;
            HBNF_C.Set_Choice (False);
         elsif A = "--compare" then
            Compare := True;
            HBNF_C.Set_Choice (False);
         elsif A = "--werror" then
            HBNF_Grammar.Set_Werror (True);
         elsif A'Length >= 9 and then A (1 .. 9) = "--layout=" then
            HBNF_Grammar.Set_Layout (A (10 .. A'Last));
         elsif A'Length >= 9 and then A (1 .. 9) = "--header=" then
            Header_File := To_Unbounded_String (A (10 .. A'Last));
            HBNF_C.Set_Header (True);
         elsif A'Length >= 9 and then A (1 .. 9) = "--prefix=" then
            Prefix := To_Unbounded_String (A (10 .. A'Last));
         elsif A'Length >= 12 and then A (1 .. 12) = "--templates=" then
            Template_Dir := To_Unbounded_String (A (13 .. A'Last));
         elsif A'Length >= 10 and then A (1 .. 10) = "--layouts=" then
            Layouts_Dir := To_Unbounded_String (A (11 .. A'Last));
         elsif A (A'First) /= '-' then
            Schema_Path := To_Unbounded_String (A);
         end if;
      end;
   end loop;

   if Schema_Path = Null_Unbounded_String then
      Usage;
      return;
   end if;

   declare
      Dir : constant String := Template_Directory;
   begin
      if Dir = "" then
         Ada.Text_IO.Put_Line
           (Ada.Text_IO.Standard_Error,
            "hbnf: no template directory found; use --templates=DIR");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      HBNF_Template.Load (Dir);
      HBNF_Grammar.Set_Layout_Dir (Layouts_Directory (Dir));
   end;

   --  One schema per run, so the warning count starts clean.  A process that
   --  reads several schemas calls Reset_Warnings between them; the reader does
   --  not do it itself, because Parse_File recurses for includes and a reset
   --  there would drop the including file's warnings and re-arm its
   --  once-per-file keys.
   HBNF_Grammar.Reset_Warnings;

   --  The C, Rust, Zig and Ada backends scan a rule of characters that holds a lookahead or repeats a group
   --  (the Iter atom); tree-sitter and the rest read it a character at a time, as before.
   HBNF_Grammar.Set_Scan_Look (To_String (Backend) in "c" | "rust" | "zig" | "ada");
   --  A run of 32 or more single-code-point branches (a Unicode class) is one class in the C backend, which reads more than two ranges of one.
   HBNF_Compilable.Set_Class_Merge (if To_String (Backend) = "c" then 32 else 0);

   --  A grammar whose first rule holds bit fields (RFCPLAN.md step 7b) goes to
   --  the wire emitters; the text rules it keeps (those `bitsof` names) are
   --  read from the same grammar.
   declare
      Parsed : constant HBNF_Grammar.Rule_Vectors.Vector :=
        HBNF_Grammar.Parse_File (To_String (Schema_Path));

      --  A first text rule that only names a bit rule (`doc = segwit`).
      function Alias_Root return Boolean is
         use type HBNF_Grammar.Element_Kind;
      begin
         if Parsed.Is_Empty or else Natural (Parsed.First_Element.Pattern.Length) /= 1
         then
            return False;
         end if;
         declare
            E : constant HBNF_Grammar.Element_Access :=
              Parsed.First_Element.Pattern (1);
         begin
            return E.Kind = HBNF_Grammar.Name and then E.Min = 1 and then E.Max = 1
              and then (for some W of HBNF_Grammar.Wire_Rules =>
                          To_String (W.Name) = To_String (E.Name));
         end;
      end Alias_Root;
   begin
      if Header_File /= Null_Unbounded_String and then To_String (Backend) /= "c" then
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "hbnf: --header is for the C backend");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      if Forks and then To_String (Backend) /= "c" then
         Ada.Text_IO.Put_Line
           (Ada.Text_IO.Standard_Error,
            "hbnf: --forks is C only so far (" & To_String (Backend)
            & " follows; RFCPLAN.md decision 14)");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      --  Compact nodes are a mark in the type tree (`partial`), which the layout `nocompact` takes away; C also keeps, for the
      --  allocation of a field that breaks a cycle, whether the compact form is wanted.
      HBNF_C.Set_Compact (Compact and then not Forks);
      HBNF_C.Set_Forks (Forks, Quiet);
      HBNF_Compilable.Allow_Shadowing (Forks);
      if HBNF_Grammar.Uses_Backref
        and then To_String (Backend) not in "c" | "tree-sitter" | "rust" | "zig" | "ada"
      then
         Ada.Text_IO.Put_Line
           (Ada.Text_IO.Standard_Error,
            "hbnf: a grammar with `as` / `$K` can be emitted in C so far ("
            & To_String (Backend) & " follows; RFCPLAN.md, W-grammars)");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      if HBNF_Grammar.Context_Count > 0
        and then To_String (Backend) not in "c" | "rust" | "zig" | "ada" | "tree-sitter"
      then
         Ada.Text_IO.Put_Line
           (Ada.Text_IO.Standard_Error,
            "hbnf: a grammar with `context` can be emitted in C so far ("
            & To_String (Backend) & " follows; RFCPLAN.md decision 13)");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      if HBNF_Grammar.Uses_Frames
        and then (To_String (Backend) not in "c" | "rust" | "zig" | "ada" or else Tree_Tools
                  or else Idref or else Forks or else Compare)
      then
         Ada.Text_IO.Put_Line
           (Ada.Text_IO.Standard_Error,
            "hbnf: a grammar with parameters that are numbers worked out while "
            & "parsing (`k in 0..`, `%spaces`, `%col`) can be emitted in C, Rust, Zig "
            & "and Ada so far, without --writer, --ast, --idref, --forks or --compare ("
            & To_String (Backend) & " follows; RFCPLAN.md, W-grammars)");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      --  A string in the C tree is a slice of the input, unless the tool that reads the tree
      --  needs it copied (the writer, AST, id-ref,
      --  fork and compare tools read the strings as C strings).  --views asks for the slices
      --  and says so if they cannot be; --no-views asks for the copies.
      declare
         Cannot : constant Boolean :=
           To_String (Backend) /= "c" or else Tree_Tools or else Idref or else Forks
           or else Compare or else HBNF_Grammar.Statements
           or else not HBNF_Grammar.Wire_Rules.Is_Empty
           or else HBNF_Grammar.Context_Code
           or else HBNF_C.Needs_Copies;
      begin
         if Views and then Cannot then
            Ada.Text_IO.Put_Line
              (Ada.Text_IO.Standard_Error,
               "hbnf: --views (strings that are slices of the input) is for the C backend, "
               & "without --writer, --ast, --ast-tools, --idref, --forks or --compare, and for grammars without bit fields or `context`, so far");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;
         HBNF_C.Set_Views (not Cannot and then not No_Views);
      end;
      if Ir_Dump and then not HBNF_Grammar.Wire_Rules.Is_Empty then
         --  a grammar with bit fields: its rules as read (the wire emitters take the bit rules from them)
         Ada.Text_IO.Put
           (HBNF_IR.Image (HBNF_IR.Dump (Parsed)));
         return;
      end if;
      if HBNF_Grammar.Wire_Root then
         if To_String (Backend) not in "c" | "rust" | "zig" | "ada" then
            Ada.Text_IO.Put_Line
              (Ada.Text_IO.Standard_Error,
               "hbnf: a grammar of bit fields can be emitted in C, Rust, Zig and Ada "
               & "so far (" & To_String (Backend)
               & " follows; RFCPLAN.md step 7b)");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;
         declare
            G : constant HBNF_Wire.Grammar :=
              HBNF_Wire.Lower.Lower
                (HBNF_Grammar.Wire_Rules, Parsed, To_String (Schema_Path));
            Out_Text : constant String :=
              (if To_String (Backend) = "rust" then HBNF_Wire.Rust.Emit (G)
               elsif To_String (Backend) = "zig" then HBNF_Wire.Zig.Emit (G)
               elsif To_String (Backend) = "ada" then
                  HBNF_Wire.Ada_Lang.Emit (G, To_String (Package_Name))
               else HBNF_Wire.C.Emit (G));
         begin
            Ada.Text_IO.Put (Out_Text);
         end;
         return;
      end if;
      --  Text rules that hold bit rules: the C text parser reads the bit rules
      --  too, from its own state.
      if not HBNF_Grammar.Wire_Rules.Is_Empty
        and then To_String (Backend) = "zig"
        and then not Alias_Root
      then
         declare
            G : constant HBNF_Wire.Grammar :=
              HBNF_Wire.Lower.Lower
                (HBNF_Grammar.Wire_Rules, Parsed, To_String (Schema_Path));
            Types, Code, Walks : Unbounded_String;
         begin
            for N of HBNF_Wire.Walk_Set (G) loop
               Append (Walks, (if Length (Walks) > 0 then " " else "") & To_String (N));
            end loop;
            HBNF_Wire.Zig.Emit_Hosted (G, Types, Code);
            HBNF_Zig.Set_Hosted (To_String (Types), To_String (Code), To_String (Walks));
         end;
      elsif not HBNF_Grammar.Wire_Rules.Is_Empty
        and then To_String (Backend) = "ada"
        and then not Alias_Root
      then
         declare
            G : constant HBNF_Wire.Grammar :=
              HBNF_Wire.Lower.Lower
                (HBNF_Grammar.Wire_Rules, Parsed, To_String (Schema_Path));
            Types, Spec, Withs, Code, Walks : Unbounded_String;
         begin
            for N of HBNF_Wire.Walk_Set (G) loop
               Append (Walks, (if Length (Walks) > 0 then " " else "")
                       & To_String (N) & "="
                       & HBNF_Wire.Ada_Lang.Walk_Proc (To_String (N)));
            end loop;
            HBNF_Wire.Ada_Lang.Emit_Hosted
              (G, To_String (Package_Name), Types, Spec, Withs, Code);
            HBNF_Ada.Set_Hosted
              (To_String (Types), To_String (Spec), To_String (Withs),
               To_String (Code), To_String (Walks));
         end;
      elsif not HBNF_Grammar.Wire_Rules.Is_Empty
        and then To_String (Backend) = "rust"
        and then not Alias_Root
      then
         declare
            G : constant HBNF_Wire.Grammar :=
              HBNF_Wire.Lower.Lower
                (HBNF_Grammar.Wire_Rules, Parsed, To_String (Schema_Path));
            Types, Code, Walks : Unbounded_String;
         begin
            for N of HBNF_Wire.Walk_Set (G) loop
               Append (Walks, (if Length (Walks) > 0 then " " else "") & To_String (N));
            end loop;
            HBNF_Wire.Rust.Emit_Hosted (G, Types, Code);
            HBNF_Rust.Set_Hosted (To_String (Types), To_String (Code), To_String (Walks));
         end;
      elsif not HBNF_Grammar.Wire_Rules.Is_Empty
        and then To_String (Backend) in "rust" | "zig" | "ada"
      then
         --  The one text form these backends read: a first rule that only
         --  names a bit rule (`doc = segwit`), whose words `bitsof` reads.
         declare
            Root : constant HBNF_Grammar.Rule := Parsed.First_Element;
            Ok   : Boolean := Natural (Root.Pattern.Length) = 1;
         begin
            if Ok then
               declare
                  use type HBNF_Grammar.Element_Kind;
                  E : constant HBNF_Grammar.Element_Access := Root.Pattern (1);
               begin
                  Ok := E.Kind = HBNF_Grammar.Name and then E.Min = 1
                    and then E.Max = 1
                    and then (for some W of HBNF_Grammar.Wire_Rules =>
                                To_String (W.Name) = To_String (E.Name));
               end;
            end if;
            if not Ok then
               Ada.Text_IO.Put_Line
                 (Ada.Text_IO.Standard_Error,
                  "hbnf: a grammar with text rules and bit rules together can "
                  & "be emitted in C so far; " & To_String (Backend) & " reads "
                  & "a first rule that only names a bit rule (`doc = segwit`), "
                  & "with the text read by `bitsof` (RFCPLAN.md step 7b)");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            declare
               G : constant HBNF_Wire.Grammar :=
                 HBNF_Wire.Rooted
                   (HBNF_Wire.Lower.Lower
                      (HBNF_Grammar.Wire_Rules, Parsed, To_String (Schema_Path)),
                    Ada.Strings.Fixed.Translate
                      (To_String (Root.Pattern (1).Name),
                       Ada.Strings.Maps.To_Mapping ("-", "_")));
            begin
               Ada.Text_IO.Put
                 (if To_String (Backend) = "rust" then HBNF_Wire.Rust.Emit (G)
                  elsif To_String (Backend) = "zig" then HBNF_Wire.Zig.Emit (G)
                  else HBNF_Wire.Ada_Lang.Emit (G, To_String (Package_Name)));
            end;
            return;
         end;
      end if;
      if not HBNF_Grammar.Wire_Rules.Is_Empty
        and then To_String (Backend) not in "zig" | "ada" | "rust"
      then
         if To_String (Backend) /= "c" then
            Ada.Text_IO.Put_Line
              (Ada.Text_IO.Standard_Error,
               "hbnf: a grammar with text rules and bit rules together can "
               & "be emitted in C so far (" & To_String (Backend)
               & " follows; RFCPLAN.md step 7b)");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;
         declare
            G : constant HBNF_Wire.Grammar :=
              HBNF_Wire.Lower.Lower
                (HBNF_Grammar.Wire_Rules, Parsed, To_String (Schema_Path));
            Types, Code : Unbounded_String;
         begin
            HBNF_Wire.C.Emit_Hosted (G, Types, Code);
            HBNF_C.Set_Hosted
              (To_String (Types), To_String (Code),
               Actions => (for some R of G.Rules =>
                             R.Action /= Null_Unbounded_String));
            if HBNF_Wire.Shift_Note /= Null_Unbounded_String then
               Ada.Text_IO.Put_Line
                 (Ada.Text_IO.Standard_Error,
                  "hbnf: note: " & To_String (HBNF_Wire.Shift_Note));
            end if;
         end;
      end if;
   end;

   declare
      --  The rules the parser uses, with what the backends do not take
      --  inside a sequence given a rule of its own.
      Rules : constant HBNF_Grammar.Rule_Vectors.Vector :=
        HBNF_Grammar.Lift
          (HBNF_Grammar.Reachable
             (HBNF_Grammar.Parse_File (To_String (Schema_Path))));
      B     : constant String := To_String (Backend);
      --  tree-sitter reads the grammar as written (a group is a group), not
      --  with the groups lifted into rules of their own.
      Raw   : constant HBNF_Grammar.Rule_Vectors.Vector :=
        (if B = "tree-sitter"
         then HBNF_Grammar.Reachable
                (HBNF_Grammar.Parse_File (To_String (Schema_Path)))
         else Rules);
      Output : Unbounded_String;

      --  The grammar's name for tree-sitter: --package=, else the file's.
      function Language return String is
         P : constant String := To_String (Schema_Path);
         First : Natural := P'First;
         Last  : Natural := P'Last;
      begin
         if Package_Name /= To_Unbounded_String ("Schema") then
            return To_String (Package_Name);
         end if;
         for K in P'Range loop
            if P (K) = '/' then
               First := K + 1;
            end if;
         end loop;
         for K in reverse First .. P'Last loop
            if P (K) = '.' then
               Last := K - 1;
               exit;
            end if;
         end loop;
         declare
            R : String := P (First .. Last);
         begin
            for C of R loop
               if C not in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' then
                  C := '_';
               end if;
            end loop;
            return R;
         end;
      end Language;

      procedure Put (S : String) is
      begin
         Append (Output, S);
      end Put;

      procedure Put_Line (S : String) is
      begin
         Append (Output, S & ASCII.LF);
      end Put_Line;
   begin
      if Prefix /= Null_Unbounded_String then
         HBNF_Grammar.Set_Type_Prefix (To_String (Prefix));
      end if;
      HBNF_Grammar.Note_Rule_Names (Rules);
      if HBNF_Grammar.Uses_Switch then
         if B = "tree-sitter" then
            raise HBNF_Grammar.Parse_Error with
              "this grammar switches grammars (`=> grammar(...)`), and tree-sitter has one "
              & "fixed set of rules and one `extras`; a switch would need an external "
              & "scanner that keeps the current grammar, which hbnf does not generate yet";
         end if;
      end if;
      if B /= "tree-sitter" then
         declare
            --  The layouts of the types (layouts/): the flags that change the shape of a type choose which rewrites run.
            Types : HBNF_IR.Node_Access := HBNF_IR.Program_Types (Rules);
            Plain : Boolean := True;
         begin
            if not Compact or else (B = "c" and then Forks) then
               Types := HBNF_Layout.Apply ("nocompact", Types);
               Plain := False;
            end if;
            if No_Overlay then
               Types := HBNF_Layout.Apply ("nooverlay", Types);
               Plain := False;
            end if;
            if Plain then
               Types := HBNF_Layout.Apply ("ast", Types);
            end if;
            HBNF_IR.Install_Program (Rules, Types);
         end;
         HBNF_Compilable.Check (Rules, B);
         if B = "c" then
            HBNF_Compilable.Check_Names (Rules, B, HBNF_Shape.C_Name'Access);
         elsif B = "rust" then
            HBNF_Compilable.Check_Names (Rules, B, HBNF_Rust.Type_Key'Access);
         elsif B = "zig" then
            HBNF_Compilable.Check_Names (Rules, B, HBNF_Zig.Type_Key'Access);
         elsif B = "ada" then
            HBNF_Compilable.Check_Names (Rules, B, HBNF_Ada.Type_Key'Access);
         end if;
      end if;
      if B = "tree-sitter" then
         Put (HBNF_Tree_Sitter.Emit
                (Raw, Language, To_String (Ts_Conflicts), Ts_Ordered,
                 Scanner => Ts_Scanner /= Null_Unbounded_String));
         if Ts_Scanner /= Null_Unbounded_String
           and then HBNF_Tree_Sitter.Scanner_Source'Length > 0
         then
            declare
               F : Ada.Text_IO.File_Type;
            begin
               Ada.Text_IO.Create (F, Ada.Text_IO.Out_File, To_String (Ts_Scanner));
               Ada.Text_IO.Put (F, HBNF_Tree_Sitter.Scanner_Source);
               Ada.Text_IO.Close (F);
            end;
         end if;
      elsif B = "c" and then Ir_Dump then
         --  the Parser IR of the rules (hbnf-ir(5)), as S-expressions
         Put (HBNF_IR.Image (HBNF_IR.Dump (Rules)));
      elsif B = "c" then
         Lap ("grammar read");
         declare
            Types : constant String := HBNF_C.Emit (Rules, Idref);
         begin
            Put (Types);
            Lap ("types written");
            declare
               Parser : constant String := HBNF_C.Emit_Parser (Rules);
            begin
               Put (Parser);
               Lap ("parser written");
               declare
                  Lexer : constant String := HBNF_C.Emit_Lexer (Rules);
               begin
                  Put (Lexer);
                  Lap ("lexer written");
                  if Lint then
                     Note_GNU (Types & Parser & Lexer);
                  end if;
               end;
            end;
         end;
         if Header_File /= Null_Unbounded_String then
            declare
               Path : constant String := To_String (Header_File);
               Base : constant String := Ada.Directories.Simple_Name (Path);
               Mark : String := "HBNF_" & Base;
               F    : Ada.Text_IO.File_Type;
            begin
               for C of Mark loop
                  C := (if C in 'a' .. 'z' then Character'Val (Character'Pos (C) - 32)
                        elsif C in 'A' .. 'Z' | '0' .. '9' then C else '_');
               end loop;
               Ada.Text_IO.Create (F, Ada.Text_IO.Out_File, Path);
               Ada.Text_IO.Put (F, HBNF_C.Header (Mark));
               Ada.Text_IO.Close (F);
            end;
         end if;
         if Idref then
            Put (HBNF_C.Emit_Serializer (Rules));
            Put (HBNF_C.Emit_Rebuild (Rules));
         end if;
         if Compare then
            Put (HBNF_C.Emit_Compare (Rules));
         end if;
      elsif B = "rust" then
         Put (HBNF_Rust.Emit (Rules));
         Put (HBNF_Rust.Emit_Parser (Rules));
         Put (HBNF_Rust.Emit_Lexer (Rules));
      elsif B = "zig" then
         Put (HBNF_Zig.Emit (Rules));
         Put (HBNF_Zig.Emit_Parser (Rules));
         Put (HBNF_Zig.Emit_Lexer (Rules));
      elsif B = "ada" then
         Put (HBNF_Ada.Emit (Rules, To_String (Package_Name)));
         Put
           (HBNF_Ada.Emit_Parser (Rules, To_String (Package_Name)));
      else
         Ada.Text_IO.Put_Line
           (Ada.Text_IO.Standard_Error, "unknown backend: " & B);
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
      --  Written only once all of it is made, so a schema a backend
      --  refuses part way leaves no half a file.
      Ada.Text_IO.Put (To_String (Output));
   end;
exception
   when E : HBNF_Grammar.Parse_Error =>
      --  A schema error: the whole message (it can quote the line, with a
      --  caret, and run past the 200 characters GNAT keeps).
      Ada.Text_IO.Put_Line
        (Ada.Text_IO.Standard_Error,
         "hbnf: " & HBNF_Grammar.Error_Message (E));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   when Storage_Error =>
      Ada.Text_IO.Put_Line
        (Ada.Text_IO.Standard_Error,
         "hbnf: ran out of stack while checking the grammar.  The usual "
         & "cause is a union (`/`) of very many alternatives that something "
         & "can follow directly, so that hbnf has to tell them apart by what "
         & "comes next: a word list repeated with no separator is that, since "
         & "one word's end can be the start of another.  Put a separator "
         & "between them, or write the choice with `|` in the order to "
         & "prefer.");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   when E : HBNF_Wire.Wire_Error =>
      Ada.Text_IO.Put_Line
        (Ada.Text_IO.Standard_Error,
         "hbnf: " & Ada.Exceptions.Exception_Message (E));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   when E : HBNF_Template.Template_Error =>
      Ada.Text_IO.Put_Line
        (Ada.Text_IO.Standard_Error,
         "hbnf: " & Ada.Exceptions.Exception_Message (E));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
end Hbnf;
