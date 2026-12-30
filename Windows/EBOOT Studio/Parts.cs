using System.IO.Compression;

namespace EBOOTStudio;

internal static class Parts
{
    private static string Folder { get; set; } =
#if DEBUG
        Environment.GetEnvironmentVariable("EBOOT_STUDIO_PARTS") ??
#endif
        AppContext.BaseDirectory;

    // Swift loads its own DLLs and resources by path. FFmpeg and FFprobe
    // are separate programs. Keep the layout of these files together.
    public static void Prepare()
    {
        var module = typeof(Parts).Module;
        using var stream = module.Assembly.GetManifestResourceStream("StudioParts.zip");
        if (stream is null) return; // Development builds use external tools.

        var cache = Environment.GetEnvironmentVariable("DOTNET_BUNDLE_EXTRACT_BASE_DIR");
        if (string.IsNullOrWhiteSpace(cache)) cache = Path.GetTempPath();
        // Each build has its own ID, even when the visible version is reused.
        Folder = Path.Combine(cache, "EBOOT Studio", module.ModuleVersionId.ToString("N"));
        using var archive = new ZipArchive(stream, ZipArchiveMode.Read);
        foreach (var entry in archive.Entries)
        {
            if (entry.Name.Length == 0) continue;
            var file = Path.Combine(Folder, entry.FullName);
            if (File.Exists(file)) continue;
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            // A second launch must never load a partially written DLL.
            var temporary = file + "." + Path.GetRandomFileName();
            try
            {
                entry.ExtractToFile(temporary);
                try { File.Move(temporary, file); }
                catch (IOException) when (File.Exists(file)) { }
            }
            finally { File.Delete(temporary); }
        }
    }

    public static string Engine => Path.Combine(Folder, "Engine");
    public static string Licenses => Path.Combine(Folder, "Licenses");

    public static string EngineLibrary => Path.Combine(Engine, OperatingSystem.IsWindows() ? "EBOOTEngine.dll"
        : OperatingSystem.IsMacOS() ? "libEBOOTEngine.dylib" : "libEBOOTEngine.so");

    public static string Program(string name) =>
        Path.Combine(Folder, "FFmpeg", OperatingSystem.IsWindows() ? name + ".exe" : name);
}

// A problem whose message is written for the person using the app.
internal sealed class StudioException(string message) : Exception(message);
