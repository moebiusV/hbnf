pragma Ada_2022;

--  Copyright (c) 2026 David Walther
--
--  Permission to use, copy, modify, and/or distribute this software for any
--  purpose with or without fee is hereby granted, provided that the above
--  copyright notice and this permission notice appear in all copies.

with HBNF_IR;

--  HBNF_Layout: runs a layout over the Parser IR (ROADMAP 3.2, E1).  The layout is a grammar over the IR text, made into C by hbnf and
--  linked in (cli/hbnf-layout.c); the tree goes out as text, through the layout, and comes back as a tree.
package HBNF_Layout is

   --  Program through the layout Name (`ast`), as a new tree.  Raises Program_Error with the layout's message when it refuses the text.
   function Apply (Name : String; Program : HBNF_IR.Node_Access) return HBNF_IR.Node_Access;

   --  Whether there is a layout, or a pass of a language, of this name.
   function Exists (Name : String) return Boolean;

end HBNF_Layout;
