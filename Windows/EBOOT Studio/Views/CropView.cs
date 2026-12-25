using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using EBOOTStudio.Engine;
using EBOOTStudio.ViewModels;

namespace EBOOTStudio.Views;

// The clip's picture as the icon will show it. It can be dragged and zoomed
// while it fills the icon.
internal sealed class CropView : Control
{
    public static readonly StyledProperty<Bitmap?> PictureProperty = AvaloniaProperty.Register<CropView, Bitmap?>(nameof(Picture));
    public static readonly StyledProperty<PictureSize> SourceSizeProperty = AvaloniaProperty.Register<CropView, PictureSize>(nameof(SourceSize));
    public static readonly StyledProperty<ClipTrim> TrimProperty = AvaloniaProperty.Register<CropView, ClipTrim>(nameof(Trim));
    public static readonly StyledProperty<bool> IsFramedProperty = AvaloniaProperty.Register<CropView, bool>(nameof(IsFramed), true);
    public static readonly StyledProperty<bool> IsZoomingProperty = AvaloniaProperty.Register<CropView, bool>(nameof(IsZooming));

    private const double Step = 6;
    private static readonly Pen Line = new(new SolidColorBrush(Colors.White, 0.75));
    private static readonly Pen Shadow = new(new SolidColorBrush(Colors.Black, 0.35), 3);

    // Where a drag began, and the clip as it was then.
    private (Point Point, ClipTrim Trim)? drag;
    private bool isMoving;

    static CropView() => AffectsRender<CropView>(PictureProperty, SourceSizeProperty, TrimProperty, IsFramedProperty, IsZoomingProperty);

    public CropView()
    {
        ClipToBounds = true;
        RenderOptions.SetBitmapInterpolationMode(this, BitmapInterpolationMode.MediumQuality);
        AutomationProperties.SetName(this, "Crop position");
        AutomationProperties.SetHelpText(this, "Drag or use the arrow keys to move the picture. Double-click or turn the mouse wheel to zoom.");
    }

    public Bitmap? Picture { get => GetValue(PictureProperty); set => SetValue(PictureProperty, value); }
    public PictureSize SourceSize { get => GetValue(SourceSizeProperty); set => SetValue(SourceSizeProperty, value); }
    public ClipTrim Trim { get => GetValue(TrimProperty); set => SetValue(TrimProperty, value); }
    // Off for music, where the whole picture is only there to go by.
    public bool IsFramed { get => GetValue(IsFramedProperty); set => SetValue(IsFramedProperty, value); }
    public bool IsZooming { get => GetValue(IsZoomingProperty); set => SetValue(IsZoomingProperty, value); }

    public event Action<ClipTrim>? Reframed;

    private bool CanMove => IsFramed && Trim.Mode == Framing.Fill;

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
    {
        base.OnPropertyChanged(change);
        if (change.Property != TrimProperty && change.Property != IsFramedProperty) return;
        Focusable = CanMove;
        Cursor = CanMove ? new Cursor(StandardCursorType.SizeAll) : Cursor.Default;
        ToolTip.SetTip(this, CanMove ? "Drag to reposition • Double-click or scroll to zoom" : null);
        ToolTip.SetShowDelay(this, 1200);
    }

    public override void Render(DrawingContext context)
    {
        context.FillRectangle(Brushes.Black, new Rect(Bounds.Size));
        if (Picture is { } picture && SourceSize.Width > 0)
        {
            var place = (IsFramed ? Trim : Trim with { Mode = Framing.Fit }).Place(SourceSize, TrimViewModel.Canvas);
            context.DrawImage(picture, new Rect(picture.Size), new Rect(place.X, place.Y, place.Width, place.Height));
        }
        if (!isMoving && !IsZooming) return;
        foreach (var pen in (Pen[])[Shadow, Line])
        {
            for (var third = 1; third < 3; third++)
            {
                var (x, y) = (Math.Round(Bounds.Width * third / 3) + 0.5, Math.Round(Bounds.Height * third / 3) + 0.5);
                context.DrawLine(pen, new Point(x, 0), new Point(x, Bounds.Height));
                context.DrawLine(pen, new Point(0, y), new Point(Bounds.Width, y));
            }
        }
    }

    private void Move(ClipTrim from, double x, double y) => Reframed?.Invoke(from.Moved(x, y, SourceSize, TrimViewModel.Canvas));
    private void Zoom(double zoom, Point around) => Reframed?.Invoke(Trim.Zoomed(zoom, around.X, around.Y, SourceSize, TrimViewModel.Canvas));

    protected override void OnPointerPressed(PointerPressedEventArgs e)
    {
        base.OnPointerPressed(e);
        if (!CanMove || !e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) return;
        e.Handled = true;
        Focus();
        if (e.ClickCount == 2)
        {
            Zoom(Trim.Zoom > 1 ? 1 : 2, e.GetPosition(this));
            return;
        }
        drag = (e.GetPosition(this), Trim);
        e.Pointer.Capture(this);
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        if (drag is not { } start) return;
        var way = e.GetPosition(this) - start.Point;
        if (!isMoving && Math.Abs(way.X) <= 2 && Math.Abs(way.Y) <= 2) return;
        isMoving = true;
        Move(start.Trim, way.X, way.Y);
    }

    protected override void OnPointerReleased(PointerReleasedEventArgs e)
    {
        base.OnPointerReleased(e);
        EndDrag();
    }

    protected override void OnPointerCaptureLost(PointerCaptureLostEventArgs e)
    {
        base.OnPointerCaptureLost(e);
        EndDrag();
    }

    private void EndDrag()
    {
        drag = null;
        isMoving = false;
        InvalidateVisual();
    }

    protected override void OnPointerWheelChanged(PointerWheelEventArgs e)
    {
        base.OnPointerWheelChanged(e);
        if (!CanMove || drag is not null) return;
        Zoom(Trim.Zoom * Math.Pow(1.1, e.Delta.Y), e.GetPosition(this));
        e.Handled = true;
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (!CanMove) return;
        var (x, y) = e.Key switch { Key.Left => (-Step, 0.0), Key.Right => (Step, 0), Key.Up => (0, -Step), Key.Down => (0, Step), _ => (0, 0) };
        if (x == 0 && y == 0) return;
        Move(Trim, x, y);
        e.Handled = true;
    }
}
