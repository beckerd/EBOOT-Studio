using System.Globalization;
using System.Runtime.CompilerServices;
using Avalonia;
using Avalonia.Headless;
using EBOOTStudio.Engine;
using EBOOTStudio.Media;
using EBOOTStudio.Tests;
using EBOOTStudio.ViewModels;

[assembly: AvaloniaTestApplication(typeof(TestApp))]

namespace EBOOTStudio.Tests;

// The app without a screen. It draws its windows all the same.
internal static class TestApp
{
    [ModuleInitializer]
    internal static void Start() => CultureInfo.DefaultThreadCurrentCulture = CultureInfo.CurrentCulture = CultureInfo.InvariantCulture;

    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>().UseSkia().UseHarfBuzz()
        .UseHeadless(new AvaloniaHeadlessPlatformOptions { UseHeadlessDrawing = false });
}

// Answers for the person at the keyboard.
internal sealed class Answers : IDialogs
{
    public List<string> Asked { get; } = [];
    public IReadOnlyList<string> Files { get; set; } = [];
    public string? Destination { get; set; }
    public Func<ClipEdit, ClipTrim?> Trim { get; set; } = clip => clip.Trim;
    public Func<IReadOnlyList<string>, string?> Convert { get; set; } = _ => null;

    private T Note<T>(string question, T answer)
    {
        Asked.Add(question);
        return answer;
    }

    public Task<IReadOnlyList<string>> OpenFilesAsync(FileKind kind, bool several) => Task.FromResult(Note($"open {kind.Name}", Files));
    public Task<string?> SaveFileAsync(string name, string? folder, FileKind kind) => Task.FromResult(Note($"save {name}", Destination));
    public Task<ClipTrim?> TrimAsync(ClipEdit clip, bool isSoundOnly) => Task.FromResult(Note(isSoundOnly ? "trim sound" : "trim video", Trim(clip)));
    public Task<string?> ConvertAsync(IReadOnlyList<string> files) => Task.FromResult(Note($"convert {files.Count}", Convert(files)));
}
