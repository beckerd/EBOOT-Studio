using Avalonia;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using EBOOTStudio.Engine;
using EBOOTStudio.Media;

namespace EBOOTStudio.ViewModels;

// Chooses the part of a clip to use, and how its picture sits in the icon.
internal sealed partial class TrimViewModel : ObservableObject, IDisposable
{
    // The icon's shape, as large as the window shows it.
    public static readonly PictureSize Canvas = new(540, 300);
    private const int Pictures = 9, Peaks = 164, StripHeight = 54;

    private readonly CancellationTokenSource closing = new();
    private readonly DispatcherTimer timer;
    private readonly MediaSource source;
    private ClipPlayback? playback;
    private double? wanted;
    private bool isReading;
    // How often playing was stopped. A start that took a while can tell from it
    // that it's no longer wanted.
    private int pauses;

    public TrimViewModel(ClipEdit clip, bool isSoundOnly)
    {
        (source, Clip, IsSoundOnly) = (clip.Source, clip.Trim, isSoundOnly);
        timer = new(TimeSpan.FromMilliseconds(15), DispatcherPriority.Render, (_, _) => Follow());
        timer.Stop();
        Seek(Clip.Start);
        Loading = LoadStripAsync();
    }

    public string FileName => Path.GetFileName(source.Path);
    public double Total => source.Duration;
    public string Length => Words.FineClock(Total);
    public bool HasPicture => source.HasVideo;
    public PictureSize SourceSize => source.Size;
    public bool IsSoundOnly { get; }
    public bool IsFramed => !IsSoundOnly;
    public string Heading => IsSoundOnly ? "Trim Music" : "Edit Animated Icon";
    public Task Loading { get; }

    [ObservableProperty]
    public partial Bitmap? Picture { get; private set; }

    // Set when the clip wouldn't play. It can still be used.
    [ObservableProperty]
    public partial string? Error { get; private set; }

    [ObservableProperty]
    public partial IReadOnlyList<Bitmap?> Thumbnails { get; private set; } = [];

