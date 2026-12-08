$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class WithPinFullscreen {
    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    private struct MonitorInfo {
        public int Size;
        public Rect Monitor, WorkArea;
        public uint Flags;
    }

    [DllImport("user32.dll")] private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr window, StringBuilder name, int length);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromWindow(IntPtr window, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong(IntPtr window, int index);
    [DllImport("shell32.dll")] private static extern int SHQueryUserNotificationState(out int state);

    public static bool Check(long edgeHandle, uint ownProcessId) {
        const uint nearestMonitor = 2;
        const int styleIndex = -16;
        const int captionStyle = 0x00C00000;
        IntPtr previousDpi = SetThreadDpiAwarenessContext(new IntPtr(-3)); // Per-monitor DPI aware
        try {
            IntPtr foreground = GetForegroundWindow();
            if (foreground == IntPtr.Zero || !IsWindowVisible(foreground) || IsIconic(foreground)) return false;
            uint pid;
            if (GetWindowThreadProcessId(foreground, out pid) == 0 || pid == ownProcessId) return false;

            var name = new StringBuilder(256);
            if (GetClassName(foreground, name, name.Capacity) == 0) return false;
            switch (name.ToString()) {
                case "Progman": case "WorkerW": case "Shell_TrayWnd": case "Shell_SecondaryTrayWnd": return false;
            }

            // Resolve the real HWND's monitor and compare physical coordinates entirely in Win32.
            IntPtr monitor = MonitorFromWindow(new IntPtr(edgeHandle), nearestMonitor);
            if (monitor == IntPtr.Zero || MonitorFromWindow(foreground, 0) != monitor) return false;
            var info = new MonitorInfo { Size = Marshal.SizeOf(typeof(MonitorInfo)) };
            Rect window;
            if (!GetMonitorInfo(monitor, ref info) || !GetWindowRect(foreground, out window)) return false;
            if (Covers(window, info.Monitor)) return true;

            // The shell state is global. A regular maximized window on a different monitor
            // from the fullscreen app can still be foreground, so require a borderless candidate.
            int state;
            return (GetWindowLong(foreground, styleIndex) & captionStyle) == 0 &&
                Covers(window, info.WorkArea) && SHQueryUserNotificationState(out state) == 0 &&
                (state == 2 || state == 3 || state == 4); // BUSY, RUNNING_D3D_FULL_SCREEN, PRESENTATION_MODE
        } finally {
            if (previousDpi != IntPtr.Zero) SetThreadDpiAwarenessContext(previousDpi);
        }
    }

    private static bool Covers(Rect window, Rect target) {
        return window.Left <= target.Left && window.Top <= target.Top &&
            window.Right >= target.Right && window.Bottom >= target.Bottom;
    }
}
'@

while ($null -ne ($line = [Console]::ReadLine())) {
    $request = $line.Split(' ')
    try {
        $fullscreen = [WithPinFullscreen]::Check([long]$request[0], [uint32]$request[1])
        [Console]::WriteLine([int]$fullscreen)
    } catch {
        [Console]::Error.WriteLine($_.Exception.Message)
        [Console]::WriteLine('0')
    }
}
