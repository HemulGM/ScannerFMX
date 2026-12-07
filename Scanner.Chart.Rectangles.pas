unit Scanner.Chart.Rectangles;

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Math, System.Messaging,
  System.Generics.Collections, FMX.Types, FMX.Graphics, Scanner.Model,
  Scanner.ViewModel, Scanner.Chart;

type
  TRectangleChartTile = record
    Node: TDiskNode;
    Bounds, ContentBounds: TRectF;
    Depth: Integer;
    Color: TAlphaColor;
  end;

  TRectangleChartView = class abstract(TDiskChartView)
  private type
    TTileLink = record
      TileIndex, Next: Integer;
    end;
  private
    FPaintedFocus: TDiskNode;
    FPaintedBounds, FHeaderBounds, FBodyBounds: TRectF;
    FColumns, FRows: Integer;
    FCellScaleX, FCellScaleY: Single;
    FBuckets: TArray<Integer>;
    FTileLinks: TList<TTileLink>;
    FTileByNode: TDictionary<TDiskNode, Integer>;
    FBitmap: TBitmap;
    FBitmapTheme: TChartTheme;
    FBitmapValid: Boolean;
    FContextLostSubscription: Integer;
    procedure BuildTileIndex;
    function CellX(X: Single): Integer;
    function CellY(Y: Single): Integer;
    procedure ContextLost(const Sender: TObject; const Message: TMessage);
    procedure PaintTile(Canvas: TCanvas; const Tile: TRectangleChartTile; Outline: Boolean = False);
    procedure PaintBase(Canvas: TCanvas);
    function PrepareBitmap(Scale: Single): Boolean;
    function GetTiles: TArray<TRectangleChartTile>;
  protected
    FTiles: TList<TRectangleChartTile>;
    function TileTitleSuffix(Node: TDiskNode): string; virtual;
    procedure LayoutContent(const Bounds: TRectF); virtual; abstract;
    procedure DoPaint(Canvas: TCanvas; const Bounds: TRectF); override;
  public
    constructor Create; override;
    destructor Destroy; override;
    procedure Reset; override;
    function HitTest(const Bounds: TRectF; const Context: TChartContext; X, Y: Single): TChartHit; override;
    property Tiles: TArray<TRectangleChartTile> read GetTiles;
    property HeaderBounds: TRectF read FHeaderBounds;
  end;

implementation

uses
  System.Math.Vectors, FMX.Types3D;

constructor TRectangleChartView.Create;
begin
  inherited;
  FTiles := TList<TRectangleChartTile>.Create;
  FTileLinks := TList<TTileLink>.Create;
  FTileByNode := TDictionary<TDiskNode, Integer>.Create;
  FBitmap := TBitmap.Create;
  FContextLostSubscription := TMessageManager.DefaultManager.SubscribeToMessage(TContextLostMessage, ContextLost);
end;

destructor TRectangleChartView.Destroy;
begin
  TMessageManager.DefaultManager.Unsubscribe(TContextLostMessage, FContextLostSubscription);
  FBitmap.Free;
  FTileByNode.Free;
  FTileLinks.Free;
  FTiles.Free;
  inherited;
end;

procedure TRectangleChartView.Reset;
begin
  FTiles.Clear;
  FTileLinks.Clear;
  FTileByNode.Clear;
  FBuckets := nil;
  FBitmapValid := False;
  FPaintedFocus := nil;
  FHeaderBounds := TRectF.Empty;
  FBodyBounds := TRectF.Empty;
end;

procedure TRectangleChartView.ContextLost(const Sender: TObject; const Message: TMessage);
begin
  FBitmapValid := False;
end;

function TRectangleChartView.CellX(X: Single): Integer;
begin
  Result := EnsureRange(Trunc((X - FBodyBounds.Left) * FCellScaleX), 0, FColumns - 1);
end;

function TRectangleChartView.CellY(Y: Single): Integer;
begin
  Result := EnsureRange(Trunc((Y - FBodyBounds.Top) * FCellScaleY), 0, FRows - 1);
