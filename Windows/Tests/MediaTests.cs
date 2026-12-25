using EBOOTStudio.Engine;
using EBOOTStudio.Media;
using SkiaSharp;

namespace EBOOTStudio.Tests;

public sealed class MediaTests : IDisposable
{
    private readonly Scratch scratch = new();
    public void Dispose() => scratch.Dispose();

    private static Task<List<byte[]>> FilmAsync(MediaSource source, ClipTrim trim) => AnimatedIcon.FilmAsync(source, trim, _ => { }, default);

    // The brightness of one pixel, and its two colour values.
    private static (int Luma, int Blue, int Red) Pixel(byte[] picture, int x, int y) =>
        (picture[y * 144 + x], picture[144 * 80 + y / 2 * 72 + x / 2], picture[144 * 100 + y / 2 * 72 + x / 2]);

    private static void Near(int expected, int actual, int within) => Assert.InRange(actual, expected - within, expected + within);

    // Each picture's brightness is its number, so one that's early or late shows.
    [Theory]
    [InlineData("24", 0)]
    [InlineData("24", 1.37)]
    [InlineData("30000/1001", 2.5)]
    [InlineData("60", 0.75)]
    [InlineData("2", 2.25)]
    public async Task ShowsThePictureThatAPlayerWould(string rate, double start)
    {
        var parts = rate.Split('/').Select(double.Parse).ToArray();
        var perSecond = parts[0] / parts.ElementAtOrDefault(1) is var value && double.IsFinite(value) ? value : parts[0];
        var path = await scratch.ClipAsync("numbered.mp4", "-f", "lavfi", "-i",
            $"color=c=black:s=288x160:r={rate}:d=5,format=yuv420p,geq=lum='mod(N,60)*3+16':cb=128:cr=128", "-c:v", "libx264", "-qp", "0", "-g", "48");
        var film = await FilmAsync(await MediaSource.OpenAsync(path), new(start, 2));
        Assert.Equal(60, film.Count);
        for (var index = 0; index < film.Count; index++)
        {
            var number = (int)((start + index * 1001 / 30000.0) * perSecond + 1e-6);
            // Video keeps black at 16 and white at 235. The icon uses the full range.
            Near(number % 60 * 3 * 255 / 219, Pixel(film[index], 72, 40).Luma, 1);
        }
    }

    [Fact]
    public async Task CropsPadsAndStretchesLikeThePreview()
    {
        // Red on the left, blue on the right, twice as wide as the icon is.
        var path = await scratch.ClipAsync("halves.mp4", "-f", "lavfi", "-i", "color=c=red:s=640x360:r=30:d=1",
            "-f", "lavfi", "-i", "color=c=blue:s=640x360:r=30:d=1", "-filter_complex", "[0][1]hstack,format=yuv444p", "-c:v", "libx264", "-qp", "0");
        var source = await MediaSource.OpenAsync(path);
        Assert.Equal(new PictureSize(1280, 360), source.Size);
        (int, int, int) red = (76, 85, 255), blue = (29, 255, 107);
        void Matches((int Luma, int Blue, int Red) expected, (int Luma, int Blue, int Red) pixel)
        {
            Near(expected.Luma, pixel.Luma, 3);
            Near(expected.Blue, pixel.Blue, 3);
            Near(expected.Red, pixel.Red, 3);
        }

        var middle = (await FilmAsync(source, new(0, 1)))[0];
        Matches(red, Pixel(middle, 60, 40));
        Matches(blue, Pixel(middle, 84, 40));
        var left = (await FilmAsync(source, new(0, 1, X: 0)))[0];
        Matches(red, Pixel(left, 136, 40));
        var fitted = (await FilmAsync(source, new(0, 1, Framing.Fit)))[0];
        Assert.Equal((0, 128, 128), Pixel(fitted, 10, 4));
        Matches(red, Pixel(fitted, 10, 40));
        var stretched = (await FilmAsync(source, new(0, 1, Framing.Stretch)))[0];
        Matches(red, Pixel(stretched, 4, 4));
        Matches(blue, Pixel(stretched, 140, 76));
    }

