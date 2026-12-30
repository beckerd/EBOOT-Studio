using System.Globalization;
using EBOOTStudio.Engine;

namespace EBOOTStudio.Media;

// Turns a video or a GIF into an animated icon (ICON1.PMF): 144 by 80 pixels at
// 29.97 pictures a second, without sound. This follows AnimatedIcon.swift in the
// Mac app, with x264 in place of the Mac's encoder.
internal static class AnimatedIcon
{
    public const double PicturesPerSecond = 30000.0 / 1001;
    public static readonly PictureSize Size = new(Width, Height);
    private const int Width = 144, Height = 80;
    // Brightness for every pixel, then two colour values for every 2 by 2 block.
    private const int PictureBytes = Width * Height * 3 / 2;

    // The menu gives the icon and the music together about 500 kB, going by
    // what people have found to work. This leaves the music half of it.
    public const int SizeLimit = 240_000;
    // Short GIFs are repeated to last about this long, so that the icon
    // doesn't have to start over several times a second.
    private const double Shortest = 4;
    // More than this doesn't show at the icon's size.
    private const int HighestBitRate = 300_000;

    public static async Task<byte[]> MakeAsync(MediaSource source, ClipTrim trim, Action<double> progress, CancellationToken cancel)
    {
        var film = await FilmAsync(source, trim, value => progress(value * 0.6), cancel);
        return await EncodeAsync(film, value => progress(0.6 + value * 0.4), cancel);
    }

    // The icon's pictures, one for each 1001/30000 of a second.
    public static async Task<List<byte[]>> FilmAsync(MediaSource source, ClipTrim trim, Action<double> progress, CancellationToken cancel)
    {
        if (!source.HasVideo || trim.LimitedTo(source.Duration) is not { } clip)
            throw new StudioException("The file isn’t a video or GIF this app can read.");

        // Repeat only whole GIFs. A deliberately trimmed excerpt should keep
        // the exact duration chosen in the editor.
        var isWhole = source.IsGIF && clip.Start == 0 && clip.Duration == source.Duration;
        var rounds = isWhole ? Math.Max(1, (int)(Shortest / clip.Duration)) : 1;
        var seconds = Math.Min(clip.Duration * rounds, ClipTrim.Longest);
        var count = Math.Max(1, (int)Math.Round(seconds * PicturesPerSecond, MidpointRounding.AwayFromZero));

        // Placed at twice the size and then halved, which puts the crop within
        // a quarter of a pixel. Black goes behind transparency and around Fit.
        var place = clip.Place(source.Size, Size);
        var (width, height) = ((int)Math.Round(place.Width * 2), (int)Math.Round(place.Height * 2));
        var (left, top) = ((int)Math.Round(place.X * 2), (int)Math.Round(place.Y * 2));
        var fit = clip.Mode == Framing.Fit
            ? $"pad={Width * 2}:{Height * 2}:{left}:{top}:black"
            : $"crop={Width * 2}:{Height * 2}:{-left}:{-top}";
        var then = $",format=gbrap,premultiply=inplace=1,{fit},"
            + $"scale={Width}:{Height}:flags=area:out_range=full:out_color_matrix=bt601";

        var film = new List<byte[]>(count);
        try
        {
            await FFmpeg.ReadAsync(source.Pictures(clip.Start, count, Math.Max(1, width), Math.Max(1, height), "yuvj420p", then, rounds),
                PictureBytes, picture =>
                {
                    if (picture.Length == PictureBytes) film.Add(picture.ToArray());
                    progress((double)film.Count / count);
                    return ValueTask.CompletedTask;
                }, cancel);
        }
        // A file that's damaged further on still gives what came before.
        catch (FFmpegException) { }
        if (film.Count == 0) throw new StudioException("The file isn’t a video or GIF this app can read.");
        // The picture can end before the sound does. Hold the last one.
        while (film.Count < count) film.Add(film[^1]);
        return film;
    }