end;

procedure TRectangleChartView.BuildTileIndex;
const
  CellSize = 32;
  MaxCells = 64;
var
  Tile: TRectangleChartTile;
  Link: TTileLink;
  Index, X, Y, Bucket, LeftCell, RightCell: Integer;
begin
  FColumns := EnsureRange(Ceil(FBodyBounds.Width / CellSize), 1, MaxCells);
  FRows := EnsureRange(Ceil(FBodyBounds.Height / CellSize), 1, MaxCells);
  FCellScaleX := FColumns / FBodyBounds.Width;
  FCellScaleY := FRows / FBodyBounds.Height;
  SetLength(FBuckets, FColumns * FRows);
  for Index := 0 to FTiles.Count - 1 do
  begin
    Tile := FTiles[Index];
    FTileByNode.AddOrSetValue(Tile.Node, Index);
    Link.TileIndex := Index;
    LeftCell := CellX(Tile.Bounds.Left);
    RightCell := CellX(Tile.Bounds.Right);
    for Y := CellY(Tile.Bounds.Top) to CellY(Tile.Bounds.Bottom) do
      for X := LeftCell to RightCell do
      begin
        // Prepend in paint order so descendants and later siblings win ties.
        Bucket := Y * FColumns + X;
        Link.Next := FBuckets[Bucket];
        FBuckets[Bucket] := FTileLinks.Add(Link) + 1;
      end;
  end;
end;

function TRectangleChartView.GetTiles: TArray<TRectangleChartTile>;
begin
  Result := FTiles.ToArray;
end;

function TRectangleChartView.TileTitleSuffix(Node: TDiskNode): string;
begin
  Result := '';
end;

procedure TRectangleChartView.PaintTile(Canvas: TCanvas; const Tile: TRectangleChartTile; Outline: Boolean);
var
  R, TextBounds: TRectF;
  Color: TAlphaColorRec;
  Background: TAlphaColorRec;
  Alpha, Luminance: Single;
  Title, Suffix: string;

  function Shorten(const Text: string; Width: Single): string;
  var
    Count: Integer;
  begin
    Result := Text;
    if Canvas.TextWidth(Result) <= Width then
      Exit;
    Count := Length(Text);
    while (Count > 0) and (Canvas.TextWidth(Copy(Text, 1, Count) + '…') > Width) do
      Dec(Count);
    if Count = 0 then
      Result := ''
    else
      Result := Copy(Text, 1, Count) + '…';
  end;

