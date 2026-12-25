using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace EBOOTStudio.ViewModels;

// Something shown in front of the window until it's been dealt with.
internal abstract class Card : ObservableObject;

internal sealed partial class ProgressCard(string title) : Card
{
    private readonly CancellationTokenSource stop = new();
    private double reported = -1;

    [ObservableProperty]
    public partial string Title { get; private set; } = title;

    // Null until the first word of how far it is.
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(Percent), nameof(IsVague))]
    public partial double? Progress { get; private set; }

    public string Percent => Progress is { } value ? $"{Math.Round(value * 100)}%" : "";
    public bool IsVague => Progress is null;
    public CancellationToken Cancellation => stop.Token;

    // Comes from whichever thread does the work, and more often than shows.
    public void Report(double value)
    {
        if (value < 1 && value - Volatile.Read(ref reported) < 0.004) return;
        Volatile.Write(ref reported, value);
        Dispatcher.UIThread.Post(() => Progress = value);
    }

    // The card stays until the work has really stopped.
    [RelayCommand(CanExecute = nameof(CanCancel))]
    private void Cancel()
    {
        Title = "Cancelling…";
        stop.Cancel();
        CancelCommand.NotifyCanExecuteChanged();
    }

    private bool CanCancel => !stop.IsCancellationRequested;
}

// Asks for one of two answers.
internal abstract partial class ChoiceCard(string primary, string? secondary) : Card
{
    private readonly TaskCompletionSource<bool> answer = new(TaskCreationOptions.RunContinuationsAsynchronously);

    // The one that stands out, and that Enter stands for.
    public string Primary { get; } = primary;
    public string? Secondary { get; } = secondary;
    public Task<bool> IsPrimary => answer.Task;

    [RelayCommand]
    private void ChoosePrimary() => answer.TrySetResult(true);

    [RelayCommand]
    private void ChooseSecondary() => answer.TrySetResult(false);

    // Escape never loses anything.
    [RelayCommand]
    private void Escape() => answer.TrySetResult(EscapeIsPrimary);

    protected virtual bool EscapeIsPrimary => Secondary is null;
}

internal sealed class MessageCard(string title, string message, string primary = "OK", string? secondary = null, bool isRisky = false)
    : ChoiceCard(primary, secondary)
{
    public string Title { get; } = title;
    public string Message { get; } = message;
    // Whether the other answer throws something away.
    public bool IsRisky { get; } = isRisky;
    protected override bool EscapeIsPrimary => IsRisky || base.EscapeIsPrimary;
}

internal sealed class SavedCard(string path) : ChoiceCard("Done", "Continue Editing")
{
    public string Name { get; } = Path.GetFileName(path);
    public string Folder { get; } = Path.GetDirectoryName(path) ?? "";
}
