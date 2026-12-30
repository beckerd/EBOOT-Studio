using Avalonia.Headless.XUnit;
using EBOOTStudio.Engine;
using EBOOTStudio.Media;
using EBOOTStudio.ViewModels;
using SkiaSharp;

namespace EBOOTStudio.Tests;

// What the app does, from the commands behind its buttons down to the files.
public sealed class StudioTests : IDisposable
{
    private readonly Scratch scratch = new();
    private readonly Answers answers = new();
    private readonly StudioViewModel studio;

    public StudioTests() => studio = new StudioViewModel(answers);

    public void Dispose()
    {
        studio.Close();
        scratch.Dispose();
    }

    private async Task<EditorViewModel> OpenAsync(params (string Name, byte[] Data)[] extras)
    {
        await studio.OpenAsync([scratch.Write("EBOOT.PBP", Fixtures.PBP("Before", extras))]);
        return Assert.IsType<EditorViewModel>(studio.Editor);
    }

    private static SlotViewModel Slot(EditorViewModel editor, string section) => editor.Slots.Single(slot => slot.Section == section);

    // Waits for a card with two answers, checks it, and gives one of them.
    private async Task AnswerAsync(string title, bool primary)
    {
        await ScreenTests.SettleAsync(() => studio.Card is ChoiceCard);
        var card = (ChoiceCard)studio.Card!;
        Assert.Equal(title, card is MessageCard message ? message.Title : "Saved");
        (primary ? card.ChoosePrimaryCommand : card.ChooseSecondaryCommand).Execute(null);
    }

    private async Task<string> ReadErrorAsync()
    {
        await ScreenTests.SettleAsync(() => studio.Card is MessageCard);
        var card = (MessageCard)studio.Card!;
        Assert.Equal("Error", card.Title);
        card.EscapeCommand.Execute(null);
        return card.Message;
    }

    [AvaloniaFact]
    public async Task OpensEditsAndSaves()
    {
        var editor = await OpenAsync();
        Assert.Equal(("Before", "EBOOT.PBP", true, false), (editor.Title, editor.FileName, editor.CanRename, editor.IsEdited));
        editor.Title = "After";
        Assert.True(editor.IsEdited);
        editor.Title = "Before";
        Assert.False(editor.IsEdited);
        editor.Title = "After";

        // Any image will do. It's fitted to the size that's there.
        answers.Files = [scratch.Write("photo.jpg", Fixtures.Picture(400, 400, SKColors.Teal, SKEncodedImageFormat.Jpeg))];
        var icon = Slot(editor, "ICON0.PNG");
        await icon.ChooseCommand.ExecuteAsync(null);
        Assert.StartsWith("144 × 80", icon.Summary);
        Assert.Equal(144, icon.Picture!.PixelSize.Width);

        // Nothing happens when the file dialog is cancelled.
        await editor.SaveCommand.ExecuteAsync(null);
        Assert.True(editor.IsEdited);

        answers.Destination = scratch["Renamed.PBP"];
        var saving = editor.SaveCommand.ExecuteAsync(null);
        await AnswerAsync("Saved", primary: false);
        await saving;
        Assert.Equal((false, "Renamed.PBP", editor), (editor.IsEdited, editor.FileName, studio.Editor));
        using (var saved = Game.Open(answers.Destination)) Assert.Equal("After", saved.Report().Title);

        // Over the same file this time, and back to the start.
        editor.Title = "Again";
        saving = editor.SaveCommand.ExecuteAsync(null);
        await AnswerAsync("Saved", primary: true);
        await saving;
        Assert.True(studio.IsWelcoming);
        using (var saved = Game.Open(answers.Destination)) Assert.Equal("Again", saved.Report().Title);
        using (var original = Game.Open(scratch["EBOOT.PBP"])) Assert.Equal("Before", original.Report().Title);
    }