begin
  R := Tile.Bounds;
  R.Inflate(-0.5, -0.5);
  if R.IsEmpty then
    Exit;
  Canvas.Stroke.Kind := TBrushKind.Solid;
  if Outline then
  begin
    // Keep the complete outline inside the tile, clear of neighboring tiles.
    R.Inflate(-2.5, -2.5);
    if R.IsEmpty then
      Exit;
    Canvas.Stroke.Color := FContext.Theme.Background;
    Canvas.Stroke.Thickness := 5;
    Canvas.DrawRect(R, 0, 0, [], 1);
    Canvas.Stroke.Color := FContext.Theme.Text;
    Canvas.Stroke.Thickness := 2;
    Canvas.DrawRect(R, 0, 0, [], 1);
    Exit;
  end;
  Canvas.Fill.Color := Tile.Color;
  Canvas.FillRect(R, 0, 0, [], 1);
  Canvas.Stroke.Color := FContext.Theme.Background;
  Canvas.Stroke.Thickness := 1;
  Canvas.DrawRect(R, 0, 0, [], 1);
  if (R.Width < 28) or (R.Height < 18) then
    Exit;
  Color := TAlphaColorRec(Tile.Color);
  Background := TAlphaColorRec(FContext.Theme.Background);
  Alpha := Color.A / 255;
  Luminance := (0.2126 * Color.R + 0.7152 * Color.G + 0.0722 * Color.B) * Alpha +
    (0.2126 * Background.R + 0.7152 * Background.G + 0.0722 * Background.B) * (1 - Alpha);
  if Luminance > 145 then
    Canvas.Fill.Color := $FF152034
  else
    Canvas.Fill.Color := $FFFFFFFF;
  Canvas.Font.Family := 'Segoe UI';
  Canvas.Font.Size := 12;
  Canvas.Font.Style := [];
  if Tile.Node.IsFolder then
    Canvas.Font.Style := [TFontStyle.fsBold];
  TextBounds := R;
  TextBounds.Inflate(-5, -2);
  TextBounds.Bottom := Min(TextBounds.Bottom, TextBounds.Top + 19);
  Suffix := TileTitleSuffix(Tile.Node);
  if (Suffix <> '') and (Canvas.TextWidth(Suffix + '…') <= TextBounds.Width) then
    Title := Shorten(DiskNodeTitle(Tile.Node), TextBounds.Width - Canvas.TextWidth(Suffix)) + Suffix
  else
    Title := Shorten(DiskNodeTitle(Tile.Node) + Suffix, TextBounds.Width);
  if Title <> '' then
    Canvas.FillText(TextBounds, Title, False, 1, [], TTextAlign.Leading, TTextAlign.Center);
  if (Suffix = '') and Tile.ContentBounds.IsEmpty and (R.Height >= 40) then
  begin
    TextBounds.Offset(0, 19);
    Canvas.Font.Size := 11;
    Canvas.Font.Style := [];
    Title := Shorten(FormatDiskBytes(Tile.Node.Size), TextBounds.Width);
    if Title <> '' then
      Canvas.FillText(TextBounds, Title, False, 1, [], TTextAlign.Leading, TTextAlign.Center);
  end;
end;

procedure TRectangleChartView.PaintBase(Canvas: TCanvas);
var
  TextBounds: TRectF;
  Title: string;
  Tile: TRectangleChartTile;
begin
  Title := DiskNodeTitle(FContext.Focus);
  if FContext.Focus.ParentFolder <> nil then
    Title := Translate('Parent folder') + ' · ' + Title;
  Canvas.Font.Family := 'Segoe UI';
  Canvas.Font.Size := 13;
  Canvas.Font.Style := [];
  Canvas.Fill.Color := FContext.Theme.Text;
  TextBounds := FHeaderBounds;
  TextBounds.Inflate(-5, 0);
  Canvas.FillText(TextBounds, Title, False, 1, [], TTextAlign.Leading, TTextAlign.Center);
  for var i := 0 to FTiles.Count - 1 do
  begin
    Tile := FTiles[i];
    Tile.Color := ChartNodeColor(FContext.Data, FContext.Focus, Tile.Node, Tile.Depth, FContext.Theme);
    if Tile.Node.Hidden then
      Tile.Color := FContext.Theme.Muted;
    FTiles[i] := Tile;
    PaintTile(Canvas, Tile);
  end;
  if FTiles.Count = 0 then
  begin
    Canvas.Fill.Color := FContext.Theme.Muted;
    Canvas.FillText(FBodyBounds, Translate('Folder is empty'), False, 1, [], TTextAlign.Center, TTextAlign.Center);
  end;
end;

function TRectangleChartView.PrepareBitmap(Scale: Single): Boolean;
var
  BitmapCanvas: TCanvas;
  Width, Height, MaxSize: Integer;
