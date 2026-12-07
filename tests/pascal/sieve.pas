program Sieve;
var p: array[2..100] of integer;
    i, j, c: integer;
begin
  for i := 2 to 100 do p[i] := 1;
  i := 2;
  while i * i <= 100 do
  begin
    j := i * i;
    while j <= 100 do
    begin
      p[j] := 0;
      j := j + i
    end;
    i := i + 1
  end;
  c := 0;
  for i := 2 to 100 do
    if p[i] = 1 then c := c + 1;
  writeln(c)
end.