    // The PMF for `film`, small enough for the menu.
    public static async Task<byte[]> EncodeAsync(List<byte[]> film, Action<double> progress, CancellationToken cancel)
    {
        var seconds = film.Count / PicturesPerSecond;
        var done = 0.0;
        // Asking the encoder for a lower rate is tried first. Pictures full of
        // fine detail can stay too large even at its coarsest, though, and then
        // each stage softens them a little more and holds each one a picture
        // longer, which is what makes them cheap to encode.
        for (var stage = 0; stage < 7; stage++)
        {
            if (stage > 0) film = Simplified(film, stage);
            // The container and the messages around each picture take their share.
            var bitRate = Math.Min(HighestBitRate, (int)(SizeLimit * 8 * 0.85 / seconds));
            int? lastSize = null;
            for (var attempt = 0; attempt < 4; attempt++)
            {
                var icon = PSPMedia.MakeIcon(await VideoAsync(film, bitRate, cancel));
                if (icon.Length <= SizeLimit)
                {
                    progress(1);
                    return icon;
                }
                done += (1 - done) / 3;
                progress(done);
                // Hardly smaller than last time: the encoder has no coarser
                // setting left to give.
                if (icon.Length * 100L > lastSize * 95L) break;
                lastSize = icon.Length;
                bitRate = (int)((double)bitRate * SizeLimit / icon.Length * 0.9);
            }
        }
        throw new StudioException("The video couldn’t be made small enough for an animated icon.");
    }

    // What Sony's icons use: Main profile with arithmetic coding, one slice a
    // picture, each built on the one before, and a fresh start every second.
    // The engine refuses a stream that strays from that.
    private static Task<byte[]> VideoAsync(List<byte[]> film, int bitRate, CancellationToken cancel) =>
        FFmpeg.RunAsync("ffmpeg", ["-f", "rawvideo", "-pix_fmt", "yuvj420p", "-video_size", $"{Width}x{Height}",
            "-framerate", "30000/1001", "-i", "pipe:0", "-c:v", "libx264", "-profile:v", "main", "-preset", "slower",
            "-b:v", bitRate.ToString(CultureInfo.InvariantCulture), "-x264-params",
            "bframes=0:ref=1:slices=1:weightp=0:cabac=1:8x8dct=0:scenecut=0:keyint=30:min-keyint=30",
            "-f", "h264", "pipe:1"], film.SelectMany(picture => picture).ToArray(), cancel);

    // `film` with every picture blurred slightly and shown `count` pictures in
    // a row before the next one gets its turn.
    private static List<byte[]> Simplified(List<byte[]> film, int count)
    {
        var softer = film.ConvertAll(Softened);
        return [.. softer.Select((_, index) => softer[index - index % count])];
    }

    private static byte[] Softened(byte[] picture)
    {
        var result = new byte[picture.Length];
        const int luma = Width * Height, chroma = luma / 4;
        Soften(picture.AsSpan(0, luma), result.AsSpan(0, luma), Width);
        Soften(picture.AsSpan(luma, chroma), result.AsSpan(luma, chroma), Width / 2);
        Soften(picture.AsSpan(luma + chroma, chroma), result.AsSpan(luma + chroma, chroma), Width / 2);
        return result;
    }

    // Each value averaged with its neighbours, across and then down.
    private static void Soften(ReadOnlySpan<byte> plane, Span<byte> result, int width)
    {
        var rows = plane.Length / width;
        var across = new byte[plane.Length];
        for (var here = 0; here < plane.Length; here++)
        {
            var column = here % width;
            var (before, after) = (column > 0 ? here - 1 : here, column + 1 < width ? here + 1 : here);
            across[here] = (byte)((plane[before] + 2 * plane[here] + plane[after] + 2) / 4);
        }
        for (var here = 0; here < plane.Length; here++)
        {
            var row = here / width;
            var (above, below) = (row > 0 ? here - width : here, row + 1 < rows ? here + width : here);
            result[here] = (byte)((across[above] + 2 * across[here] + across[below] + 2) / 4);
        }
    }

    // An icon's pictures, ready to draw.
    public static async Task<List<byte[]>> PreviewAsync(byte[] icon, CancellationToken cancel)
    {
        var (video, count) = await Task.Run(() => PSPMedia.IconVideo(icon), cancel);
        var pictures = new List<byte[]>(count);
        var bytes = await FFmpeg.RunAsync("ffmpeg", ["-f", "h264", "-framerate", "30000/1001", "-i", "pipe:0",
            "-vf", $"scale={Width}:{Height},format=bgra", "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1"], video, cancel);
        for (var start = 0; start + Width * Height * 4 <= bytes.Length; start += Width * Height * 4)
            pictures.Add(bytes[start..(start + Width * Height * 4)]);
        return pictures.Count > 0 ? pictures : throw new FFmpegException("The icon has no pictures.");
    }
}
