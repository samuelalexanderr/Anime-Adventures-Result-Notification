<# : Anime Adventures Result Notification
@echo off
rem This window only flashes briefly: it starts the hidden program, then closes itself.
title Opening Anime Adventures Result Notification...
set "AA_SELF=%~f0"
set "AA_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "AA_ARGS=-NoProfile -ExecutionPolicy Bypass -STA -Command & ([ScriptBlock]::Create((Get-Content -LiteralPath $env:AA_SELF -Raw -Encoding UTF8)))"
"%AA_PS%" -NoProfile -Command "Start-Process -FilePath $env:AA_PS -ArgumentList $env:AA_ARGS -WindowStyle Hidden"
exit
#>

# This program only LOOKS at an image of the Roblox window and reads its text with
# the OCR built into Windows. It presses no keys, never touches game memory, and
# sends nothing to the internet.

$ErrorActionPreference = 'Stop'

$source = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Media;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

namespace AaNotif
{
    // One line of OCR text and its position in the image.
    public class TextLine
    {
        public string Text; public int X, Y, W, H;
        public TextLine(string text, int x, int y, int w, int h) { Text = text; X = x; Y = y; W = w; H = h; }
    }

    // Window image: 4 bytes per pixel, in B G R A order.
    public class Frame
    {
        public byte[] Px; public int W, H;
        public Frame(byte[] px, int w, int h) { Px = px; W = w; H = h; }

        public bool IsBlack()
        {
            for (int y = H / 40; y < H; y += Math.Max(1, H / 40))
                for (int x = W / 40; x < W; x += Math.Max(1, W / 40))
                {
                    int i = (y * W + x) * 4;
                    if (Px[i] > 8 || Px[i + 1] > 8 || Px[i + 2] > 8) return false;
                }
            return true;
        }

        public Bitmap ToBitmap()
        {
            var b = new Bitmap(W, H, PixelFormat.Format32bppRgb);
            BitmapData d = b.LockBits(new Rectangle(0, 0, W, H), ImageLockMode.WriteOnly, PixelFormat.Format32bppRgb);
            for (int y = 0; y < H; y++) Marshal.Copy(Px, y * W * 4, new IntPtr(d.Scan0.ToInt64() + (long)y * d.Stride), W * 4);
            b.UnlockBits(d);
            return b;
        }
    }

    public delegate TextLine[] OcrFunc(byte[] px, int w, int h);

    public enum Screen_ { Other, End, Drop, Disconnected }
    public enum Outcome { Unknown, Win, Loss }

    public class Detection
    {
        public Screen_ Screen = Screen_.Other;
        public Outcome Result = Outcome.Unknown;
        public bool Sure;                 // every sign matched, no need to read again
        public string Time = "", Waves = "";
        public int Runs = -1, Won = -1;   // Auto mode counter, -1 = not readable
    }

    // Works out which screen is showing.
    public static class Detector
    {
        static string Norm(string s)
        {
            var b = new StringBuilder();
            foreach (char c in s.ToLowerInvariant())
                if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) b.Append(c);
            return b.ToString();
        }

        // The game font is thick, so OCR sometimes gets 1-2 letters wrong. Look for "key"
        // inside "text", allowing up to "miss" wrong letters.
        public static bool Has(string text, string key, int miss)
        {
            string t = Norm(text), k = Norm(key);
            if (t.Length + miss < k.Length) return false;
            var row = new int[t.Length + 1];
            for (int i = 1; i <= k.Length; i++)
            {
                int diag = row[0];
                row[0] = i;
                for (int j = 1; j <= t.Length; j++)
                {
                    int old = row[j];
                    row[j] = Math.Min(Math.Min(row[j], row[j - 1]) + 1, diag + (k[i - 1] == t[j - 1] ? 0 : 1));
                    diag = old;
                }
            }
            foreach (int d in row) if (d <= miss) return true;
            return false;
        }

        static TextLine Find(TextLine[] lines, string key, int miss)
        {
            foreach (var l in lines) if (Has(l.Text, key, miss)) return l;
            return null;
        }

        // Big title above "Total Time": yellow = win, red = loss.
        static Outcome TitleColor(Frame f, TextLine anchor)
        {
            int h = Math.Max(anchor.H, 8);
            int top = Math.Max(0, anchor.Y - 7 * h), bottom = Math.Max(0, anchor.Y - 2 * h);
            int cx = anchor.X + anchor.W / 2;
            int half = Math.Max(anchor.W, 8 * h);
            return Dominant(f, Math.Max(0, cx - half), top, Math.Min(f.W, cx + half), bottom, 0.01);
        }

        // Title text above "Total Time", even when partly covered ("C TORY!!!").
        // Only trusted if the letter color matches.
        static Outcome TitleText(Frame f, TextLine[] lines, TextLine anchor)
        {
            foreach (var l in lines)
            {
                if (l.Y >= anchor.Y || l.H < anchor.H * 1.2) continue;
                if (Has(l.Text, "tory", 0) && InkColor(f, l) == Outcome.Win) return Outcome.Win;
                if ((Has(l.Text, "defe", 0) || Has(l.Text, "feat", 0)) && InkColor(f, l) == Outcome.Loss) return Outcome.Loss;
            }
            return Outcome.Unknown;
        }

        static Outcome InkColor(Frame f, TextLine l)
        {
            return Dominant(f, Math.Max(0, l.X), Math.Max(0, l.Y), Math.Min(f.W, l.X + l.W), Math.Min(f.H, l.Y + l.H), 0.12);
        }

        static Outcome Dominant(Frame f, int left, int top, int right, int bottom, double share)
        {
            int red = 0, yellow = 0, all = 0;
            for (int y = top; y < bottom; y++)
                for (int x = left; x < right; x++)
                {
                    int i = (y * f.W + x) * 4;
                    int b = f.Px[i], g = f.Px[i + 1], r = f.Px[i + 2];
                    all++;
                    if (r > 165 && g < 70 && b < 70) red++;
                    else if (r > 200 && g > 150 && b < 90) yellow++;
                }
            if (red > all * share && red > yellow * 1.5) return Outcome.Loss;
            if (yellow > all * share && yellow > red * 1.5) return Outcome.Win;
            return Outcome.Unknown;
        }

        // Auto mode box: "Runs: 36 | Won: 35". It may be read as one or two lines.
        static void ReadCounter(TextLine[] lines, Detection d)
        {
            int runs = -1, won = -1;
            foreach (var l in lines)
            {
                Match m = Regex.Match(l.Text, @"uns\W{0,3}(\d{1,4})\b", RegexOptions.IgnoreCase);
                if (m.Success && runs < 0) runs = int.Parse(m.Groups[1].Value);
                m = Regex.Match(l.Text, @"\bwon\W{0,3}(\d{1,4})\b", RegexOptions.IgnoreCase);
                if (m.Success && won < 0) won = int.Parse(m.Groups[1].Value);
            }
            if (runs >= 0 && won >= 0 && won <= runs) { d.Runs = runs; d.Won = won; }
        }

