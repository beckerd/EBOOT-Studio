using System.Diagnostics;
using System.Threading.Channels;
using Avalonia;
using Avalonia.Media.Imaging;
using EBOOTStudio.Engine;
using EBOOTStudio.ViewModels;

namespace EBOOTStudio.Media;

// Plays part of a clip once: its sound, and its pictures when they're due.
internal sealed class ClipPlayback : IDisposable
{
    private readonly CancellationTokenSource stop = new();
    // A few pictures ahead of time. FFmpeg waits while there's no room.
    private readonly Channel<Bitmap> pictures = Channel.CreateBounded<Bitmap>(8);
    private readonly double start, end;
    private SoundPlayer? player;
    private int shown = -1;

    private ClipPlayback(double start, double end) => (this.start, this.end) = (start, end);

    public double Position => Math.Min(end, start + (player?.Elapsed ?? 0));

    public static async Task<ClipPlayback> StartAsync(MediaSource source, double start, double end, PixelSize size)
    {
        var playback = new ClipPlayback(start, end);
        try
        {
            if (source.HasVideo) _ = playback.ReadAsync(source, size);
            else playback.pictures.Writer.Complete();
            // Sound can end before the picture does. The rest is silence, so
            // that the clock runs to the end.
            var samples = new short[(int)Math.Ceiling((end - start) * MenuMusic.SampleRate) * 2];
            if (source.HasSound)
            {
                var sound = await FFmpeg.RunAsync("ffmpeg", source.Sound(start, end - start, MenuMusic.SampleRate), cancel: playback.stop.Token);
                sound.AsSpan(0, Math.Min(sound.Length, samples.Length * 2)).CopyTo(System.Runtime.InteropServices.MemoryMarshal.AsBytes(samples.AsSpan()));
            }
            await playback.pictures.Reader.WaitToReadAsync(playback.stop.Token);
            // Without a sound card there's still something to see.
            try { playback.player = SoundPlayer.Play(samples, MenuMusic.SampleRate, 2, repeats: false); }
            catch (StudioException) { playback.player = new SilentPlayer(samples, MenuMusic.SampleRate, 2, repeats: false); }
            return playback;
        }
        catch
        {
            playback.Dispose();
            throw;
        }
    }

    private async Task ReadAsync(MediaSource source, PixelSize size)
    {
        var count = (int)Math.Ceiling((end - start) * AnimatedIcon.PicturesPerSecond);
        try
        {
            await FFmpeg.ReadAsync(source.Pictures(start, count, size.Width, size.Height, "bgra"), size.Width * size.Height * 4, async pixels =>
            {
                if (pixels.Length == size.Width * size.Height * 4)
                    await pictures.Writer.WriteAsync(Pixels.ToBitmap(pixels.Span, size.Width, size.Height), stop.Token);
            }, stop.Token);
        }
        catch (Exception error) when (error is OperationCanceledException or FFmpegException or StudioException) { Debug.WriteLine(error); }
        pictures.Writer.TryComplete();
    }

    // The picture that's due, unless it's the one that was handed out last.
    // It belongs to the caller.
    public Bitmap? NextPicture()
    {
        Bitmap? next = null;
        var due = (int)((player?.Elapsed ?? 0) * AnimatedIcon.PicturesPerSecond);
        while (shown < due && pictures.Reader.TryRead(out var picture))
        {
            next?.Dispose();
            next = picture;
            shown++;
        }
        return next;
    }

    public void Dispose()
    {
        stop.Cancel();
        player?.Dispose();
        pictures.Writer.TryComplete();
        while (pictures.Reader.TryRead(out var picture)) picture.Dispose();
    }
}
