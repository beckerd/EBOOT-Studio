using Avalonia;
using Avalonia.Automation;
using Avalonia.Automation.Peers;
using Avalonia.Automation.Provider;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using EBOOTStudio.Engine;
using EBOOTStudio.ViewModels;

namespace EBOOTStudio.Views;

// The whole file from left to right, with handles around the part to use and a
// playhead. This follows ClipTimelineView.swift in the Mac app.
internal sealed class ClipTimeline : Control
{
    public static readonly StyledProperty<double> TotalProperty = AvaloniaProperty.Register<ClipTimeline, double>(nameof(Total), 1);
    public static readonly StyledProperty<ClipTrim> TrimProperty = AvaloniaProperty.Register<ClipTimeline, ClipTrim>(nameof(Trim), new(0, 1));
    public static readonly StyledProperty<double> PositionProperty = AvaloniaProperty.Register<ClipTimeline, double>(nameof(Position));
    public static readonly StyledProperty<IReadOnlyList<Bitmap?>> ThumbnailsProperty =
        AvaloniaProperty.Register<ClipTimeline, IReadOnlyList<Bitmap?>>(nameof(Thumbnails), []);
    public static readonly StyledProperty<IReadOnlyList<float>> LoudnessProperty =
        AvaloniaProperty.Register<ClipTimeline, IReadOnlyList<float>>(nameof(Loudness), []);

    private const double HandleWidth = 16, StripHeight = 54, Overhang = 5;
    private static readonly IBrush Yellow = new SolidColorBrush(Color.FromRgb(255, 207, 31));
    // The handle that the arrow keys move.
    private static readonly IBrush Orange = new SolidColorBrush(Color.FromRgb(255, 159, 10));
    private static readonly IBrush Backdrop = new SolidColorBrush(Color.FromRgb(41, 41, 41));
    private static readonly IBrush Shade = new SolidColorBrush(Colors.Black, 0.56);
    private static readonly IBrush Tick = new SolidColorBrush(Colors.White, 0.4);
    private static readonly IBrush Wave = new SolidColorBrush(Color.FromRgb(92, 214, 168));

    private readonly Part start, end, selection, playhead;
    private (Part Target, ClipTrim Trim, double Origin, double X, bool IsMoving)? drag;

    static ClipTimeline()
    {
        AffectsArrange<ClipTimeline>(TotalProperty, TrimProperty, PositionProperty);
        AffectsRender<ClipTimeline>(TotalProperty, TrimProperty, ThumbnailsProperty, LoudnessProperty);
    }

    public ClipTimeline()
    {
        Height = StripHeight + 2 * Overhang;
        // Tab goes through them in this order.
        start = Add("Clip start");
        selection = Add("Move clip");
        end = Add("Clip end");
        playhead = Add("Playhead");
        ToolTip.SetTip(this, "Drag the handles to trim. Click inside to seek or outside to move the clip. Click a handle and use ← or → to adjust it by 0.01 seconds.");
        ToolTip.SetShowDelay(this, 1200);
    }

    private Part Add(string name)
    {
        var part = new Part(this, name);
        VisualChildren.Add(part);
        LogicalChildren.Add(part);
        return part;
    }

    public double Total { get => GetValue(TotalProperty); set => SetValue(TotalProperty, value); }
    public ClipTrim Trim { get => GetValue(TrimProperty); set => SetValue(TrimProperty, value); }
    public double Position { get => GetValue(PositionProperty); set => SetValue(PositionProperty, value); }
    public IReadOnlyList<Bitmap?> Thumbnails { get => GetValue(ThumbnailsProperty); set => SetValue(ThumbnailsProperty, value); }
    public IReadOnlyList<float> Loudness { get => GetValue(LoudnessProperty); set => SetValue(LoudnessProperty, value); }

    // A new cut, and where the playhead goes with it.
    public event Action<ClipTrim, double>? Edited;

    // The strip reaches both sides. Time runs between the inner edges of the
    // handles, so that neither of them can leave it.
    private double Scale => (Bounds.Width - 2 * HandleWidth) / Total;
    private double Left => HandleWidth + Trim.Start * Scale;
    private double Right => HandleWidth + Trim.End * Scale;
    private double Head => HandleWidth + Position * Scale;

    protected override Size ArrangeOverride(Size size)
    {
        // The size is only official once this has returned.
        var scale = (size.Width - 2 * HandleWidth) / Total;
        var (left, right) = (HandleWidth + Trim.Start * scale, HandleWidth + Trim.End * scale);
        start.Arrange(new Rect(left - HandleWidth, Overhang, HandleWidth, StripHeight));
        selection.Arrange(new Rect(left, Overhang, Math.Max(0, right - left), StripHeight));
        end.Arrange(new Rect(right, Overhang, HandleWidth, StripHeight));
        playhead.Arrange(new Rect(HandleWidth + Position * scale - 6, 0, 12, size.Height));
        return size;
    }

