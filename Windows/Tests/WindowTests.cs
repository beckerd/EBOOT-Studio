using System.Diagnostics;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.Input.Raw;
using Avalonia.Media.Imaging;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using Avalonia.VisualTree;
using EBOOTStudio.Engine;
using EBOOTStudio.Media;
using EBOOTStudio.ViewModels;
using EBOOTStudio.Views;
using SkiaSharp;

namespace EBOOTStudio.Tests;

// The windows, used with a mouse and a keyboard.
public sealed class WindowTests : IDisposable
{
    private readonly Scratch scratch = new();
    private readonly Answers answers = new();
    public void Dispose() => scratch.Dispose();

    private static T Find<T>(Visual root, Func<T, bool>? isIt = null) where T : Visual =>
        root.GetVisualDescendants().OfType<T>().First(item => isIt?.Invoke(item) ?? true);

    private static Point Middle(Control control, Window window) =>
        control.TranslatePoint(new Point(control.Bounds.Width / 2, control.Bounds.Height / 2), window)!.Value;

    private static void Click(Window window, Point point)
    {
        window.MouseMove(point);
        window.MouseDown(point, MouseButton.Left);
        window.MouseUp(point, MouseButton.Left);
    }

    private static void Drag(Window window, Point from, Vector way)
    {
        window.MouseMove(from);
        window.MouseDown(from, MouseButton.Left);
        window.MouseMove(from + way / 2);
        window.MouseMove(from + way);
        window.MouseUp(from + way, MouseButton.Left);
        // A second click right after one would count as a double-click.
        Thread.Sleep(5);
    }

    private static void Press(Window window, PhysicalKey key, RawInputModifiers modifiers = RawInputModifiers.None)
    {
        window.KeyPressQwerty(key, modifiers);
        // Some keys close the window.
        if (window.IsVisible) window.KeyReleaseQwerty(key, modifiers);
    }

    // The files as Explorer would hand them over.
    private static DataTransfer Files(params string[] paths)
    {
        var kind = typeof(IStorageFile).Assembly.GetType("Avalonia.Platform.Storage.FileIO.BclStorageFile", throwOnError: true)!;
        var files = new DataTransfer();
        foreach (var path in paths) files.Add(DataTransferItem.CreateFile((IStorageItem)Activator.CreateInstance(kind, new FileInfo(path))!));
        return files;
    }

    private async Task<(MainWindow Window, StudioViewModel Studio)> ShowAsync(params string[] files)
    {
        var window = new MainWindow(answers);
        window.Show();
        if (files.Length > 0) await window.OpenAsync(files);
        await ScreenTests.SettleAsync();
        return (window, (StudioViewModel)window.DataContext!);
    }

    [AvaloniaFact]
    public async Task TakesDroppedFiles()
    {
        var game = scratch.Write("EBOOT.PBP", Fixtures.PBP("Dropped"));
        var (window, studio) = await ShowAsync();
        var target = Find<Panel>(window, panel => FileDrop.GetCommand(panel) is not null);
        var point = new Point(320, 90);
        window.DragDrop(point, RawDragEventType.DragEnter, Files(game), DragDropEffects.Copy);
        window.DragDrop(point, RawDragEventType.DragOver, Files(game), DragDropEffects.Copy);
        Assert.Contains("Dropping", target.Classes);
        window.DragDrop(point, RawDragEventType.DragLeave, Files(game), DragDropEffects.Copy);
        Assert.DoesNotContain("Dropping", target.Classes);
        window.DragDrop(point, RawDragEventType.DragEnter, Files(game), DragDropEffects.Copy);
        window.DragDrop(point, RawDragEventType.Drop, Files(game), DragDropEffects.Copy);
        await ScreenTests.SettleAsync(() => studio.Editor is not null && studio.Card is null);
        Assert.Equal("Dropped", studio.Editor!.Title);

        // Each preview takes files of its own.
        var photo = scratch.Write("photo.jpg", Fixtures.Picture(300, 300, SKColors.Red, SKEncodedImageFormat.Jpeg));
        var slot = Find<SlotView>(window, view => view.DataContext is SlotViewModel { Section: "PIC1.PNG" });
        var preview = Find<Border>(slot, border => border.Name == "Preview");
        window.DragDrop(Middle(preview, window), RawDragEventType.DragEnter, Files(photo), DragDropEffects.Copy);
        window.DragDrop(Middle(preview, window), RawDragEventType.Drop, Files(photo), DragDropEffects.Copy);
        await ScreenTests.SettleAsync(() => studio.Editor.IsEdited);
        Assert.Equal(480, ((SlotViewModel)slot.DataContext!).Picture!.PixelSize.Width);
        studio.Close();
        window.Close();
    }

