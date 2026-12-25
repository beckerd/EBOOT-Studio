using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Chrome;
using Avalonia.Input;

namespace EBOOTStudio.Views;

// A window in front of the main one, as tall as what's in it.
internal abstract class PanelWindow : Window
{
    protected override Type StyleKeyOverride => typeof(Window);

    protected PanelWindow()
    {
        SizeToContent = SizeToContent.WidthAndHeight;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        CanResize = CanMinimize = ShowInTaskbar = false;
        ExtendClientAreaToDecorationsHint = true;
        WindowDrawnDecorations.SetTitleBarDecorations(this, TitleBarDecorations.CloseButton);
    }

    protected override void OnOpened(EventArgs e)
    {
        base.OnOpened(e);
        StayOnScreen();
    }

    protected override void OnSizeChanged(SizeChangedEventArgs e)
    {
        base.OnSizeChanged(e);
        if (IsVisible) StayOnScreen();
    }

    // Content that doesn't fit scrolls, and a window that has grown past the
    // bottom of the screen moves up.
    private void StayOnScreen()
    {
        if (Screens.ScreenFromWindow(this) is not { } screen) return;
        var area = screen.WorkingArea;
        MaxHeight = area.Height / screen.Scaling;
        var bottom = Position.Y + (int)Math.Ceiling(Bounds.Height * screen.Scaling);
        if (bottom > area.Bottom) Position = new PixelPoint(Position.X, Math.Max(area.Y, Position.Y - (bottom - area.Bottom)));
    }
}