    public override void Render(DrawingContext context)
    {
        var strip = new Rect(0, Overhang, Bounds.Width, StripHeight);
        using (context.PushClip(new RoundedRect(strip, 7)))
        {
            context.FillRectangle(Backdrop, strip);
            if (Loudness.Count > 0) DrawWave(context, strip);
            else if (Thumbnails.Any(picture => picture is not null)) DrawThumbnails(context, strip);
            else DrawTicks(context, strip);
            context.FillRectangle(Shade, strip.WithWidth(Math.Max(0, Left)));
            context.FillRectangle(Shade, new Rect(Right, strip.Y, Math.Max(0, strip.Width - Right), strip.Height));
        }
    }

    // Something to go by until there's more, or if there never is.
    private static void DrawTicks(DrawingContext context, Rect strip)
    {
        for (var tick = 0; tick < 61; tick++)
        {
            var height = tick % 5 == 0 ? 22 : 10;
            context.FillRectangle(Tick, new Rect((tick + 0.5) * strip.Width / 61, strip.Center.Y - height / 2.0, 1, height));
        }
    }

    private void DrawWave(DrawingContext context, Rect strip)
    {
        var step = (strip.Width - 2 * HandleWidth) / Loudness.Count;
        context.FillRectangle(Wave, new Rect(0, strip.Center.Y - 0.5, strip.Width, 1));
        for (var index = 0; index < Loudness.Count; index++)
        {
            var height = Math.Max(2, Loudness[index] * (strip.Height - 10));
            context.DrawRectangle(Wave, null, new Rect(HandleWidth + index * step, strip.Center.Y - height / 2, step * 0.7, height), 1, 1);
        }
    }

    // Each picture sits around the time it's from. The outer two also cover
    // the strip's ends.
    private void DrawThumbnails(DrawingContext context, Rect strip)
    {
        var cell = (strip.Width - 2 * HandleWidth) / Thumbnails.Count;
        for (var index = 0; index < Thumbnails.Count; index++)
        {
            if (Thumbnails[index] is not { } picture) continue;
            var from = index == 0 ? 0 : HandleWidth + index * cell;
            var to = index == Thumbnails.Count - 1 ? strip.Width : HandleWidth + (index + 1) * cell;
            var place = new Rect(from, strip.Y, to - from, strip.Height);
            var fill = Math.Max(place.Width / picture.Size.Width, place.Height / picture.Size.Height);
            context.DrawImage(picture, new Rect(picture.Size).CenterRect(new Rect(place.Size / fill)), place);
        }
    }

    // Gives one edge the keyboard and shows the picture there.
    public void Select(ClipEdge edge)
    {
        (edge == ClipEdge.Start ? start : end).Focus();
        Scrub(edge == ClipEdge.Start ? Trim.Start : Trim.End);
    }

    private void Scrub(double time) => Edited?.Invoke(Trim, Math.Clamp(time, Trim.Start, Trim.End));

    private void Edit(ClipTrim clip, Part part) => Edited?.Invoke(clip, part == end ? clip.End : clip.Start);

    private ClipEdge EdgeOf(Part part) => part == start ? ClipEdge.Start : part == end ? ClipEdge.End : ClipEdge.Move;

    private double TimeOf(Part part) => part == playhead ? Position : part == end ? Trim.End : Trim.Start;

    private void Set(Part part, double time)
    {
        if (part == playhead) Scrub(time);
        else Edit(Trim.Adjusted(EdgeOf(part), time, Total), part);
    }

    private void Nudge(Part part, bool forward)
    {
        if (part == playhead) Scrub(Position + (forward ? 0.1 : -0.1));
        else Edit(Trim.Nudged(EdgeOf(part), forward, Total), part);
    }

    // What a press at `point` takes hold of, and the time that belongs to it.
    private (Part Target, double Origin, bool IsMoving) PartAt(Point point)
    {
        var (x, left, right) = (point.X, Left, Right);
        var fromHead = Math.Abs(x - Head);
        // The playhead's cap can still be reached when it sits on a handle.
        var isOverCap = point.Y <= Overhang || point.Y >= StripHeight + Overhang;
        if (fromHead < (isOverCap ? 8 : 3)) return (playhead, Position, false);
        if (x < left && x >= left - HandleWidth) return (start, Trim.Start, false);
        if (x > right && x <= right + HandleWidth) return (end, Trim.End, false);
        if (fromHead < 7) return (playhead, Position, false);
        var time = (x - HandleWidth) / Scale;
        // With all of it selected there's nowhere to move the clip to.
        if (Total - Trim.Duration <= 0.0001) return (playhead, time, false);
        if (x < left || x > right) return (selection, time - Trim.Duration / 2, true);
        return (selection, Trim.Start, false);
    }