    [AvaloniaFact]
    public async Task KeepsEditsWhenClosing()
    {
        var (window, studio) = await ShowAsync(scratch.Write("EBOOT.PBP", Fixtures.PBP("Game")));
        var isClosed = false;
        window.Closed += (_, _) => isClosed = true;
        var title = Find<TextBox>(window);
        Click(window, Middle(title, window));
        Assert.True(title.IsFocused);
        Press(window, PhysicalKey.End);
        window.KeyTextInput(" 2");
        Assert.Equal("Game 2", studio.Editor!.Title);

        window.Close();
        await ScreenTests.SettleAsync(() => studio.Card is MessageCard);
        // A second try doesn't ask a second time.
        window.Close();
        Assert.False(isClosed);
        // What's underneath can't be typed in or clicked.
        window.KeyTextInput("x");
        Click(window, Middle(Find<Button>(window, button => button.Content is "Start Over"), window));
        Assert.Equal("Game 2", studio.Editor.Title);
        Press(window, PhysicalKey.Escape);
        await ScreenTests.SettleAsync(() => studio.Card is null);
        Assert.False(isClosed);
        Assert.True(title.IsFocused);

        window.Close();
        await ScreenTests.SettleAsync(() => studio.Card is MessageCard);
        // Enter stands for the button that stands out: Keep Editing.
        Press(window, PhysicalKey.Enter);
        await ScreenTests.SettleAsync(() => studio.Card is null);
        Assert.False(isClosed);

        window.Close();
        await ScreenTests.SettleAsync(() => studio.Card is MessageCard);
        Click(window, Middle(Find<Button>(window, button => button.Content is "Discard Changes"), window));
        await ScreenTests.SettleAsync(() => isClosed);
        Assert.Null(studio.Editor);
    }

    [AvaloniaFact]
    public async Task SavesOnTheFirstClickAfterHovering()
    {
        var (window, studio) = await ShowAsync(scratch.Write("EBOOT.PBP", Fixtures.PBP("Game")));
        var save = Find<Button>(window, button => button.Content is "Save As…");
        var at = Middle(save, window);

        // Leave the pointer still long enough for a shortcut popup to appear.
        ToolTip.SetShowDelay(save, 5);
        window.MouseMove(at);
        await ScreenTests.SettleAsync();
        window.MouseDown(at, MouseButton.Left);
        window.MouseUp(at, MouseButton.Left);
        await ScreenTests.SettleAsync();
        Assert.Equal(["save EBOOT.PBP"], answers.Asked);

        // The first picker was cancelled. One more click should reopen it.
        answers.Destination = scratch["Copy.PBP"];
        Click(window, at);
        await ScreenTests.SettleAsync(() => studio.Card is SavedCard);
        Assert.Equal(["save EBOOT.PBP", "save EBOOT.PBP"], answers.Asked);
        Assert.True(File.Exists(answers.Destination));
        Press(window, PhysicalKey.Enter);
        await ScreenTests.SettleAsync(() => studio.IsWelcoming);
        window.Close();
    }

    [AvaloniaFact]
    public async Task SavesFromTheKeyboard()
    {
        var (window, studio) = await ShowAsync();
        answers.Files = [scratch.Write("EBOOT.PBP", Fixtures.PBP("Game"))];
        Press(window, PhysicalKey.O, RawInputModifiers.Control);
        await ScreenTests.SettleAsync(() => studio.Editor is not null && studio.Card is null);
        // Not asked again while there's a game open.
        Press(window, PhysicalKey.O, RawInputModifiers.Control);
        await ScreenTests.SettleAsync();
        answers.Destination = scratch["Copy.PBP"];
        Press(window, PhysicalKey.S, RawInputModifiers.Control);
        await ScreenTests.SettleAsync(() => studio.Card is SavedCard);
        Press(window, PhysicalKey.Enter);
        await ScreenTests.SettleAsync(() => studio.IsWelcoming);
        Assert.True(File.Exists(answers.Destination));
        Assert.Equal(["open PSP games", "save EBOOT.PBP"], answers.Asked);
        window.Close();
    }

