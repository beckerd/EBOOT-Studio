namespace EBOOTStudio;

// The self-extracting .NET host sets BaseDirectory to the bundle cache.
internal static class Parts
{
    private static readonly string Folder =
#if DEBUG
        Environment.GetEnvironmentVariable("EBOOT_STUDIO_PARTS") ??
#endif
        AppContext.BaseDirectory;

    public static string Engine => Path.Combine(Folder, "Engine");
    public static string Licenses => Path.Combine(Folder, "Licenses");

    public static string EngineLibrary => Path.Combine(Engine, OperatingSystem.IsWindows() ? "EBOOTEngine.dll"
        : OperatingSystem.IsMacOS() ? "libEBOOTEngine.dylib" : "libEBOOTEngine.so");

    public static string Program(string name) =>
        Path.Combine(Folder, "FFmpeg", OperatingSystem.IsWindows() ? name + ".exe" : name);
}

// A problem whose message is written for the person using the app.
internal sealed class StudioException(string message) : Exception(message);
