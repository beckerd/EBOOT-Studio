using EBOOTStudio.Engine;
using EBOOTStudio.Media;
using SkiaSharp;

namespace EBOOTStudio.Tests;

public sealed class GameTests : IDisposable
{
    private readonly Scratch scratch = new();
    public void Dispose() => scratch.Dispose();

    [Fact]
    public void OpensEditsAndSavesAPBP()
    {
        var path = scratch.Write("Spiel – ゲーム.PBP", Fixtures.PBP("Crash “2”"));
        using var game = Game.Open(path);
        var report = game.Report();
        Assert.False(report.IsDisc);
        Assert.Equal("Crash “2”", report.Title);
        Assert.Equal((144, 80), (report.Sections["ICON0.PNG"].Width, report.Sections["ICON0.PNG"].Height));
        Assert.DoesNotContain("PIC1.PNG", report.Sections.Keys);

        var background = Fixtures.Picture(480, 272, SKColors.Maroon);
        Assert.True(game.Replace("PIC1.PNG", background));
        Assert.False(game.Replace("PIC1.PNG", background));

        // Over the file it came from, twice, and then under another name.
        double last = 0;
        game.Save("Crash 3", path, value => last = value);
        Assert.Equal(1, last);
        game.Save("Crash 4", path);
        game.Save("Crash 5", scratch["copy.pbp"]);
        using var saved = Game.Open(path);
        using var copy = Game.Open(scratch["copy.pbp"]);
        Assert.Equal("Crash 4", saved.Report().Title);
        Assert.Equal("Crash 5", copy.Report().Title);
        Assert.Equal(background, copy.Section("PIC1.PNG"));
        Assert.Equal(2, Directory.GetFileSystemEntries(scratch.Folder).Length);
    }

    [Fact]
    public void RefusesFilesThatDontFit()
    {
        using var game = Game.Open(scratch.Write("EBOOT.PBP", Fixtures.PBP("Game")));
        var size = Assert.Throws<StudioException>(() => game.Replace("ICON0.PNG", Fixtures.Picture(100, 80, SKColors.Red)));
        Assert.Contains("144", size.Message);
        Assert.Throws<StudioException>(() => game.Replace("ICON1.PMF", "PSMFnot really"u8));
        Assert.Throws<StudioException>(() => game.Replace("SND0.AT3", "RIFFnot really"u8));
        // Leaving a section empty is always fine.
        Assert.True(game.Replace("ICON0.PNG", []));
        Assert.DoesNotContain("ICON0.PNG", game.Report().Sections.Keys);
    }

    [Fact]
    public void CanRepairArtworkWithADamagedHeader()
    {
        var broken = Fixtures.Picture(480, 272, SKColors.Blue);
        broken.AsSpan(16, 4).Fill(0xff);
        var path = scratch.Write("Damaged.pbp", Fixtures.PBP("Game", ("PIC1.PNG", broken)));
        using var game = Game.Open(path);
        Assert.Null(game.Report().Sections["PIC1.PNG"].Width);
        Assert.Throws<StudioException>(() => game.Replace("PIC1.PNG", broken));
        Assert.True(game.Replace("PIC1.PNG", Fixtures.Picture(480, 272, SKColors.Green)));
        game.Save(null, path);
        using var fixedGame = Game.Open(path);
        Assert.Equal(480, fixedGame.Report().Sections["PIC1.PNG"].Width);
    }

    [Fact]
    public void EditsADiscAndTellsOtherDiscsApart()
    {
        var path = scratch.Write("game.iso", Fixtures.ISO("Original"));
        using (var game = Game.Open(path))
        {
            Assert.True(game.Report().IsDisc);
            game.Replace("ICON0.PNG", Fixtures.Picture(144, 80, SKColors.Orange));
            game.Save("Renamed", path);
            game.Save("Renamed again", path);
        }
        using (var game = Game.Open(path))
        {
            Assert.Equal("Renamed again", game.Report().Title);
            Assert.True(game.Report().Sections.ContainsKey("ICON0.PNG"));
        }
        Assert.True(PSXDisc.IsPSPGame(path));
        var other = scratch.Write("other.iso", new byte[100_000]);
        Assert.False(PSXDisc.IsPSPGame(other));
        Assert.Throws<NotAGameException>(() => Game.Open(other));
    }

    [Fact]
    public void NeverSavesOverANewerVersion()
    {
        var path = scratch.Write("EBOOT.PBP", Fixtures.PBP("First"));
        var timestamp = new DateTime(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc);
        File.SetLastWriteTimeUtc(path, timestamp);
        using var game = Game.Open(path);
        var newer = Fixtures.PBP("Somebody else’s");
        // An in-place edit can change the title without changing file length.
        Assert.Equal(newer.Length, new FileInfo(path).Length);
        File.WriteAllBytes(path, newer);
        File.SetLastWriteTimeUtc(path, timestamp.AddMilliseconds(500));
        var problem = Assert.Throws<StudioException>(() => game.Save("Mine", path));
        Assert.Contains("changed on disk", problem.Message);
        Assert.Equal(newer, File.ReadAllBytes(path));
        // The edits are still there to be saved somewhere else.
        game.Save("Mine", scratch["mine.pbp"]);
        using var copy = Game.Open(scratch["mine.pbp"]);
        Assert.Equal("Mine", copy.Report().Title);
    }

