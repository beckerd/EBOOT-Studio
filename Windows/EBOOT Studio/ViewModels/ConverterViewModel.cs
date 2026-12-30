using System.Collections.ObjectModel;
using System.Text.RegularExpressions;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using EBOOTStudio.Engine;

namespace EBOOTStudio.ViewModels;

// Turns up to five PSX discs into one PBP.
internal sealed partial class ConverterViewModel : ObservableObject
{
    private const int MostDiscs = 5;
    private readonly IDialogs dialogs;
    private CancellationTokenSource? stop;

    public ConverterViewModel(IDialogs dialogs, IReadOnlyList<string> files)
    {
        this.dialogs = dialogs;
        Discs.CollectionChanged += (_, _) => Renumber();
        Discs.Add(new DiscViewModel(this));
        Discs[0].Add(files);
    }

    public ObservableCollection<DiscViewModel> Discs { get; } = [];

    [ObservableProperty]
    [NotifyCanExecuteChangedFor(nameof(ConvertCommand))]
    public partial string Title { get; set; } = "";

    [ObservableProperty]
    public partial bool UseBuiltInProfiles { get; set; } = true;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(UseDefaultBootScreen))]
    public partial bool UseOriginalBootScreen { get; set; }

    public bool UseDefaultBootScreen
    {
        get => !UseOriginalBootScreen;
        set => UseOriginalBootScreen = !value;
    }

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsIdle))]
    [NotifyCanExecuteChangedFor(nameof(ConvertCommand), nameof(AddDiscCommand))]
    public partial bool IsConverting { get; private set; }

    public bool IsIdle => !IsConverting;

    [ObservableProperty]
    public partial double Progress { get; private set; }

    [ObservableProperty]
    public partial string Status { get; private set; } = "";

    [ObservableProperty]
    public partial string? Error { get; set; }

    // Tells the window to go, along with the PBP if one was made.
    public event Action<string?>? Finished;

    private bool CanAddDisc => IsIdle && Discs.Count < MostDiscs;

    [RelayCommand(CanExecute = nameof(CanAddDisc))]
    private void AddDisc() => Discs.Add(new DiscViewModel(this));

    public void Remove(DiscViewModel disc)
    {
        if (Discs.Count > 1) Discs.Remove(disc);
    }

    private void Renumber()
    {
        for (var index = 0; index < Discs.Count; index++) (Discs[index].Number, Discs[index].IsOnly) = (index + 1, Discs.Count == 1);
        AddDiscCommand.NotifyCanExecuteChanged();
        ConvertCommand.NotifyCanExecuteChanged();
    }

    public async Task ChooseAsync(DiscViewModel disc) => disc.Add(await dialogs.OpenFilesAsync(FileKind.Discs, several: true));

    // Names the game after the first file, without the "(Track 1)" of a split disc.
    public void SuggestTitle(string path)
    {
        if (Title.Length == 0) Title = TrackNumber().Replace(Path.GetFileNameWithoutExtension(path), "");
    }

    [GeneratedRegex(@"\s*\(Track\s*\d+\)\s*$")]
    private static partial Regex TrackNumber();

    public void DiscChanged() => ConvertCommand.NotifyCanExecuteChanged();

    private bool CanConvert => IsIdle && Title.Length > 0 && Discs.All(disc => disc.IsComplete);

    [RelayCommand(CanExecute = nameof(CanConvert))]
    private async Task ConvertAsync()
    {
        Error = null;
        if (await dialogs.SaveFileAsync("EBOOT.PBP", null, FileKind.For("EBOOT.PBP")) is not { } output) return;
        var conversion = new Conversion([.. Discs.Select(disc => disc.Files)], output, Title, UseOriginalBootScreen, UseBuiltInProfiles);
        using var stop = this.stop = new CancellationTokenSource();
        (IsConverting, Progress, Status) = (true, 0, "Starting…");
        try
        {
            await Task.Run(() => PSXDisc.Convert(conversion, (value, status) => Dispatcher.UIThread.Post(() =>
            {
                if (stop.IsCancellationRequested || !IsConverting) return;
                Progress = value;
                Status = status ?? Status;
            }), stop.Token), CancellationToken.None);
            Finished?.Invoke(output);
        }
        catch (OperationCanceledException) { Finished?.Invoke(null); }
        catch (StudioException error) { Error = $"Conversion failed: {error.Message}"; }
        finally { (IsConverting, this.stop) = (false, null); }
    }

    // While converting, the window stays until the unfinished file is gone
    // or the finished one is in place.
    [RelayCommand]
    private void Cancel()
    {
        if (stop is null)
        {
            Finished?.Invoke(null);
            return;
        }
        Status = "Cancelling…";
        stop.Cancel();
    }
}

internal enum FileState { Missing, Optional, Found, Gone }

// One disc's files.
internal sealed partial class DiscViewModel(ConverterViewModel converter) : ObservableObject
{
    private List<string> images = [];
    private string? sheet, subchannel, profile;
    private DiscReport? report;

    [ObservableProperty]
    public partial int Number { get; set; }

    [ObservableProperty]
    [NotifyCanExecuteChangedFor(nameof(RemoveCommand))]
    public partial bool IsOnly { get; set; }

