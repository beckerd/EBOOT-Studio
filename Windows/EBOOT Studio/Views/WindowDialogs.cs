using Avalonia.Controls;
using Avalonia.Platform.Storage;
using EBOOTStudio.Engine;
using EBOOTStudio.Media;
using EBOOTStudio.ViewModels;

namespace EBOOTStudio.Views;

// The app's questions as real windows in front of `owner`.
internal sealed class WindowDialogs(Window owner) : IDialogs
{
    private static readonly FilePickerFileType AnyFile = new("All files") { Patterns = ["*"] };

    private static FilePickerFileType TypeFor(FileKind kind) => new(kind.Name) { Patterns = [.. kind.Extensions.Select(extension => $"*.{extension}")] };

    public async Task<IReadOnlyList<string>> OpenFilesAsync(FileKind kind, bool several = false)
    {
        var files = await owner.StorageProvider.OpenFilePickerAsync(new() { AllowMultiple = several, FileTypeFilter = [TypeFor(kind), AnyFile] });
        return [.. files.Select(file => file.TryGetLocalPath()).OfType<string>()];
    }

    public async Task<string?> SaveFileAsync(string name, string? folder, FileKind kind)
    {
        var file = await owner.StorageProvider.SaveFilePickerAsync(new()
        {
            SuggestedFileName = name,
            SuggestedStartLocation = folder is null ? null : await owner.StorageProvider.TryGetFolderFromPathAsync(folder),
            DefaultExtension = kind.Extensions[0],
            FileTypeChoices = [TypeFor(kind)],
            ShowOverwritePrompt = true,
        });
        return file?.TryGetLocalPath();
    }

    public async Task<ClipTrim?> TrimAsync(ClipEdit clip, bool isSoundOnly)
    {
        using var trim = new TrimViewModel(clip, isSoundOnly);
        return await new TrimWindow(trim).ShowDialog<ClipTrim?>(owner);
    }

    public Task<string?> ConvertAsync(IReadOnlyList<string> files) => new ConverterWindow(files).ShowDialog<string?>(owner);
}
