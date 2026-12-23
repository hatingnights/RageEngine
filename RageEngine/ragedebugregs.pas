unit ragedebugregs;

{ DR6, the debug status register of x86 and x64. }

{$mode objfpc}{$H+}

interface

// True while DR6 holds a debug event nobody handled yet: one of the four breakpoints (bits 0 to 3),
// a debug register access (13), a single step (14) or a task switch (15). Setting the thread's context
// then would lose it, so the registers of such a thread are left alone until later.
// The other bits say nothing about that. Processors with bus lock detection leave bit 11 at 0 once DR6
// has been cleared, so an idle thread reads $FFFF07F0 there, not $FFFF0FF0.
function DebugEventPending(dr6: QWord): Boolean;

implementation

function DebugEventPending(dr6: QWord): Boolean;
begin
  Result := (dr6 and $E00F) <> 0;
end;

end.