    private async Task<(TrimWindow Window, TrimViewModel Trim)> TrimAsync(string pattern, ClipTrim clip, double seconds)
    {
        var path = await scratch.ClipAsync("movie.mp4", "-f", "lavfi", "-i", $"{pattern}s=1280x720:r=30:d={seconds}", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p");
        var trim = new TrimViewModel(new ClipEdit(await MediaSource.OpenAsync(path), clip), false);
        var window = new TrimWindow(trim);
        window.Show();
        await trim.Loading;
        await ScreenTests.SettleAsync(() => trim.Picture is not null);
        return (window, trim);
    }

    [AvaloniaFact]
    public async Task TrimsOnTheTimeline()
    {
        var (window, trim) = await TrimAsync("testsrc2=", new(6, 6), 20);
        var timeline = Find<ClipTimeline>(window);
        var corner = timeline.TranslatePoint(default, window)!.Value;
        // Time runs between the inner edges of two 16-pixel handles.
        double Scale() => (timeline.Bounds.Width - 32) / 20;
        Point At(double time, double nudge = 0) => corner + new Point(16 + time * Scale() + nudge, 32);

        // The handles
        Drag(window, At(6, -8), new(-2 * Scale(), 0));
        Assert.Equal((4, 12, 4), (Math.Round(trim.Clip.Start, 2), Math.Round(trim.Clip.End, 2), Math.Round(trim.Position, 2)));
        Drag(window, At(12, 8), new(3 * Scale(), 0));
        Assert.Equal((4, 15, 15), (Math.Round(trim.Clip.Start, 2), Math.Round(trim.Clip.End, 2), Math.Round(trim.Position, 2)));
        // Fifteen seconds is the most there can be.
        Drag(window, At(15, 8), new(5 * Scale(), 0));
        Assert.Equal((4, 19), (Math.Round(trim.Clip.Start, 2), Math.Round(trim.Clip.End, 2)));

        // The end handle still has the keyboard.
        Press(window, PhysicalKey.ArrowLeft);
        Assert.Equal(18.99, trim.Clip.End, 2);
        Click(window, Middle(Find<Button>(window, button => button.Name == "StartButton"), window));
        Assert.Equal(trim.Clip.Start, trim.Position);
        Press(window, PhysicalKey.ArrowRight);
        Press(window, PhysicalKey.ArrowRight);
        Assert.Equal(4.02, trim.Clip.Start, 2);

        // A click inside only moves the playhead, a drag there the clip, and
        // the playhead can be dragged itself.
        trim.Edit(new(2, 8), 2);
        Dispatcher.UIThread.RunJobs();
        Click(window, At(6));
        Assert.Equal((2, 6), (trim.Clip.Start, Math.Round(trim.Position, 1)));
        Press(window, PhysicalKey.ArrowRight);
        Assert.Equal(6.1, trim.Position, 1);
        Drag(window, At(4), new(3 * Scale(), 0));
        Assert.Equal((5, 8), (Math.Round(trim.Clip.Start, 2), Math.Round(trim.Clip.Duration, 2)));
        Drag(window, At(5), new(4 * Scale(), 0));
        Assert.Equal((5, 9), (Math.Round(trim.Clip.Start, 2), Math.Round(trim.Position, 2)));
        // Outside it, the clip comes to the pointer.
        Click(window, At(16));
        Assert.Equal((12, 8), (Math.Round(trim.Clip.Start, 2), Math.Round(trim.Clip.Duration, 2)));
        window.Close();
        trim.Dispose();
    }

    [AvaloniaFact]
    public async Task CropsWithTheMouse()
    {
        var (window, trim) = await TrimAsync("color=c=0xE04020:", new(0, 2), 2);
        var crop = Find<CropView>(window);
        var middle = Middle(crop, window);
        using (var frame = window.CaptureRenderedFrame()!)
        {
            using var stream = new MemoryStream();
            frame.Save(stream, new PngBitmapEncoderOptions());
            var color = SKBitmap.Decode(stream.ToArray()).GetPixel((int)middle.X, (int)middle.Y);
            Assert.True(color.Red > 200 && color.Blue < 60, $"{color} instead of red");
        }

        window.MouseMove(middle);
        window.MouseWheel(middle, new Vector(0, 3));
        Assert.Equal(1.331, trim.Clip.Zoom, 3);
        var before = trim.Clip;
        Drag(window, middle, new(-30, -10));
        Assert.True(trim.Clip.X > before.X && trim.Clip.Y > before.Y);
        before = trim.Clip;
        Press(window, PhysicalKey.ArrowLeft);
        Assert.True(trim.Clip.X != before.X);
        await Task.Delay(600);
        Click(window, middle);
        Click(window, middle);
        Assert.Equal(1, trim.Clip.Zoom);

        // Fit and Stretch leave nothing to move.
        Click(window, Middle(Find<RadioButton>(window, button => button.Content is "Fit"), window));
        Assert.Equal(Framing.Fit, trim.Mode);
        before = trim.Clip;
        window.MouseWheel(middle, new Vector(0, 3));
        Drag(window, middle, new(40, 0));
        Assert.Equal(before, trim.Clip);
        Click(window, Middle(Find<RadioButton>(window, button => button.Content is "Fill"), window));
        Assert.True(trim.IsFill && !trim.IsFit);

        // The slider and its two buttons
        var slider = Find<ZoomSlider>(window);
        Click(window, slider.TranslatePoint(new(slider.Bounds.Width - 9, 16), window)!.Value);
        Assert.Equal(4, trim.Clip.Zoom, 1);
        window.Close();
        trim.Dispose();
    }

    [AvaloniaFact]
    public async Task PlaysTheSelection()
    {
        var (window, trim) = await TrimAsync("testsrc2=", new(1, 1), 4);
        var first = trim.Picture;
        Press(window, PhysicalKey.Space);
        Assert.True(trim.IsPlaying);
        await ScreenTests.SettleAsync(() => trim.Position > 1.2);
        Assert.NotSame(first, trim.Picture);
        Press(window, PhysicalKey.Space);
        Assert.False(trim.IsPlaying);
        var paused = trim.Position;
        await Task.Delay(100);
        Assert.Equal(paused, trim.Position);
        Assert.InRange(paused, 1.2, 1.9);
        Press(window, PhysicalKey.Space);
        await ScreenTests.SettleAsync(() => !trim.IsPlaying);
        Assert.Equal((2, null), (trim.Position, trim.Error));

        // Enter takes the clip, and Escape leaves without one.
        List<ClipTrim?> choices = [];
        trim.Finished += choices.Add;
        Press(window, PhysicalKey.Enter);
        Assert.Equal([trim.Clip], choices);
        Assert.False(window.IsVisible);
        trim.Dispose();
    }

    // Windows doesn't share a file that FFmpeg has open. Elsewhere its command line gives it away.
    private static bool IsBeingRead(string path)
    {
        if (OperatingSystem.IsWindows())
        {
            try { using var file = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.None); }
            catch (IOException) { return true; }
            return false;
        }
        using var search = Process.Start(new ProcessStartInfo("pgrep", ["-f", path]) { RedirectStandardOutput = true })!;
        search.WaitForExit();
        return search.ExitCode == 0;
    }

