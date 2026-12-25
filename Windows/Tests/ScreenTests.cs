using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Media.Imaging;
using Avalonia.Styling;
using Avalonia.Threading;
using EBOOTStudio.Media;
using EBOOTStudio.ViewModels;
using EBOOTStudio.Views;
using SkiaSharp;

namespace EBOOTStudio.Tests;

// Draws every screen, light and dark. With EBOOT_STUDIO_SCREENSHOTS set to a
// folder, the pictures are kept there to look at.
public sealed class ScreenTests : IDisposable
{
    private static readonly string? Folder = Environment.GetEnvironmentVariable("EBOOT_STUDIO_SCREENSHOTS");
    private readonly Scratch scratch = new();
    public void Dispose() => scratch.Dispose();

    // Lets everything that's due happen, for as long as `isDone` says no.
    internal static async Task SettleAsync(Func<bool>? isDone = null)
    {
        for (var turn = 0; turn < 1000 && (turn < 3 || isDone?.Invoke() == false); turn++)
        {
            Dispatcher.UIThread.RunJobs();
            AvaloniaHeadlessPlatform.ForceRenderTimerTick();
            await Task.Delay(10);
        }
        Assert.True(isDone?.Invoke() ?? true, "It took too long.");
    }

    private static async Task ShootAsync(Window window, string name)
    {
        foreach (var theme in (ThemeVariant[])[ThemeVariant.Light, ThemeVariant.Dark])
        {
            window.RequestedThemeVariant = theme;
            // Cards take a moment to fade in, once.
            for (var turn = 0; turn < (theme == ThemeVariant.Light ? 28 : 4); turn++)
            {
                AvaloniaHeadlessPlatform.ForceRenderTimerTick();
                await Task.Delay(10);
                Dispatcher.UIThread.RunJobs();
            }
            using var frame = window.CaptureRenderedFrame();
            Assert.NotNull(frame);
            if (Folder is null) continue;
            Directory.CreateDirectory(Folder);
            frame.Save(Path.Combine(Folder, $"{name} {theme.Key?.ToString()?.ToLowerInvariant()}.png"), new PngBitmapEncoderOptions());
        }
    }

    private static byte[] Artwork(int width, int height, string from, string to)
    {
        using var surface = SKSurface.Create(new SKImageInfo(width, height));
        using var shader = SKShader.CreateLinearGradient(new(0, 0), new(width, height), [SKColor.Parse(from), SKColor.Parse(to)], SKShaderTileMode.Clamp);
        using var paint = new SKPaint { Shader = shader, IsAntialias = true };
        surface.Canvas.DrawRect(0, 0, width, height, paint);
        using var sun = new SKPaint { Color = SKColor.Parse("#FFF3C4"), IsAntialias = true };
        surface.Canvas.DrawCircle(width * 0.7f, height * 0.35f, height * 0.16f, sun);
        using var image = surface.Snapshot();
        return image.Encode(SKEncodedImageFormat.Png, 100).ToArray();
    }