    [AvaloniaFact]
    public async Task AsksBeforeLosingEdits()
    {
        var editor = await OpenAsync();
        editor.Title = "Edited";
        var leaving = editor.StartOverCommand.ExecuteAsync(null);
        await AnswerAsync("Discard unsaved changes?", primary: true);
        await leaving;
        Assert.Same(editor, studio.Editor);
        // Another file doesn't push out the one that's open.
        await studio.OpenAsync([scratch.Write("other.pbp", Fixtures.PBP("Other"))]);
        Assert.Equal("Edited", studio.Editor!.Title);
        leaving = editor.StartOverCommand.ExecuteAsync(null);
        await AnswerAsync("Discard unsaved changes?", primary: false);
        await leaving;
        Assert.True(studio.IsWelcoming);
    }

    [AvaloniaFact]
    public async Task SaysWhyAFileCantBeOpened()
    {
        var opening = studio.OpenAsync([scratch.Write("broken.pbp", [1, 2, 3])]);
        Assert.StartsWith("Could not open broken.pbp: ", await ReadErrorAsync());
        await opening;
        opening = studio.OpenAsync([scratch.Write("squeezed.zso", [1])]);
        Assert.Contains("can’t read", await ReadErrorAsync());
        await opening;
        Assert.True(studio.IsWelcoming);
        Assert.Empty(answers.Asked);
    }

    [AvaloniaFact]
    public async Task SendsEachFileToWhereItBelongs()
    {
        await studio.OpenAsync([scratch.Write("game.iso", Fixtures.ISO("A disc"))]);
        Assert.True(studio.Editor!.IsDisc);
        studio.Close();
        // An ISO can also be a PS1 rip. What the converter makes is opened.
        answers.Convert = _ => scratch.Write("made.pbp", Fixtures.PBP("Converted"));
        await studio.OpenAsync([scratch.Write("rip.iso", new byte[100_000])]);
        Assert.Equal(["convert 1"], answers.Asked);
        Assert.Equal("Converted", studio.Editor!.Title);
        studio.Close();
        await studio.OpenAsync([scratch["rip.iso"], scratch["made.pbp"]]);
        Assert.Equal("Converted", studio.Editor!.Title);
        Assert.Single(answers.Asked);
    }

    [AvaloniaFact]
    public async Task MakesAnIconAndMusicFromAVideo()
    {
        var movie = await scratch.ClipAsync("movie.mp4", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=30:d=4", "-f", "lavfi", "-i", "sine=d=4",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac");
        var editor = await OpenAsync();
        var (icon, music) = (Slot(editor, "ICON1.PMF"), Slot(editor, "SND0.AT3"));
        Assert.Equal(("Empty · MP4, MOV, GIF or PMF", "Add…", false), (icon.Summary, icon.ChooseLabel, icon.CanEditClip));

        // Cancelling the trim window changes nothing.
        answers.Trim = _ => null;
        await icon.DropCommand.ExecuteAsync(new[] { movie });
        Assert.False(icon.HasData || editor.IsEdited);

        // The first time, the sound comes along.
        answers.Trim = clip => clip.Trim with { Start = 1, Duration = 2 };
        await icon.DropCommand.ExecuteAsync(new[] { movie });
        Assert.StartsWith("144 × 80 · 2 sec · ", icon.Summary);
        Assert.StartsWith("ATRAC3 · 2 sec · ", music.Summary);
        Assert.True(icon.CanEditClip && music.CanEditClip && editor.IsEdited);
        await icon.Video!.Loading;
        Assert.False(icon.Video.HasFailed);

        // Another crop leaves the music alone. Another cut offers a new one,
        // until that's been turned down.
        var tune = music.Music;
        answers.Trim = clip => clip.Trim with { Zoom = 2 };
        await icon.EditClipCommand.ExecuteAsync(null);
        Assert.Equal((2, 1), (icon.Clip!.Trim.Zoom, icon.Clip.Trim.Start));
        Assert.Same(tune, music.Music);
        answers.Trim = clip => clip.Trim with { Start = 0, Duration = 3 };
        var editing = icon.EditClipCommand.ExecuteAsync(null);
        await AnswerAsync("Use the video’s sound as the music?", primary: false);
        await editing;
        Assert.Same(tune, music.Music);
        answers.Trim = clip => clip.Trim with { Start = 0.5 };
        await icon.EditClipCommand.ExecuteAsync(null);
        Assert.Same(tune, music.Music);
        editing = icon.DropCommand.ExecuteAsync(new[] { movie });
        await AnswerAsync("Use the video’s sound as the music?", primary: true);
        await editing;
        Assert.StartsWith("ATRAC3 · 4 sec · ", music.Summary);

        // What was made can be exported, and put back as it is.
        answers.Destination = scratch["ICON1.PMF"];
        await icon.ExportCommand.ExecuteAsync(null);
        icon.RemoveCommand.Execute(null);
        Assert.Equal((false, false, true), (icon.HasData, icon.CanEditClip, icon.IsBlank));
        await icon.DropCommand.ExecuteAsync(new[] { answers.Destination });
        Assert.StartsWith("144 × 80 · 4 sec · ", icon.Summary);
        Assert.False(icon.CanEditClip);
    }