    protected override void OnPointerPressed(PointerPressedEventArgs e)
    {
        base.OnPointerPressed(e);
        if (!e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) return;
        var point = e.GetPosition(this);
        var (target, origin, isMoving) = PartAt(point);
        drag = (target, Trim, origin, point.X, isMoving);
        e.Pointer.Capture(this);
        e.Handled = true;
        Drag(point.X);
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        var point = e.GetPosition(this);
        if (drag is not null)
        {
            Drag(point.X);
            return;
        }
        var target = PartAt(point).Target;
        Cursor = target == start || target == end ? new Cursor(StandardCursorType.SizeWestEast) : Cursor.Default;
    }

    private void Drag(double x)
    {
        if (drag is not { } held) return;
        var way = x - held.X;
        // A click inside the clip only moves the playhead.
        if (held.Target == selection && !held.IsMoving && Math.Abs(way) <= 2)
        {
            playhead.Focus();
            Scrub((x - HandleWidth) / Scale);
            return;
        }
        // From here on it moves, even when the pointer comes back.
        drag = held with { IsMoving = true };
        held.Target.Focus();
        var time = held.Origin + way / Scale;
        if (held.Target == playhead) Scrub(time);
        else Edit(held.Trim.Adjusted(EdgeOf(held.Target), time, Total), held.Target);
    }

    protected override void OnPointerReleased(PointerReleasedEventArgs e)
    {
        base.OnPointerReleased(e);
        drag = null;
    }

    protected override void OnPointerCaptureLost(PointerCaptureLostEventArgs e)
    {
        base.OnPointerCaptureLost(e);
        drag = null;
    }

    // A handle, the clip between them, or the playhead. The timeline takes
    // care of the mouse, each of these of the keyboard.
    private sealed class Part : Control
    {
        private readonly ClipTimeline timeline;

        static Part() => AffectsRender<Part>(IsFocusedProperty);

        public Part(ClipTimeline timeline, string name)
        {
            this.timeline = timeline;
            Focusable = true;
            IsHitTestVisible = false;
            AutomationProperties.SetName(this, name);
            AutomationProperties.SetHelpText(this, "Use the left and right arrows to adjust.");
        }

        protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

        protected override void OnKeyDown(KeyEventArgs e)
        {
            base.OnKeyDown(e);
            if (e.Key is not (Key.Left or Key.Right)) return;
            timeline.Nudge(this, e.Key == Key.Right);
            e.Handled = true;
        }

        public override void Render(DrawingContext context)
        {
            var (width, height) = (Bounds.Width, Bounds.Height);
            if (this == timeline.playhead)
            {
                context.DrawRectangle(Brushes.White, null, new Rect(5, 0, 2, height), 1, 1, BoxShadows.Parse("0 0 2 0 #CC000000"));
                context.DrawRectangle(Brushes.White, null, new Rect(2, 0, 8, 5), 2.5, 2.5, BoxShadows.Parse("0 0 2 0 #CC000000"));
            }
            else if (this == timeline.selection)
            {
                context.FillRectangle(Yellow, new Rect(0, 0, width, 3));
                context.FillRectangle(Yellow, new Rect(0, height - 3, width, 3));
            }
            else
            {
                var isStart = this == timeline.start;
                var corners = isStart ? new CornerRadius(7, 0, 0, 7) : new CornerRadius(0, 7, 7, 0);
                using (context.PushClip(new RoundedRect(new Rect(Bounds.Size), corners))) context.FillRectangle(IsFocused ? Orange : Yellow, new Rect(Bounds.Size));
                var pen = new Pen(Brushes.Black, 2, lineCap: PenLineCap.Round);
                var (middle, side) = (height / 2, isStart ? 1 : -1);
                var tip = new Point(width / 2 + 2 * side, middle);
                context.DrawLine(pen, new Point(width / 2 - 2 * side, middle - 4), tip);
                context.DrawLine(pen, new Point(width / 2 - 2 * side, middle + 4), tip);
            }
        }

        // For screen readers, a slider in seconds.
        private sealed class Peer(Part part) : ControlAutomationPeer(part), IRangeValueProvider
        {
            public bool IsReadOnly => false;
            public double Minimum => 0;
            public double Maximum => Math.Round(part.timeline.Total, 2);
            public double Value => Math.Round(part.timeline.TimeOf(part), 2);
            public double SmallChange => 0.01;
            public double LargeChange => 1;
            public void SetValue(double value) => part.timeline.Set(part, value);
            protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Slider;
        }
    }
}
