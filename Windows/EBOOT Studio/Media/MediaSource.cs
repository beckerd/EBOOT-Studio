using System.Globalization;
using System.Text.Json;
using EBOOTStudio.Engine;

namespace EBOOTStudio.Media;

// Where something in the game came from, so its cut can be changed again.
internal sealed record ClipEdit(MediaSource Source, ClipTrim Trim)
{
    // Music follows a new cut of the icon only when the last cut supplied
    // both. Reframing, or music that was edited separately, leaves it alone.
    public bool RetimesMusic(ClipTrim next, ClipEdit? music) =>
        music?.Source == Source && music.Trim.HasSameTiming(Trim) && !next.HasSameTiming(Trim);
}

// A video, GIF or sound file, and how to have FFmpeg read it.
internal sealed class MediaSource
{
    // What FFmpeg is told to open. Without the prefix, a file name that looks
    // like one of its protocols would be taken for one.
    private readonly string input;
    private readonly int videoIndex;
    private readonly string scaling;
    private readonly bool isMono;
    private readonly ClipSource file;

    public string Path { get; }
    public double Duration { get; private init; }
    // The picture as it's shown: upright, with square pixels.
    public PictureSize Size { get; }
    public bool IsGIF { get; }
    public bool HasSound { get; }
    public bool HasVideo => videoIndex >= 0;

    public static async Task<MediaSource> OpenAsync(string path, CancellationToken cancel = default)
    {
        var file = await Task.Run(() => new ClipSource(path), cancel);
        try
        {
            var json = await FFmpeg.RunAsync("ffprobe", ["-show_format", "-show_streams", "-of", "json", "file:" + path], cancel: cancel);
            var source = new MediaSource(path, file, JsonDocument.Parse(json).RootElement);
            if (source.Duration > 0 || (!source.HasVideo && !source.HasSound)) return source;
            // Recordings made in a browser don't say how long they are.
            return new MediaSource(source, await source.MeasureAsync(cancel));
        }
        catch (Exception error) when (error is FFmpegException or JsonException)
        {
            throw new StudioException("The file isn’t a video, GIF or sound this app can read.");
        }
    }

    // Throws once the file has changed or gone.
    public void Check() => file.Check();

    private MediaSource(MediaSource source, double duration)
    {
        file = source.file;
        (Path, input, videoIndex, scaling, isMono) = (source.Path, source.input, source.videoIndex, source.scaling, source.isMono);
        (Size, IsGIF, HasSound, Duration) = (source.Size, source.IsGIF, source.HasSound, duration);
    }

    private MediaSource(string path, ClipSource file, JsonElement probe)
    {
        this.file = file;
        Path = path;
        input = "file:" + path;
        videoIndex = -1;
        scaling = "";
        var format = probe.GetProperty("format");
        Duration = Number(format, "duration") ?? 0;
        IsGIF = Text(format, "format_name") == "gif";
        foreach (var stream in probe.GetProperty("streams").EnumerateArray())
        {
            var kind = Text(stream, "codec_type");
            if (kind == "audio" && !HasSound) (HasSound, isMono) = (true, Number(stream, "channels") == 1);
            // Songs carry their cover as a video of one picture.
            if (kind != "video" || HasVideo || Number(stream.GetProperty("disposition"), "attached_pic") == 1) continue;
            var (width, height) = (Number(stream, "width") ?? 0, Number(stream, "height") ?? 0);
            if (width <= 0 || height <= 0) continue;
            videoIndex = stream.GetProperty("index").GetInt32();
            scaling = Scaling(stream, height);
            if (Text(stream, "sample_aspect_ratio")?.Split(':') is [var across, var down]
                && double.TryParse(across, CultureInfo.InvariantCulture, out var x)
                && double.TryParse(down, CultureInfo.InvariantCulture, out var y) && x > 0 && y > 0) width = Math.Round(width * x / y);
            var turned = stream.TryGetProperty("side_data_list", out var extras)
                && extras.EnumerateArray().Any(extra => Math.Abs((Number(extra, "rotation") ?? 0) % 180) == 90);
            Size = turned ? new(height, width) : new(width, height);
        }
    }