    [AvaloniaFact]
    public async Task RefusesWhatItCantUse()
    {
        var silent = await scratch.ClipAsync("silent.gif", "-f", "lavfi", "-i", "testsrc2=s=64x64:r=10:d=1");
        var editor = await OpenAsync();
        async Task<string> TryAsync(string section, string file)
        {
            var dropping = Slot(editor, section).DropCommand.ExecuteAsync(new[] { file });
            var said = await ReadErrorAsync();
            await dropping;
            return said;
        }
        Assert.Equal("The file has no sound in it.", await TryAsync("SND0.AT3", silent));
        Assert.Contains("isn’t a video", await TryAsync("ICON1.PMF", scratch.Write("photo.png", Fixtures.Picture(20, 20, SKColors.Red))));
        Assert.Contains("isn’t a video", await TryAsync("ICON1.PMF", scratch.Write("photo.jpg", Fixtures.Picture(20, 20, SKColors.Red, SKEncodedImageFormat.Jpeg))));
        Assert.NotEmpty(await TryAsync("ICON1.PMF", scratch.Write("notes.mp4", "Not a movie"u8.ToArray())));
        Assert.NotEmpty(await TryAsync("PIC1.PNG", scratch.Write("notes.png", "Not a picture"u8.ToArray())));
        Assert.NotEmpty(await TryAsync("PIC1.PNG", scratch["gone.png"]));
        Assert.False(editor.IsEdited);
        Assert.Empty(answers.Asked);
    }

    [AvaloniaFact]
    public async Task WarnsAboutLargeExtras()
    {
        var editor = await OpenAsync(("ICON1.PMF", new byte[300_000]), ("SND0.AT3", new byte[250_000]));
        var (icon, music) = (Slot(editor, "ICON1.PMF"), Slot(editor, "SND0.AT3"));
        Assert.Contains("550 kB together", icon.Caution);
        Assert.Equal(icon.Caution, music.Caution);
        await icon.Video!.Loading;
        Assert.True(icon.Video.HasFailed);
        await music.Music!.ToggleCommand.ExecuteAsync(null);
        Assert.NotNull(music.Music.Error);
        music.RemoveCommand.Execute(null);
        Assert.Null(icon.Caution);
        Assert.Null(music.Caution);
    }

