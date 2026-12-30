using System.Windows.Input;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Platform.Storage;
using Avalonia.Threading;

namespace EBOOTStudio.Views;

// Lets a control take files that are dropped on it. While some are over it, it
// has the class "Dropping".
internal sealed class FileDrop
{
    // Gets the paths, as an IReadOnlyList<string>.
    public static readonly AttachedProperty<ICommand?> CommandProperty =
        AvaloniaProperty.RegisterAttached<FileDrop, Control, ICommand?>("Command");

    public static ICommand? GetCommand(Control control) => control.GetValue(CommandProperty);
    public static void SetCommand(Control control, ICommand? value) => control.SetValue(CommandProperty, value);

    static FileDrop() => CommandProperty.Changed.AddClassHandler<Control>((control, change) =>
    {
        if (change.OldValue is not null || change.NewValue is null) return;
        DragDrop.SetAllowDrop(control, true);
        control.AddHandler(DragDrop.DragOverEvent, Over);
        control.AddHandler(DragDrop.DragLeaveEvent, Leave);
        control.AddHandler(DragDrop.DropEvent, Drop);
    });

    private static void Over(object? sender, DragEventArgs e)
    {
        var control = (Control)sender!;
        var isWelcome = e.DataTransfer.Contains(DataFormat.File) && GetCommand(control)?.CanExecute(null) == true;
        control.Classes.Set("Dropping", isWelcome);
        e.DragEffects = isWelcome ? DragDropEffects.Copy : DragDropEffects.None;
        e.Handled = true;
    }

    private static void Leave(object? sender, RoutedEventArgs e) => ((Control)sender!).Classes.Set("Dropping", false);

    private static void Drop(object? sender, DragEventArgs e)
    {
        var control = (Control)sender!;
        control.Classes.Set("Dropping", false);
        e.Handled = true;
        IReadOnlyList<string> files = [.. (e.DataTransfer.TryGetFiles() ?? []).Select(file => file.TryGetLocalPath()).OfType<string>()];
        if (files.Count == 0) return;
        // Explorer waits for the drop to finish, so let it go before starting.
        Dispatcher.UIThread.Post(() =>
        {
            (TopLevel.GetTopLevel(control) as Window)?.Activate();
            if (GetCommand(control) is { } command && command.CanExecute(files)) command.Execute(files);
        });
    }
}
