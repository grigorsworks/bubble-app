# Bubble's eyes and hands on Windows (Windows PowerShell 5.1).
# Reads one JSON request per line on stdin and writes one JSON answer per line on stdout.
# Every request is a fixed command name plus data. Nothing received is ever run as code.
# Windows PowerShell reads a file without a BOM in the old Windows code page, so this file stays plain ASCII.
# Its C# is compiled by the .NET Framework compiler, which knows C# 5 and nothing newer.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$utf8 = New-Object System.Text.UTF8Encoding($false)
$stdin = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), $utf8)
$stdout = New-Object System.IO.StreamWriter([Console]::OpenStandardOutput(), $utf8)
$stdout.AutoFlush = $true

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase, System.Drawing

$uiaRefs = @(
    [System.Windows.Automation.AutomationElement].Assembly.Location,
    [System.Windows.Automation.ControlType].Assembly.Location,
    [System.Windows.Rect].Assembly.Location
)

Add-Type -IgnoreWarnings -ReferencedAssemblies $uiaRefs -TypeDefinition @'
using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Automation;

// An error with a short code the app can act on.
public class HandsProblem : Exception {
    public HandsProblem(string code, string message) : base(message) { Data["code"] = code; }
}

public static class Hands {
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public int mouseData; public uint dwFlags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Explicit)] struct UNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public UNION u; }
    delegate bool EnumProc(IntPtr h, IntPtr l);

    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO info);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("shcore.dll")] static extern int SetProcessDpiAwareness(int kind);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc p, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint kind);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint kind);
    [DllImport("user32.dll")] public static extern bool IsHungAppWindow(IntPtr h);
    [DllImport("user32.dll")] static extern uint MapVirtualKeyW(uint code, uint kind);
    [DllImport("user32.dll")] static extern bool AllowSetForegroundWindow(uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern uint RegisterClipboardFormatW(string name);
    [DllImport("user32.dll")] static extern bool IsClipboardFormatAvailable(uint format);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll")] static extern uint GetCurrentProcessId();
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool GetTokenInformation(IntPtr token, int kind, out int value, int size, out int needed);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(IntPtr h, StringBuilder s, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, StringBuilder s, int max);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int v, int size);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int i);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern short VkKeyScanExW(char c, IntPtr layout);
    [DllImport("user32.dll")] static extern IntPtr GetKeyboardLayout(uint thread);

    static uint ownTick;
    static POINT ownPos;

    // Real pixels on every screen, also when the screens have different scaling. Must run before anything asks for a place.
    public static void RealPixels() {
        var perMonitorV2 = new IntPtr(-4);
        try { if (SetProcessDpiAwarenessContext(perMonitorV2)) return; } catch (EntryPointNotFoundException) { }
        try { if (SetThreadDpiAwarenessContext(perMonitorV2) != IntPtr.Zero) return; } catch (EntryPointNotFoundException) { }
        try { if (SetProcessDpiAwareness(2) == 0) return; } catch (DllNotFoundException) { } catch (EntryPointNotFoundException) { }
        SetProcessDPIAware();
    }

    // Does a program run as administrator? Windows does not even let others look at such a program closely.
    static bool Elevated(uint pid) {
        IntPtr process = OpenProcess(0x1000, false, pid);
        if (process == IntPtr.Zero) return Marshal.GetLastWin32Error() == 5;
        IntPtr token = IntPtr.Zero;
        try {
            if (!OpenProcessToken(process, 8, out token)) return Marshal.GetLastWin32Error() == 5;
            int value, needed;
            return GetTokenInformation(token, 20, out value, 4, out needed) && value != 0;
        } finally {
            if (token != IntPtr.Zero) CloseHandle(token);
            CloseHandle(process);
        }
    }
    static readonly bool selfElevated = Elevated(GetCurrentProcessId());

    // Says plainly why a window cannot be used, instead of failing quietly.
    public static void Reachable(IntPtr h) {
        if (IsHungAppWindow(h)) throw new HandsProblem("busy", "That app is not answering right now. Wait a moment and try again.");
        if (!selfElevated && Elevated(AppPid(h)))
            throw new HandsProblem("elevated", "That app runs as administrator, and Windows does not let Bubble read or use such apps. The user has to do this part.");
    }

    // Store apps such as Settings live inside a frame window that belongs to another program.
    public static uint AppPid(IntPtr h) {
        uint own = Pid(h), found = own;
        if (Class(h) == "ApplicationFrameWindow")
            EnumChildWindows(h, (c, l) => { uint p = Pid(c); if (p == own || p == 0) return true; found = p; return false; }, IntPtr.Zero);
        return found;
    }

    // Is this window part of the one Bubble works in: inside it, or a menu or list it opened?
    static bool Belongs(IntPtr there, IntPtr window) {
        if (there == IntPtr.Zero) return false;
        IntPtr root = GetAncestor(there, 2);
        if (root == window || GetAncestor(there, 3) == window) return true;
        uint p = Pid(root);
        // The taskbar and the desktop are of the same program as the file windows, but are not part of them.
        return (p == Pid(window) || p == AppPid(window)) && GetWindowLong(root, -16) < 0 && !Class(root).StartsWith("Shell_");
    }

    public static bool PrivateClipboard() {
        return IsClipboardFormatAvailable(RegisterClipboardFormatW("ExcludeClipboardContentFromMonitorProcessing"))
            || IsClipboardFormatAvailable(RegisterClipboardFormatW("Clipboard Viewer Ignore"));
    }

    public static uint Pid(IntPtr h) { uint p; GetWindowThreadProcessId(h, out p); return p; }
    public static string Title(IntPtr h) { var s = new StringBuilder(512); GetWindowTextW(h, s, 512); return s.ToString(); }
    public static string Class(IntPtr h) { var s = new StringBuilder(256); GetClassNameW(h, s, 256); return s.ToString(); }

    static bool Usable(IntPtr h, uint self) {
        if (h == IntPtr.Zero || !IsWindowVisible(h) || IsIconic(h) || Pid(h) == self) return false;
        int cloaked = 0;
        DwmGetWindowAttribute(h, 14, out cloaked, 4);
        return cloaked == 0;
    }

    // The window the user works in. When that is Bubble itself, the one right behind it.
    public static IntPtr Front(uint self) {
        IntPtr fg = GetForegroundWindow();
        if (Usable(fg, self)) return fg;
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, l) => {
            if (!Usable(h, self) || (GetWindowLong(h, -20) & 0x80) != 0 || Title(h).Length == 0 || Class(h) == "Progman") return true;
            found = h;
            return false;
        }, IntPtr.Zero);
        return found;
    }

    // Open menus and lists of the same app are windows of their own.
    static List<IntPtr> Popups(IntPtr window) {
        var list = new List<IntPtr>();
        uint a = Pid(window), b = AppPid(window);
        EnumWindows((h, l) => {
            if (h == window || !IsWindowVisible(h)) return true;
            uint p = Pid(h);
            if (p != a && p != b) return true;
            string c = Class(h);
            if (c == "#32768" || c == "ComboLBox" || c.Contains("Popup") || (GetWindow(h, 4) == window && Usable(h, 0))) list.Add(h);
            return list.Count < 6;
        }, IntPtr.Zero);
        return list;
    }

    public static bool Activate(IntPtr h) {
        IntPtr front = GetForegroundWindow();
        if (front == h) return true;
        uint p;
        uint other = GetWindowThreadProcessId(front, out p);
        uint me = GetCurrentThreadId();
        // Sharing input with a stuck app would make Bubble stuck too.
        bool joined = other != 0 && other != me && !IsHungAppWindow(front) && AttachThreadInput(me, other, true);
        try {
            BringWindowToTop(h);
            SetForegroundWindow(h);
        } finally { if (joined) AttachThreadInput(me, other, false); }
        for (int i = 0; i < 20 && GetForegroundWindow() != h; i++) Thread.Sleep(10);
        if (GetForegroundWindow() == h) return true;
        // Windows only lets the program with the latest input choose the front window. An empty mouse move, which goes nowhere, makes that Bubble.
        Send(new INPUT[] { Mouse(0, 0) });
        SetForegroundWindow(h);
        for (int i = 0; i < 20 && GetForegroundWindow() != h; i++) Thread.Sleep(10);
        return GetForegroundWindow() == h;
    }

    // After an app was opened: gives it a moment to come to the front.
    public static void LetOpen() { AllowSetForegroundWindow(0xFFFFFFFF); }
    public static void AwaitFront(IntPtr before) {
        for (int i = 0; i < 25 && (GetForegroundWindow() == before || GetForegroundWindow() == IntPtr.Zero); i++) Thread.Sleep(100);
    }

    static uint LastInput() {
        var i = new LASTINPUTINFO();
        i.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
        GetLastInputInfo(ref i);
        return i.dwTime;
    }

    static void Own() { ownTick = LastInput(); GetCursorPos(out ownPos); }

    // Starts watching for the user. False when they are using the mouse or keyboard right now.
    public static bool Mark() {
        for (int i = 0; i < 50; i++) {
            if (unchecked((uint)Environment.TickCount - LastInput()) >= 120) { Own(); return true; }
            Thread.Sleep(10);
        }
        Own();
        return false;
    }

    public static bool Touched() {
        uint t = LastInput();
        if (t == ownTick) return false;
        POINT p;
        GetCursorPos(out p);
        int dx = p.X - ownPos.X, dy = p.Y - ownPos.Y, far = dx * dx + dy * dy;
        if (far > 0 && far < 36) { ownTick = t; return false; }  // a bumped desk is not a wish to stop
        return true;
    }

    static void Send(INPUT[] inputs) {
        uint sent = SendInput((uint)inputs.Length, inputs, Marshal.SizeOf(typeof(INPUT)));
        Thread.Sleep(10);
        Own();
        if (sent != inputs.Length) throw new HandsProblem("blocked", "Windows did not let Bubble use the mouse or keyboard there.");
    }

    static INPUT Key(ushort vk, ushort scan, uint flags) {
        var i = new INPUT();
        i.type = 1;
        i.u.ki.wVk = vk; i.u.ki.wScan = scan; i.u.ki.dwFlags = flags;
        return i;
    }

    static INPUT Mouse(uint flags, int data) {
        var i = new INPUT();
        i.type = 0;
        i.u.mi.dwFlags = flags; i.u.mi.mouseData = data;
        return i;
    }

    static void MoveTo(IntPtr window, int x, int y) {
        var p = new POINT(); p.X = x; p.Y = y;
        if (!Belongs(WindowFromPoint(p), window)) throw new HandsProblem("covered", "Something else lies over that place, so Bubble did nothing there.");
        // Between screens with different scaling the first move can land a little off.
        for (int i = 0; i < 3; i++) {
            SetCursorPos(x, y);
            GetCursorPos(out p);
            if (Math.Abs(p.X - x) <= 1 && Math.Abs(p.Y - y) <= 1) { Own(); return; }
        }
        Own();
        throw new HandsProblem("blocked", "The mouse did not go to that place, so Bubble did not click.");
    }

    public static void Click(IntPtr window, int x, int y, bool right, bool twice) {
        CheckPlace(window, x, y);
        MoveTo(window, x, y);
        bool swapped = GetSystemMetrics(23) != 0;
        bool useRight = right != swapped;
        uint down = useRight ? 0x0008u : 0x0002u, up = useRight ? 0x0010u : 0x0004u;
        for (int i = 0; i < (twice ? 2 : 1); i++) {
            Send(new INPUT[] { Mouse(down, 0), Mouse(up, 0) });
            if (twice && i == 0) Thread.Sleep(40);
        }
    }

    // The wheel turns what is under the pointer, so it goes over the list or page the last reading spoke of.
    public static void Wheel(IntPtr window, bool sideways, int delta) {
        RECT r;
        GetWindowRect(window, out r);
        int x = (r.Left + r.Right) / 2, y = (r.Top + r.Bottom) / 2;
        if (mainPane != null) {
            int px = (int)(mainPane.x + mainPane.w / 2), py = (int)(mainPane.y + mainPane.h / 2);
            if (px > r.Left && px < r.Right && py > r.Top && py < r.Bottom) { x = px; y = py; }
        }
        MoveTo(window, x, y);
        Send(new INPUT[] { Mouse(sideways ? 0x1000u : 0x0800u, delta) });
    }

    // One letter; an emoji is two halves that must go together.
    public static void Text(string s) {
        var list = new List<INPUT>();
        foreach (char c in s) { list.Add(Key(0, c, 4)); list.Add(Key(0, c, 6)); }
        Send(list.ToArray());
    }

    static bool Extended(ushort vk) { return (vk >= 0x21 && vk <= 0x28) || vk == 0x2E; }

    // With its scan code, which some apps and remote desktops look at.
    static INPUT Press(ushort vk, bool up) {
        return Key(vk, (ushort)MapVirtualKeyW(vk, 0), (Extended(vk) ? 1u : 0u) | (up ? 2u : 0u));
    }

    public static void Combo(ushort[] mods, ushort vk) {
        var list = new List<INPUT>();
        foreach (var m in mods) list.Add(Press(m, false));
        list.Add(Press(vk, false));
        list.Add(Press(vk, true));
        for (int i = mods.Length - 1; i >= 0; i--) list.Add(Press(mods[i], true));
        Send(list.ToArray());
    }

    // The key of a character in the front window's keyboard layout: low byte the key, high byte Shift/Ctrl/Alt. -1: none.
    public static int Scan(char c, IntPtr window) {
        uint p;
        return VkKeyScanExW(c, GetKeyboardLayout(GetWindowThreadProcessId(window, out p)));
    }

    // Some presses answer only when the dialog they open is closed again, so they get a thread of their own.
    static string Run(Action action) {
        Exception error = null;
        var t = new Thread(() => { try { action(); } catch (Exception e) { error = e; } });
        t.IsBackground = true;
        t.Start();
        if (!t.Join(700)) return "pending";
        if (error != null) throw error;
        return "ok";
    }

    // False when the element has no action of its own.
    public static bool Press(int n) {
        var e = Same(n);
        var c = e.Current;
        if (c.IsPassword) throw new HandsProblem("secret", "That is a password field, which is only for you.");
        if (!c.IsEnabled) throw new HandsProblem("disabled", "That is disabled right now.");
        // A field gets the keyboard from a real click, so there is nothing to press.
        if (c.ControlType == ControlType.Edit || c.ControlType == ControlType.Document) return false;
        object p;
        if (e.TryGetCurrentPattern(InvokePattern.Pattern, out p)) { var x = (InvokePattern)p; Run(() => x.Invoke()); return true; }
        if (e.TryGetCurrentPattern(TogglePattern.Pattern, out p)) { var x = (TogglePattern)p; Run(() => x.Toggle()); return true; }
        if (e.TryGetCurrentPattern(SelectionItemPattern.Pattern, out p)) { var x = (SelectionItemPattern)p; Run(() => x.Select()); return true; }
        if (e.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out p)) {
            var x = (ExpandCollapsePattern)p;
            Run(() => { if (x.Current.ExpandCollapseState == ExpandCollapseState.Collapsed) x.Expand(); else x.Collapse(); });
            return true;
        }
        return false;
    }

    // ---------- reading ----------

    class Pane { public AutomationElement el; public double x, y, w, h; public bool upDown, sideways; public double down, across; }
    class Node { public AutomationElement el; public Hashtable rec; public bool off; public bool web; public Pane pane; public Node button; public List<Node> kids = new List<Node>(); }

    static readonly List<Node> known = new List<Node>(); // number n is known[n - 1]
    static Pane mainPane;
    static RECT knownRect;
    static CacheRequest cache;
    // What a click on something inside of it presses.
    static readonly List<string> pressed = new List<string> { "Button", "Hyperlink", "SplitButton", "CheckBox", "RadioButton", "MenuItem", "TabItem" };
    static readonly List<string> quiet = new List<string> { "Pane", "Group", "Custom", "Image", "Separator", "ScrollBar", "Thumb", "TitleBar", "ToolBar", "List", "Table", "Tree" };
    static readonly List<string> endless = new List<string> { "List", "DataGrid", "Table", "Tree" };

    public static int Count { get { return known.Count; } }

    static CacheRequest Cache() {
        if (cache != null) return cache;
        var c = new CacheRequest(); // the control view, and full elements, are its defaults
        c.Add(AutomationElement.NameProperty);
        c.Add(AutomationElement.ControlTypeProperty);
        c.Add(AutomationElement.ClassNameProperty);
        c.Add(AutomationElement.BoundingRectangleProperty);
        c.Add(AutomationElement.IsEnabledProperty);
        c.Add(AutomationElement.HasKeyboardFocusProperty);
        c.Add(AutomationElement.IsPasswordProperty);
        c.Add(AutomationElement.IsOffscreenProperty);
        c.Add(ScrollPattern.VerticallyScrollableProperty);
        c.Add(ScrollPattern.HorizontallyScrollableProperty);
        c.Add(ScrollPattern.VerticalScrollPercentProperty);
        c.Add(ScrollPattern.HorizontalScrollPercentProperty);
        return cache = c;
    }

    static string Role(ControlType t) { return t == null ? "Custom" : t.ProgrammaticName.Replace("ControlType.", ""); }
    static string Short(string s) { return s == null ? "" : s.Length > 300 ? s.Substring(0, 300) : s; }
    static bool Yes(AutomationElement e, AutomationProperty p) { object v = e.GetCachedPropertyValue(p); return v is bool && (bool)v; }
    static double Percent(AutomationElement e, AutomationProperty p) { object v = e.GetCachedPropertyValue(p); return v is double ? (double)v : -1; }

    static Pane PaneOf(AutomationElement e) {
        bool v = Yes(e, ScrollPattern.VerticallyScrollableProperty), h = Yes(e, ScrollPattern.HorizontallyScrollableProperty);
        if (!v && !h) return null;
        var r = e.Cached.BoundingRectangle;
        if (r.IsEmpty || r.Width < 30 || r.Height < 30 || r.Width > 100000 || r.Height > 100000) return null;
        var p = new Pane();
        p.el = e; p.x = r.X; p.y = r.Y; p.w = r.Width; p.h = r.Height; p.upDown = v; p.sideways = h;
        p.down = Percent(e, ScrollPattern.VerticalScrollPercentProperty);
        p.across = Percent(e, ScrollPattern.HorizontalScrollPercentProperty);
        return p;
    }

    // Whether a person can type in this text: true, false, or null when the text doesn't know.
    static bool? Writable(System.Windows.Automation.Text.TextPatternRange range) {
        try {
            object locked = range.GetAttributeValue(TextPattern.IsReadOnlyAttribute);
            if (locked is bool) return !(bool)locked;
            // Partly locked, such as a page with a form in it: no.
            if (locked == TextPattern.MixedAttributeValue) return false;
        } catch (Exception) { }
        return null;
    }

    // The number Windows gives it for as long as it is there. Empty when there is none.
    static string Own(AutomationElement e) {
        try {
            int[] id = e.GetRuntimeId();
            if (id == null) return "";
            var all = new string[id.Length];
            for (int i = 0; i < id.Length; i++) all[i] = id[i].ToString();
            return string.Join(".", all);
        } catch (Exception) { return ""; }
    }

    static Hashtable Record(AutomationElement e) {
        var c = e.Cached;
        string role = Role(c.ControlType);
        var r = c.BoundingRectangle;
        bool placed = !r.IsEmpty && r.Width < 100000 && r.Height < 100000 && Math.Abs(r.X) < 200000 && Math.Abs(r.Y) < 200000;
        var rec = new Hashtable();
        rec["role"] = role;
        rec["label"] = Short(c.Name);
        rec["value"] = "";
        rec["x"] = placed ? (int)Math.Round(r.X) : 0;
        rec["y"] = placed ? (int)Math.Round(r.Y) : 0;
        rec["w"] = placed ? (int)Math.Round(r.Width) : 0;
        rec["h"] = placed ? (int)Math.Round(r.Height) : 0;
        rec["enabled"] = c.IsEnabled;
        rec["focused"] = c.HasKeyboardFocus;
        rec["secret"] = c.IsPassword;
        // What is in a password field is never asked for.
        if (c.IsPassword || (role != "Edit" && role != "ComboBox" && role != "Document")) return rec;
        try {
            object p;
            bool editable = false, asked = false;
            string text = "";
            if (e.TryGetCurrentPattern(ValuePattern.Pattern, out p)) {
                var v = ((ValuePattern)p).Current;
                editable = !v.IsReadOnly;
                asked = true;
                rec["editable"] = editable;
                if (role != "Document" || editable) text = v.Value ?? "";
            }
            // Large text areas, such as Notepad's, often have no value, only a text.
            if (role != "ComboBox" && text.Length == 0 && (!asked || (editable && role == "Document"))
                && e.TryGetCurrentPattern(TextPattern.Pattern, out p)) {
                var range = ((TextPattern)p).DocumentRange;
                // Windows' own text boxes, "Edit", "RichEdit20W" and the like, are read in any case, as their small ones are.
                bool box = (c.ClassName ?? "").IndexOf("edit", StringComparison.OrdinalIgnoreCase) >= 0;
                bool? free = asked ? editable : Writable(range);
                if (free == null && box) free = true;
                if (free != null) rec["editable"] = free.Value;
                // Else only what a person can type in: a page or a document to read never pours in.
                if (free == true || box) text = range.GetText(300);
            }
            rec["value"] = Short(text);
        } catch (Exception) { }
        return rec;
    }

    static List<AutomationElement> Children(AutomationElement parent, Stopwatch clock, long limit) {
        var list = new List<AutomationElement>();
        if (!endless.Contains(Role(parent.Cached.ControlType))) {
            // One question for all of them is far faster than one each.
            foreach (AutomationElement e in parent.FindAll(TreeScope.Children, Automation.ControlViewCondition)) list.Add(e);
            return list;
        }
        // A list can have thousands of rows, so it is read row by row and left once the visible ones are past.
        var walker = TreeWalker.ControlViewWalker;
        bool shown = false;
        int hidden = 0;
        for (var e = walker.GetFirstChild(parent, cache); e != null; e = walker.GetNextSibling(e, cache)) {
            list.Add(e);
            if (e.Cached.IsOffscreen) hidden++; else { shown = true; hidden = 0; }
            if ((shown && hidden > 20) || list.Count >= 1500 || clock.ElapsedMilliseconds > limit) break;
        }
        return list;
    }

    static void Collect(List<Node> nodes, bool off, List<Node> into) {
        foreach (var n in nodes) {
            if (n.rec != null && n.off == off) into.Add(n);
            Collect(n.kids, off, into);
        }
    }

    // The window as a list of elements: those in view first, in reading order, then some that need scrolling.
    public static Hashtable Read(IntPtr window) {
        var clock = Stopwatch.StartNew();
        known.Clear();
        mainPane = null;
        GetWindowRect(window, out knownRect);
        var top = new List<Node>();
        var near = new Queue<Node>();
        var far = new Queue<Node>();
        var panes = new List<Pane>();
        int seen = 0, count = 0, hidden = 0;
        int page = 0; // things inside a web page; a browser may show only its own buttons
        bool cut = false, focused = false;
        using (Cache().Activate()) {
            var roots = new List<IntPtr>();
            roots.Add(window);
            roots.AddRange(Popups(window));
            foreach (IntPtr h in roots) {
                try {
                    var n = new Node();
                    n.el = AutomationElement.FromHandle(h);
                    n.pane = PaneOf(n.el);
                    if (n.pane != null) panes.Add(n.pane);
                    top.Add(n);
                    near.Enqueue(n);
                } catch (Exception) { if (h == window) throw new HandsProblem("gone", "That window closed. Read the screen again."); }
            }
            while (near.Count + far.Count > 0) {
                bool late = near.Count == 0;
                if (count >= 400 || seen > 4000 || clock.ElapsedMilliseconds > 1500) { cut = cut || !late; break; }
                if (late && hidden >= 60) break;
                var parent = late ? far.Dequeue() : near.Dequeue();
                List<AutomationElement> children;
                try { children = Children(parent.el, clock, 1500); } catch (Exception) { continue; }
                foreach (var e in children) {
                    seen++;
                    if (count >= 400 || clock.ElapsedMilliseconds > 1700) { cut = cut || !late; break; }
                    if (late && hidden >= 60) break;
                    try {
                        var c = e.Cached;
                        var r = c.BoundingRectangle;
                        var n = new Node();
                        n.el = e;
                        n.pane = parent.pane;
                        n.button = parent.rec != null && pressed.Contains(Role(parent.el.Cached.ControlType)) ? parent : parent.button;
                        n.off = parent.off || c.IsOffscreen;
                        // Some apps call a thing visible although it is scrolled away.
                        var pane = parent.pane;
                        if (!n.off && pane != null && !r.IsEmpty && r.Width > 0 && r.Height > 0
                            && (r.X >= pane.x + pane.w || r.Y >= pane.y + pane.h || r.X + r.Width <= pane.x || r.Y + r.Height <= pane.y)) n.off = true;
                        // Hidden things outside of a list or page are not there for the user at all.
                        if (n.off && pane == null) continue;
                        if (!n.off) {
                            var own = PaneOf(e);
                            if (own != null) { n.pane = own; panes.Add(own); }
                        }
                        string role = Role(c.ControlType);
                        if (parent.web) page++;
                        n.web = parent.web || role == "Document";
                        bool named = !string.IsNullOrEmpty(c.Name);
                        bool worth = n.off ? named && role != "Text" && !quiet.Contains(role)
                            : named || c.IsPassword || c.HasKeyboardFocus || !quiet.Contains(role);
                        if (worth) {
                            n.rec = Record(e);
                            if (!n.off && role != "Text" && clock.ElapsedMilliseconds < 1000) n.rec["id"] = Own(e);
                            if (n.off) { n.rec["offscreen"] = true; hidden++; } else count++;
                            if (c.HasKeyboardFocus) focused = true;
                        }
                        parent.kids.Add(n);
                        // Nothing inside a password field is looked at.
                        if (!c.IsPassword) (n.off ? far : near).Enqueue(n);
                    } catch (Exception) { }
                }
            }
            // The focused element decides where keys go, so it is listed even past the limits.
            if (!focused && GetForegroundWindow() == window) {
                try {
                    var e = AutomationElement.FocusedElement;
                    if (e != null) {
                        var n = new Node();
                        n.el = e.GetUpdatedCache(cache);
                        n.rec = Record(n.el);
                        n.rec["focused"] = true;
                        top.Add(n);
                    }
                } catch (Exception) { }
            }
        }
        Collect(top, false, known);
        Collect(top, true, known);
        var records = new object[known.Count];
        for (int i = 0; i < records.Length; i++) { known[i].rec["n"] = i + 1; records[i] = known[i].rec; }
        foreach (var k in known) if (k.button != null && k.button.rec != null && k.button.rec.ContainsKey("n")) k.rec["in"] = k.button.rec["n"];

        // The list or page in the middle of the window, else the biggest one.
        double mx = (knownRect.Left + knownRect.Right) / 2.0, my = (knownRect.Top + knownRect.Bottom) / 2.0;
        bool central = false;
        foreach (var p in panes) {
            bool mid = p.x <= mx && mx < p.x + p.w && p.y <= my && my < p.y + p.h;
            double size = p.w * p.h, best = mainPane == null ? 0 : mainPane.w * mainPane.h;
            if (mainPane == null || (mid && !central) || (mid == central && (mid ? size < best : size > best))) { mainPane = p; central = mid; }
        }
        var result = new Hashtable();
        result["elements"] = records;
        result["truncated"] = cut;
        result["page"] = page;
        if (mainPane != null) {
            var more = new Hashtable();
            more["up"] = mainPane.upDown && mainPane.down > 0.5;
            more["down"] = mainPane.upDown && mainPane.down >= 0 && mainPane.down < 99.5;
            more["left"] = mainPane.sideways && mainPane.across > 0.5;
            more["right"] = mainPane.sideways && mainPane.across >= 0 && mainPane.across < 99.5;
            result["more"] = more;
        }
        return result;
    }

    // Element n of the last reading, if it is still there and still the same thing.
    static AutomationElement Same(int n) {
        if (n < 1 || n > known.Count) throw new HandsProblem("gone", "There is no element with that number. Read the screen again.");
        var e = known[n - 1].el;
        bool same;
        try { same = Role(e.Current.ControlType) == Role(e.Cached.ControlType) && Short(e.Current.Name) == Short(e.Cached.Name); }
        catch (Exception) { throw new HandsProblem("gone", "That element is gone. Read the screen again."); }
        if (!same) throw new HandsProblem("changed", "That element changed since the screen was read. Read the screen again.");
        return e;
    }

    static CacheRequest nameCache;
    static CacheRequest Names() {
        if (nameCache != null) return nameCache;
        var c = new CacheRequest();
        c.TreeFilter = Automation.RawViewCondition; // plain boxes of a page have names in its code too
        c.Add(AutomationElement.AutomationIdProperty);
        c.Add(AutomationElement.ClassNameProperty);
        c.Add(AutomationElement.ControlTypeProperty);
        c.Add(AutomationElement.BoundingRectangleProperty);
        c.Add(AutomationElement.IsPasswordProperty);
        return nameCache = c;
    }

    // About something without a name: ids and classes in the page's code, and the address behind it. Its own, those of what
    // is inside it, and those of a box, link or button around it. "whole" is false when the time was over first.
    public static Hashtable About(int n, int limit) {
        var clock = Stopwatch.StartNew();
        var walker = TreeWalker.RawViewWalker;
        var names = new List<string>();
        string link = "";
        bool whole = true;
        int calls = 12;
        var e = Same(n).GetUpdatedCache(Names());
        if (e.Cached.IsPassword) throw new HandsProblem("secret", "That is a password field, which is only for you.");
        var own = e.Cached.BoundingRectangle;
        Func<AutomationElement, bool, bool> note = (at, around) => {
            if (clock.ElapsedMilliseconds > limit) { whole = false; return false; }
            if (calls-- <= 0) return false;
            var c = at.Cached;
            string role = Role(c.ControlType);
            if (role == "Document" || role == "Window") return false;
            var r = c.BoundingRectangle;
            bool tight = !r.IsEmpty && !own.IsEmpty && r.Width * r.Height <= own.Width * own.Height * 1.6;
            // A larger box names a whole part of the page.
            if (around && !tight && role != "Hyperlink" && role != "Button") return true;
            names.Add(c.AutomationId ?? "");
            names.AddRange((c.ClassName ?? "").Split(new char[] { ' ', '\t', '\n' }, StringSplitOptions.RemoveEmptyEntries));
            if (role == "Hyperlink" && link.Length == 0) {
                try { link = (at.GetCurrentPropertyValue(ValuePattern.ValueProperty) as string) ?? ""; } catch (Exception) { }
            }
            return true;
        };
        try {
            if (note(e, false)) {
                int i = 0;
                for (var kid = walker.GetFirstChild(e, Names()); kid != null && i < 3; kid = walker.GetNextSibling(kid, Names()), i++) {
                    if (!note(kid, false)) break;
                    int j = 0;
                    for (var inner = walker.GetFirstChild(kid, Names()); inner != null && j < 2; inner = walker.GetNextSibling(inner, Names()), j++) if (!note(inner, false)) break;
                }
                var up = walker.GetParent(e, Names());
                for (int k = 0; k < 3 && up != null && note(up, true); k++) up = walker.GetParent(up, Names());
            }
        } catch (Exception) { whole = false; }
        names.RemoveAll(x => x.Trim().Length == 0);
        string code = string.Join(" | ", names.ToArray());
        var result = new Hashtable();
        result["code"] = code.Length > 1000 ? code.Substring(0, 1000) : code;
        result["link"] = link.Length > 2000 ? link.Substring(0, 2000) : link;
        result["whole"] = whole;
        return result;
    }

    // Right before a click: what was read at this place must still be at this place.
    static void CheckPlace(IntPtr window, int x, int y) {
        int found = 0;
        double size = 0;
        for (int i = 0; i < known.Count; i++) {
            var r = known[i].rec;
            double w = (int)r["w"], h = (int)r["h"];
            if (known[i].off || w <= 0 || h <= 0) continue;
            if (Math.Abs((int)r["x"] + w / 2 - x) > 1 || Math.Abs((int)r["y"] + h / 2 - y) > 1) continue;
            if (found == 0 || w * h < size) { found = i + 1; size = w * h; }
        }
        if (found > 0) {
            var e = Same(found);
            bool there;
            try { var b = e.Current.BoundingRectangle; there = !b.IsEmpty && b.X <= x && x <= b.X + b.Width && b.Y <= y && y <= b.Y + b.Height; }
            catch (Exception) { there = false; }
            if (!there) throw new HandsProblem("changed", "That element moved. Read the screen again.");
            return;
        }
        RECT now;
        GetWindowRect(window, out now);
        if (now.Left != knownRect.Left || now.Top != knownRect.Top || now.Right != knownRect.Right || now.Bottom != knownRect.Bottom)
            throw new HandsProblem("changed", "The window moved. Read the screen again.");
    }

    static bool InView(AutomationElement e, Pane p) {
        var r = e.Current.BoundingRectangle;
        if (r.IsEmpty || r.Width <= 0 || r.Height <= 0) return false;
        double y = r.Y + r.Height / 2, x = r.X + r.Width / 2;
        if (p != null) return x >= p.x && x < p.x + p.w && y >= p.y && y < p.y + p.h;
        return !e.Current.IsOffscreen;
    }

    // Scrolls element n into view. True only when it can be seen afterwards.
    public static bool Reveal(int n) {
        var e = Same(n);
        var pane = known[n - 1].pane;
        try {
            if (InView(e, pane)) return true;
            object p;
            if (e.TryGetCurrentPattern(ScrollItemPattern.Pattern, out p)) {
                var item = (ScrollItemPattern)p;
                try { Run(() => item.ScrollIntoView()); } catch (InvalidOperationException) { }
                for (int i = 0; i < 10; i++) { if (InView(e, pane)) return true; Thread.Sleep(50); }
            }
            if (pane == null || !pane.el.TryGetCurrentPattern(ScrollPattern.Pattern, out p)) return false;
            var scroll = (ScrollPattern)p;
            for (int i = 0; i < 25; i++) {
                if (InView(e, pane)) return true;
                var r = e.Current.BoundingRectangle;
                if (r.IsEmpty) return false;
                var state = scroll.Current;
                double y = r.Y + r.Height / 2, x = r.X + r.Width / 2;
                ScrollAmount v = ScrollAmount.NoAmount, h = ScrollAmount.NoAmount;
                // A big step can jump past something close by, so the last bit goes in small ones.
                if (state.VerticallyScrollable && y >= pane.y + pane.h) v = y > pane.y + 1.9 * pane.h ? ScrollAmount.LargeIncrement : ScrollAmount.SmallIncrement;
                else if (state.VerticallyScrollable && y < pane.y) v = y < pane.y - 0.9 * pane.h ? ScrollAmount.LargeDecrement : ScrollAmount.SmallDecrement;
                else if (state.HorizontallyScrollable && x >= pane.x + pane.w) h = ScrollAmount.SmallIncrement;
                else if (state.HorizontallyScrollable && x < pane.x) h = ScrollAmount.SmallDecrement;
                else return false;
                scroll.Scroll(h, v);
                Thread.Sleep(30);
            }
            return InView(e, pane);
        } catch (HandsProblem) { throw; }
        catch (ElementNotAvailableException) { throw new HandsProblem("gone", "That element is gone. Read the screen again."); }
    }
}
'@

