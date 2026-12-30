using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using EBOOTStudio.Engine;
using EBOOTStudio.Media;

namespace EBOOTStudio.ViewModels;

// An open game: its name, its artwork, and what's been done to them.
internal sealed partial class EditorViewModel : ObservableObject, IDisposable
{
    private readonly StudioViewModel studio;
    private readonly IDialogs dialogs;
    private readonly Game game;
    private readonly SlotViewModel music;
    private string savedTitle;
    private bool hasArtworkChanges;

    public EditorViewModel(StudioViewModel studio, IDialogs dialogs, Game game, string path)
    {
        (this.studio, this.dialogs, this.game, FilePath) = (studio, dialogs, game, path);
        var report = game.Report();
        IsDisc = report.IsDisc;
        CanRename = report.Title is not null;
        savedTitle = Title = report.Title ?? "";
        if (report.Profiles is { Length: > 0 } profiles)
        {
            var count = profiles.Count(isThere => isThere);
            Profiles = profiles.Length > 1 ? $"POPS profiles · {count} of {profiles.Length} discs"
                : count == 1 ? "POPS profile embedded" : "No POPS profile";
            ProfilesDetail = string.Join("\n", profiles.Select((isThere, index) =>
                $"Disc {index + 1} · {(isThere ? "POPS profile embedded" : "No POPS profile")}"));
        }

        // The two that nearly every edit is about, then the ones that move and
        // play, then the rarely used panel.
        music = new(this, "SND0.AT3", SlotKind.Sound, "Music", "WAV, MP3, MP4 or AT3",
            "Choose up to 15 seconds from a song or video. Click play to hear the converted music.");
        Groups =
        [
            [
                new(this, "ICON0.PNG", SlotKind.Picture, "Game Icon", "144 × 80 recommended",
                    "Shown in the PSP’s game list. Images are resized and center-cropped to fit.", 144, 80),
                new(this, "PIC1.PNG", SlotKind.Picture, "Background", "480 × 272 recommended",
                    "Full-screen backdrop shown behind the menu while the game is highlighted.", 480, 272),
            ],
            [
                new(this, "ICON1.PMF", SlotKind.Video, "Animated Icon", "MP4, MOV, GIF or PMF",
                    "Trim and crop up to 15 seconds of video or GIF. A video’s sound can become the menu music."),
                music,
            ],
            [
                new(this, "PIC0.PNG", SlotKind.Picture, "Info Panel", "310 × 180 recommended",
                    "Small panel drawn on top of the background when highlighted. Most games leave this empty.", 310, 180),
            ],
        ];
        foreach (var slot in Slots) Show(slot, report);
        ShowCautions(report);
    }

