using System.Diagnostics;
using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using EBOOTStudio.Engine;
using EBOOTStudio.Media;

namespace EBOOTStudio.ViewModels;

internal static class Pixels
{
    // A picture from rows of blue, green, red and one unused byte.
    public static unsafe Bitmap ToBitmap(ReadOnlySpan<byte> pixels, int width, int height)
    {
        fixed (byte* start = pixels)
            return new Bitmap(PixelFormat.Bgra8888, AlphaFormat.Opaque, (nint)start, new PixelSize(width, height), new Vector(96, 96), width * 4);
    }
}

// Plays an animated icon over and over, once asked to.
internal sealed partial class IconPreview : ObservableObject, IDisposable
{
    private readonly DispatcherTimer timer;
    private readonly Stopwatch clock = new();
    private readonly CancellationTokenSource closing = new();
    private List<byte[]> pictures = [];
    private int shown = -1;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsLoading))]
    public partial Bitmap? Picture { get; private set; }

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsLoading))]
    public partial bool HasFailed { get; private set; }

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(Hint))]
    public partial bool IsPlaying { get; private set; }

    public bool IsLoading => Picture is null && !HasFailed;
    public string Hint => IsPlaying ? "Pause animated icon" : "Play animated icon";
    public Task Loading { get; }

    public IconPreview(byte[] icon)
    {
        timer = new(TimeSpan.FromSeconds(1 / AnimatedIcon.PicturesPerSecond), DispatcherPriority.Render, (_, _) => ShowPicture());
        timer.Stop();
        Loading = LoadAsync(icon);
    }

    private async Task LoadAsync(byte[] icon)
    {
        try
        {
            pictures = await AnimatedIcon.PreviewAsync(icon, closing.Token);
            if (!closing.IsCancellationRequested) ShowPicture();
        }
        catch (OperationCanceledException) { }
        catch (Exception error) when (error is StudioException or FFmpegException) { HasFailed = true; }
    }

    private void ShowPicture()
    {
        var index = (int)(clock.Elapsed.TotalSeconds * AnimatedIcon.PicturesPerSecond) % pictures.Count;
        if (index == shown) return;
        shown = index;
        var last = Picture;
        Picture = Pixels.ToBitmap(pictures[index], (int)AnimatedIcon.Size.Width, (int)AnimatedIcon.Size.Height);
        last?.Dispose();
    }

    [RelayCommand]
    private void Toggle()
    {
        if (IsPlaying)
        {
            Pause();
            return;
        }
        IsPlaying = true;
        clock.Start();
        timer.Start();
    }

    public void Pause()
    {
        IsPlaying = false;
        clock.Stop();
        timer.Stop();
    }

    public void Dispose()
    {
        closing.Cancel();
        Pause();
        var last = Picture;
        Picture = null;
        last?.Dispose();
    }
}

// Plays a game's music over and over, once asked to.
internal sealed partial class MusicPreview : ObservableObject, IDisposable
{
    private readonly byte[] music;
    private readonly DispatcherTimer timer;
    private SoundPlayer? player;
    // Something else took over while the music was being decoded.
    private bool wasPaused;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(Hint))]
    public partial bool IsPlaying { get; private set; }

    [ObservableProperty]
    public partial bool IsLoading { get; private set; }

    // Whether there's a place in the music to show.
    [ObservableProperty]
    public partial bool IsReady { get; private set; }

    [ObservableProperty]
    public partial double Progress { get; private set; }

    [ObservableProperty]
    public partial string Time { get; private set; } = "Play music";

    [ObservableProperty]
    public partial string? Error { get; private set; }

    public string Hint => IsPlaying ? "Pause music" : "Play music";

    public MusicPreview(byte[] music)
    {
        this.music = music;
        timer = new(TimeSpan.FromSeconds(0.1), DispatcherPriority.Background, (_, _) => ShowTime());
        timer.Stop();
    }

    [RelayCommand]
    private async Task ToggleAsync()
    {
        if (IsPlaying)
        {
            Pause();
            return;
        }
        if (player is null)
        {
            (IsLoading, wasPaused) = (true, false);
            try
            {
                var wave = await Task.Run(() => PSPMedia.MusicWave(music));
                if (wasPaused) return;
                player = SoundPlayer.Play(MemoryMarshal.Cast<byte, short>(wave.AsSpan(44)),
                    BitConverter.ToInt32(wave, 24), BitConverter.ToUInt16(wave, 22), repeats: true);
            }
            catch (StudioException error)
            {
                Error = error.Message;
                return;
            }
            finally { IsLoading = false; }
        }
        else player.Resume();
        IsPlaying = IsReady = true;
        ShowTime();
        timer.Start();
    }

    private void ShowTime()
    {
        if (player is null) return;
        var time = player.Elapsed % player.Duration;
        Progress = time / player.Duration;
        Time = $"{Words.Clock(time)} / {Words.Clock(player.Duration)}";
    }

    public void Pause()
    {
        (IsPlaying, wasPaused) = (false, true);
        timer.Stop();
        player?.Pause();
    }

    public void Dispose()
    {
        Pause();
        player?.Dispose();
        player = null;
    }
}