    [ObservableProperty]
    public partial IReadOnlyList<float> Loudness { get; private set; } = [];

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(Mode), nameof(IsFill), nameof(IsFit), nameof(IsStretch), nameof(Zoom), nameof(ZoomText))]
    [NotifyPropertyChangedFor(nameof(StartText), nameof(EndText), nameof(DurationText))]
    [NotifyCanExecuteChangedFor(nameof(ZoomInCommand), nameof(ZoomOutCommand))]
    public partial ClipTrim Clip { get; private set; }

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(PositionText))]
    public partial double Position { get; private set; }

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(PlayHint))]
    public partial bool IsPlaying { get; private set; }

    public string PositionText => Words.FineClock(Position);
    public string StartText => Words.FineClock(Clip.Start);
    public string EndText => Words.FineClock(Clip.End);
    public string DurationText => $"{Clip.Duration:0.00} s";
    public string PlayHint => IsPlaying ? "Pause" : "Play selection";

    // Tells the window to go, along with the choice if one was made.
    public event Action<ClipTrim?>? Finished;

    // The timeline works without these, so nothing waits for them.
    private async Task LoadStripAsync()
    {
        try
        {
            if (IsSoundOnly)
            {
                Loudness = await ClipStrip.PeaksAsync(source, Peaks, closing.Token);
                return;
            }
            var pictures = await ClipStrip.ThumbnailsAsync(source, Pictures, StripHeight * 2, closing.Token);
            Thumbnails = Array.ConvertAll(pictures, picture => picture is null ? null : Pixels.ToBitmap(picture.Pixels, picture.Width, picture.Height));
        }
        catch (OperationCanceledException) { }
    }

    // The picture

    // Enough detail for the window on a sharp screen, and no more than there is.
    private PixelSize PreviewSize
    {
        get
        {
            var scale = Math.Min(1, Math.Sqrt(960 * 540 / (SourceSize.Width * SourceSize.Height)));
            return new(Math.Max(1, (int)(SourceSize.Width * scale)), Math.Max(1, (int)(SourceSize.Height * scale)));
        }
    }

    private void Show(Bitmap picture)
    {
        var last = Picture;
        Picture = picture;
        last?.Dispose();
    }

    // Moves the playhead. The end is exclusive: the picture is the last one
    // inside the cut, while the playhead sits right on the handle.
    private void Seek(double time)
    {
        Pause();
        Position = time;
        if (!HasPicture) return;
        wanted = Math.Max(Clip.Start, Math.Min(time, Clip.End - 0.001));
        if (!isReading) _ = ReadPicturesAsync();
    }

    // One at a time, and always the latest that was asked for.
    private async Task ReadPicturesAsync()
    {
        isReading = true;
        try
        {
            while (wanted is { } time)
            {
                wanted = null;
                var size = PreviewSize;
                var pixels = await source.PictureAsync(time, size.Width, size.Height, closing.Token);
                if (pixels is not null && !IsPlaying) Show(Pixels.ToBitmap(pixels, size.Width, size.Height));
            }
        }
        catch (OperationCanceledException) { }
        finally { isReading = false; }
    }

    // Playing

    [RelayCommand]
    private async Task PlayAsync()
    {
        if (IsPlaying)
        {
            Pause();
            return;
        }
        if (Position >= Clip.End - 0.001) Position = Clip.Start;
        (IsPlaying, Error) = (true, null);
        var before = pauses;
        try
        {
            var started = await ClipPlayback.StartAsync(source, Math.Max(Clip.Start, Position), Clip.End, PreviewSize);
            // It may have been paused while the first pictures were read, and
            // even started again.
            if (pauses != before)
            {
                started.Dispose();
                return;
            }
            playback = started;
            timer.Start();
        }
        catch (Exception error) when (error is FFmpegException or StudioException)
        {
            if (pauses != before) return;
            Pause();
            Error = "This clip couldn’t be played here. You can still use it.";
        }
    }

    private void Follow()
    {
        if (playback is null) return;
        Position = playback.Position;
        if (playback.NextPicture() is { } picture) Show(picture);
        if (Position < Clip.End - 0.001) return;
        Pause();
        Position = Clip.End;
    }

    public void Pause()
    {
        pauses++;
        IsPlaying = false;
        timer.Stop();
        playback?.Dispose();
        playback = null;
    }

    // Changes from the timeline and the picture

    public void Edit(ClipTrim clip, double position)
    {
        Clip = clip;
        Seek(position);
    }

    public void Reframe(ClipTrim clip) => Clip = clip;

    public Framing Mode
    {
        get => Clip.Mode;
        set => Clip = Clip with { Mode = value };
    }

    // One for each choice. Only the one that's chosen has something to say.
    public bool IsFill { get => Mode == Framing.Fill; set { if (value) Mode = Framing.Fill; } }
    public bool IsFit { get => Mode == Framing.Fit; set { if (value) Mode = Framing.Fit; } }
    public bool IsStretch { get => Mode == Framing.Stretch; set { if (value) Mode = Framing.Stretch; } }

    public double Zoom
    {
        get => Clip.Zoom;
        set => Clip = Clip.Zoomed(value, Canvas.Width / 2, Canvas.Height / 2, SourceSize, Canvas);
    }

    public string ZoomText => $"{Clip.Zoom:0.00}×";
    private bool CanZoomIn => Clip.Zoom < ClipTrim.LargestZoom;
    private bool CanZoomOut => Clip.Zoom > ClipTrim.SmallestZoom;

    [RelayCommand(CanExecute = nameof(CanZoomIn))]
    private void ZoomIn() => Zoom += 0.1;

    [RelayCommand(CanExecute = nameof(CanZoomOut))]
    private void ZoomOut() => Zoom -= 0.1;

    [RelayCommand]
    private void UseClip() => Finished?.Invoke(Clip);

    [RelayCommand]
    private void Cancel() => Finished?.Invoke(null);

    public void Dispose()
    {
        closing.Cancel();
        Pause();
        var picture = Picture;
        Picture = null;
        picture?.Dispose();
    }
}
