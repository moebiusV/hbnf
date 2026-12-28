--  yield-driver.adb: parses the text on the command line with a `->` grammar (package Yp, root `doc`) and writes what
--  the root yields, and nothing after it.
with Ada.Command_Line;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Ada.Text_IO.Text_Streams;
with Yp;
with Yp.Parser; use Yp.Parser;

procedure Yield_Driver is
   Out_S : constant Ada.Text_IO.Text_Streams.Stream_Access :=
     Ada.Text_IO.Text_Streams.Stream (Ada.Text_IO.Standard_Output);
begin
   declare
      V : constant Yp.Doc_Type := Parse_Text (Ada.Command_Line.Argument (1));
   begin
      String'Write (Out_S, Ada.Strings.Unbounded.To_String (V.Str));
   end;
exception
   when Parse_Error =>
      String'Write (Out_S, "error");
end Yield_Driver;
