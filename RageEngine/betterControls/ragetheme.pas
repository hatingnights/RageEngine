unit ragetheme;

{ The only place in RageEngine that holds colour values.

  Every colour the program draws with is one of the variables below. They start as
  the Windows system colours; betterControls switches them to the RageEngine dark
  palette when dark mode is in use. With "Disable DarkMode Support" or the NOTDARK
  argument they stay the system ones, so nothing here may assume a dark
  background.

  Colours are written as $RRGGBB through RageRGB, because TColor is $00BBGGRR. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Graphics, StdCtrls, Types{$ifdef windows}, Windows, Registry{$endif};

const
  // bumped when the default colours change: colours saved by an older version are ignored
  RagePaletteVersion = 2;
  RagePaletteValue = 'PaletteVersion';

var
  RageDark: Boolean = False;

  // surfaces
  rtBgBase: TColor = clBtnFace;       // window background
  rtBgSurface: TColor = clBtnFace;    // panels, groups
  rtBgRaised: TColor = clBtnFace;     // menu, headers, bars, buttons
  rtBgMenu: TColor = clMenu;          // drop-down menus, which Windows draws itself
  rtBgInput: TColor = clWindow;       // fields, lists, memory views
  rtBgHover: TColor = clBtnHighlight; // under the mouse
  rtBgSelected: TColor = clHighlight; // selection
  rtTextSelected: TColor = clHighlightText;
  rtBorder: TColor = clBtnShadow;
  rtBorderStrong: TColor = clBtnShadow;

  // text
  rtText: TColor = clWindowText;
  rtTextMuted: TColor = clGrayText;
  rtTextDisabled: TColor = clGrayText;

  // the one accent
  rtAccent: TColor = clHighlight;
  rtAccentHover: TColor = clHighlight;
  rtAccentPressed: TColor = clHighlight;
  rtOnAccent: TColor = clHighlightText;

  // meaning only, never decoration
  rtSuccess: TColor = clGreen;
  rtWarning: TColor = clOlive;
  rtDanger: TColor = clRed;
  rtInfo: TColor = clBlue;

  // code
  rtSynString: TColor = clMaroon;
  rtSynComment: TColor = clGrayText;
  rtSynKeyword: TColor = clNavy;

  // disassembler and hex view. Combined states differ by background, not by new text colours.
  // The light values are the ones Cheat Engine always had.
  rtCodeRegister: TColor = clRed;
  rtCodeSymbol: TColor = clGreen;
  rtCodeNumber: TColor = clBlue;
  rtCodeRegisterSel: TColor = clRed;       // the same three on a selected row
  rtCodeSymbolSel: TColor = clLime;
  rtCodeNumberSel: TColor = clYellow;
  rtJumpConditional: TColor = clRed;
  rtJumpAlways: TColor = clGreen;
  rtJumpCall: TColor = clYellow;
  rtBgBreakpoint: TColor = clRed;
  rtBgBreakpointSelected: TColor = clGreen;
  rtTextOnBreakpoint: TColor = clBlack;
  rtBgMarked: TColor = clYellow;           // ultimap / code filter / DBVM hits
  rtBgMarkedSelected: TColor = clGreen;
  rtTextOnMarked: TColor = clBlack;
  rtBgSecondary: TColor = clYellow;        // the other selection of the hex view
  rtBgDifferent: TColor = clBlue;          // bytes that differ from the compared address
  rtTextDifferent: TColor = clYellow;
  rtBgChanged: TColor = clRed;             // a value that just changed, fading out
  rtBgPositive: TColor = clGreen;          // a marked row: changed earlier, or the one looked for
  rtHexSeparator: TColor = clYellow;
  rtHexCursor: TColor = clRed;
  rtBgAccessed: TColor = clAqua;           // register the instruction reads or writes
  rtHexStatic: TColor = clGreen;           // bytes of a module: a screen full of them

// $RRGGBB to TColor
function RageRGB(rgb: LongWord): TColor;
// a mix of two colours, amount 0..255 of the second one
function RageBlend(a, b: TColor; amount: Byte): TColor;
// switches every token to the dark palette
procedure RageThemeUseDark;
// the fixed-width font of the program: Consolas, Courier New where it is missing
function RageMonoFont: string;
// 96 dpi pixels to screen pixels
function RageScale(px: Integer): Integer;

{$ifdef windows}
// check box and radio button glyphs, drawn smoothly into dc
procedure RageDrawCheck(dc: HDC; const r: Types.TRect; State: TCheckBoxState; Enabled, Hot, Focused: Boolean; Background: TColor);
procedure RageDrawRadio(dc: HDC; const r: Types.TRect; Checked, Enabled, Hot, Focused: Boolean; Background: TColor);
// an entry of a list that is switched on or off, size pixels square
procedure RageDrawListCheck(dc: HDC; left, top, size: Integer; checked: Boolean; Background: TColor);

// saved colours: true when the open key was written by this palette
function RagePaletteCurrent(reg: TRegistry): Boolean;
procedure RageStampPalette(reg: TRegistry);
procedure RageStampPaletteKey(const Key: string);
function RagePaletteKeyCurrent(const Key: string): Boolean;
{$endif}

implementation

uses
  Forms;

function RageRGB(rgb: LongWord): TColor;
begin
  Result := TColor(((rgb and $FF) shl 16) or (rgb and $FF00) or ((rgb shr 16) and $FF));
end;

function RageBlend(a, b: TColor; amount: Byte): TColor;
var
  x, y: LongInt;

  function Mix(p, q: Integer): Integer;
  begin
    Result := p + ((q - p) * amount) div 255;
  end;

begin
  x := ColorToRGB(a);
  y := ColorToRGB(b);
  Result := TColor(Mix(x and $FF, y and $FF) or
    (Mix((x shr 8) and $FF, (y shr 8) and $FF) shl 8) or
    (Mix((x shr 16) and $FF, (y shr 16) and $FF) shl 16));
end;

procedure RageThemeUseDark;
begin
  RageDark := True;

  rtBgBase := RageRGB($161618);
  rtBgSurface := RageRGB($1D1D20);
  rtBgRaised := RageRGB($252529);
  rtBgMenu := RageRGB($2B2B2B);       // the grey of Windows' dark menus
  rtBgInput := RageRGB($101012);
  rtBgHover := RageRGB($2F2F34);
  rtBgSelected := RageRGB($4A2A0E);
  rtBorder := RageRGB($35353B);
  rtBorderStrong := RageRGB($4C4C54);

  rtText := RageRGB($ECECEF);
  rtTextSelected := rtText;
  rtTextMuted := RageRGB($A4A4AD);
  rtTextDisabled := RageRGB($6A6A73);

  rtAccent := RageRGB($F86E00);
  rtAccentHover := RageRGB($FF8624);
  rtAccentPressed := RageRGB($D65F00);
  rtOnAccent := RageRGB($161618);

  rtSuccess := RageRGB($4CC36B);
  rtWarning := RageRGB($E0B341);
  rtDanger := RageRGB($F0605A);
  rtInfo := RageRGB($6CB0F5);

  rtSynString := RageRGB($B5CEA8);
  rtSynComment := rtTextMuted;
  rtSynKeyword := rtAccent;

  rtCodeRegister := rtWarning;
  rtCodeSymbol := rtSuccess;
  rtCodeNumber := rtInfo;
  rtCodeRegisterSel := rtWarning;
  rtCodeSymbolSel := rtSuccess;
  rtCodeNumberSel := rtInfo;
  rtJumpConditional := rtWarning;
  rtJumpAlways := rtSuccess;
  rtJumpCall := rtInfo;
  rtBgBreakpoint := RageRGB($5A1F1D);
  rtBgBreakpointSelected := RageRGB($73301A);
  rtTextOnBreakpoint := rtText;
  rtBgMarked := RageRGB($3D3416);
  rtBgMarkedSelected := RageRGB($574813);
  rtTextOnMarked := rtText;
  rtBgSecondary := rtBgHover;
  rtBgDifferent := rtBgMarked;
  rtTextDifferent := rtText;
  rtBgChanged := RageRGB($8C2F2B);
  rtBgPositive := RageRGB($1F4A2C);
  rtHexSeparator := rtBorderStrong;
  rtHexCursor := rtAccent;
  rtBgAccessed := rtBgSelected;
  rtHexStatic := RageBlend(rtSuccess, rtText, 120);
end;

var
  MonoName: string = '';

function RageMonoFont: string;
begin
  if MonoName = '' then
  begin
    if Screen.Fonts.IndexOf('Consolas') >= 0 then
      MonoName := 'Consolas'
    else
      MonoName := 'Courier New';
  end;
  Result := MonoName;
end;

function RageScale(px: Integer): Integer;
begin
  Result := (px * Screen.PixelsPerInch + 48) div 96;
end;

{$ifdef windows}
const
  SUPER = 4;   // glyphs are drawn this many times larger, then shrunk

// Plain GDI: these run inside the paint handlers of other controls.
type
  TGlyph = record
    dc: HDC;
    bmp, old: HGDIOBJ;
    w, h: Integer;      // of the large copy
  end;

procedure FillBox(dc: HDC; left, top, right, bottom: Integer; color: TColor);
var
  b: HBRUSH;
  area: Windows.TRect;
begin
  area.Left := left;
  area.Top := top;
  area.Right := right;
  area.Bottom := bottom;
  b := CreateSolidBrush(ColorToRGB(color));
  Windows.FillRect(dc, area, b);
  DeleteObject(b);
end;

procedure FillOval(dc: HDC; left, top, right, bottom: Integer; color: TColor);
var
  b, oldBrush, oldPen: HGDIOBJ;
begin
  b := CreateSolidBrush(ColorToRGB(color));
  oldBrush := SelectObject(dc, b);
  oldPen := SelectObject(dc, GetStockObject(NULL_PEN));
  Windows.Ellipse(dc, left, top, right, bottom);
  SelectObject(dc, oldPen);
  SelectObject(dc, oldBrush);
  DeleteObject(b);
end;

function BeginGlyph(target: HDC; width, height: Integer; Background: TColor): TGlyph;
begin
  Result.w := width * SUPER;
  Result.h := height * SUPER;
  Result.dc := CreateCompatibleDC(target);
  Result.bmp := CreateCompatibleBitmap(target, Result.w, Result.h);
  Result.old := SelectObject(Result.dc, Result.bmp);
  FillBox(Result.dc, 0, 0, Result.w, Result.h, Background);
end;

procedure EndGlyph(target: HDC; x, y: Integer; const g: TGlyph);
var
  mode: Integer;
begin
  mode := SetStretchBltMode(target, HALFTONE);
  SetBrushOrgEx(target, 0, 0, nil);
  StretchBlt(target, x, y, g.w div SUPER, g.h div SUPER, g.dc, 0, 0, g.w, g.h, SRCCOPY);
  SetStretchBltMode(target, mode);
  SelectObject(g.dc, g.old);
  DeleteObject(g.bmp);
  DeleteDC(g.dc);
end;

procedure GlyphColors(Marked, Enabled, Hot, Focused: Boolean; out Fill, Edge, Mark: TColor);
begin
  if not Enabled then
  begin
    if Marked then
    begin
      Fill := rtBorderStrong;
      Edge := rtBorderStrong;
      Mark := rtText;
    end
    else
    begin
      Fill := rtBgSurface;
      Edge := rtBorder;
      Mark := rtBgSurface;
    end;
    Exit;
  end;
  if Marked then
  begin
    if Hot then Fill := rtAccentHover else Fill := rtAccent;
    Edge := Fill;
    Mark := rtOnAccent;
    if Focused then Edge := rtText;
  end
  else
  begin
    Fill := rtBgInput;
    Mark := rtBgInput;
    if Hot or Focused then Edge := rtAccent else Edge := rtTextDisabled;
  end;
end;

procedure RageDrawCheck(dc: HDC; const r: Types.TRect; State: TCheckBoxState; Enabled, Hot, Focused: Boolean; Background: TColor);
var
  g: TGlyph;
  fill, edge, mark: TColor;
  pen, oldPen: HGDIOBJ;
  p: array[0..2] of Windows.TPoint;
begin
  if (r.Right - r.Left < 4) or (r.Bottom - r.Top < 4) or (r.Right - r.Left > 200) or (r.Bottom - r.Top > 200) then Exit;
  GlyphColors(State <> cbUnchecked, Enabled, Hot, Focused, fill, edge, mark);
  g := BeginGlyph(dc, r.Right - r.Left, r.Bottom - r.Top, Background);
  FillBox(g.dc, 0, 0, g.w, g.h, edge);
  FillBox(g.dc, SUPER, SUPER, g.w - SUPER, g.h - SUPER, fill);
  case State of
    cbChecked:
    begin
      p[0].x := (g.w * 20) div 100;  p[0].y := (g.h * 52) div 100;
      p[1].x := (g.w * 41) div 100;  p[1].y := (g.h * 72) div 100;
      p[2].x := (g.w * 80) div 100;  p[2].y := (g.h * 29) div 100;
      pen := CreatePen(PS_SOLID, (g.w * 13) div 100, ColorToRGB(mark));
      oldPen := SelectObject(g.dc, pen);
      Windows.Polyline(g.dc, p[0], 3);
      SelectObject(g.dc, oldPen);
      DeleteObject(pen);
    end;
    cbGrayed:   // mixed: a bar
      FillBox(g.dc, (g.w * 24) div 100, (g.h * 43) div 100, (g.w * 76) div 100, (g.h * 57) div 100, mark);
    cbUnchecked: ;
  end;
  EndGlyph(dc, r.Left, r.Top, g);
end;

procedure RageDrawRadio(dc: HDC; const r: Types.TRect; Checked, Enabled, Hot, Focused: Boolean; Background: TColor);
var
  g: TGlyph;
  fill, edge, mark: TColor;
begin
  if (r.Right - r.Left < 4) or (r.Bottom - r.Top < 4) or (r.Right - r.Left > 200) or (r.Bottom - r.Top > 200) then Exit;
  GlyphColors(Checked, Enabled, Hot, Focused, fill, edge, mark);
  g := BeginGlyph(dc, r.Right - r.Left, r.Bottom - r.Top, Background);
  FillOval(g.dc, 0, 0, g.w + 1, g.h + 1, edge);
  FillOval(g.dc, SUPER, SUPER, g.w - SUPER + 1, g.h - SUPER + 1, fill);
  if Checked then
    FillOval(g.dc, (g.w * 31) div 100, (g.h * 31) div 100, (g.w * 69) div 100 + 1, (g.h * 69) div 100 + 1, mark);
  EndGlyph(dc, r.Left, r.Top, g);
end;

procedure RageDrawListCheck(dc: HDC; left, top, size: Integer; checked: Boolean; Background: TColor);
var
  r: Types.TRect;
begin
  r.Left := left;
  r.Top := top;
  r.Right := left + size;
  r.Bottom := top + size;
  if checked then
    RageDrawCheck(dc, r, cbChecked, True, False, False, Background)
  else
    RageDrawCheck(dc, r, cbUnchecked, True, False, False, Background);
end;

function RagePaletteCurrent(reg: TRegistry): Boolean;
begin
  try
    Result := reg.ValueExists(RagePaletteValue) and (reg.ReadInteger(RagePaletteValue) >= RagePaletteVersion);
  except
    Result := False;
  end;
end;

procedure RageStampPalette(reg: TRegistry);
begin
  reg.WriteInteger(RagePaletteValue, RagePaletteVersion);
end;

procedure RageStampPaletteKey(const Key: string);
var
  reg: TRegistry;
begin
  reg := TRegistry.Create;
  try
    reg.RootKey := HKEY_CURRENT_USER;
    if reg.OpenKey(Key, True) then RageStampPalette(reg);
  finally
    reg.Free;
  end;
end;

function RagePaletteKeyCurrent(const Key: string): Boolean;
var
  reg: TRegistry;
begin
  reg := TRegistry.Create;
  try
    reg.RootKey := HKEY_CURRENT_USER;
    Result := reg.OpenKeyReadOnly(Key) and RagePaletteCurrent(reg);
  finally
    reg.Free;
  end;
end;
{$endif}

end.
