using Avalonia;
using EBOOTStudio.Engine;
using EBOOTStudio.Media;

namespace EBOOTStudio;

internal static class Program
{
    [STAThread]
    public static int Main(string[] arguments)
    {
        try { Parts.Prepare(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            if (arguments is ["--verify-package"]) Console.Error.WriteLine(error);
            else Alert.Show("EBOOT Studio couldn’t unpack its tools. Check your temporary folder and free disk space.\n\n" + error.Message);
            return 1;
        }
        if (arguments is ["--verify-package"]) return VerifyPackage();
        if (!File.Exists(Parts.EngineLibrary))
        {
            Alert.Show("EBOOT Studio couldn’t find its bundled engine. Check for a Windows security notification or download a fresh copy of the app.");
            return 1;
        }
        AppDomain.CurrentDomain.UnhandledException += (_, problem) => Alert.Crashed(problem.ExceptionObject);
        return BuildAvaloniaApp().StartWithClassicDesktopLifetime(arguments);
    }

    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>().UsePlatformDetect();

    // Run the published EXE without opening a window. The build uses a fresh
    // cache and a minimal PATH so an installed tool can't mask a missing file.
    private static int VerifyPackage()
    {
        try
        {
            if (ClipTrim.Whole.LimitedTo(1) is not { Duration: 1 }) return 1;
            using var bitmap = new SkiaSharp.SKBitmap(1, 1);
            if (bitmap.IsEmpty) return 1;
            foreach (var tool in new[] { "ffmpeg", "ffprobe" })
                if (FFmpeg.RunAsync(tool, ["-version"]).GetAwaiter().GetResult().Length == 0) return 1;
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error);
            return 1;
        }
    }
}