    // Left blank, the engine reads it off the disc.
    [ObservableProperty]
    [NotifyCanExecuteChangedFor(nameof(ClearCommand))]
    public partial string ID { get; set; } = "";

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(AudioNote))]
    public partial bool IncludesATRAC3 { get; set; } = true;

    public ConversionDisc Files => new(images, sheet, subchannel, profile, ID, !IncludesATRAC3);
    public bool IsComplete => images.Count > 0 && Issue is null;

    // What the row says

    public FileState ImageState => images.Count == 0 ? FileState.Missing : images.All(File.Exists) ? FileState.Found : FileState.Gone;
    public IReadOnlyList<string> ImageNames => images.Count == 0 ? ["missing"] : [.. images.Take(2).Select(image => Path.GetFileName(image))];
    public string? ImageTip => images.Count == 0 ? null : string.Join("\n", images.Select(Path.GetFileName));
    public string? ImageNote => report is { Tracks: > 1 } ? $"{images.Count} of {report.Files} files selected · {report.Tracks} tracks in CUE"
        : images.Count > 1 ? $"{images.Count} files in filename order" : null;
    public string SheetLabel => sheet is null ? "TOC" : IsKind(sheet, ".ccd") ? "CCD" : "CUE";
    public FileState SheetState => sheet is null ? FileState.Optional : FileState.Found;
    public string SheetName => NameOf(sheet);
    public FileState SubchannelState => subchannel is null ? FileState.Optional : FileState.Found;
    public string SubchannelName => NameOf(subchannel);
    public bool HasSubchannel => subchannel is not null;
    public string ProfileName => NameOf(profile);
    public bool HasProfile => profile is not null;
    public string? Issue => images.Count == 0 && sheet is null ? null : report?.Issue;
    public bool CanChooseAudio => Issue is null && report is { HasAudio: true, CanEncodeAudio: true };
    public string? AudioNote => Issue is not null || report is not { HasAudio: true } ? null
        : report.CanEncodeAudio && IncludesATRAC3 ? "CD audio playback depends on the game and PSP firmware."
        : "Only raw CD audio will be included. Some games may play without music.";
    public string? Warning => images.Count > 1 && sheet is null
        ? "Without a CUE, these files become one track in filename order. Add a CUE to preserve track positions and CD audio." : null;
    public string? Prompt => images.Count == 0 && sheet is null && subchannel is null
        ? "Drop the disc data (.bin/.img/.iso/.ecm) and optionally .cue/.ccd/.sub." : null;

    private static string NameOf(string? path) => path is null ? "not provided (optional)" : Path.GetFileName(path);
    private static bool IsKind(string path, params string[] extensions) => extensions.Contains(Path.GetExtension(path), StringComparer.OrdinalIgnoreCase);

    // Takes files that were dropped or chosen, each for what it is.
    public void Add(IReadOnlyList<string> files)
    {
        if (converter.IsConverting || files.Count == 0) return;
        converter.Error = null;
        string? first = null;
        foreach (var file in files)
        {
            if (IsKind(file, ".cue", ".ccd")) (sheet, IncludesATRAC3) = (file, true);
            else if (IsKind(file, ".sub")) subchannel = file;
            else if (IsKind(file, ".pspconfig"))
            {
                profile = file;
                continue;
            }
            // A CSO is always a PSP game, and an ISO can be one.
            else if (IsKind(file, ".cso") || (IsKind(file, ".iso") && PSXDisc.IsPSPGame(file)))
            {
                converter.Error = $"{Path.GetFileName(file)} is a PSP game, not a PSX disc. Open it from the main window to edit its artwork.";
                continue;
            }
            else if (IsKind(file, ".bin", ".img", ".iso", ".ecm"))
            {
                if (!images.Contains(file)) images.Add(file);
            }
            else
            {
                converter.Error = "Choose a .bin, .img, .iso, .ecm, .cue, .ccd, .sub, or .pspconfig file.";
                continue;
            }
            first ??= file;
        }
        if (first is not null) converter.SuggestTitle(first);
        Update();
    }

    private void Update()
    {
        try
        {
            report = images.Count == 0 && sheet is null ? null : PSXDisc.Report(new DiscFiles(images, sheet));
            if (report is { Order.Length: > 0 }) images = [.. report.Order.Select(index => images[index])];
        }
        catch (StudioException error) { converter.Error = error.Message; }
        // Everything the row says depends on the files.
        OnPropertyChanged("");
        ClearCommand.NotifyCanExecuteChanged();
        converter.DiscChanged();
    }

    [RelayCommand]
    private Task ChooseAsync() => converter.ChooseAsync(this);

    [RelayCommand]
    private void Drop(IReadOnlyList<string> files) => Add(files);

    private bool HasAnything => images.Count > 0 || sheet is not null || subchannel is not null || profile is not null || ID.Length > 0;

    [RelayCommand(CanExecute = nameof(HasAnything))]
    private void Clear()
    {
        images = [];
        (sheet, subchannel, profile, ID, IncludesATRAC3, converter.Error) = (null, null, null, "", true, null);
        Update();
    }

    [RelayCommand]
    private void RemoveSubchannel()
    {
        subchannel = converter.Error = null;
        Update();
    }

    [RelayCommand]
    private void RemoveProfile()
    {
        profile = converter.Error = null;
        Update();
    }

    private bool HasCompany => !IsOnly;

    [RelayCommand(CanExecute = nameof(HasCompany))]
    private void Remove() => converter.Remove(this);
}