    [Fact]
    public async Task ReadsTurnedAndWidenedVideo()
    {
        var upright = await scratch.ClipAsync("wide.mp4", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=30:d=1", "-c:v", "libx264", "-pix_fmt", "yuv420p");
        var turned = await scratch.ClipAsync("turned.mp4", "-display_rotation", "90", "-i", upright, "-c", "copy");
        Assert.Equal(new PictureSize(360, 640), (await MediaSource.OpenAsync(turned)).Size);
        var widened = await scratch.ClipAsync("widened.mp4", "-f", "lavfi", "-i", "testsrc2=s=720x480:r=30:d=1", "-vf", "setsar=32/27", "-c:v", "libx264", "-pix_fmt", "yuv420p");
        Assert.Equal(new PictureSize(853, 480), (await MediaSource.OpenAsync(widened)).Size);
    }

    [Fact]
    public async Task RepeatsOnlyWholeShortGIFs()
    {
        var path = await scratch.ClipAsync("short.gif", "-f", "lavfi", "-i", "color=c=black:s=144x80:r=10:d=1.5,format=gray,geq=lum='N*16+8'");
        var source = await MediaSource.OpenAsync(path);
        Assert.True(source.IsGIF);
        Assert.Equal(1.5, source.Duration, 3);
        var film = await FilmAsync(source, ClipTrim.Whole);
        Assert.Equal(90, film.Count);
        for (var index = 0; index < film.Count; index++)
            Near((int)(index * 1001 / 30000.0 % 1.5 * 10 + 1e-6) * 16 + 8, Pixel(film[index], 70, 40).Luma, 2);
        Assert.Equal(30, (await FilmAsync(source, new(0.5, 1))).Count);
    }

    [Fact]
    public async Task PutsBlackBehindTransparency()
    {
        var path = await scratch.ClipAsync("clear.gif", "-f", "lavfi", "-i", "color=c=white:s=144x80:r=10:d=1",
            "-vf", "format=rgba,geq=r=255:g=255:b=255:a='if(lt(X,72),255,0)',split[a][b];[a]palettegen=reserve_transparent=1[p];[b][p]paletteuse");
        var picture = (await FilmAsync(await MediaSource.OpenAsync(path), ClipTrim.Whole))[0];
        Near(255, Pixel(picture, 30, 40).Luma, 2);
        Near(0, Pixel(picture, 110, 40).Luma, 2);
    }

    [Fact]
    public async Task MakesAnIconThePSPsFormatHolds()
    {
        var path = await scratch.ClipAsync("clip.mp4", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=30:d=6", "-c:v", "libx264", "-pix_fmt", "yuv420p");
        var film = await FilmAsync(await MediaSource.OpenAsync(path), new(1, 4));
        var icon = await AnimatedIcon.EncodeAsync(film, _ => { }, default);
        Assert.InRange(icon.Length, 20_000, AnimatedIcon.SizeLimit);

        using var game = Game.Open(scratch.Write("EBOOT.PBP", Fixtures.PBP("Game")));
        Assert.True(game.Replace("ICON1.PMF", icon));
        var section = game.Report().Sections["ICON1.PMF"];
        Assert.Equal((144, 80), (section.Width, section.Height));
        Assert.Equal(4, section.Seconds!.Value, 1);

        var shown = await AnimatedIcon.PreviewAsync(icon, default);
        Assert.Equal(film.Count, shown.Count);
        double error = 0;
        for (var pixel = 0; pixel < 144 * 80; pixel++)
        {
            var bgra = shown[60].AsSpan(pixel * 4);
            error += Math.Pow((77 * bgra[2] + 150 * bgra[1] + 29 * bgra[0]) / 256.0 - film[60][pixel], 2);
        }
        Assert.InRange(Math.Sqrt(error / (144 * 80)), 0, 12);
    }

    [Fact]
    public async Task SqueezesNoiseIntoTheLimit()
    {
        var random = new Random(7);
        var film = Enumerable.Range(0, 450).Select(_ => { var picture = new byte[17_280]; random.NextBytes(picture); return picture; }).ToList();
        double last = 0;
        var icon = await AnimatedIcon.EncodeAsync(film, value => { Assert.True(value >= last); last = value; }, default);
        Assert.InRange(icon.Length, 1, AnimatedIcon.SizeLimit);
        Assert.Equal(1, last);
    }

    [Fact]
    public async Task MakesMusicAndFadesWhatWasCut()
    {
        var path = await scratch.ClipAsync("tone.wav", "-f", "lavfi", "-i", "aevalsrc=0.5*sin(2*PI*441*t):s=48000:d=20");
        var source = await MediaSource.OpenAsync(path);
        Assert.False(source.HasVideo);
        var samples = await MenuMusic.SamplesAsync(source, new(2, 10), default);
        Assert.Equal(10 * 44_100 * 2, samples.Length);
        int Loudest(double from, double to) => samples[((int)(from * 44_100) * 2)..((int)(to * 44_100) * 2)].Max(sample => Math.Abs((int)sample));
        Near(16_384, Loudest(1, 2), 300);
        Near(8_192, Loudest(9.5, 9.51), 400);
        Assert.InRange(Loudest(9.99, 10), 0, 300);
        // A sound that's used to its end isn't faded.
        var whole = await MenuMusic.SamplesAsync(source, new(10, 10), default);
        Near(16_384, whole[^2000..].Max(sample => Math.Abs((int)sample)), 300);

        var music = await MenuMusic.MakeAsync(source, new(2, 10), _ => { }, default);
        using var game = Game.Open(scratch.Write("EBOOT.PBP", Fixtures.PBP("Game")));
        game.Replace("SND0.AT3", music);
        Assert.Equal("ATRAC3", game.Report().Sections["SND0.AT3"].Codec);
        var wave = PSPMedia.MusicWave(music);
        Assert.Equal("RIFF"u8, wave.AsSpan(0, 4));
        Assert.InRange(wave.Length, 44 + 9.9 * 176_400, 44 + 10.1 * 176_400);
    }

    [Fact]
    public async Task KeepsSoundInStepWithThePicture()
    {
        var path = await scratch.ClipAsync("late.mkv", "-f", "lavfi", "-i", "color=c=gray:s=320x180:r=30:d=4", "-itsoffset", "1",
            "-f", "lavfi", "-i", "aevalsrc=0.5*sin(2*PI*441*t):s=44100:d=3", "-c:v", "libx264", "-c:a", "pcm_s16le");
        var samples = await MenuMusic.SamplesAsync(await MediaSource.OpenAsync(path), new(0, 4), default);
        Assert.InRange(samples[..(int)(0.95 * 88_200)].Max(sample => Math.Abs((int)sample)), 0, 100);
        Assert.InRange(samples[(int)(1.05 * 88_200)..].Max(sample => Math.Abs((int)sample)), 15_000, 17_000);
    }

    // The levels the Mac app gets from the same files.
    [Theory]
    [InlineData("mono", "S", 16_384, 16_384)]
    [InlineData("stereo", "S|0", 16_384, 0)]
    [InlineData("5.1", "S|0|0|0|0|0", 16_384, 0)]
    [InlineData("5.1", "0|0|S|0|0|0", 11_585, 11_585)]
    public async Task KeepsTheVolume(string layout, string channels, int left, int right)
    {
        var path = await scratch.ClipAsync("sound.wav", "-f", "lavfi", "-i",
            $"aevalsrc={channels.Replace("S", "0.5*sin(2*PI*441*t)")}:s=48000:d=2:c={layout}");
        var samples = await MenuMusic.SamplesAsync(await MediaSource.OpenAsync(path), ClipTrim.Whole, default);
        Near(left, samples.Where((_, index) => index % 2 == 0).Max(sample => Math.Abs((int)sample)), 40);
        Near(right, samples.Where((_, index) => index % 2 == 1).Max(sample => Math.Abs((int)sample)), 40);
    }

    [Fact]
    public async Task KeepsFullRangeVideoAsItIs()
    {
        var path = await scratch.ClipAsync("full.mp4", "-f", "lavfi", "-i",
            "color=c=black:s=288x160:r=30:d=1,format=yuv420p,geq=lum=200:cb=128:cr=128,setparams=range=pc", "-c:v", "libx264", "-qp", "0");
        Near(200, Pixel((await FilmAsync(await MediaSource.OpenAsync(path), ClipTrim.Whole))[0], 72, 40).Luma, 1);
    }

    [Fact]
    public async Task SaysWhenThereIsNothingToUse()
    {
        var silent = await MediaSource.OpenAsync(await scratch.ClipAsync("silent.mp4", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=30:d=1", "-c:v", "libx264", "-pix_fmt", "yuv420p"));
        Assert.Contains("no sound", (await Assert.ThrowsAsync<StudioException>(() => MenuMusic.SamplesAsync(silent, ClipTrim.Whole, default))).Message);
        var tone = await MediaSource.OpenAsync(await scratch.ClipAsync("tone.wav", "-f", "lavfi", "-i", "sine=d=2"));
        await Assert.ThrowsAsync<StudioException>(() => FilmAsync(tone, ClipTrim.Whole));
        await Assert.ThrowsAsync<StudioException>(() => MediaSource.OpenAsync(scratch.Write("text.mp4", "Not a video"u8.ToArray())));
        await Assert.ThrowsAsync<StudioException>(() => MediaSource.OpenAsync(scratch["missing.mp4"]));
    }

    [Fact]
    public async Task StopsWhenAsked()
    {
        var path = await scratch.ClipAsync("clip.mp4", "-f", "lavfi", "-i", "testsrc2=s=1280x720:r=30:d=15", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p");
        var source = await MediaSource.OpenAsync(path);
        using var stop = new CancellationTokenSource();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            AnimatedIcon.MakeAsync(source, ClipTrim.Whole, value => { if (value > 0.1) stop.Cancel(); }, stop.Token));
    }

    [Fact]
    public async Task ShowsTheWholeFileOnTheTimeline()
    {
        var path = await scratch.ClipAsync("clip.mp4", "-f", "lavfi", "-i", "color=c=black:s=320x180:r=30:d=9,format=yuv420p,geq=lum='floor(T)*22+16':cb=128:cr=128",
            "-f", "lavfi", "-i", "aevalsrc=t/9*sin(2*PI*441*t):s=44100:d=9", "-c:v", "libx264", "-c:a", "aac");
        var source = await MediaSource.OpenAsync(path);
        var pictures = await ClipStrip.ThumbnailsAsync(source, 9, 54, default);
        for (var index = 0; index < 9; index++) Near(index * 22 * 255 / 219, pictures[index]!.Pixels[4 * 1000], 3);
        var peaks = await ClipStrip.PeaksAsync(source, 90, default);
        Assert.Equal(90, peaks.Length);
        Assert.InRange(peaks[45], 0.45f, 0.56f);
        Assert.Equal(1, peaks.Max());
    }

    [Fact]
    public async Task FitsArtworkToItsPlace()
    {
        // A tall picture, stored on its side the way phones do: red above blue.
        using var stored = new SKBitmap(400, 200);
        using (var canvas = new SKCanvas(stored))
        {
            canvas.Clear(SKColors.Blue);
            canvas.DrawRect(0, 0, 200, 200, new SKPaint { Color = SKColors.Red });
        }
        var photo = scratch.Write("photo.jpg", Turned(stored.Encode(SKEncodedImageFormat.Jpeg, 95).ToArray(), 6));
        using var icon = SKBitmap.Decode(await ArtworkImage.MakeAsync(photo, 144, 80));
        Assert.Equal((144, 80), (icon.Width, icon.Height));
        Assert.True(icon.GetPixel(72, 5).Red > 200 && icon.GetPixel(72, 5).Blue < 60);
        Assert.True(icon.GetPixel(72, 75).Blue > 200 && icon.GetPixel(72, 75).Red < 60);

        // One that already fits goes in untouched, as long as it's whole.
        var ready = Fixtures.Picture(480, 272, SKColors.Teal);
        Assert.Equal(ready, await ArtworkImage.MakeAsync(scratch.Write("ready.png", ready), 480, 272));
        await Assert.ThrowsAsync<StudioException>(() => ArtworkImage.MakeAsync(scratch.Write("cut.png", ready[..^40]), 480, 272));
        await Assert.ThrowsAsync<StudioException>(() => ArtworkImage.MakeAsync(photo, 0, 80));
        // And one that Skia can't read goes by way of FFmpeg.
        var tiff = await scratch.ClipAsync("picture.tiff", "-f", "lavfi", "-i", "color=c=red:s=300x200", "-frames:v", "1");
        using var converted = SKBitmap.Decode(await ArtworkImage.MakeAsync(tiff, 310, 180));
        Assert.True(converted.GetPixel(155, 90).Red > 240);
    }

    // The JPEG with a note in front that says how to turn it.
    private static byte[] Turned(byte[] jpeg, byte orientation) =>
        [.. jpeg[..2], 0xFF, 0xE1, 0, 34, .. "Exif\0\0"u8, .. "II*\0"u8, 8, 0, 0, 0, 1, 0, 0x12, 1, 3, 0, 1, 0, 0, 0, orientation, 0, 0, 0, 0, 0, 0, 0, .. jpeg[2..]];
}
