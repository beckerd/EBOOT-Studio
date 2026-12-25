using Avalonia.Media.Imaging;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using EBOOTStudio.Engine;
using EBOOTStudio.Media;

namespace EBOOTStudio.ViewModels;

internal enum SlotKind { Picture, Video, Sound }

// One of the things a game shows and plays in the PSP's menu. `Section` is the
// name it goes by inside a PBP, and inside an ISO's PSP_GAME folder.
internal sealed partial class SlotViewModel(EditorViewModel editor, string section, SlotKind kind, string title, string format,
    string detail, int width = 0, int height = 0) : ObservableObject, IDisposable
{
    public string Section { get; } = section;
    public SlotKind Kind { get; } = kind;
    public string Title { get; } = title;
    public string Detail { get; } = detail;
    // A picture has to keep its size, or takes the usual one while there's none.
    public int Width { get; private set; } = width;
    public int Height { get; private set; } = height;

    // The video and the music are extras, which a game can also have taken out.
    public bool IsExtra => Kind != SlotKind.Picture;
    public FileKind Files => Kind switch { SlotKind.Picture => FileKind.Pictures, SlotKind.Video => FileKind.Icons, _ => FileKind.Music };
    public string Symbol => Kind switch { SlotKind.Picture => "Image", SlotKind.Video => "Film", _ => "Sound" };
    public string DropPrompt => Kind switch { SlotKind.Picture => "Drop an image", SlotKind.Video => "Drop a video or GIF", _ => "Drop a sound or video" };
    public string EditName => $"Edit {Title} clip";

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ChooseLabel), nameof(CanEditClip), nameof(IsBlank))]
    [NotifyCanExecuteChangedFor(nameof(ExportCommand), nameof(RemoveCommand))]
    public partial bool HasData { get; private set; }

    // What's here, such as "144 × 80 · 5 sec · 102 kB".
    [ObservableProperty]
    public partial string Summary { get; private set; } = "";

    [ObservableProperty]
    public partial string? Caution { get; set; }

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsBlank))]
    public partial Bitmap? Picture { get; private set; }

    [ObservableProperty]
    public partial IconPreview? Video { get; private set; }

    [ObservableProperty]
    public partial MusicPreview? Music { get; private set; }

    // Where it was cut from, if that was done here.
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CanEditClip))]
    public partial ClipEdit? Clip { get; set; }

    // Nothing to show, whether or not there's something here.
    public bool IsBlank => !HasData || (Kind == SlotKind.Picture && Picture is null);
    public bool CanEditClip => HasData && Clip is not null;
    public string ChooseLabel => HasData ? "Replace…" : "Add…";

    public void Show(SectionReport? report, Func<string, byte[]> read)
    {
        HasData = report is not null;
        Clear();
        if (report is null)
        {
            Summary = $"Empty · {format}";
            return;
        }
        List<string> parts = [];
        if (report.Codec is { } codec) parts.Add(codec);
        if (report is { Width: { } across, Height: { } down })
        {
            parts.Add($"{across} × {down}");
            if (Kind == SlotKind.Picture) (Width, Height) = (across, down);
        }
        if (report.Seconds is { } seconds) parts.Add(Words.Length(seconds));
        parts.Add(Words.Size(report.Size));
        Summary = string.Join(" · ", parts);

        if (Kind == SlotKind.Picture && report.Width is null) return;
        var data = read(Section);
        switch (Kind)
        {
            case SlotKind.Video: Video = new IconPreview(data); break;
            case SlotKind.Sound: Music = new MusicPreview(data); break;
            default:
                try { Picture = new Bitmap(new MemoryStream(data)); }
                catch (Exception error) when (error is ArgumentException or InvalidOperationException) { }
                break;
        }
    }

    [RelayCommand]
    private Task ChooseAsync() => editor.ChooseAsync(this);

    [RelayCommand(CanExecute = nameof(HasData))]
    private Task ExportAsync() => editor.ExportAsync(this);

    [RelayCommand(CanExecute = nameof(HasData))]
    private void Remove() => editor.Remove(this);

    [RelayCommand]
    private Task EditClipAsync() => editor.EditClipAsync(this);

    [RelayCommand]
    private Task DropAsync(IReadOnlyList<string> files) => editor.ReplaceAsync(this, files[0]);

    public void PausePreview()
    {
        Video?.Pause();
        Music?.Pause();
    }

    private void Clear()
    {
        var (picture, video, music) = (Picture, Video, Music);
        (Picture, Video, Music) = (null, null, null);
        picture?.Dispose();
        video?.Dispose();
        music?.Dispose();
    }

    public void Dispose() => Clear();
}
