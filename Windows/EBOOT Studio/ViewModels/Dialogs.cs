using EBOOTStudio.Engine;
using EBOOTStudio.Media;

namespace EBOOTStudio.ViewModels;

// What the app asks of its windows. Tests answer in their place.
internal interface IDialogs
{
    // Empty when it's cancelled.
    Task<IReadOnlyList<string>> OpenFilesAsync(FileKind kind, bool several = false);

    // Null when it's cancelled.
    Task<string?> SaveFileAsync(string name, string? folder, FileKind kind);

    // The part of a clip to use. Null when it's cancelled.
    Task<ClipTrim?> TrimAsync(ClipEdit clip, bool isSoundOnly);

    // The PBP that was made from a PSX disc.
    Task<string?> ConvertAsync(IReadOnlyList<string> files);
}

// A line in a file dialog's list of types.
internal sealed record FileKind(string Name, params string[] Extensions)
{
    private static readonly string[] Movies = ["mp4", "mov", "m4v", "mkv", "webm", "avi", "wmv", "mpg", "mpeg", "3gp", "ts"];

    public static readonly FileKind Games = new("PSP games", "pbp", "iso", "cso");
    public static readonly FileKind Discs = new("PSX discs", "bin", "img", "iso", "ecm", "cue", "ccd", "sub", "pspconfig");
    public static readonly FileKind Pictures = new("Pictures", "png", "jpg", "jpeg", "webp", "bmp", "gif", "tif", "tiff", "heic", "avif");
    public static readonly FileKind Icons = new("Videos and GIFs", ["pmf", "gif", .. Movies]);
    public static readonly FileKind Music = new("Sounds and videos", ["at3", "wav", "mp3", "m4a", "aac", "flac", "ogg", "opus", "wma", "aif", "aiff", .. Movies]);

    // For saving a file under the kind of name it already has.
    public static FileKind For(string name)
    {
        var extension = Path.GetExtension(name).TrimStart('.');
        return new($"{extension.ToUpperInvariant()} file", extension);
    }
}