    // Players take high-definition video for BT.709 when it doesn't say, and
    // FFmpeg doesn't. HDR video is brought to ordinary brightness.
    private static string Scaling(JsonElement stream, double height)
    {
        if (Text(stream, "color_transfer") is "smpte2084" or "arib-std-b67") return ":out_primaries=bt709:out_transfer=bt709:intent=perceptual";
        return height >= 720 && Text(stream, "color_space") is null or "unknown" ? ":in_color_matrix=bt709" : "";
    }

    private async Task<double> MeasureAsync(CancellationToken cancel)
    {
        var report = await FFmpeg.RunAsync("ffmpeg", ["-i", input, "-c", "copy", "-f", "null", "-progress", "pipe:1", "-"], cancel: cancel);
        var lines = System.Text.Encoding.UTF8.GetString(report).Split('\n');
        // To FFmpeg, a photo is a video of one picture.
        return !HasSound && Last("frame=") <= 1 ? 0 : Last("out_time_us=") / 1e6;

        double Last(string name) =>
            long.TryParse(lines.LastOrDefault(line => line.StartsWith(name))?[name.Length..].Trim(), out var value) ? value : 0;
    }

    private static string? Text(JsonElement element, string name) =>
        element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    private static double? Number(JsonElement element, string name) =>
        !element.TryGetProperty(name, out var value) ? null
        : value.ValueKind == JsonValueKind.Number ? value.GetDouble()
        : double.TryParse(value.GetString(), CultureInfo.InvariantCulture, out var number) ? number : null;

    private static string Seconds(double value) => value.ToString("0.######", CultureInfo.InvariantCulture);

    // How to read `count` pictures from `start` on, at the PSP's 30000/1001 a
    // second, each the one a player would be showing just then. Reading begins
    // a second early to find the one that's already up at `start`.
    public IEnumerable<string> Pictures(double start, int count, int width, int height, string format, string then = "", int rounds = 1)
    {
        var from = Math.Max(0, start - 1);
        if (rounds > 1) yield return "-stream_loop";
        if (rounds > 1) yield return $"{rounds - 1}";
        foreach (var argument in (string[])["-ss", Seconds(from), "-i", input, "-map", $"0:{videoIndex}",
            "-vf", $"setpts=PTS-{Seconds(start - from)}/TB,fps=30000/1001:start_time=0:round=up,"
                + $"scale={width}:{height}:flags=bicubic+accurate_rnd+full_chroma_int{scaling}{then},format={format}",
            "-frames:v", $"{count}", "-f", "rawvideo", "pipe:1"]) yield return argument;
    }

    // The picture at `time`. Past the last one, which can come before the end
    // of the sound, that's the one to show. Null if there's none at all.
    public async Task<byte[]?> PictureAsync(double time, int width, int height, CancellationToken cancel)
    {
        byte[]? picture = null;
        foreach (var (start, count) in ((double, int)[])[(time, 1), (Math.Max(0, time - 1), 30)])
        {
            try
            {
                await FFmpeg.ReadAsync(Pictures(start, count, width, height, "bgra"), width * height * 4, pixels =>
                {
                    if (pixels.Length == width * height * 4) picture = pixels.ToArray();
                    return ValueTask.CompletedTask;
                }, cancel);
            }
            catch (FFmpegException) { }
            if (picture is not null) break;
        }
        return picture;
    }

    // How to read one picture near `time`, quickly. `reach` is how far off it may be.
    public IEnumerable<string> Thumbnail(double time, double reach, int width, int height)
    {
        // Going to the nearest place decoding can start saves the most in long films.
        if (reach > 12) yield return "-noaccurate_seek";
        foreach (var argument in (string[])["-ss", Seconds(time), "-i", input, "-map", $"0:{videoIndex}",
            "-vf", $"scale={width}:{height}{scaling},format=bgra", "-frames:v", "1", "-f", "rawvideo", "pipe:1"]) yield return argument;
    }

    // How to read sound as 16-bit stereo. Silence stands in for any that's
    // missing at the start, which keeps it in step with the picture. Left to
    // itself, FFmpeg turns the volume down for mono and surround sound.
    public IEnumerable<string> Sound(double start, double duration, int rate) =>
        ["-ss", Seconds(start), "-t", Seconds(duration), "-i", input, "-map", "0:a:0",
            "-af", isMono ? "pan=stereo|c0=c0|c1=c0,aresample=async=1:first_pts=0" : "aresample=async=1:first_pts=0:ochl=stereo:rematrix_maxval=1000",
            "-ac", "2", "-ar", $"{rate}", "-f", "s16le", "pipe:1"];
}