    [AvaloniaFact]
    public async Task CancelsAConversion()
    {
        var movie = await scratch.ClipAsync("long.mp4", "-f", "lavfi", "-i", "testsrc2=s=1920x1080:r=30:d=16", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p");
        var editor = await OpenAsync();
        var making = Slot(editor, "ICON1.PMF").DropCommand.ExecuteAsync(new[] { movie });
        await ScreenTests.SettleAsync(() => studio.Card is ProgressCard { Title: "Converting…", Progress: > 0 });
        Assert.True(studio.HasPendingChanges);
        ((ProgressCard)studio.Card!).CancelCommand.Execute(null);
        await making;
        Assert.Null(studio.Card);
        Assert.False(studio.HasPendingChanges || Slot(editor, "ICON1.PMF").HasData);
    }

    // The converter

    private string[] Rip(int blocks = 300)
    {
        var image = new byte[2352 * blocks];
        new Random(1).NextBytes(image);
        return [scratch.Write("Game (Track 1).bin", image), scratch.Write("Game (Track 2).bin", image), scratch.Write("Game.cue", """
            FILE "Game (Track 1).bin" BINARY
              TRACK 01 MODE2/2352
                INDEX 01 00:00:00
            FILE "Game (Track 2).bin" BINARY
              TRACK 02 AUDIO
                INDEX 01 00:00:00
            """u8.ToArray())];
    }

    [AvaloniaFact]
    public async Task ConvertsADisc()
    {
        var files = Rip();
        var converter = new ConverterViewModel(answers, []);
        var disc = Assert.Single(converter.Discs);
        Assert.Equal((FileState.Missing, false, false), (disc.ImageState, converter.ConvertCommand.CanExecute(null), disc.RemoveCommand.CanExecute(null)));
        Assert.NotNull(disc.Prompt);

        // A sheet alone says what else it needs.
        disc.DropCommand.Execute(new[] { files[2] });
        Assert.NotNull(disc.Issue);
        disc.DropCommand.Execute(new[] { files[1], files[0], scratch.Write("PSP.iso", Fixtures.ISO("PSP")) });
        Assert.Contains("is a PSP game", converter.Error);
        Assert.Equal(("Game", null, true, "CUE"), (converter.Title, disc.Issue, disc.CanChooseAudio, disc.SheetLabel));
        Assert.Equal(["Game (Track 1).bin", "Game (Track 2).bin"], disc.ImageNames);
        disc.IncludesATRAC3 = false;

        string? made = null;
        converter.Finished += path => made = path;
        answers.Destination = files[0];
        await converter.ConvertCommand.ExecuteAsync(null);
        Assert.Contains("source files", converter.Error);
        Assert.Null(made);

        answers.Destination = scratch["EBOOT.PBP"];
        converter.Title = "Another name";
        converter.UseOriginalBootScreen = true;
        await converter.ConvertCommand.ExecuteAsync(null);
        Assert.Equal((answers.Destination, null, false), (made, converter.Error, converter.IsConverting));
        await studio.OpenAsync([made!]);
        Assert.Equal(("Another name", "No POPS profile"), (studio.Editor!.Title, studio.Editor.Profiles));
    }

    [AvaloniaFact]
    public async Task CancellingTheConverterLeavesNothing()
    {
        var converter = new ConverterViewModel(answers, Rip(20_000));
        List<string?> finished = [];
        converter.Finished += finished.Add;
        answers.Destination = scratch["EBOOT.PBP"];
        var converting = converter.ConvertCommand.ExecuteAsync(null);
        await ScreenTests.SettleAsync(() => converter.Progress > 0);
        Assert.False(converter.AddDiscCommand.CanExecute(null));
        converter.CancelCommand.Execute(null);
        Assert.Equal("Cancelling…", converter.Status);
        await converting;
        Assert.Equal([null], finished);
        Assert.Equal(3, Directory.GetFileSystemEntries(scratch.Folder).Length);
    }

    [AvaloniaFact]
    public void KeepsUpToFiveDiscs()
    {
        var converter = new ConverterViewModel(answers, []);
        for (var disc = 2; disc <= 5; disc++) converter.AddDiscCommand.Execute(null);
        Assert.False(converter.AddDiscCommand.CanExecute(null));
        converter.Discs[1].ID = "SLUS00001";
        Assert.True(converter.Discs[1].ClearCommand.CanExecute(null));
        converter.Discs[0].RemoveCommand.Execute(null);
        Assert.Equal([1, 2, 3, 4], converter.Discs.Select(disc => disc.Number));
        Assert.Equal("SLUS00001", converter.Discs[0].ID);
        Assert.True(converter.AddDiscCommand.CanExecute(null));
        converter.Discs[0].ClearCommand.Execute(null);
        Assert.Equal("", converter.Discs[0].ID);
    }
}