    public IReadOnlyList<IReadOnlyList<SlotViewModel>> Groups { get; }
    public IEnumerable<SlotViewModel> Slots => Groups.SelectMany(group => group);

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsEdited))]
    public partial string Title { get; set; }

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(FileName))]
    public partial string FilePath { get; private set; }

    public string FileName => Path.GetFileName(FilePath);
    public bool IsDisc { get; }
    public bool CanRename { get; }
    public string? Profiles { get; }
    public string? ProfilesDetail { get; }
    public bool IsEdited => hasArtworkChanges || Title != savedTitle;

    private void Show(SlotViewModel slot, GameReport report) => slot.Show(report.Sections.GetValueOrDefault(slot.Section), game.Section);

    // The PSP is reported to play a game's animated icon and music only while
    // the two together stay under about 500 kB.
    private void ShowCautions(GameReport report)
    {
        var video = report.Sections.GetValueOrDefault("ICON1.PMF")?.Size ?? 0;
        var sound = report.Sections.GetValueOrDefault("SND0.AT3")?.Size ?? 0;
        var caution = video + sound <= 500_000 ? null
            : video == 0 || sound == 0 ? "Above about 500 kB the PSP may not play this."
            : $"The animated icon and the music come to {Words.Size(video + sound)} together. Above about 500 kB the PSP may not play them.";
        foreach (var slot in Slots.Where(slot => slot.IsExtra)) slot.Caution = slot.HasData ? caution : null;
    }

    public void PausePreviews()
    {
        foreach (var slot in Slots) slot.PausePreview();
    }

    // Leaving and saving

    [RelayCommand]
    private async Task StartOverAsync()
    {
        if (studio.IsFree && (!IsEdited || await studio.MayDiscardAsync())) studio.Close();
    }

    [RelayCommand]
    private async Task SaveAsync()
    {
        if (!studio.IsFree) return;
        // Offers the original file. Saving over it is safe: the engine writes
        // everything to a draft first.
        var name = FileName;
        if (await dialogs.SaveFileAsync(name, Path.GetDirectoryName(FilePath), FileKind.For(name)) is not { } path) return;
        var title = CanRename ? Title : null;
        if (!await studio.RunAsync(Activity.Saving, "Save failed: ", (progress, cancel) =>
            Task.Run(() => game.Save(title, path, progress, cancel), CancellationToken.None))) return;
        FilePath = path;
        savedTitle = title ?? savedTitle;
        hasArtworkChanges = false;
        OnPropertyChanged(nameof(IsEdited));
        if (await studio.AskAsync(new SavedCard(path))) studio.Close();
    }

    // Artwork

    public async Task ChooseAsync(SlotViewModel slot)
    {
        if (!studio.IsFree) return;
        if (await dialogs.OpenFilesAsync(slot.Files) is [var path, ..]) await ReplaceAsync(slot, path);
    }

    public async Task ReplaceAsync(SlotViewModel slot, string path)
    {
        if (!studio.IsFree) return;
        byte[]? data = null;
        ClipEdit? clip = null;
        if (!await studio.RunAsync(Activity.Opening, "", async (_, cancel) =>
        {
            if (slot.Kind == SlotKind.Picture) data = await ArtworkImage.MakeAsync(path, slot.Width, slot.Height, cancel);
            else if (await Task.Run(() => Game.IsReadyMade(path, slot.Section), cancel)) data = await File.ReadAllBytesAsync(path, cancel);
            else clip = await OpenClipAsync(path, slot, cancel);
        })) return;
        if (data is not null) await PlaceAsync(slot, data);
        else if (clip is not null) await TrimAsync(slot, clip, isNew: true);
    }

    private static async Task<ClipEdit> OpenClipAsync(string path, SlotViewModel slot, CancellationToken cancel)
    {
        var source = await MediaSource.OpenAsync(path, cancel);
        if (slot.Kind == SlotKind.Sound && !source.HasSound) throw new StudioException("The file has no sound in it.");
        if ((slot.Kind == SlotKind.Video && !source.HasVideo) || ClipTrim.Whole.LimitedTo(source.Duration) is not { } trim)
            throw new StudioException("The file isn’t a video or GIF this app can read.");
        return new(source, trim);
    }

    public async Task ExportAsync(SlotViewModel slot)
    {
        if (!studio.IsFree || !slot.HasData) return;
        if (await dialogs.SaveFileAsync(slot.Section, null, FileKind.For(slot.Section)) is not { } path) return;
        await studio.RunAsync(Activity.Saving, $"Could not save {slot.Section}: ", (_, _) => Task.Run(() => game.Export(slot.Section, path)));
    }

    public void Remove(SlotViewModel slot)
    {
        if (!studio.IsFree) return;
        slot.Clip = null;
        if (game.Replace(slot.Section, [])) Changed(slot);
    }

    public async Task EditClipAsync(SlotViewModel slot)
    {
        if (!studio.IsFree || slot.Clip is not { } clip) return;
        try { clip.Source.Check(); }
        catch (StudioException error)
        {
            await studio.TellAsync(error.Message);
            return;
        }
        await TrimAsync(slot, clip, isNew: false);
    }

    private async Task TrimAsync(SlotViewModel slot, ClipEdit clip, bool isNew)
    {
        var isSound = slot.Kind == SlotKind.Sound;
        if (await studio.InWindowAsync(() => dialogs.TrimAsync(clip, isSound)) is not { } trim) return;
        if (!isNew && trim == clip.Trim) return;
        await MakeAsync(slot, clip with { Trim = trim }, withMusic: !isSound && (isNew || clip.RetimesMusic(trim, music.Clip)));
    }

    // Always converts the original file, so edits don't add up to a loss of quality.
    private async Task MakeAsync(SlotViewModel slot, ClipEdit clip, bool withMusic)
    {
        byte[]? made = null, sound = null;
        if (!await studio.RunAsync(Activity.Converting, "", async (progress, cancel) =>
        {
            clip.Source.Check();
            var source = clip.Source;
            if (slot.Kind == SlotKind.Sound) made = await MenuMusic.MakeAsync(source, clip.Trim, progress, cancel);
            else
            {
                // A GIF or a silent video simply has no sound to give.
                withMusic &= source.HasSound;
                made = await AnimatedIcon.MakeAsync(source, clip.Trim, value => progress(withMusic ? value * 0.75 : value), cancel);
                try
                {
                    if (withMusic) sound = await MenuMusic.MakeAsync(source, clip.Trim, value => progress(0.75 + value * 0.25), cancel);
                }
                catch (StudioException) { }
            }
            source.Check();
        })) return;
        if (!await PlaceAsync(slot, made!, clip) || sound is null) return;
        // Music that's already there isn't replaced unasked.
        if (!music.HasData || await studio.AskAsync(new MessageCard("Use the video’s sound as the music?",
            "This game already has music. The video’s sound would take its place.", "Replace Music", "Keep Current Music")))
            await PlaceAsync(music, sound, clip);
    }

    // Puts a file into the game, or says why it doesn't belong there.
    private async Task<bool> PlaceAsync(SlotViewModel slot, byte[] data, ClipEdit? clip = null)
    {
        bool isDifferent;
        try { isDifferent = game.Replace(slot.Section, data); }
        catch (StudioException error)
        {
            await studio.TellAsync(error.Message);
            return false;
        }
        // Two cuts can come out as the same file. The last one still counts.
        slot.Clip = clip;
        if (isDifferent) Changed(slot);
        return true;
    }

    private void Changed(SlotViewModel slot)
    {
        var report = game.Report();
        Show(slot, report);
        ShowCautions(report);
        hasArtworkChanges = true;
        OnPropertyChanged(nameof(IsEdited));
    }

    public void Dispose()
    {
        foreach (var slot in Slots) slot.Dispose();
        game.Dispose();
    }
}
