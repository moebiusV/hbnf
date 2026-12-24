pragma Ada_2022;

--  Copyright (c) 2026 David Walther
--
--  Permission to use, copy, modify, and/or distribute this software for any
--  purpose with or without fee is hereby granted, provided that the above
--  copyright notice and this permission notice appear in all copies.

with HBNF_Grammar;
with HBNF_IR;

--  HBNF_Lang: the text a language writes for the program's types (ROADMAP 3.3).  A language is a directory languages/NAME of two
--  passes over the IR text, grammars made into C and linked in as the layouts are: `ir` rewrites the neutral IR into the shape the
--  language wants, `print` rewrites that into `(text TYPE (s "...")...)` nodes, the text of a type being those strings joined in
--  order.  The `ir` pass is also given `(names (name "rule" "spelled")...)`, each rule's name as the grammar spells it in what it
--  generates.  Nothing here knows any language.
package HBNF_Lang is

   --  Runs the passes of the language Name over Program and keeps the texts, in place of those of the run before; a name with no
   --  language leaves none.
   --  Raises Program_Error with a pass's message when it refuses the text.
   procedure Run (Name : String; Rules : HBNF_Grammar.Rule_Vectors.Vector; Program : HBNF_IR.Node_Access);

   --  The text the language wrote for the type Type_Name, and whether it wrote one.
   function Has (Type_Name : String) return Boolean;
   function Text (Type_Name : String) return String;

end HBNF_Lang;
