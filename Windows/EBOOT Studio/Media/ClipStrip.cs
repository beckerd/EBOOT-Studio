using System.Runtime.InteropServices;

namespace EBOOTStudio.Media;

// What the timeline shows of a whole file: a row of pictures, or its loudness.
internal static class ClipStrip
{
    public sealed record Thumbnail(int Width, int Height, byte[] Pixels);

    // One picture for the middle of each of `count` equal parts, or null
    // where there's none to show.
    public static async Task<Thumbnail?[]> ThumbnailsAsync(MediaSource source, int count, int height, CancellationToken cancel)
    {
        var width = Math.Clamp((int)Math.Round(source.Size.Width * height / source.Size.Height), 1, height * 4);
        var part = source.Duration / count;
        var pictures = new Thumbnail?[count];
        await Parallel.ForAsync(0, count, new ParallelOptions { MaxDegreeOfParallelism = 3, CancellationToken = cancel }, async (index, cancel) =>
        {
            try
            {
                var pixels = await FFmpeg.RunAsync("ffmpeg", source.Thumbnail((index + 0.5) * part, part / 2, width, height), cancel: cancel);
                if (pixels.Length == width * height * 4) pictures[index] = new(width, height, pixels);
            }
            catch (FFmpegException) { }
        });
        // The picture can end before the sound does. Show the last one there.
        for (var index = 1; index < count; index++) pictures[index] ??= pictures[index - 1];
        return pictures;
    }

    // The loudest moment in each of `count` equal parts, against the loudest
    // of all. Empty if there's no sound to be read.
    public static async Task<float[]> PeaksAsync(MediaSource source, int count, CancellationToken cancel)
    {
        const int rate = 11_025;
        // Either side can be the loudest, so both count.
        var samplesPerPart = source.Duration * rate * 2 / count;
        var peaks = new float[count];
        long position = 0;
        try
        {
            await FFmpeg.ReadAsync(source.Sound(0, source.Duration, rate), 65_536, bytes =>
            {
                foreach (var sample in MemoryMarshal.Cast<byte, short>(bytes.Span))
                {
                    var part = Math.Min(count - 1, (int)(position++ / samplesPerPart));
                    peaks[part] = Math.Max(peaks[part], Math.Abs((float)sample));
                }
                return ValueTask.CompletedTask;
            }, cancel);
        }
        catch (FFmpegException) { return []; }
        if (position == 0) return [];
        var loudest = peaks.Max();
        return loudest > 0 ? Array.ConvertAll(peaks, peak => peak / loudest) : peaks;
    }
}
