using Avalonia;

namespace EBOOTStudio;

internal static class Program
{
    [STAThread]
    public static int Main(string[] arguments)
    {
        // Opened from inside the ZIP, Windows unpacks the app without the rest.
        if (!File.Exists(Parts.EngineLibrary))
        {
            Alert.Show("Some of EBOOT Studio’s files are missing. If you opened it from inside the ZIP, extract the whole folder first and open it from there.");
            return 1;
        }
        AppDomain.CurrentDomain.UnhandledException += (_, problem) => Alert.Crashed(problem.ExceptionObject);
        return BuildAvaloniaApp().StartWithClassicDesktopLifetime(arguments);
    }

    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>().UsePlatformDetect();
}
