unit ragemono;

{ The menus, lists and small buttons of the forms carry many colour bitmaps. This
  puts the monochrome glyphs of ragemenuicons in their place, coloured with the
  theme's text colour; a colour stays where it means something. }

{$mode objfpc}{$H+}

interface

uses
  Classes;

// replaces the pictures of the image lists and glyph buttons that belong to c
procedure RageMonoIcons(c: TComponent);

implementation

uses
  SysUtils, Graphics, Controls, ImgList, Buttons, IntfGraphics, FPImage, GraphType,
  ragemenuicons, ragetheme;

function ToneColor(tone: TRageTone): LongWord;
var
  c: TColor;
begin
  case tone of
    gtDanger: c := rtDanger;
    gtSuccess: c := rtSuccess;
    gtAccent: c := rtAccent;
    gtInfo: c := rtInfo;
  else
    c := rtText;
  end;
  result := LongWord(ColorToRGB(c));
end;

// opacity 0..255 of one pixel of a mask shown at size pixels: the average of the
// stored pixels it covers
function Coverage(mask, x, y, size: integer): integer;
var
  sx, sy, i, value, wx, wy, total, x0, x1, y0, y1: integer;
begin
  // lengths are counted in 1/size of a stored pixel
  x0 := x * RageGlyphSize;
  x1 := x0 + RageGlyphSize;
  y0 := y * RageGlyphSize;
  y1 := y0 + RageGlyphSize;
  total := 0;
  for sy := y0 div size to (y1 - 1) div size do
  begin
    wy := size;
    if y0 > sy * size then dec(wy, y0 - sy * size);
    if y1 < (sy + 1) * size then dec(wy, (sy + 1) * size - y1);
    for sx := x0 div size to (x1 - 1) div size do
    begin
      wx := size;
      if x0 > sx * size then dec(wx, x0 - sx * size);
      if x1 < (sx + 1) * size then dec(wx, (sx + 1) * size - x1);
      i := sy * RageGlyphSize + sx;
      value := RageMasks[mask, i div 2];
      if odd(i) then value := value and $F else value := value shr 4;
      inc(total, wx * wy * value);
    end;
  end;
  result := total * 17 div (RageGlyphSize * RageGlyphSize);
end;

function Render(glyph, size: integer): TBitmap;
var
  img: TLazIntfImage;
  x, y, i, layer, a, below, outa: integer;
  r, g, b: integer;
  tone: LongWord;
  c: TFPColor;
begin
  img := TLazIntfImage.Create(size, size, [riqfRGB, riqfAlpha]);
  try
    img.CreateData;
    for y := 0 to size - 1 do
      for x := 0 to size - 1 do
      begin
        outa := 0;
        r := 0;
        g := 0;
        b := 0;
        for i := 0 to RageGlyphs[glyph].Count - 1 do
        begin
          layer := RageGlyphs[glyph].First + i;
          a := Coverage(RageLayers[layer].Mask, x, y, size);
          if a = 0 then continue;
          tone := ToneColor(RageLayers[layer].Tone);
          below := outa * (255 - a) div 255;
          r := (integer(tone and $FF) * a + r * below) div (a + below);
          g := (integer((tone shr 8) and $FF) * a + g * below) div (a + below);
          b := (integer((tone shr 16) and $FF) * a + b * below) div (a + below);
          outa := a + below;
        end;
        c.Red := r * 257;
        c.Green := g * 257;
        c.Blue := b * 257;
        c.Alpha := outa * 257;
        img.Colors[x, y] := c;
      end;
    result := TBitmap.Create;
    result.LoadFromIntfImage(img);
  finally
    img.Free;
  end;
end;

procedure MonoList(list: TCustomImageList; first, count, extra: integer);
var
  i, glyph: integer;
  res: TCustomImageListResolution;
  bmp: TBitmap;
begin
  if (list.Count < count) or (list.Width <> list.Height) then exit;

  // the appended ones keep the indexes the generator gave them only on an untouched list
  if list.Count = count then
    for i := 0 to extra - 1 do
    begin
      bmp := Render(RageListGlyphs[first + count + i], list.Width);
      try
        list.Add(bmp, nil);
      finally
        bmp.Free;
      end;
    end
  else
    extra := 0;

  // sharp at 150 and 200 per cent too
  if list.Width = 16 then
    TImageList(list).RegisterResolutions([24, 32]);

  list.BeginUpdate;
  try
    for i := 0 to count + extra - 1 do
    begin
      glyph := RageListGlyphs[first + i];
      if glyph < 0 then continue;
      for res in list.Resolutions do
      begin
        bmp := Render(glyph, res.Width);
        try
          list.Replace(i, bmp, nil, False);
        finally
          bmp.Free;
        end;
      end;
    end;
  finally
    list.EndUpdate;
  end;
end;

procedure MonoButton(button: TSpeedButton; glyph: integer);
var
  size: integer;
  bmp: TBitmap;
begin
  size := RageScale(16);
  if size >= 28 then size := 32
  else if size >= 20 then size := 24
  else size := 16;

  bmp := Render(glyph, size);
  try
    button.Images := nil;
    button.ImageIndex := -1;
    button.NumGlyphs := 1;
    button.Glyph.Assign(bmp);
  finally
    bmp.Free;
  end;
end;

procedure Apply(c: TComponent);
var
  i: integer;
  key: string;
begin
  if (c.Owner <> nil) and ((c is TCustomImageList) or (c is TSpeedButton)) then
  begin
    key := c.Owner.ClassName + '.' + c.Name;
    if c is TCustomImageList then
    begin
      for i := 0 to High(RageListMaps) do
        if SameText(RageListMaps[i].Key, key) then
        begin
          MonoList(TCustomImageList(c), RageListMaps[i].First, RageListMaps[i].Count, RageListMaps[i].Extra);
          break;
        end;
    end
    else
    begin
      for i := 0 to High(RageButtonMaps) do
        if SameText(RageButtonMaps[i].Key, key) then
        begin
          MonoButton(TSpeedButton(c), RageButtonMaps[i].Glyph);
          break;
        end;
    end;
  end;

  for i := 0 to c.ComponentCount - 1 do
    Apply(c.Components[i]);
end;

procedure RageMonoIcons(c: TComponent);
begin
  Apply(c);
end;

end.
