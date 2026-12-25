using Avalonia;
using Avalonia.Controls;
using EBOOTStudio.ViewModels;

namespace EBOOTStudio.Views;

// Says whether a disc's file is there, still needed, or could be added.
internal sealed class FileMark : Decorator
{
    public static readonly StyledProperty<FileState> StateProperty = AvaloniaProperty.Register<FileMark, FileState>(nameof(State));

    private readonly Symbol symbol = new();

    public FileMark()
    {
        Child = symbol;
        Show();
    }

    public FileState State { get => GetValue(StateProperty); set => SetValue(StateProperty, value); }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
    {
        base.OnPropertyChanged(change);
        if (change.Property == StateProperty) Show();
    }

    private void Show()
    {
        var (kind, brush) = State switch
        {
            FileState.Found => ("Check", "AccentBrush"),
            FileState.Gone => ("Warning", "ErrorBrush"),
            FileState.Missing => ("Dashed", "CautionBrush"),
            _ => ("Dashed", "TertiaryBrush"),
        };
        symbol.Kind = kind;
        symbol[!Symbol.ForegroundProperty] = this.GetResourceObservable(brush).ToBinding();
    }
}
