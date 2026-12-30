using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Threading;
using EBOOTStudio.ViewModels;

namespace EBOOTStudio.Views;

// Shows a card over the dimmed window, and keeps clicks and keys away from
// what's underneath.
internal sealed partial class CardHost : UserControl
{
    public static readonly StyledProperty<Card?> CardProperty = AvaloniaProperty.Register<CardHost, Card?>(nameof(Card));

    // Where the keyboard was before the card came up.
    private IInputElement? last;

    public CardHost() => InitializeComponent();

    public Card? Card { get => GetValue(CardProperty); set => SetValue(CardProperty, value); }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
    {
        base.OnPropertyChanged(change);
        if (change.Property != CardProperty) return;
        if (change.OldValue is null) last = TopLevel.GetTopLevel(this)?.FocusManager?.GetFocusedElement();
        IsVisible = Card is not null;
        if (Card is not null)
        {
            Dispatcher.UIThread.Post(() => { if (Card is not null) Frame.Focus(); }, DispatcherPriority.Loaded);
            return;
        }
        last?.Focus();
        last = null;
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.Handled || e.Key != Key.Escape || Card is not ChoiceCard choice) return;
        choice.EscapeCommand.Execute(null);
        e.Handled = true;
    }
}