    [Fact]
    public void CancellingLeavesEverythingAsItWas()
    {
        var original = Fixtures.PBP("Big", ("DATA.PSAR", new byte[30_000_000]));
        var path = scratch.Write("EBOOT.PBP", original);
        using var stop = new CancellationTokenSource();
        Assert.Throws<OperationCanceledException>(() => Game.Open(path, value => { if (value > 0.3) stop.Cancel(); }, stop.Token));
        using var game = Game.Open(path);
        using var stopSaving = new CancellationTokenSource();
        Assert.Throws<OperationCanceledException>(() =>
            game.Save("Smaller", path, value => { if (value > 0.5) stopSaving.Cancel(); }, stopSaving.Token));
        Assert.Equal(original, File.ReadAllBytes(path));
        Assert.Single(Directory.GetFileSystemEntries(scratch.Folder));
    }

    [Fact]
    public void ExplainsWhatWentWrong()
    {
        Assert.Contains("doesn’t exist", Assert.Throws<StudioException>(() => Game.Open(scratch["nothing.pbp"])).Message);
        Assert.Contains("empty", Assert.Throws<StudioException>(() => Game.Open(scratch.Write("empty.pbp", []))).Message);
        using var game = Game.Open(scratch.Write("EBOOT.PBP", Fixtures.PBP("Game")));
        var missing = Path.Combine(scratch.Folder, "no such folder", "ICON0.PNG");
        Assert.NotEmpty(Assert.Throws<StudioException>(() => game.Export("ICON0.PNG", missing)).Message);
    }

    [Fact]
    public void ExportsArtworkWithoutOverwritingTheOpenGame()
    {
        using var game = Game.Open(scratch.Write("EBOOT.PBP", Fixtures.PBP("Game")));
        var copy = scratch["Copy.PBP"];
        game.Save("Renamed", copy);
        var before = File.ReadAllBytes(copy);
        Assert.Contains("overwrite", Assert.Throws<StudioException>(() => game.Export("ICON0.PNG", copy)).Message);
        Assert.Equal(before, File.ReadAllBytes(copy));
        game.Export("ICON0.PNG", scratch["ICON0.PNG"]);
        Assert.Equal(game.Section("ICON0.PNG"), File.ReadAllBytes(scratch["ICON0.PNG"]));
    }

    [Fact]
    public void ReadsACueAndConvertsItsDisc()
    {
        var image = new byte[2352 * 300];
        new Random(1).NextBytes(image.AsSpan(0, 100_000));
        var second = scratch.Write("Game (Track 2).bin", image);
        var first = scratch.Write("Game (Track 1).bin", image);
        var sheet = scratch.Write("Game.cue", """
            FILE "Game (Track 1).bin" BINARY
              TRACK 01 MODE2/2352
                INDEX 01 00:00:00
            FILE "Game (Track 2).bin" BINARY
              TRACK 02 AUDIO
                INDEX 01 00:00:00
            """u8.ToArray());
        var report = PSXDisc.Report(new([second, first], sheet));
        Assert.Equal([1, 0], report.Order);
        Assert.Equal((2, 2, true, true), (report.Files, report.Tracks, report.HasAudio, report.CanEncodeAudio));
        Assert.Contains("Add Game (Track 2).bin", PSXDisc.Report(new([first], sheet)).Issue);
        Assert.Equal([1, 2, 0], PSXDisc.Report(new(["d/disc10.bin", "d/disc2.bin", "d/Disc3.bin"], null)).Order);

        var output = scratch["EBOOT.PBP"];
        var said = new List<string?>();
        PSXDisc.Convert(new([new([first, second], sheet, null, null, "", false)], output, "My Disc", true, true), (_, text) => said.Add(text));
        Assert.Contains("Done", said);
        using var game = Game.Open(output);
        Assert.Equal("My Disc", game.Report().Title);
        Assert.Equal([false], game.Report().Profiles!);

        var clash = Assert.Throws<StudioException>(() =>
            PSXDisc.Convert(new([new([first, second], sheet, null, null, "", false)], sheet, "My Disc", false, true)));
        Assert.Contains("source files", clash.Message);
    }

    [Fact]
    public void ClipArithmeticComesFromTheEngine()
    {
        var clip = ClipTrim.Whole.LimitedTo(8)!.Value;
        Assert.Equal(8, clip.Duration);
        Assert.Null(new ClipTrim(9, 2).LimitedTo(8));
        Assert.Equal(new ClipTrim(2, 6), clip.Adjusted(ClipEdge.Start, 2, 8));
        Assert.Equal(7.99, clip.Nudged(ClipEdge.End, false, 8).Duration, 6);
        PictureSize wide = new(1920, 1080), canvas = new(540, 300);
        var whole = (clip with { Mode = Framing.Fit }).Place(wide, canvas);
        Assert.Equal((300 * 16 / 9.0, 300), (whole.Width, whole.Height));
        var zoomed = clip.Zoomed(2, 0, 0, wide, canvas);
        // The corner stays where it was, a little below the cropped-off top.
        Assert.Equal((2, 0), (zoomed.Zoom, zoomed.X));
        Assert.Equal(3.75 / 307.5, zoomed.Y, 9);
        Assert.True(zoomed.Moved(-54, 0, wide, canvas).X > 0);
    }

    [Fact]
    public async Task NoticesAChangedClip()
    {
        var path = await scratch.ClipAsync("clip.gif", "-f", "lavfi", "-i", "testsrc2=s=64x64:r=10:d=1");
        var source = await MediaSource.OpenAsync(path);
        source.Check();
        var icon = new ClipEdit(source, new(0, 15));
        Assert.True(icon.RetimesMusic(new(1, 10), icon));
        Assert.False(icon.RetimesMusic(new(0, 15, Zoom: 2), icon));
        Assert.False(icon.RetimesMusic(new(1, 10), new(await MediaSource.OpenAsync(path), new(0, 15))));
        File.WriteAllBytes(path, [1, 2, 3, 4]);
        Assert.Contains("has changed", Assert.Throws<StudioException>(source.Check).Message);
    }
}
