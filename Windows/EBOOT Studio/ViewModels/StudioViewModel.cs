using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using EBOOTStudio.Engine;
using EBOOTStudio.Media;

namespace EBOOTStudio.ViewModels;

internal enum Activity { Opening, Converting, Saving }

// Everything the main window shows: the welcome screen or an open game, and
// the card in front of it while there's something to wait for or to answer.
internal sealed partial class StudioViewModel(IDialogs dialogs) : ObservableObject
{
    private readonly List<Card> cards = [];
    private bool hasWindowOpen;
    private Activity? activity;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsWelcoming))]
    public partial EditorViewModel? Editor { get; private set; }

    [ObservableProperty]
    public partial Card? Card { get; private set; }

    public bool IsWelcoming => Editor is null;
    // Whether the window itself is what's being used.
    public bool IsFree => Card is null && !hasWindowOpen;

    // Closing now could leave a half-written game behind.
    public bool IsSaving => activity == Activity.Saving;
    public bool HasPendingChanges => Editor is { IsEdited: true } || activity == Activity.Converting;

    partial void OnCardChanged(Card? value)
    {
        if (value is not null) Editor?.PausePreviews();
    }

    // Cards

    private async Task<T> ShowAsync<T>(Card card, Task<T> answer)
    {
        cards.Add(card);
        Card = card;
        try { return await answer; }
        finally
        {
            cards.Remove(card);
            Card = cards.LastOrDefault();
        }
    }

    // Returns whether the primary answer was chosen.
    public Task<bool> AskAsync(ChoiceCard card) => ShowAsync(card, card.IsPrimary);

    public Task TellAsync(string message) => AskAsync(new MessageCard("Error", message));

    public async Task<bool> MayDiscardAsync() => !await AskAsync(new MessageCard("Discard unsaved changes?",
        "Unsaved edits will be lost. Choose Keep Editing to return and save them.", "Keep Editing", "Discard Changes", isRisky: true));

    // Does something that takes a while, behind a card that says how far it
    // is. Returns whether it went through. If it failed, that's been said.
    public async Task<bool> RunAsync(Activity kind, string failure, Func<Action<double>, CancellationToken, Task> work)
    {
        var card = new ProgressCard($"{kind}…");
        string problem;
        activity = kind;
        try
        {
            return await ShowAsync(card, DoAsync());
        }
        catch (OperationCanceledException) { return false; }
        catch (Exception error) { problem = Describe(error); }
        finally { activity = null; }
        await TellAsync(failure + problem);
        return false;

        async Task<bool> DoAsync()
        {
            await work(card.Report, card.Cancellation);
            return true;
        }
    }

    public static string Describe(Exception error) =>
        error is FFmpegException ? "FFmpeg, which reads and writes video for this app, stopped unexpectedly." : error.Message;

    // Opening

    [RelayCommand]
    private async Task ChooseGameAsync()
    {
        if (IsFree && IsWelcoming) await OpenAsync(await dialogs.OpenFilesAsync(FileKind.Games));
    }

    [RelayCommand]
    private Task ConvertAsync() => ConvertAsync([]);

    [RelayCommand]
    private Task OpenFilesAsync(IReadOnlyList<string> files) => OpenAsync(files);

    // Opens whatever was dropped or chosen. A PBP or a PSP ISO or CSO goes to
    // the editor; anything else is taken for a PS1 disc rip and goes to the
    // converter.
    public async Task OpenAsync(IReadOnlyList<string> files)
    {
        if (!IsFree || Editor is not null || files.Count == 0) return;
        if (files.FirstOrDefault(file => Has(file, ".pbp")) is { } pbp)
        {
            await LoadAsync(pbp);
            return;
        }
        foreach (var disc in files.Where(file => Has(file, ".iso", ".cso")))
        {
            if (await LoadAsync(disc)) return;
        }
        if (files.FirstOrDefault(file => Has(file, ".zso", ".jso", ".dax")) is { } compressed)
        {
            await TellAsync($"{Path.GetFileName(compressed)} is compressed in a way this app can’t read. Convert it to an ISO or a CSO to edit it.");
            return;
        }
        await ConvertAsync(files);
    }

    private static bool Has(string file, params string[] extensions) =>
        extensions.Contains(Path.GetExtension(file), StringComparer.OrdinalIgnoreCase);

    // Returns false for an ISO of something else: a PS1 rip can be one too.
    private async Task<bool> LoadAsync(string path)
    {
        Game? game = null;
        var isGame = true;
        var opened = await RunAsync(Activity.Opening, $"Could not open {Path.GetFileName(path)}: ", (progress, cancel) => Task.Run(() =>
        {
            try { game = Game.Open(path, progress, cancel); }
            catch (NotAGameException) { isGame = false; }
        }, CancellationToken.None));
        if (opened && game is not null) Editor = new EditorViewModel(this, dialogs, game, path);
        if (isGame) return true;
        if (Has(path, ".iso")) return false;
        await TellAsync($"{Path.GetFileName(path)} isn’t a PSP game.");
        return true;
    }

    private async Task ConvertAsync(IReadOnlyList<string> files)
    {
        if (!IsFree) return;
        if (await InWindowAsync(() => dialogs.ConvertAsync(files)) is { } made) await LoadAsync(made);
    }

    // Keeps the main window still while another one is in front of it.
    public async Task<T> InWindowAsync<T>(Func<Task<T>> window)
    {
        hasWindowOpen = true;
        Editor?.PausePreviews();
        try { return await window(); }
        finally { hasWindowOpen = false; }
    }

    // Back to the welcome screen.
    public void Close()
    {
        foreach (var card in cards.OfType<ProgressCard>()) card.CancelCommand.Execute(null);
        Editor?.Dispose();
        Editor = null;
    }
}