[Hands]::RealPixels()
# Without this, 5.1 can write a list as {"value": [...], "Count": n}.
Remove-TypeData -TypeName System.Array -ErrorAction SilentlyContinue

$self = [uint32]0
[void][uint32]::TryParse([string]$env:BUBBLE_PID, [ref]$self)
$script:window = [IntPtr]::Zero
$script:words = 0  # words read from the picture, numbered after the elements
$script:greeted = @{}

function Stop-With($code, $message) {
    $e = New-Object System.Exception($message)
    $e.Data['code'] = $code
    throw $e
}

function Test-User { if ([Hands]::Touched()) { Stop-With 'user_touched' 'The user moved the mouse or typed.' } }

function Use-Window {
    if ($script:window -eq [IntPtr]::Zero) { Stop-With 'no_window' 'There is no app window to act in.' }
    Test-User
    [Hands]::Reachable($script:window)
    if (-not [Hands]::Activate($script:window)) { Stop-With 'not_front' 'Bubble could not bring that window to the front, so it did nothing.' }
}

function Get-Focus {
    try { return [System.Windows.Automation.AutomationElement]::FocusedElement } catch { return $null }
}

# Checked again here, right before writing: never into a password field.
function Test-Secret {
    $f = Get-Focus
    if ($f -ne $null -and $f.Current.IsPassword) { Stop-With 'secret' 'That is a password field, which is only for you.' }
}

