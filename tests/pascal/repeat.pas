program RepUntil;
var i: integer;
begin
  i := 10;
  repeat
    i := i - 3
  until i < 0;
  writeln(i)
end.