        public static Detection Detect(Frame f, TextLine[] lines)
        {
            var d = new Detection();
            ReadCounter(lines, d);
            if (Find(lines, "reconnect", 1) != null &&
                (Find(lines, "disconnected", 2) != null || Find(lines, "lost connection", 2) != null || Find(lines, "error code", 1) != null))
            {
                d.Screen = Screen_.Disconnected;
                return d;
            }

            // The unit panel can cover the left side of the end screen, so sometimes only
            // "'tat Time: 05:36" and "'es Completed: 20" are read. Match their right-hand ends.
            // The "Wave Completed!" banner on each wave has no number, so it doesn't count.
            TextLine time = null, waves = null, next = null;
            foreach (var l in lines)
            {
                if (time == null && (Regex.IsMatch(l.Text, @"\b[TI1l]?ime\W{1,3}\d{1,2}:\d{2}\b") || Has(l.Text, "total time", 1))) time = l;
                if (waves == null && Regex.IsMatch(l.Text, @"\d\s*$") && Has(l.Text, "completed", 2)) waves = l;
                if (next == null && Norm(l.Text) == "next") next = l;
            }
            if (time != null && (waves != null || next != null) || (waves != null && next != null))
            {
                TextLine anchor = time ?? waves;
                d.Screen = Screen_.End;
                Outcome title = TitleText(f, lines, anchor);
                d.Result = title != Outcome.Unknown ? title : TitleColor(f, anchor);
                d.Sure = title != Outcome.Unknown && time != null && waves != null;
                if (d.Result == Outcome.Unknown)
                {
                    if (Find(lines, "victory", 2) != null) d.Result = Outcome.Win;
                    else if (Find(lines, "defeat", 1) != null) d.Result = Outcome.Loss;
                }
                Match m;
                if (time != null && (m = Regex.Match(time.Text, @"\d{1,2}(:\d{2}){1,2}")).Success) d.Time = m.Value;
                if (waves != null && (m = Regex.Match(waves.Text, @"\d+\s*$")).Success) d.Waves = m.Value.Trim();
                return d;
            }

            // The unit panel sometimes covers "Total Time". The title alone is enough, as long
            // as its letters are big and the right color (chat text is never that big).
            foreach (var l in lines)
            {
                if (l.H < f.H * 0.045) continue;
                bool win = Has(l.Text, "victory", 1), loss = Has(l.Text, "defeat", 1);
                if (win == loss || InkColor(f, l) != (win ? Outcome.Win : Outcome.Loss)) continue;
                d.Screen = Screen_.End; d.Result = win ? Outcome.Win : Outcome.Loss;
                return d;
            }

            if (Find(lines, "click anywhere to continue", 5) != null) d.Screen = Screen_.Drop;
            return d;
        }
    }

    public enum Alert { None, Finished, Disconnected }

    // Makes sure one match raises only one alert. All limits are in milliseconds,
    // so they don't depend on how often the screen is read.
    public class Tracker
    {
        const int Confirm = 2;         // must be read twice in a row
        const int GiveUp = 3000;       // result unreadable for this long: alert anyway
        const int Rearm = 8000;        // no end screen for this long: ready for a new match
        const int Expect = 25000;      // the counter must catch up within this time
        const int LossHold = 600;      // "Won" may change slightly after "Runs"
        int runs = -1, won = -1, newRuns = -1, newWon = -1, newStreak;
        int endStreak, wins, losses, dcStreak;
        long last = -1, newSince, endTime, awayTime, countOwed;
        bool told, dcTold, justSeen;
        public Outcome Result;

        // Read only once so far: check again as soon as possible.
        public bool Pending { get { return (endStreak > 0 && !told) || (dcStreak > 0 && !dcTold) || justSeen; } }

        public Alert Feed(Detection d, long now)
        {
            // Long gaps (Roblox minimized) are not counted in full.
            long step = last < 0 ? 0 : Math.Min(now - last, 2000);
            last = now;
            Alert a = FeedScreen(d, step);
            if (a == Alert.Finished) countOwed = Expect;
            Alert c = FeedCounter(d, step, now);
            return a != Alert.None ? a : c;
        }

        // Auto mode box: Runs goes up = match over, Won goes up too =
        // win. The numbers change shortly before the VICTORY/DEFEAT screen appears.
        Alert FeedCounter(Detection d, long step, long now)
        {
            // The counter is often covered while the end screen shows: don't count down yet.
            if (countOwed > 0 && d.Screen == Screen_.Other) countOwed -= step;
            justSeen = false;
            if (d.Runs < 0) return Alert.None;
            if (d.Runs == runs && d.Won == won) { newStreak = 0; return Alert.None; }
            if (d.Runs == newRuns && d.Won == newWon && newStreak > 0) newStreak++;
            else { newRuns = d.Runs; newWon = d.Won; newStreak = 1; newSince = now; }
            justSeen = newStreak == 1;
            if (newStreak < Confirm) return Alert.None;

            int dr = d.Runs - runs, dw = d.Won - won;
            bool known = runs >= 0;
            if (known && dr > 0 && dw < dr && now - newSince < LossHold) return Alert.None;
            runs = d.Runs; won = d.Won; newStreak = 0;
            // First reading, new Auto session, or a corrected misread: just record it.
            if (!known || dr < 1 || dr > 3 || dw < 0 || dw > dr) return Alert.None;
            if (countOwed > 0) { countOwed = 0; return Alert.None; }   // already alerted through the end screen
            Result = dw == dr ? Outcome.Win : dw == 0 ? Outcome.Loss : Outcome.Unknown;
            told = true; awayTime = 0;
            return Alert.Finished;
        }

        Alert FeedScreen(Detection d, long step)
        {
            if (d.Screen == Screen_.Disconnected)
            {
                dcStreak++;
                if (dcStreak >= Confirm && !dcTold) { dcTold = true; return Alert.Disconnected; }
                return Alert.None;
            }
            dcStreak = 0; dcTold = false;

            if (d.Screen == Screen_.End)
            {
                awayTime = 0;
                if (endStreak++ > 0) endTime += step;
                if (d.Result == Outcome.Win) wins++;
                if (d.Result == Outcome.Loss) losses++;
                if (told) return Alert.None;
                if (d.Sure || wins >= Confirm || losses >= Confirm || endTime >= GiveUp)
                {
                    told = true;
                    Result = d.Sure ? d.Result : wins == losses ? Outcome.Unknown : (wins > losses ? Outcome.Win : Outcome.Loss);
                    return Alert.Finished;
                }
                return Alert.None;
            }

            endStreak = wins = losses = 0; endTime = 0;
            // A reward popup can cover the end screen, so this doesn't mean a new match.
            if (d.Screen != Screen_.Drop) { awayTime += step; if (awayTime >= Rearm) told = false; }
            return Alert.None;
        }
    }

    public static class Native
    {
        [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
        [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
        [StructLayout(LayoutKind.Sequential)]
        public struct BMI
        {
            public int Size, Width, Height; public short Planes, BitCount;
            public int Compression, SizeImage, XPels, YPels, ClrUsed, ClrImportant, Colors;
        }
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowW(string cls, string title);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, StringBuilder s, int max);
        [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsHungAppWindow(IntPtr h);
        [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
        [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref POINT p);
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
        [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
        [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
        [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
        [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
        [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
        [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleBitmap(IntPtr dc, int w, int h);
        [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
        [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
        [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
        [DllImport("gdi32.dll")] static extern int SetStretchBltMode(IntPtr dc, int mode);
        [DllImport("gdi32.dll")] static extern bool BitBlt(IntPtr d, int x, int y, int w, int h, IntPtr s, int sx, int sy, uint rop);
        [DllImport("gdi32.dll")] static extern bool StretchBlt(IntPtr d, int x, int y, int w, int h, IntPtr s, int sx, int sy, int sw, int sh, uint rop);
        [DllImport("gdi32.dll")] static extern int GetDIBits(IntPtr dc, IntPtr bmp, uint start, uint lines, byte[] bits, ref BMI bi, uint usage);
        const uint SRCCOPY = 0x00CC0020;

        public static IntPtr FindRoblox()
        {
            IntPtr found = IntPtr.Zero;
            foreach (Process p in Process.GetProcessesByName("RobloxPlayerBeta"))
            {
                try { if (found == IntPtr.Zero) found = p.MainWindowHandle; } catch { }
                p.Dispose();
            }
            if (found != IntPtr.Zero) return found;
            // Microsoft Store version of Roblox. Explorer folders named "Roblox" are skipped.
            IntPtr h = FindWindowW(null, "Roblox");
            if (h == IntPtr.Zero) return h;
            var cls = new StringBuilder(128);
            GetClassNameW(h, cls, 128);
            return cls.ToString() == "CabinetWClass" ? IntPtr.Zero : h;
        }

        [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int ht, uint flags);
        // Topmost, without moving, resizing, or stealing focus.
        public static void KeepOnTop(IntPtr h) { SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010); }

        // The program starts hidden, and Windows may hide its first window as well.
        // So the main window is explicitly shown once more.
        public static void Reveal(IntPtr h) { ShowWindow(h, 1); SetForegroundWindow(h); }

        public static void BringToFront(IntPtr h)
        {
            if (h == IntPtr.Zero) return;
            if (IsIconic(h)) ShowWindow(h, 9);
            SetForegroundWindow(h);
        }

        [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint key);
        // 1 = Alt, 2 = Ctrl, 0x4000 = no repeat. false = already used by another program.
        public static bool SetHotkey(IntPtr h) { return RegisterHotKey(h, 1, 1 | 2 | 0x4000, 'N'); }

        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int value, int size);
        // Windows 11 built-in rounded corners. false = older Windows.
        public static bool RoundCorners(IntPtr h)
        {
            try { int v = 2; return DwmSetWindowAttribute(h, 33, ref v, 4) == 0; } catch { return false; }
        }

        public static readonly RectangleF Whole = new RectangleF(0, 0, 1, 1);
        // Center part: the VICTORY/DEFEAT panel and the Auto box. Smaller = faster to read.
        public static readonly RectangleF Center = new RectangleF(0.15f, 0.18f, 0.53f, 0.63f);

        // Captures the window contents, even when other windows cover it. null = failed.
        public static Frame Capture(IntPtr h, RectangleF part)
        {
            RECT r;
            if (h == IntPtr.Zero || IsIconic(h) || IsHungAppWindow(h) || !GetClientRect(h, out r)) return null;
            int w = r.R - r.L, ht = r.B - r.T;
            if (w < 200 || ht < 150) return null;
            // If Roblox is in front, just copy from the screen (lighter on the game).
            if (GetForegroundWindow() == h)
            {
                Frame f = Grab(h, w, ht, true, part);
                if (f != null && !f.IsBlack()) return f;
            }
            return Grab(h, w, ht, false, part);
        }

        static Frame Grab(IntPtr h, int w, int ht, bool fromScreen, RectangleF part)
        {
            IntPtr src = fromScreen ? IntPtr.Zero : h;
            IntPtr dc = GetDC(src);
            if (dc == IntPtr.Zero) return null;
            IntPtr m1 = CreateCompatibleDC(dc), b1 = CreateCompatibleBitmap(dc, w, ht), o1 = SelectObject(m1, b1);
            // Scale to about 1600 px wide: sharp enough for OCR and still light.
            double k = w > 1600 ? 1600.0 / w : (w < 900 ? 2.0 : 1.0);
            int sx = (int)(w * part.X), sy = (int)(ht * part.Y), sw = (int)(w * part.Width), sh = (int)(ht * part.Height);
            int nw = (int)(sw * k), nh = (int)(sh * k);
            IntPtr m2 = CreateCompatibleDC(dc), b2 = CreateCompatibleBitmap(dc, nw, nh), o2 = SelectObject(m2, b2);
            bool selected = true;
            try
            {
                bool ok;
                if (fromScreen)
                {
                    var p = new POINT();
                    ClientToScreen(h, ref p);
                    ok = BitBlt(m1, 0, 0, w, ht, dc, p.X, p.Y, SRCCOPY);
                }
                else ok = PrintWindow(h, m1, 3);   // 1 = client area only, 2 = include DirectX
                if (!ok) return null;
                SetStretchBltMode(m2, 4);          // HALFTONE
                if (!StretchBlt(m2, 0, 0, nw, nh, m1, sx, sy, sw, sh, SRCCOPY)) return null;
                SelectObject(m2, o2); selected = false;
                var bi = new BMI();
                bi.Size = 40; bi.Width = nw; bi.Height = -nh; bi.Planes = 1; bi.BitCount = 32;
                var px = new byte[nw * nh * 4];
                if (GetDIBits(m2, b2, 0, (uint)nh, px, ref bi, 0) != nh) return null;
                for (int i = 3; i < px.Length; i += 4) px[i] = 255;
                return new Frame(px, nw, nh);
            }
            finally
            {
                SelectObject(m1, o1); if (selected) SelectObject(m2, o2);
                DeleteObject(b1); DeleteObject(b2); DeleteDC(m1); DeleteDC(m2);
                ReleaseDC(src, dc);
            }
        }
    }

    // Contents of an alert card.
    public class Card
    {
        public string Title = "", Body = "", Left = "", Right = "";
        public Color Accent = Color.White;
        public int Seconds = 12;
        public bool Silent;
        public Bitmap Picture;      // null = no picture
    }

    // Alert card styled like the Windows media player, at the top center of the main screen.
    // Always above other windows and never steals keyboard focus.
    public class Popup : Form
    {
        const int CardW = 380, SlideMs = 180;
        readonly System.Windows.Forms.Timer clock = new System.Windows.Forms.Timer();
        readonly Stopwatch age = Stopwatch.StartNew();
        readonly Card card; readonly float s; readonly int lifeMs; readonly int restY;
        Bitmap back; int raised;
        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams
        {
            get
            {
                CreateParams p = base.CreateParams;
                p.ExStyle |= 0x00000008 | 0x08000000 | 0x00000080;   // topmost, noactivate, toolwindow
                p.ClassStyle |= 0x00020000;                           // shadow
                return p;
            }
        }

        // Screen reading waits while the card slides in, so the animation stays smooth.
        public bool Sliding { get { return age.ElapsedMilliseconds < SlideMs + 40 || HoverMoving; } }

        // Play button hover effect: 0 = normal, 1 = full. Moves smoothly toward its target.
        const float HoverMs = 130;
        float hover; bool overPlay, pressed; long lastStep;
        public float Hover { get { return hover; } }
        bool HoverMoving { get { return hover != (overPlay ? 1f : 0f); } }

        void SetPlayState(bool over, bool down)
        {
            if (over == overPlay && down == pressed) return;
            overPlay = over; pressed = down;
            clock.Interval = 15;
            Invalidate(PlayArea());
        }

        // Area to redraw: the button and the glow around it.
        Rectangle PlayArea() { RectangleF a = PlayBox(); a.Inflate(14 * s, 14 * s); return Rectangle.Ceiling(a); }
        public bool WaitingForEnd;   // raised by the Auto counter, time and wave come later

        // onPlay: play button clicked. onCard: rest of the card clicked (null = nothing happens).
        public Popup(Card card, float scale, int seconds, Action onPlay, Action onCard)
        {
            this.card = card; s = scale; lifeMs = seconds * 1000;
            FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; DoubleBuffered = true;
            StartPosition = FormStartPosition.Manual; BackColor = Color.FromArgb(32, 32, 38);
            // Warnings without a picture are shorter.
            Size = new Size((int)(CardW * s), (int)((card.Picture == null ? 100 : 132) * s));
            Rectangle a = Screen.PrimaryScreen.Bounds;
            restY = a.Top + (int)(12 * s);
            Location = new Point(a.Left + (a.Width - Width) / 2, restY - (int)(24 * s));
            Opacity = 0;
            MouseUp += delegate(object o, MouseEventArgs e)
            {
                if (CloseBox().Contains(e.Location)) { Close(); return; }
                Action act = PlayBox().Contains(e.Location) ? onPlay : onCard;
                if (act == null) return;
                Close();
                act();
            };
            MouseDown += delegate(object o, MouseEventArgs e) { bool on = PlayBox().Contains(e.Location); SetPlayState(on, on); };
            MouseLeave += delegate { SetPlayState(false, false); };
            MouseMove += delegate(object o, MouseEventArgs e)
            {
                bool on = PlayBox().Contains(e.Location);
                SetPlayState(on, on && pressed);
                bool hot = onCard != null || CloseBox().Contains(e.Location) || PlayBox().Contains(e.Location);
                Cursor = hot ? Cursors.Hand : Cursors.Default;
            };
            clock.Interval = 15;
            clock.Tick += delegate { Step(); };
            clock.Start();
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            if (!Native.RoundCorners(Handle))
                using (GraphicsPath p = Round(new RectangleF(0, 0, Width, Height), 10 * s)) Region = new Region(p);
        }

        void Step()
        {
            long ms = age.ElapsedMilliseconds;
            if (ms >= lifeMs) { Close(); return; }
            double t = Math.Min(1.0, ms / (double)SlideMs), ease = 1 - Math.Pow(1 - t, 3);
            Opacity = ms > lifeMs - 200 ? Math.Max(0, (lifeMs - ms) / 200.0) : ease;
            int y = restY - (int)((1 - ease) * 24 * s);
            if (Top != y) Top = y;
            if (HoverMoving)
            {
                float move = Math.Min(50, ms - lastStep) / HoverMs;
                hover = overPlay ? Math.Min(1, hover + move) : Math.Max(0, hover - move);
                Invalidate(PlayArea());
            }
            lastStep = ms;
            int pace = t < 1 || HoverMoving || ms > lifeMs - 250 ? 15 : 50;
            if (clock.Interval != pace) clock.Interval = pace;
            // Stay above full screen video opened later.
            if (ms / 500 != raised) { raised = (int)(ms / 500); Native.KeepOnTop(Handle); }
        }

        // The card can appear before the VICTORY screen is read. Fill it in once the data is there.
        public void SetDetails(string left, string right, Bitmap picture)
        {
            WaitingForEnd = false;
            card.Left = left; card.Right = right;
            if (card.Picture != null) card.Picture.Dispose();
            card.Picture = picture;
            if (back != null) { back.Dispose(); back = null; }
            Invalidate();
        }

        protected override void OnFormClosed(FormClosedEventArgs e)
        {
            clock.Dispose();
            if (back != null) back.Dispose();
            if (card.Picture != null) card.Picture.Dispose();
            back = null; card.Picture = null;
            base.OnFormClosed(e);
        }

        RectangleF R(float x, float y, float w, float h) { return new RectangleF(x * s, y * s, w * s, h * s); }
        // Hover: the button grows a little, brightens, and glows. Pressed: shrinks a little.
        void DrawPlay(Graphics g)
        {
            RectangleF box = PlayBox();
            float h = hover * hover * (3 - 2 * hover), cx = box.X + box.Width / 2, cy = box.Y + box.Height / 2;
            float half = box.Width / 2 * (1 + 0.14f * h) * (pressed ? 0.92f : 1f);
            for (int i = 5; i >= 1 && h > 0; i--)
            {
                float grow = i * 2 * s;
                using (GraphicsPath p = Round(new RectangleF(cx - half - grow, cy - half - grow, (half + grow) * 2, (half + grow) * 2), 6 * s + grow))
                using (var glow = new SolidBrush(Color.FromArgb((int)(20 * h), card.Accent))) g.FillPath(glow, p);
            }
            Color a = card.Accent; float lift = 0.38f * h;
            Color fill = Color.FromArgb((int)(a.R + (255 - a.R) * lift), (int)(a.G + (255 - a.G) * lift), (int)(a.B + (255 - a.B) * lift));
            using (GraphicsPath p = Round(new RectangleF(cx - half, cy - half, half * 2, half * 2), 6 * s))
            using (var b = new SolidBrush(fill)) g.FillPath(b, p);
            float u = half / 16;
            using (var ink = new SolidBrush(Color.FromArgb(24, 24, 28)))
                g.FillPolygon(ink, new[] { new PointF(cx - 4 * u, cy - 5.5f * u), new PointF(cx + 6 * u, cy), new PointF(cx - 4 * u, cy + 5.5f * u) });
        }

        // Cards without a picture (warnings) have no play button.
        RectangleF PlayBox() { return card.Picture == null ? RectangleF.Empty : R((122 + CardW - 20) / 2f - 16, 85, 32, 32); }
        RectangleF CloseBox() { return R(CardW - 32, 4, 28, 28); }

        public static GraphicsPath Round(RectangleF r, float rad)
        {
            var p = new GraphicsPath(); float d = rad * 2;
            p.AddArc(r.X, r.Y, d, d, 180, 90); p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90); p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure(); return p;
        }

        // Square crop from the center of the picture.
        static Rectangle Square(Bitmap b)
        {
            int n = Math.Min(b.Width, b.Height);
            return new Rectangle((b.Width - n) / 2, 0, n, n);
        }

        // Background: the game picture's colors, blurred then darkened. Made only once.
        Bitmap MakeBack()
        {
            const int GX = 6, GY = 4;
            var grid = new float[GX, GY, 3];
            float[] tint = { card.Accent.R, card.Accent.G, card.Accent.B }, dark = { 30, 30, 38 };
            for (int gx = 0; gx < GX; gx++)
                for (int gy = 0; gy < GY; gy++)
                {
                    float[] c = { 60, 60, 72 };
                    if (card.Picture != null)
                    {
                        c = new float[3];
                        for (int i = 0; i < 64; i++)     // average of 8x8 points per cell
                        {
                            Color q = card.Picture.GetPixel((int)((gx + (i % 8 + 0.5f) / 8) * card.Picture.Width / GX), (int)((gy + (i / 8 + 0.5f) / 8) * card.Picture.Height / GY));
                            c[0] += q.R / 64f; c[1] += q.G / 64f; c[2] += q.B / 64f;
                        }
                    }
                    for (int k = 0; k < 3; k++) grid[gx, gy, k] = (c[k] * 0.85f + tint[k] * 0.15f) * 0.42f + dark[k] * 0.58f;
                }

            var px = new byte[Width * Height * 4];
            for (int y = 0; y < Height; y++)
            {
                float fy = Math.Max(0, Math.Min(GY - 1.001f, (y + 0.5f) * GY / Height - 0.5f)); int y0 = (int)fy; float ty = Smooth(fy - y0);
                for (int x = 0; x < Width; x++)
                {
                    float fx = Math.Max(0, Math.Min(GX - 1.001f, (x + 0.5f) * GX / Width - 0.5f)); int x0 = (int)fx; float tx = Smooth(fx - x0);
                    int noise = (x * 7 + y * 13 + x * y) % 3;    // a little noise so the gradient shows no bands
                    for (int k = 0; k < 3; k++)
                    {
                        float a = grid[x0, y0, k] * (1 - tx) + grid[x0 + 1, y0, k] * tx;
                        float b = grid[x0, y0 + 1, k] * (1 - tx) + grid[x0 + 1, y0 + 1, k] * tx;
                        px[(y * Width + x) * 4 + 2 - k] = (byte)Math.Min(255f, a * (1 - ty) + b * ty + noise * 0.5f);
                    }
                }
            }
            return new Frame(px, Width, Height).ToBitmap();
        }

        static float Smooth(float t) { return t * t * (3 - 2 * t); }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            if (back == null) back = MakeBack();
            g.DrawImageUnscaled(back, 0, 0);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;

            float x = 20;
            if (card.Picture != null)
            {
                RectangleF t = R(18, 20, 92, 92);
                using (GraphicsPath p = Round(t, 7 * s))
                using (var tex = new TextureBrush(card.Picture, WrapMode.Clamp))
                using (var edge = new Pen(Color.FromArgb(60, 255, 255, 255), Math.Max(1, s)))
                {
                    Rectangle q = Square(card.Picture);
                    float k = t.Width / q.Width;
                    tex.TranslateTransform(t.X - q.X * k, t.Y - q.Y * k);
                    tex.ScaleTransform(k, k);
                    g.FillPath(tex, p); g.DrawPath(edge, p);
                }
                x = 122;
            }
            float w = CardW - x - 20;
            bool simple = card.Left == "" && card.Right == "" && card.Picture == null;

            using (var title = new Font("Segoe UI", 20 * s, FontStyle.Bold, GraphicsUnit.Pixel))
            using (var text = new Font("Segoe UI", 14 * s, GraphicsUnit.Pixel))
            using (var small = new Font("Segoe UI", 13 * s, GraphicsUnit.Pixel))
            using (var accent = new SolidBrush(card.Accent))
            using (var grey = new SolidBrush(Color.FromArgb(185, 185, 195)))
            using (var mid = new StringFormat())
            {
                mid.Alignment = StringAlignment.Center;
                g.DrawString(card.Title, title, accent, R(x, 14, w, 28), mid);
                g.DrawString(card.Body, text, grey, R(x, 42, w, simple ? 58 : 22), mid);

                using (var pen = new Pen(Color.FromArgb(150, 255, 255, 255), 1.4f * s))
                {
                    RectangleF c = R(CardW - 21, 12, 8, 8);
                    g.DrawLine(pen, c.Left, c.Top, c.Right, c.Bottom); g.DrawLine(pen, c.Right, c.Top, c.Left, c.Bottom);
                }

                if (!simple)
                {
                    // Time and wave, for example "02:27 (dot) Wave 15".
                    string info = card.Left + (card.Left != "" && card.Right != "" ? "  \u00b7  " : "") + card.Right;
                    g.DrawString(info, small, grey, R(x, 61, w, 20), mid);

                    // Center button: open Roblox.
                    DrawPlay(g);
                }
            }
        }
    }

    // Fake end screen for the "Test detection" button.
    public class FakeEnd : Form
    {
        readonly bool win;
        protected override bool ShowWithoutActivation { get { return true; } }
        public FakeEnd(bool win)
        {
            this.win = win; Text = "Anime Adventures Result Notification test (fake screen)"; ClientSize = new Size(1000, 640);
            StartPosition = FormStartPosition.CenterScreen; ShowInTaskbar = false; DoubleBuffered = true;
        }
        protected override void OnPaint(PaintEventArgs e) { Draw(e.Graphics); }
        public void Draw(Graphics g)
        {
            g.Clear(Color.FromArgb(14, 14, 14));
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAlias;
            Put(g, win ? "VICTORY!!!" : "DEFEAT", 84, 40, win ? Color.FromArgb(255, 200, 0) : Color.FromArgb(225, 0, 0));
            Put(g, "Training: Floor 200", 32, 168, Color.FromArgb(70, 170, 255));
            Put(g, win ? "Total Time: 02:27" : "Total Time: 00:27", 40, 256, Color.White);
            Put(g, win ? "Waves Completed: 15" : "Waves Completed: 6", 40, 330, Color.White);
            using (var b = new SolidBrush(Color.FromArgb(50, 190, 20))) g.FillRectangle(b, 390, 480, 220, 80);
            Put(g, "Next", 40, 494, Color.White);
        }
        static void Put(Graphics g, string t, int px, int y, Color c)
        {
            using (var f = new Font("Arial", px, FontStyle.Bold, GraphicsUnit.Pixel))
            using (var b = new SolidBrush(c))
                g.DrawString(t, f, b, (1000 - g.MeasureString(t, f).Width) / 2, y);
        }
    }

    public class MainForm : Form
    {
        const int Slow = 220, Fast = 40;   // delay between reads (ms)
        const int FullEvery = 3000;        // read the whole window now and then (disconnects, other layouts)
        readonly OcrFunc ocr;
        readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
        readonly Label status = new Label();
        readonly ListBox history = new ListBox();
        readonly CheckBox sound = new CheckBox();
        readonly float s;
        readonly string dir;
        Tracker tracker = new Tracker();
        Popup popup;
        IntPtr roblox;
        readonly Stopwatch watch = Stopwatch.StartNew();
        long nextFull; string lastTrace = "";
        DateTime minimizedSince = DateTime.MinValue;
        uint lastSum;
        readonly NotifyIcon tray = new NotifyIcon();
        readonly EventWaitHandle wake;     // set when the program is opened a second time
        bool hotkey, revealed, restoring, minimizedTold, busy, nextFakeWin = true;

        public MainForm(OcrFunc ocr, string dataDir, EventWaitHandle wake)
        {
            this.wake = wake;
            this.ocr = ocr; dir = dataDir;
            Directory.CreateDirectory(dir);
            using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) s = g.DpiX / 96f;
            Text = "Anime Adventures Result Notification"; BackColor = Color.FromArgb(24, 24, 28); ForeColor = Color.White;
            Font = new Font("Segoe UI", 14 * s, GraphicsUnit.Pixel);
            FormBorderStyle = FormBorderStyle.FixedSingle; MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen; ClientSize = new Size(P(420), P(356));

            Place(status, 16, 14, 388, 44); status.Text = "Starting...";
            var cap = new Label(); cap.Text = "History"; cap.ForeColor = Color.FromArgb(165, 165, 175); Place(cap, 16, 64, 200, 20);
            history.BackColor = Color.FromArgb(38, 38, 44); history.ForeColor = Color.White; history.BorderStyle = BorderStyle.None;
            history.IntegralHeight = false;
            Place(history, 16, 88, 388, 150);
            sound.Text = "Play sound"; sound.Checked = true; Place(sound, 16, 246, 200, 26);
            Place(Btn("Test detection", delegate { SelfTest(); }), 16, 282, 188, 34);
            Place(Btn("Save screen sample", delegate { SaveSample(); }), 216, 282, 188, 34);

            var tip = new Label(); tip.Text = "Minimize to keep watching in the background. Ctrl + Alt + N reopens it.";
            tip.ForeColor = Color.FromArgb(165, 165, 175); tip.Font = new Font("Segoe UI", 11 * s, GraphicsUnit.Pixel); Place(tip, 16, 326, 392, 20);
            Icon = MakeIcon();
            tray.Icon = Icon; tray.Text = "Anime Adventures Result Notification"; tray.Visible = true;
            tray.MouseClick += delegate(object o, MouseEventArgs e) { if (e.Button == MouseButtons.Left) Restore(); };
            var menu = new ContextMenuStrip();
            menu.Items.Add("Open Anime Adventures Result Notification", null, delegate { Restore(); });
            menu.Items.Add("Exit", null, delegate { Close(); });
            tray.ContextMenuStrip = menu;

            timer.Interval = 100;
            timer.Tick += delegate { Tick(); };
        }

        int P(int v) { return (int)(v * s); }
        void Place(Control c, int x, int y, int w, int h) { c.SetBounds(P(x), P(y), P(w), P(h)); Controls.Add(c); }
        Button Btn(string t, EventHandler h)
        {
            var b = new Button(); b.Text = t; b.FlatStyle = FlatStyle.Flat; b.BackColor = Color.FromArgb(52, 52, 60);
            b.FlatAppearance.BorderSize = 0; b.Click += h; return b;
        }

        static Icon MakeIcon()
        {
            using (var b = new Bitmap(32, 32))
            {
                using (Graphics g = Graphics.FromImage(b))
                using (var back = new SolidBrush(Color.FromArgb(126, 226, 160)))
                using (var ink = new SolidBrush(Color.FromArgb(24, 24, 28)))
                {
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    using (GraphicsPath p = Popup.Round(new RectangleF(1, 1, 30, 30), 7)) g.FillPath(back, p);
                    g.FillPolygon(ink, new[] { new Point(12, 8), new Point(24, 16), new Point(12, 24) });
                }
                return Icon.FromHandle(b.GetHicon());
            }
        }

        // Minimize = gone from the taskbar, leaving a small icon near the clock. The timer keeps running.
        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            if (WindowState != FormWindowState.Minimized || !revealed || restoring) return;
            Hide();
            Notify(new Card
            {
                Title = "Still watching",
                Body = hotkey ? "Press Ctrl + Alt + N or click this card to reopen." : "Open the app again or click this card to reopen.",
                Accent = Color.FromArgb(126, 226, 160), Seconds = 5, Silent = true
            }, null, false, Restore);
        }

        // Ctrl + Alt + N: show or hide the window from any app.
        protected override void OnHandleCreated(EventArgs e) { base.OnHandleCreated(e); hotkey = Native.SetHotkey(Handle); }
        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x0312)
            {
                if (Visible && WindowState != FormWindowState.Minimized) WindowState = FormWindowState.Minimized; else Restore();
                return;
            }
            base.WndProc(ref m);
        }

        public void Restore()
        {
            // While being shown, the window briefly still counts as minimized. Don't hide it again.
            restoring = true;
            try
            {
                WindowState = FormWindowState.Normal;
                Show();
                WindowState = FormWindowState.Normal;
                Native.Reveal(Handle);
            }
            finally { restoring = false; }
        }

        public void StartWatching() { timer.Start(); }
        protected override void OnFormClosed(FormClosedEventArgs e) { timer.Stop(); tray.Visible = false; tray.Dispose(); base.OnFormClosed(e); }

        void Say(string text) { if (status.Text != text) status.Text = text; }

        void Log(string text)
        {
            try
            {
                string path = Path.Combine(dir, "log.txt");
                var info = new FileInfo(path);
                if (info.Exists && info.Length > 500000) info.Delete();
                File.AppendAllText(path, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss ") + text + Environment.NewLine);
            }
            catch { }
        }

        // Raw record of every read, so the cause can be found when something is missed.
        void Trace(Frame f, TextLine[] lines, Detection d, bool full, string cost)
        {
            // Quick reads are only recorded when something changed, to keep the file small.
            string state = d.Screen + "/" + d.Result + " runs=" + d.Runs + " won=" + d.Won;
            if (!full && state == lastTrace) return;
            lastTrace = state;
            uint sum = 17;
            for (int i = 0; i < f.Px.Length; i += 404) sum = unchecked(sum * 31 + f.Px[i]);
            string still = sum == lastSum ? " GAMBAR-SAMA" : "";
            lastSum = sum;
            try
            {
                string path = Path.Combine(dir, "terbaca.txt"), old = Path.Combine(dir, "terbaca-lama.txt");
                var info = new FileInfo(path);
                if (info.Exists && info.Length > 1000000) { File.Delete(old); File.Move(path, old); }
                File.AppendAllText(path, DateTime.Now.ToString("HH:mm:ss.f ") + state + still + " " + cost
                    + (full ? " penuh" : " cepat") + " [" + f.W + "x" + f.H + "] " + Join(lines, " | ") + Environment.NewLine);
            }
            catch { }
        }

        void Tick()
        {
            if (!revealed) { revealed = true; Native.Reveal(Handle); }
            if (wake != null && wake.WaitOne(0)) Restore();
            if (busy || (popup != null && !popup.IsDisposed && popup.Sliding)) return;
            busy = true; timer.Stop();
            try { Look(); }
            catch (Exception ex) { Say("Error while reading the screen: " + ex.Message); Log(ex.ToString()); }
            finally
            {
                busy = false;
                if (!IsDisposed) { timer.Interval = tracker.Pending ? Fast : Slow; timer.Start(); }
            }
        }

        void Look()
        {
            roblox = Native.FindRoblox();
            if (roblox == IntPtr.Zero) { minimizedSince = DateTime.MinValue; Say("Roblox isn't open yet. Waiting for it."); return; }
            if (Native.IsIconic(roblox))
            {
                Say("Roblox is minimized, so its screen can't be read. Restore it, then put other windows on top.");
                if (minimizedSince == DateTime.MinValue) minimizedSince = DateTime.Now;
                if (!minimizedTold && (DateTime.Now - minimizedSince).TotalSeconds > 5)
                {
                    minimizedTold = true;
                    Notify(new Card { Title = "Roblox is minimized", Body = "Its screen can't be read. Restore it, then put other windows on top.", Accent = Orange }, null, false);
                }
                return;
            }
            minimizedSince = DateTime.MinValue; minimizedTold = false;

            long began = watch.ElapsedMilliseconds;
            bool full = began >= nextFull;
            if (full) nextFull = began + FullEvery;
            Frame f = Native.Capture(roblox, full ? Native.Whole : Native.Center);
            if (f == null || f.IsBlack())
            {
                if (full) Say("Roblox is open, but its screen can't be captured yet. Still trying.");
                return;
            }
            long shot = watch.ElapsedMilliseconds;
            TextLine[] lines = ocr(f.Px, f.W, f.H) ?? new TextLine[0];
            Detection d = Detector.Detect(f, lines);
            long done = watch.ElapsedMilliseconds;
            Say(d.Screen == Screen_.End ? "Match end screen is showing." :
                d.Screen == Screen_.Disconnected ? "Roblox disconnected." : "Watching Roblox. Last checked " + DateTime.Now.ToString("HH:mm:ss") + ".");
            Alert a = tracker.Feed(d, done);
            Report(a, tracker.Result, d, "", f);
            if (a == Alert.None && d.Screen == Screen_.End && d.Time != "" && popup != null && !popup.IsDisposed && popup.WaitingForEnd)
                popup.SetDetails(d.Time, d.Waves == "" ? "" : "Wave " + d.Waves, f.ToBitmap());
            Trace(f, lines, d, full, (shot - began) + "+" + (done - shot) + "ms");
        }

        void Report(Alert a, Outcome result, Detection d, string prefix, Frame f)
        {
            if (a == Alert.Disconnected)
            {
                Notify(new Card { Title = "Roblox disconnected", Body = "The connection to the game was lost.", Accent = Orange }, "chord.wav", false);
                Record(prefix + "Disconnected from Roblox");
            }
            if (a != Alert.Finished) return;
            var card = new Card();
            card.Title = prefix + (result == Outcome.Win ? "VICTORY!" : result == Outcome.Loss ? "DEFEAT" : "MATCH OVER");
            card.Body = result == Outcome.Unknown ? "Result couldn't be read" : "Anime Adventures";
            card.Accent = result == Outcome.Win ? Color.FromArgb(126, 226, 160) : result == Outcome.Loss ? Color.FromArgb(255, 138, 138) : Color.FromArgb(150, 195, 255);
            bool fromEnd = d.Screen == Screen_.End;
            if (fromEnd) { card.Left = d.Time; card.Right = d.Waves == "" ? "" : "Wave " + d.Waves; }
            else if (d.Runs >= 0) { card.Left = "Run " + d.Runs; card.Right = d.Won + " won"; }
            card.Picture = f.ToBitmap();
            string info = card.Left + (card.Left != "" && card.Right != "" ? ", " : "") + card.Right;
            Notify(card, result == Outcome.Loss ? "chord.wav" : "tada.wav", !fromEnd);
            Record(card.Title + (info == "" ? "" : "  (" + info + ")"));
        }

        void Record(string text)
        {
            history.Items.Insert(0, DateTime.Now.ToString("HH:mm") + "   " + text);
            Log(text);
        }

        static readonly Color Orange = Color.FromArgb(255, 190, 110);

        public void Notify(Card card, string wav, bool waitingForEnd, Action onCard = null)
        {
            if (popup != null && !popup.IsDisposed) popup.Close();
            IntPtr target = roblox;
            popup = new Popup(card, s, card.Seconds, delegate { Native.BringToFront(target); }, onCard);
            popup.WaitingForEnd = waitingForEnd;
            popup.Show();
            if (!sound.Checked || card.Silent) return;
            try
            {
                string path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "Media", wav ?? "");
                if (wav != null && File.Exists(path)) new SoundPlayer(path).Play(); else SystemSounds.Exclamation.Play();
            }
            catch { }
        }

        // Runs the whole chain (capture, OCR, detection, alert) on the fake window.
        void SelfTest()
        {
            if (busy) return;
            busy = true;
            bool win = nextFakeWin; nextFakeWin = !win;
            var fake = new FakeEnd(win);
            try
            {
                fake.Show();
                var t = new Tracker(); Alert a = Alert.None; Detection d = null; Frame f = null; TextLine[] lines = new TextLine[0];
                for (int i = 0; i < 5 && a == Alert.None; i++)
                {
                    DateTime until = DateTime.Now.AddMilliseconds(400);
                    while (DateTime.Now < until) { Application.DoEvents(); Thread.Sleep(20); }
                    f = Native.Capture(fake.Handle, Native.Whole);
                    if (f == null) continue;
                    lines = ocr(f.Px, f.W, f.H);
                    d = Detector.Detect(f, lines);
                    a = t.Feed(d, watch.ElapsedMilliseconds);
                }
                if (a == Alert.Finished && t.Result == (win ? Outcome.Win : Outcome.Loss)) Report(a, t.Result, d, "Test: ", f);
                else
                {
                    Log("Test failed. Text read: " + Join(lines, " | "));
                    MessageBox.Show(this, "Detection test failed. Text read:\n\n" + Join(lines, "\n"), "Anime Adventures Result Notification");
                }
            }
            catch (Exception ex) { Log(ex.ToString()); MessageBox.Show(this, "Detection test failed:\n" + ex.Message, "Anime Adventures Result Notification"); }
            finally { fake.Dispose(); busy = false; }
        }

        static string Join(TextLine[] lines, string sep)
        {
            var b = new StringBuilder();
            foreach (var l in lines) { if (b.Length > 0) b.Append(sep); b.Append(l.Text); }
            return b.ToString();
        }

        void SaveSample()
        {
            if (busy) return;
            busy = true;
            try
            {
                Frame f = Native.Capture(Native.FindRoblox(), Native.Whole);
                if (f == null) { MessageBox.Show(this, "Couldn't capture the Roblox window. Make sure Roblox is open and not minimized.", "Anime Adventures Result Notification"); return; }
                string name = Path.Combine(dir, "sample-" + DateTime.Now.ToString("yyyyMMdd-HHmmss"));
                using (Bitmap bmp = f.ToBitmap()) bmp.Save(name + ".png", ImageFormat.Png);
                File.WriteAllText(name + ".txt", Join(ocr(f.Px, f.W, f.H), Environment.NewLine));
                Process.Start("explorer.exe", "/select,\"" + name + ".png\"");
            }
            catch (Exception ex) { Log(ex.ToString()); MessageBox.Show(this, "Couldn't save: " + ex.Message, "Anime Adventures Result Notification"); }
            finally { busy = false; }
        }
    }
}
'@

try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing, System.Runtime.WindowsRuntime

    $mutex = New-Object System.Threading.Mutex($false, 'Local\AaNotif')
    $mine = $false
    try { $mine = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $mine = $true }
    $wake = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'Local\AaNotifBuka')
    # Already running (maybe hidden): just show that window.
    if (-not $mine) { [void]$wake.Set(); return }

    Add-Type -TypeDefinition $source -ReferencedAssemblies System.Windows.Forms, System.Drawing -IgnoreWarnings
    [void][AaNotif.Native]::SetProcessDPIAware()
    [System.Windows.Forms.Application]::EnableVisualStyles()

    # --- Built-in Windows OCR ---
    [void][Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
    [void][Windows.Graphics.Imaging.SoftwareBitmap, Windows.Foundation, ContentType = WindowsRuntime]
    [void][Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime]
    [void][Windows.Storage.StorageFile, Windows.Foundation, ContentType = WindowsRuntime]
    [void][Windows.Globalization.Language, Windows.Foundation, ContentType = WindowsRuntime]

    $script:asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } | Select-Object -First 1

    function Wait-WinRt($operation, [type]$type) {
        $task = $script:asTask.MakeGenericMethod($type).Invoke($null, @($operation))
        if (-not $task.Wait(15000)) { throw 'Windows OCR did not respond.' }
        $task.Result
    }

    $script:engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
    if ($null -eq $script:engine) {
        $script:engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage([Windows.Globalization.Language]::new('en-US'))
    }
    if ($null -eq $script:engine) {
        throw 'Windows OCR is not installed. Open Settings > Time & language > Language & region, then add English (United States).'
    }

    $dataDir = Join-Path $env:LOCALAPPDATA 'AANotif'
    $script:tempBmp = Join-Path $dataDir 'frame.bmp'
    $script:viaFile = $false

    # Fallback for when the image can't be passed directly through memory.
    function Get-BitmapViaFile([byte[]]$px, [int]$w, [int]$h) {
        $pin = [System.Runtime.InteropServices.GCHandle]::Alloc($px, 'Pinned')
        try {
            $bmp = New-Object System.Drawing.Bitmap($w, $h, ($w * 4), [System.Drawing.Imaging.PixelFormat]::Format32bppRgb, $pin.AddrOfPinnedObject())
            try { $bmp.Save($script:tempBmp, [System.Drawing.Imaging.ImageFormat]::Bmp) } finally { $bmp.Dispose() }
        } finally { $pin.Free() }
        $file = Wait-WinRt ([Windows.Storage.StorageFile]::GetFileFromPathAsync($script:tempBmp)) ([Windows.Storage.StorageFile])
        $stream = Wait-WinRt ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
        try {
            $decoder = Wait-WinRt ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
            Wait-WinRt ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        } finally { try { ([System.IDisposable]$stream).Dispose() } catch { } }
    }

    $ocr = [AaNotif.OcrFunc] {
        param($px, $w, $h)
        $bitmap = $null
        if (-not $script:viaFile) {
            try {
                $buffer = [System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions]::AsBuffer([byte[]]$px)
                $bitmap = [Windows.Graphics.Imaging.SoftwareBitmap]::CreateCopyFromBuffer($buffer, [Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8, $w, $h)
            } catch { $script:viaFile = $true }
        }
        if ($null -eq $bitmap) { $bitmap = Get-BitmapViaFile $px $w $h }
        $result = Wait-WinRt ($script:engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
        $found = New-Object 'System.Collections.Generic.List[AaNotif.TextLine]'
        foreach ($line in $result.Lines) {
            $l = [double]::MaxValue; $t = [double]::MaxValue; $r = 0.0; $b = 0.0
            foreach ($word in $line.Words) {
                $q = $word.BoundingRect
                $l = [Math]::Min($l, $q.X); $t = [Math]::Min($t, $q.Y)
                $r = [Math]::Max($r, $q.X + $q.Width); $b = [Math]::Max($b, $q.Y + $q.Height)
            }
            if ($r -gt 0) { $found.Add([AaNotif.TextLine]::new($line.Text, [int]$l, [int]$t, [int]($r - $l), [int]($b - $t))) }
        }
        return , $found.ToArray()
    }

    $form = [AaNotif.MainForm]::new($ocr, $dataDir, $wake)
    $form.StartWatching()
    [System.Windows.Forms.Application]::Run($form)
} catch {
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show("Anime Adventures Result Notification couldn't start:`n`n$($_.Exception.Message)", 'Anime Adventures Result Notification')
}