function Get-Picture($h) {
    $r = New-Object Hands+RECT
    [void][Hands]::GetWindowRect($h, [ref]$r)
    $w = $r.Right - $r.Left; $ht = $r.Bottom - $r.Top
    if ($w -le 0 -or $ht -le 0) { Stop-With 'no_window' 'That window has no size.' }
    $bmp = New-Object System.Drawing.Bitmap($w, $ht, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $dc = $g.GetHdc()
    $ok = [Hands]::PrintWindow($h, $dc, 2)
    $g.ReleaseHdc($dc)
    $g.Dispose()
    # A picture of the screen instead would also show whatever lies on top.
    if (-not $ok) { $bmp.Dispose(); Stop-With 'no_picture' 'Windows gave no picture of that window.' }
    return @{ bitmap = $bmp; x = $r.Left; y = $r.Top; w = $w; h = $ht }
}

$script:ocr = $null
function Start-Reader {
    if ($script:ocr -eq $null) {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        [void][Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
        [void][Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime]
        [void][Windows.Graphics.Imaging.SoftwareBitmap, Windows.Foundation, ContentType = WindowsRuntime]
        $script:asTask = @([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
                $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
        $script:ocr = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
    }
}

# Whether this Windows can read text in pictures at all. Some have no reader, or none for the user's languages.
function Test-Reader {
    try { Start-Reader } catch { return $false }
    return ($script:ocr -ne $null)
}

# The lines of text in a picture. $ms: how long it may take in all.
function Read-Picture($bmp, $ms) {
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    Start-Reader
    # Null when none of the user's languages has Windows text reading installed.
    if ($script:ocr -eq $null) { return }
    function Wait-For($op, $type) {
        $task = $script:asTask.MakeGenericMethod($type).Invoke($null, @($op))
        if (-not $task.Wait([int][Math]::Max(1, $ms - $clock.ElapsedMilliseconds))) { throw 'Reading the picture took too long.' }
        return $task.Result
    }
    $memory = New-Object System.IO.MemoryStream
    $bmp.Save($memory, [System.Drawing.Imaging.ImageFormat]::Png)
    $memory.Position = 0
    $stream = [System.IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($memory)
    $decoder = Wait-For ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $soft = Wait-For ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
    $result = Wait-For ($script:ocr.RecognizeAsync($soft)) ([Windows.Media.Ocr.OcrResult])
    $memory.Dispose()
    foreach ($row in $result.Lines) { $row }
}

# The words drawn on one button, one line each. Only its part of the picture is read, and nothing is kept.
function Get-Drawn($h, $x, $y, $w, $ht) {
    $pic = Get-Picture $h
    try {
        $left = [Math]::Max(0, $x - $pic.x); $top = [Math]::Max(0, $y - $pic.y)
        $w = [Math]::Min($w, $pic.w - $left); $ht = [Math]::Min($ht, $pic.h - $top)
        if ($w -lt 8 -or $ht -lt 8) { return '' }
        # Small letters are read better enlarged, and Windows reads nothing in a very small picture.
        $scale = 1
        if ($ht -le 60) { $scale = 3 } elseif ($ht -le 150) { $scale = 2 }
        $room = 24
        $bmp = New-Object System.Drawing.Bitmap([int]($w * $scale + 2 * $room), [int]($ht * $scale + 2 * $room), [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.Clear($pic.bitmap.GetPixel([int]($left + [Math]::Min(3, $w - 1)), [int]($top + $ht / 2)))
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $to = New-Object System.Drawing.Rectangle($room, $room, [int]($w * $scale), [int]($ht * $scale))
        $from = New-Object System.Drawing.Rectangle([int]$left, [int]$top, [int]$w, [int]$ht)
        $g.DrawImage($pic.bitmap, $to, $from, [System.Drawing.GraphicsUnit]::Pixel)
        $g.Dispose()
    } finally { $pic.bitmap.Dispose() }
    try { $lines = @(Read-Picture $bmp 2500 | ForEach-Object { [string]$_.Text }) } finally { $bmp.Dispose() }
    return ($lines -join "`n")
}

function Get-Words($h) {
    Start-Reader
    if ($script:ocr -eq $null) { return @() }
    $pic = Get-Picture $h
    $max = [int][Windows.Media.Ocr.OcrEngine]::MaxImageDimension
    $scale = [Math]::Min(1.0, $max / [Math]::Max($pic.w, $pic.h))
    $bmp = $pic.bitmap
    if ($scale -lt 1.0) {
        $bmp = New-Object System.Drawing.Bitmap($pic.bitmap, [int]($pic.w * $scale), [int]($pic.h * $scale))
        $pic.bitmap.Dispose()
    }
    try { $rows = @(Read-Picture $bmp 9000) } finally { $bmp.Dispose() }
    $found = @()
    foreach ($row in $rows) {
        foreach ($word in $row.Words) {
            $b = $word.BoundingRect
            $found += @{ label = [string]$word.Text; hint = [string]$row.Text
                x = [int]($pic.x + $b.X / $scale); y = [int]($pic.y + $b.Y / $scale); w = [int]($b.Width / $scale); h = [int]($b.Height / $scale) }
            if ($found.Count -ge 400) { return $found }
        }
    }
    return $found
}

function Get-Snapshot {
    $h = [Hands]::Front($self)
    if ($h -eq [IntPtr]::Zero) { Stop-With 'no_window' 'There is no app window to read.' }
    $script:window = $h
    $script:words = 0
    [Hands]::Reachable($h)
    $owner = [Hands]::AppPid($h)
    $exe = ''; $app = ''
    try {
        $proc = Get-Process -Id $owner
        $exe = [string]$proc.ProcessName
        $app = [string]$proc.Description
    } catch { }
    if (-not $app) { $app = $exe }

    $class = [Hands]::Class($h)
    $read = [Hands]::Read($h)
    $records = New-Object System.Collections.ArrayList
    $records.AddRange($read['elements'])
    $named = @($records | Where-Object { $_['label'] }).Count
    # Browsers and apps built like them make their tree only after the first question.
    if (($named -lt 5 -or $read['page'] -eq 0) -and $class -like 'Chrome_WidgetWin*' -and -not $script:greeted.ContainsKey([string]$h)) {
        $script:greeted[[string]$h] = $true
        Start-Sleep -Milliseconds 600
        $read = [Hands]::Read($h)
        $records.Clear()
        $records.AddRange($read['elements'])
        $named = @($records | Where-Object { $_['label'] }).Count
    }

    $ocrUsed = $false
    # Password managers are never looked at.
    if ($named -lt 5 -and "$app $exe" -notmatch 'password|bitwarden|keepass|lastpass|dashlane|enpass|keeper|roboform|(nord|proton) ?pass|credential|authenticator') {
        try {
            $secrets = @($records | Where-Object { $_['secret'] })
            foreach ($word in (Get-Words $h)) {
                # Nothing that shows in a password field is read, not even from the picture.
                $mx = $word.x + $word.w / 2; $my = $word.y + $word.h / 2
                $covered = @($secrets | Where-Object { $_['w'] -le 0 -or ($mx -ge $_['x'] -and $mx -le ($_['x'] + $_['w']) -and $my -ge $_['y'] -and $my -le ($_['y'] + $_['h'])) }).Count
                if ($covered -gt 0) { continue }
                $hint = $word.hint
                if ($secrets.Count -gt 0) { $hint = '' }
                $n = $records.Count + 1
                [void]$records.Add(@{ n = $n; role = 'ocr'; label = $word.label; hint = $hint; value = ''; x = $word.x; y = $word.y; w = $word.w; h = $word.h; enabled = $true; focused = $false; secret = $false })
                $script:words++
                $ocrUsed = $true
            }
        } catch { }
    }

    $r = New-Object Hands+RECT
    [void][Hands]::GetWindowRect($h, [ref]$r)
    $out = @{
        app = $app; exe = $exe; pid = [int]$owner; windowId = [string]$h; window = [Hands]::Title($h); dialog = ($class -eq '#32770')
        system = 'windows'; page = $read['page']; truncated = $read['truncated']; ocr = $ocrUsed; clipboardSecret = [Hands]::PrivateClipboard()
        rect = @{ x = $r.Left; y = $r.Top; w = $r.Right - $r.Left; h = $r.Bottom - $r.Top }
        elements = @($records.ToArray())
    }
    if ($read.ContainsKey('more')) { $out['more'] = $read['more'] }
    return $out
}

$vk = @{ enter = 0x0D; escape = 0x1B; backspace = 0x08; delete = 0x2E; space = 0x20; tab = 0x09; up = 0x26; down = 0x28; left = 0x25; right = 0x27; home = 0x24; end = 0x23; pageup = 0x21; pagedown = 0x22 }
foreach ($i in 1..12) { $vk["f$i"] = 0x6F + $i }
$modifiers = @{ ctrl = 0x11; alt = 0x12; shift = 0x10 }

function Send-Keys($combo) {
    $text = [string]$combo
    $key = $text
    $mods = New-Object System.Collections.Generic.List[uint16]
    while ($key -match '^(ctrl|alt|shift|super)\+(.+)$') {
        $m = $Matches[1]; $key = $Matches[2]
        # The Windows key reaches past the app, to Run and the system menus.
        if ($m -eq 'super') { Stop-With 'refused' 'Bubble does not press the Windows key.' }
        $mods.Add([uint16]$modifiers[$m])
    }
    $writes = -not ($mods.Contains([uint16]0x11) -or $mods.Contains([uint16]0x12))
    if (($writes -and ($key.Length -eq 1 -or $key -eq 'space' -or $key -eq 'enter')) -or ($key -eq 'v' -and $mods.Contains([uint16]0x11))) { Test-Secret }
    if ($vk.ContainsKey($key)) { [Hands]::Combo($mods.ToArray(), [uint16]$vk[$key]); return }
    if ($key.Length -ne 1) { Stop-With 'bad_key' 'Bubble does not know that key.' }
    $c = [char]$key
    if (-not $writes -and $key -match '^[a-z0-9]$') { [Hands]::Combo($mods.ToArray(), [uint16][char]($key.ToUpperInvariant())); return }
    $scan = [Hands]::Scan($c, $script:window)
    if ($scan -eq -1) {
        if (-not $writes) { Stop-With 'bad_key' 'That key is not on this keyboard.' }
        [Hands]::Text([string]$c); return
    }
    if ((($scan -shr 8) -band 1) -and -not $mods.Contains([uint16]0x10)) { $mods.Add([uint16]0x10) }
    if ((($scan -shr 8) -band 6) -eq 6) { [Hands]::Text([string]$c); return }
    [Hands]::Combo($mods.ToArray(), [uint16]($scan -band 0xFF))
}

function Open-App($name) {
    $want = ([string]$name).Trim()
    if (-not $want) { Stop-With 'not_found' 'Say which app to open.' }
    # Only apps from the Start menu; the name is compared, never run.
    $apps = @(Get-StartApps)
    $hit = @($apps | Where-Object { $_.Name -eq $want })
    if ($hit.Count -eq 0) {
        $safe = @($apps | Where-Object { $_.Name -notmatch 'uninstall|remove|reset|recovery' })
        $hit = @($safe | Where-Object { $_.Name.StartsWith($want, [StringComparison]::OrdinalIgnoreCase) } | Sort-Object { $_.Name.Length })
        if ($hit.Count -eq 0) { $hit = @($safe | Where-Object { $_.Name.IndexOf($want, [StringComparison]::OrdinalIgnoreCase) -ge 0 } | Sort-Object { $_.Name.Length }) }
    }
    if ($hit.Count -eq 0) { Stop-With 'not_found' 'There is no app with that name in the Start menu.' }
    Test-User
    $before = [Hands]::GetForegroundWindow()
    [Hands]::LetOpen()
    Start-Process -FilePath 'explorer.exe' -ArgumentList ('"shell:AppsFolder\' + $hit[0].AppID + '"')
    [Hands]::AwaitFront($before)
}

function Invoke-Request($req) {
    switch ([string]$req.cmd) {
        'mark' { return @{ idle = [Hands]::Mark() } }
        'touched' { return @{ touched = [Hands]::Touched() } }
        'snapshot' { return Get-Snapshot }
        'press' {
            $n = [int]$req.n
            # A word from the picture has a place but no action.
            if ($n -gt [Hands]::Count -and $n -le ([Hands]::Count + $script:words)) { return @{ done = $false } }
            Use-Window
            return @{ done = [Hands]::Press($n) }
        }
        'about' {
            $n = [int]$req.n
            if ($n -gt [Hands]::Count) { return @{ code = ''; link = ''; whole = $true } }
            return [Hands]::About($n, [Math]::Min(2000, [Math]::Max(400, [int]$req.ms)))
        }
        'reader' {
            return @{ reader = (Test-Reader) }
        }
        'drawn' {
            $h = [Hands]::Front($self)
            # Only the window that was read.
            if ($h -eq [IntPtr]::Zero -or $h -ne $script:window) { Stop-With 'not_front' 'Another window is in front now, so Bubble took no picture. Read the screen again.' }
            [Hands]::Reachable($h)
            if ([Hands]::GetForegroundWindow() -eq $h) { Test-Secret }
            if (-not (Test-Reader)) { return @{ words = ''; reader = $false } }
            $drawn = [string](Get-Drawn $h ([int]$req.x) ([int]$req.y) ([int]$req.w) ([int]$req.h))
            return @{ words = $drawn; reader = $true }
        }
        'reveal' {
            Test-User
            [Hands]::Reachable($script:window)
            return @{ done = [Hands]::Reveal([int]$req.n) }
        }
        'click' {
            Use-Window
            [Hands]::Click($script:window, [int]$req.x, [int]$req.y, [bool]$req.right, [bool]$req.double)
            return @{}
        }
        'type' {
            Use-Window
            Test-Secret
            $text = [string]$req.text
            $i = 0; $sent = 0
            while ($i -lt $text.Length) {
                Test-User
                if ([Hands]::GetForegroundWindow() -ne $script:window) { Stop-With 'not_front' 'Another window came to the front, so Bubble stopped typing.' }
                if ($sent % 20 -eq 0) { Test-Secret }
                $size = 1
                if ([char]::IsHighSurrogate($text[$i]) -and $i + 1 -lt $text.Length) { $size = 2 }
                if ($text[$i] -eq [char]10) { [Hands]::Combo([uint16[]]@(), [uint16]0x0D); Start-Sleep -Milliseconds 40; Test-Secret }
                else { [Hands]::Text($text.Substring($i, $size)) }
                $i += $size; $sent++
            }
            return @{}
        }
        'keys' { Use-Window; Send-Keys $req.combo; return @{} }
        'scroll' {
            Use-Window
            $way = [string]$req.direction
            $sideways = $way -eq 'left' -or $way -eq 'right'
            $sign = 1
            if ($way -eq 'down' -or $way -eq 'left') { $sign = -1 }
            # One "page" is taken as five notches of the wheel.
            $delta = [int]($sign * 600 * [double]$req.amount)
            [Hands]::Wheel($script:window, $sideways, $delta)
            return @{}
        }
        'open_app' { Open-App $req.name; return @{} }
        'open_url' {
            $uri = $null
            if (-not [Uri]::TryCreate([string]$req.url, [UriKind]::Absolute, [ref]$uri) -or ($uri.Scheme -ne 'http' -and $uri.Scheme -ne 'https')) {
                Stop-With 'refused' 'Only http and https addresses can be opened.'
            }
            Test-User
            Start-Process -FilePath $uri.AbsoluteUri
            return @{}
        }
        'capture' {
            $h = [Hands]::Front($self)
            if ($h -eq [IntPtr]::Zero) { Stop-With 'no_window' 'There is no app window to look at.' }
            # The rules were checked for the window that was read.
            if ($script:window -ne [IntPtr]::Zero -and $h -ne $script:window) { Stop-With 'not_front' 'Another window is in front now, so Bubble took no picture. Read the screen again.' }
            [Hands]::Reachable($h)
            if ([Hands]::GetForegroundWindow() -eq $h) { Test-Secret }
            $pic = Get-Picture $h
            $bmp = $pic.bitmap
            $scale = [Math]::Min(1.0, 1600.0 / [Math]::Max($pic.w, $pic.h))
            if ($scale -lt 1.0) {
                $bmp = New-Object System.Drawing.Bitmap($pic.bitmap, [int]($pic.w * $scale), [int]($pic.h * $scale))
                $pic.bitmap.Dispose()
            }
            $ms = New-Object System.IO.MemoryStream
            $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
            $bmp.Dispose()
            $png = [Convert]::ToBase64String($ms.ToArray())
            $ms.Dispose()
            return @{ png = $png }
        }
        default { Stop-With 'unknown' 'Unknown command.' }
    }
}

# The app starts its clocks only now: building the C# part above can take some seconds.
$stdout.WriteLine('{"ready":true}')

while ($true) {
    $line = $stdin.ReadLine()
    if ($line -eq $null) { break }
    $id = $null
    try {
        $req = $line | ConvertFrom-Json
        $id = $req.id
        $answer = @{ id = $id; ok = $true; result = (Invoke-Request $req) }
        $json = ConvertTo-Json -InputObject $answer -Compress -Depth 6
    } catch {
        $e = $_.Exception
        $gone = $false
        while ($true) {
            if ($e -is [System.Windows.Automation.ElementNotAvailableException]) { $gone = $true }
            if ($e.InnerException -eq $null) { break }
            $e = $e.InnerException
        }
        $message = [string]$e.Message; $code = [string]$e.Data['code']
        if ($gone) { $message = 'That element is gone. Read the screen again.'; $code = 'gone' }
        $json = ConvertTo-Json -InputObject @{ id = $id; ok = $false; error = $message; code = $code } -Compress
    }
    $stdout.WriteLine($json)
}
