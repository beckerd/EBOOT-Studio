using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using EBOOTStudio.Engine;
using EBOOTStudio.ViewModels;

namespace EBOOTStudio.Views;

internal sealed partial class TrimWindow : PanelWindow
{
    private readonly TrimViewModel? trim;

    public TrimWindow() => InitializeComponent();

    public TrimWindow(TrimViewModel trim) : this()
    {
        DataContext = this.trim = trim;
        trim.Finished += choice => Close(choice);
        Crop.Reframed += trim.Reframe;
        Timeline.Edited += trim.Edit;
        StartButton.Click += (_, _) => Timeline.Select(ClipEdge.Start);
        EndButton.Click += (_, _) => Timeline.Select(ClipEdge.End);
    }

    // Space plays, unless it belongs to a button that has the keyboard.
    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.Handled || e.Key != Key.Space || e.KeyModifiers != KeyModifiers.None) return;
        trim?.PlayCommand.Execute(null);
        e.Handled = true;
    }
}

// A slider that says while it's held. The window's styles set that.
internal sealed class ZoomSlider : Slider
{
    public static readonly StyledProperty<bool> IsPressedProperty = AvaloniaProperty.Register<ZoomSlider, bool>(nameof(IsPressed));

    protected override Type StyleKeyOverride => typeof(Slider);
    public bool IsPressed { get => GetValue(IsPressedProperty); set => SetValue(IsPressedProperty, value); }
}
