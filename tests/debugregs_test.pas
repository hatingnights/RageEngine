program debugregs_test;
{ Which values of DR6 mean "a debug event is waiting to be handled". }
{$mode objfpc}{$H+}
uses
  ragedebugregs;

var
  Failed: Integer = 0;

procedure Check(const Name: string; Value: QWord; Pending: Boolean);
begin
  if DebugEventPending(Value) = Pending then WriteLn('ok ', Name)
  else
  begin
    WriteLn('FAIL ', Name, ' (', HexStr(Int64(Value), 8), ')');
    Inc(Failed);
  end;
end;

begin
  Check('cleared by writing zero, read back as zero', 0, False);
  Check('idle', $FFFF0FF0, False);
  Check('idle on a processor with bus lock detection', $FFFF07F0, False);
  Check('breakpoint 0', $FFFF0FF1, True);
  Check('breakpoint 3, bus lock bit clear', $FFFF07F8, True);
  Check('debug register access', $FFFF2FF0, True);
  Check('single step', $FFFF4FF0, True);
  Check('task switch', $FFFF8FF0, True);
  if Failed = 0 then WriteLn('ALL PASS') else WriteLn('FAILED: ', Failed);
  Halt(Failed);
end.