    [AvaloniaFact]
    public async Task LeavesNothingPlayingAfterQuickPresses()
    {
        var (window, trim) = await TrimAsync("testsrc2=", new(0, 4), 4);
        // Play, pause and play again, before there's anything to see.
        for (var press = 0; press < 3; press++) Press(window, PhysicalKey.Space);
        Assert.True(trim.IsPlaying);
        await ScreenTests.SettleAsync(() => trim.Position > 0.5);
        Press(window, PhysicalKey.Space);
        Assert.False(trim.IsPlaying);
        // Anything still playing would hold on to the file.
        await ScreenTests.SettleAsync(() => !IsBeingRead(scratch["movie.mp4"]));
        window.Close();
        trim.Dispose();
    }

    [AvaloniaFact]
    public async Task OpensTheRealWindowsInFront()
    {
        var movie = await scratch.ClipAsync("movie.mp4", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=30:d=2", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p");
        var owner = new Window();
        owner.Show();
        var dialogs = new WindowDialogs(owner);
        var source = await MediaSource.OpenAsync(movie);
        foreach (var isTaken in (bool[])[true, false])
        {
            var asking = dialogs.TrimAsync(new(source, new(0, 1)), false);
            await ScreenTests.SettleAsync(() => owner.OwnedWindows.Count == 1);
            Press(owner.OwnedWindows[0], isTaken ? PhysicalKey.Enter : PhysicalKey.Escape);
            Assert.Equal(isTaken ? new ClipTrim(0, 1) : null, await asking);
        }
        var converting = dialogs.ConvertAsync([]);
        await ScreenTests.SettleAsync(() => owner.OwnedWindows.Count == 1);
        Press(owner.OwnedWindows[0], PhysicalKey.Escape);
        Assert.Null(await converting);
        owner.Close();
    }
}