    private Task<string> MovieAsync() => scratch.ClipAsync("Holiday at the lake.mp4", "-f", "lavfi", "-i", "gradients=s=1280x720:r=30:d=24:speed=0.02:n=4:c0=0xF2994A:c1=0x8E3B73:c2=0x2F7F86:c3=0xF4D58D",
        "-f", "lavfi", "-i", "aevalsrc=0.5*sin(2*PI*220*t)*abs(sin(t*1.7))*(0.3+0.7*abs(sin(t*0.31))):s=44100:d=24",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac");

    [AvaloniaFact]
    public async Task Welcome()
    {
        var window = new MainWindow();
        window.Show();
        await SettleAsync();
        await ShootAsync(window, "1 welcome");
        window.Close();
    }

    [AvaloniaFact]
    public async Task Editor()
    {
        var source = await MediaSource.OpenAsync(await MovieAsync());
        var icon = await AnimatedIcon.MakeAsync(source, new(2, 5), _ => { }, default);
        var music = await MenuMusic.MakeAsync(source, new(2, 5), _ => { }, default);
        var path = scratch.Write("EBOOT.PBP", Fixtures.PBP("Crash Bandicoot – Warped", ("PIC1.PNG", Artwork(480, 272, "#F2994A", "#5B2A86")),
            ("ICON1.PMF", icon), ("SND0.AT3", music)));
        var window = new MainWindow();
        window.Show();
        await window.OpenAsync([path]);
        var studio = (StudioViewModel)window.DataContext!;
        await SettleAsync(() => studio.Editor!.Slots.All(slot => slot.Video?.IsLoading != true));
        await ShootAsync(window, "2 editor");
        window.Height = 1150;
        await ShootAsync(window, "3 editor, all of it");

        // At its smallest, with a long name and edits
        (window.Width, window.Height) = (560, 480);
        studio.Editor!.Title = "A title that is far too long to fit into this window at its smallest size";
        await ShootAsync(window, "4 editor, smallest");

        (window.Width, window.Height) = (640, 700);
        var discard = studio.MayDiscardAsync();
        await ShootAsync(window, "5 discard");
        Assert.True(studio.HasPendingChanges);
        ((ChoiceCard)studio.Card!).EscapeCommand.Execute(null);
        Assert.False(await discard);

        var saved = studio.AskAsync(new SavedCard(Path.Combine(OperatingSystem.IsWindows() ? @"E:\PSP\GAME\Crash Bandicoot Warped" : "/Volumes/PSP/PSP/GAME/Crash Bandicoot Warped", "EBOOT.PBP")));
        await ShootAsync(window, "6 saved");
        ((ChoiceCard)studio.Card!).ChooseSecondaryCommand.Execute(null);
        await saved;

        var error = studio.TellAsync("ICON1.PMF needs a 144 × 80 video, but this one is 480 × 272.");
        await ShootAsync(window, "7 message");
        ((ChoiceCard)studio.Card!).ChoosePrimaryCommand.Execute(null);
        await error;

        var wait = new TaskCompletionSource();
        var work = studio.RunAsync(Activity.Converting, "", (progress, _) => { progress(0.42); return wait.Task; });
        await ShootAsync(window, "8 progress");
        wait.SetResult();
        Assert.True(await work);
        studio.Close();
        window.Close();
    }

    [AvaloniaFact]
    public async Task Converter()
    {
        var empty = new ConverterWindow([]);
        empty.Show();
        await SettleAsync();
        await ShootAsync(empty, "9 converter");
        empty.Close();

        var image = scratch.Write("Wipeout XL (Track 1).bin", new byte[2352 * 200]);
        var second = scratch.Write("Wipeout XL (Track 2).bin", new byte[2352 * 200]);
        var sheet = scratch.Write("Wipeout XL.cue", "FILE \"Wipeout XL (Track 1).bin\" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\nFILE \"Wipeout XL (Track 2).bin\" BINARY\n  TRACK 02 AUDIO\n    INDEX 01 00:00:00\n"u8.ToArray());
        var full = new ConverterWindow([image, second, sheet, scratch.Write("Wipeout XL.sub", new byte[96]), scratch.Write("tuned.pspconfig", new byte[8])]);
        full.Show();
        var converter = (ConverterViewModel)full.DataContext!;
        converter.AddDiscCommand.Execute(null);
        converter.Discs[1].Add([image, second]);
        converter.Discs[1].Add([scratch.Write("notes.txt", [1])]);
        await SettleAsync();
        await ShootAsync(full, "10 converter, two discs");
        Assert.True(converter.ConvertCommand.CanExecute(null));
        full.Close();
    }

    [AvaloniaFact]
    public async Task Trimming()
    {
        var source = await MediaSource.OpenAsync(await MovieAsync());
        foreach (var isSoundOnly in (bool[])[false, true])
        {
            using var trim = new TrimViewModel(new ClipEdit(source, new(6, 9.5, Zoom: 1.5)), isSoundOnly);
            var window = new TrimWindow(trim);
            window.Show();
            await trim.Loading;
            await SettleAsync(() => trim.Picture is not null);
            await ShootAsync(window, isSoundOnly ? "12 trim music" : "11 trim icon");
            window.Close();
        }
        var tone = await MediaSource.OpenAsync(await scratch.ClipAsync("Theme song.wav", "-f", "lavfi", "-i", "aevalsrc=0.5*sin(2*PI*220*t)*abs(sin(t)):s=44100:d=8"));
        using var song = new TrimViewModel(new ClipEdit(tone, new(0, 8)), true);
        var small = new TrimWindow(song);
        small.Show();
        await song.Loading;
        await SettleAsync();
        await ShootAsync(small, "13 trim sound file");
        small.Close();
    }
}