begin
  if FBitmapValid and (FBitmap.BitmapScale = Scale) and
    CompareMem(@FBitmapTheme, @FContext.Theme, SizeOf(TChartTheme)) then
    Exit(True);

  FBitmapValid := False;
  Width := Ceil(FPaintedBounds.Width * Scale);
  Height := Ceil(FPaintedBounds.Height * Scale);
  MaxSize := FBitmap.CanvasClass.GetAttribute(TCanvasAttribute.MaxBitmapSize);
  if (Width <= 0) or (Height <= 0) or (Width > MaxSize) or (Height > MaxSize) then
    Exit(False);
  if FBitmap.BitmapScale <> Scale then
  begin
    // Bitmap canvases retain the scale at which they were created.
    FBitmap.SetSize(0, 0);
    FBitmap.BitmapScale := Scale;
  end;
  FBitmap.SetSize(Width, Height);
  BitmapCanvas := FBitmap.Canvas;
  if not BitmapCanvas.BeginScene then
    Exit(False);
  try
    BitmapCanvas.Clear(FContext.Theme.Background);
    BitmapCanvas.SetMatrix(TMatrix.CreateTranslation(-FPaintedBounds.Left, -FPaintedBounds.Top));
    PaintBase(BitmapCanvas);
    FBitmapTheme := FContext.Theme;
    FBitmapValid := True;
  finally
    BitmapCanvas.EndScene;
  end;
  Result := FBitmapValid;
end;

procedure TRectangleChartView.DoPaint(Canvas: TCanvas; const Bounds: TRectF);
var
  Selected, Hover: Integer;
  Scale: Single;
begin
  if (Bounds.Width < 30) or (Bounds.Height < 50) then
  begin
    Reset;
    Exit;
  end;
  if (FPaintedFocus <> FContext.Focus) or (FPaintedBounds <> Bounds) then
  begin
    Reset;
    FPaintedFocus := FContext.Focus;
    FPaintedBounds := Bounds;
    FHeaderBounds := RectF(Bounds.Left + 4, Bounds.Top + 2, Bounds.Right - 4, Bounds.Top + 38);
    FBodyBounds := RectF(Bounds.Left + 4, FHeaderBounds.Bottom + 3, Bounds.Right - 4, Bounds.Bottom - 4);
    LayoutContent(FBodyBounds);
    BuildTileIndex;
  end;
  Scale := Canvas.Scale;
  if PrepareBitmap(Scale) then
    Canvas.DrawBitmap(FBitmap, RectF(0, 0, Bounds.Width * Scale, Bounds.Height * Scale), Bounds, 1, False)
  else
    PaintBase(Canvas);

  if not FTileByNode.TryGetValue(FContext.Selected, Selected) then
    Selected := -1;
  if not FTileByNode.TryGetValue(FContext.Hover, Hover) then
    Hover := -1;
  if Selected > Hover then
  begin
    var Swap := Selected;
    Selected := Hover;
    Hover := Swap;
  end;
  if (Selected >= 0) and (Selected <> Hover) then
    PaintTile(Canvas, FTiles[Selected], True);
  if Hover >= 0 then
    PaintTile(Canvas, FTiles[Hover], True);
end;

function TRectangleChartView.HitTest(const Bounds: TRectF; const Context: TChartContext; X, Y: Single): TChartHit;
var
  Point: TPointF;
  LinkIndex: Integer;
  Link: TTileLink;
begin
  Result := Default(TChartHit);
  if Context.Busy or (Context.Focus = nil) or (FPaintedFocus <> Context.Focus) or (FPaintedBounds <> Bounds) then
    Exit;
  Point := PointF(X, Y);
  if FHeaderBounds.Contains(Point) then
  begin
    Result.Node := Context.Focus;
    if Context.Focus.ParentFolder <> nil then
      Result.Kind := chkParent
    else
      Result.Kind := chkNode;
    Exit;
  end;
  if (FTiles.Count = 0) or not Bounds.Contains(Point) then
    Exit;
  LinkIndex := FBuckets[CellY(Y) * FColumns + CellX(X)];
  while LinkIndex <> 0 do
  begin
    Link := FTileLinks[LinkIndex - 1];
    if FTiles[Link.TileIndex].Bounds.Contains(Point) then
    begin
      Result.Kind := chkNode;
      Result.Node := FTiles[Link.TileIndex].Node;
      Exit;
    end;
    LinkIndex := Link.Next;
  end;
end;

end.

