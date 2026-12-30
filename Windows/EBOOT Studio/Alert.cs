using System.Runtime.InteropServices;

namespace EBOOTStudio;

// Messages for when there's no window to show them in.
internal static partial class Alert
{
    public static void Show(string text)
    {
        if (OperatingSystem.IsWindows()) MessageBoxW(0, text, "EBOOT Studio", 0x10);
        else Console.Error.WriteLine(text);
    }

    // Leaves a report to send along with a description of the problem.
    public static void Crashed(object problem)
    {
        try
        {
            var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "EBOOT Studio");
            var report = Path.Combine(folder, "Crash report.txt");
            Directory.CreateDirectory(folder);
            File.WriteAllText(report, $"EBOOT Studio {typeof(Alert).Assembly.GetName().Version}\n{Environment.OSVersion}\n{DateTime.Now:u}\n\n{problem}\n");
            Show($"EBOOT Studio ran into a problem and has to close. Your saved games aren’t affected.\n\nA report is in {report}");
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    [LibraryImport("user32", StringMarshalling = StringMarshalling.Utf16)]
    private static partial int MessageBoxW(nint window, string text, string title, uint kind);
}
