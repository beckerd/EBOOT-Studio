namespace EBOOTStudio.Engine;

internal enum ClipEdge { Start, End, Move }

internal enum Framing { Fill, Fit, Stretch }

// Which part of a video or sound to use, and how its picture sits in the icon.
// The engine does the arithmetic, so both apps cut and crop alike.
internal readonly unsafe record struct ClipTrim(double Start, double Duration, Framing Mode = Framing.Fill,
    double Zoom = 1, double X = 0.5, double Y = 0.5)
{
    public const double Longest = 15;
    public const double SmallestZoom = 1, LargestZoom = 4;

    public static readonly ClipTrim Whole = new(0, Longest);

    public double End => Start + Duration;

    public bool HasSameTiming(ClipTrim other) => Start == other.Start && Duration == other.Duration;

    public ClipTrim Adjusted(ClipEdge edge, double time, double total)
    {
        var values = Values();
        Native.eboot_trim_adjust(values.Numbers, (int)edge, time, 0, total);
        return values.Trim(Mode);
    }

    public ClipTrim Nudged(ClipEdge edge, bool forward, double total)
    {
        var values = Values();
        Native.eboot_trim_nudge(values.Numbers, (int)edge, forward ? 1 : 0, 0, total);
        return values.Trim(Mode);
    }

    // Null when the clip lies outside a source this long.
    public ClipTrim? LimitedTo(double total)
    {
        var values = Values();
        return Native.eboot_trim_limit(values.Numbers, total) != 0 ? values.Trim(Mode) : null;
    }

    // Where the whole picture goes on a canvas that shows part of it.
    public PictureRect Place(PictureSize source, PictureSize canvas)
    {
        var values = Values();
        var rect = stackalloc double[4];
        Native.eboot_framing_place(values.Numbers, source.Width, source.Height, canvas.Width, canvas.Height, rect);
        return new PictureRect(rect[0], rect[1], rect[2], rect[3]);
    }

    public ClipTrim Moved(double x, double y, PictureSize source, PictureSize canvas)
    {
        var values = Values();
        Native.eboot_framing_move(values.Numbers, x, y, source.Width, source.Height, canvas.Width, canvas.Height);
        return values.Trim(Mode);
    }

    public ClipTrim Zoomed(double zoom, double x, double y, PictureSize source, PictureSize canvas)
    {
        var values = Values();
        Native.eboot_framing_zoom(values.Numbers, zoom, x, y, source.Width, source.Height, canvas.Width, canvas.Height);
        return values.Trim(Mode);
    }

    private struct Six
    {
        public fixed double Numbers[6];

        public readonly ClipTrim Trim(Framing mode) =>
            new(Numbers[0], Numbers[1], mode, Numbers[3], Numbers[4], Numbers[5]);
    }

    private Six Values()
    {
        var six = new Six();
        six.Numbers[0] = Start;
        six.Numbers[1] = Duration;
        six.Numbers[2] = (int)Mode;
        six.Numbers[3] = Zoom;
        six.Numbers[4] = X;
        six.Numbers[5] = Y;
        return six;
    }
}

internal readonly record struct PictureSize(double Width, double Height);

internal readonly record struct PictureRect(double X, double Y, double Width, double Height);

// A video or sound file as it was when it was chosen.
internal sealed class ClipSource
{
    private readonly EngineObject handle;

    public ClipSource(string path)
    {
        Native.Check(Native.eboot_clip_open(path, out var clip, out var message), message);
        handle = new EngineObject(clip);
    }

    // Throws once the file has changed or gone.
    public void Check() => Native.Check(Native.eboot_clip_check(handle, out var message), message);
}
