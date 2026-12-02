param([switch]$StartHidden)

$ErrorActionPreference = 'SilentlyContinue'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Add-Type -ReferencedAssemblies System,System.Windows.Forms,System.Drawing -ErrorAction Stop -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public sealed class SystemUsageSampler
{
    [DllImport("kernel32.dll")]
    private static extern ushort GetActiveProcessorGroupCount();

    [DllImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetSystemTimes(out long idle, out long kernel, out long user);

    private long previousIdle, previousTotal;
    private long previousNetworkTime;
    private Dictionary<string, long[]> previousNetwork = new Dictionary<string, long[]>();
    public bool HasMultipleProcessorGroups { get; private set; }

    public SystemUsageSampler()
    {
        HasMultipleProcessorGroups = GetActiveProcessorGroupCount() > 1;
    }

    public double ReadCpuPercent()
    {
        long idle, kernel, user;
        if (!GetSystemTimes(out idle, out kernel, out user)) return double.NaN;
        long total = kernel + user;
        long elapsed = total - previousTotal;
        // Kernel time includes idle time. Only the delta since the last read is relevant.
        double percent = previousTotal == 0 || elapsed <= 0
            ? double.NaN : 100.0 * (elapsed - (idle - previousIdle)) / elapsed;
        previousTotal = total;
        previousIdle = idle;
        return Math.Max(0, Math.Min(100, percent));
    }

    public double[] ReadNetworkRates()
    {
        long now = Stopwatch.GetTimestamp();
        double elapsed = previousNetworkTime == 0 ? 0 : (now - previousNetworkTime) / (double)Stopwatch.Frequency;
        double received = 0, sent = 0;
        Dictionary<string, long[]> current = new Dictionary<string, long[]>();
        foreach (NetworkInterface adapter in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (adapter.OperationalStatus != OperationalStatus.Up ||
                adapter.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
            try
            {
                IPInterfaceStatistics stats = adapter.GetIPStatistics();
                long[] counters = { stats.BytesReceived, stats.BytesSent };
                current[adapter.Id] = counters;
                long[] previous;
                if (previousNetwork.TryGetValue(adapter.Id, out previous))
                {
                    received += Math.Max(0, counters[0] - previous[0]);
                    sent += Math.Max(0, counters[1] - previous[1]);
                }
            }
            catch (NetworkInformationException) { /* An adapter can disconnect during the read. */ }
        }
        previousNetwork = current;
        previousNetworkTime = now;
        return elapsed > 0 ? new double[] { received / elapsed, sent / elapsed } : new double[] { 0, 0 };
    }
}

public class InstrumentCluster : Form
{
    private static readonly Color Face = Color.FromArgb(15, 13, 11);
    private static readonly Color Tick = Color.FromArgb(239, 222, 186);
    private static readonly Color Soft = Color.FromArgb(180, 161, 129);
    private static readonly Color Phosphor = Color.FromArgb(178, 231, 146);
    private static readonly Color Needle = Color.FromArgb(255, 111, 64);
    private static readonly Color Amber = Color.FromArgb(244, 187, 104);
    private const int ClockIndex = 5, CloseIndex = 6;
    private static readonly RectangleF[] TopControls =
    {
        new RectangleF(24, 10, 76, 28),
        new RectangleF(109, 10, 76, 28),
        new RectangleF(194, 10, 76, 28),
        new RectangleF(279, 10, 76, 28),
        new RectangleF(364, 10, 76, 28),
        new RectangleF(465, 10, 111, 28)
    };
    private static readonly RectangleF CloseButton = new RectangleF(594, 12, 30, 27);
    // Segment order is top, upper right, lower right, bottom, lower left, upper left, middle.
    private static readonly byte[] DigitMasks = { 63, 6, 91, 79, 102, 109, 125, 7, 127, 111 };
    private static readonly RectangleF[] DigitSegments =
    {
        new RectangleF(1.5f, 0, 6, 1.5f), new RectangleF(7.5f, 1.4f, 1.5f, 3.7f),
        new RectangleF(7.5f, 6.1f, 1.5f, 3.7f), new RectangleF(1.5f, 9.7f, 6, 1.5f),
        new RectangleF(0, 6.1f, 1.5f, 3.7f), new RectangleF(0, 1.4f, 1.5f, 3.7f),
        new RectangleF(1.5f, 4.85f, 6, 1.5f)
    };
    private static readonly StringFormat Center = new StringFormat
    {
        Alignment = StringAlignment.Center,
        LineAlignment = StringAlignment.Center
    };

    public bool Locked { get; set; }
    private readonly NeedleMotion cpu = new NeedleMotion();
    private readonly NeedleMotion gpu = new NeedleMotion();
    private readonly NeedleMotion memory = new NeedleMotion();
    private readonly NeedleMotion cpuTemperature = new NeedleMotion();
    private readonly NeedleMotion gpuTemperature = new NeedleMotion();
    private readonly NeedleMotion downloadBar = new NeedleMotion();
    private readonly NeedleMotion uploadBar = new NeedleMotion();
    private readonly Queue<KeyValuePair<double, double>> networkPeaks = new Queue<KeyValuePair<double, double>>();
    private readonly Stopwatch animationClock = Stopwatch.StartNew();
    private readonly Timer animationTimer = new Timer { Interval = 16 };
    private readonly Timer clockTimer = new Timer { Interval = 100 };
    private string clockText = DateTime.Now.ToString("HH:mm:ss", System.Globalization.CultureInfo.InvariantCulture);
    private string vramDetail = "—", memoryDetail = "—";
    private double download = double.NaN, upload = double.NaN;
    private const double MinimumNetworkScale = 32 * 1024;
    private double networkScale = MinimumNetworkScale;
    private readonly ToolTip indicatorTip = new ToolTip { InitialDelay = 450 };
    private int hoverIndex = -1;
    private bool cpuAlert, gpuAlert, memoryAlert, temperatureAlert, batteryAlert;

    public InstrumentCluster()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        FormBorderStyle = FormBorderStyle.None;
        AutoScaleMode = AutoScaleMode.None;
        BackColor = Face;
        MinimumSize = new Size(425, 250);
        ClientSize = new Size(640, 340);
        ShowInTaskbar = false;
        MaximizeBox = false;
        Text = "PC Performance Monitor";
        animationTimer.Tick += AnimateNeedles;
        clockTimer.Tick += delegate { RefreshClock(); };
    }

    public void UpdateReadings(double cpuLoad, double gpuLoad, double memoryLoad,
        double cpuTemp, double gpuTemp, string vramInfo, string memoryInfo,
        double down, double up)
    {
        double now = animationClock.Elapsed.TotalMilliseconds;
        cpu.MoveTo(cpuLoad, now);
        gpu.MoveTo(gpuLoad, now);
        memory.MoveTo(memoryLoad, now);
        cpuTemperature.MoveTo(cpuTemp, now);
        gpuTemperature.MoveTo(gpuTemp, now);
        vramDetail = vramInfo;
        memoryDetail = memoryInfo;
        download = down;
        upload = up;
        cpuAlert = AboveThreshold(cpuLoad, cpuAlert, 90, 85);
        gpuAlert = AboveThreshold(gpuLoad, gpuAlert, 90, 85);
        memoryAlert = AboveThreshold(memoryLoad, memoryAlert, 85, 80);
        temperatureAlert = AboveThreshold(cpuTemp, temperatureAlert, 90, 85) ||
            AboveThreshold(gpuTemp, temperatureAlert, 85, 80);
        batteryAlert = SystemInformation.PowerStatus.PowerLineStatus == PowerLineStatus.Offline;
        UpdateNetworkScale(now);
        if (Visible && HasActiveMotion(now)) animationTimer.Start();
        Invalidate();
    }

    private static bool AboveThreshold(double reading, bool wasLit, double turnOn, double turnOff)
    {
        return reading >= (wasLit ? turnOff : turnOn);
    }

    private bool HasActiveMotion(double now)
    {
        return cpu.IsMoving(now) || gpu.IsMoving(now) || memory.IsMoving(now) ||
            cpuTemperature.IsMoving(now) || gpuTemperature.IsMoving(now) ||
            downloadBar.IsMoving(now) || uploadBar.IsMoving(now);
    }

    private void UpdateNetworkScale(double now)
    {
        // Hold recent peaks on a shared scale so one direction can be compared with the other.
        double down = double.IsNaN(download) || double.IsInfinity(download) ? 0 : download;
        double up = double.IsNaN(upload) || double.IsInfinity(upload) ? 0 : upload;
        networkPeaks.Enqueue(new KeyValuePair<double, double>(now, Math.Max(down, up)));
        while (networkPeaks.Peek().Key < now - 8000) networkPeaks.Dequeue();
        double peak = MinimumNetworkScale;
        foreach (KeyValuePair<double, double> sample in networkPeaks)
            peak = Math.Max(peak, sample.Value);
        networkScale = MinimumNetworkScale;
        while (networkScale < peak) networkScale *= 2;
        downloadBar.MoveTo(down / networkScale, now);
        uploadBar.MoveTo(up / networkScale, now);
    }

    public static string FormatRate(double bytes)
    {
        const double kb = 1024, mb = kb * 1024, gb = mb * 1024;
        if (double.IsNaN(bytes) || double.IsInfinity(bytes)) return "—";
        if (bytes >= gb) return (bytes / gb).ToString("N1") + " GB/s";
        if (bytes >= mb) return (bytes / mb).ToString("N1") + " MB/s";
        if (bytes >= kb) return (bytes / kb).ToString("N1") + " KB/s";
        return bytes.ToString("N0") + " B/s";
    }

    private void AnimateNeedles(object sender, EventArgs e)
    {
        if (Visible) Invalidate();
        if (!Visible || !HasActiveMotion(animationClock.Elapsed.TotalMilliseconds))
            animationTimer.Stop();
    }

    private void RefreshClock()
    {
        string localTime = DateTime.Now.ToString("HH:mm:ss", System.Globalization.CultureInfo.InvariantCulture);
        if (clockText == localTime) return;
        clockText = localTime;
        RectangleF bounds = TopControls[ClockIndex];
        PointF offset = Offset;
        float scale = ScaleFactor;
        Invalidate(Rectangle.Ceiling(new RectangleF(offset.X + bounds.X * scale - 1,
            offset.Y + bounds.Y * scale - 1, bounds.Width * scale + 2, bounds.Height * scale + 2)));
    }

    protected override void OnVisibleChanged(EventArgs e)
    {
        base.OnVisibleChanged(e);
        if (animationTimer == null || clockTimer == null) return;
        if (Visible)
        {
            if (HasActiveMotion(animationClock.Elapsed.TotalMilliseconds)) animationTimer.Start();
            RefreshClock();
            clockTimer.Start();
        }
        else
        {
            animationTimer.Stop();
            clockTimer.Stop();
        }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            animationTimer.Dispose();
            clockTimer.Dispose();
            indicatorTip.Dispose();
        }
        base.Dispose(disposing);
    }

    private sealed class NeedleMotion
    {
        private const double Duration = 340;
        private double startValue;
        private double startTime;
        public double Target { get; private set; }

        public NeedleMotion() { Target = double.NaN; }

        public void MoveTo(double target, double now)
        {
            if (Target.Equals(target)) return;
            // When a fresh sample arrives partway through a sweep, continue from the current angle.
            startValue = double.IsNaN(Target) ? 0 : At(now);
            startTime = now;
            Target = target;
        }

        public bool IsMoving(double now)
        {
            return !double.IsNaN(Target) && startValue != Target && now < startTime + Duration;
        }

        public double At(double now)
        {
            if (!IsMoving(now)) return Target;
            double t = Math.Max(0, (now - startTime) / Duration);
            double eased = t * t * (3 - 2 * t);
            return startValue + (Target - startValue) * eased;
        }
    }

    // The artwork uses one set of coordinates. The instrument faces stay circular.
    private float ScaleFactor { get { return Math.Min(ClientSize.Width / 640f, ClientSize.Height / 340f); } }
    private PointF Offset
    {
        get { return new PointF((ClientSize.Width - 640 * ScaleFactor) / 2,
            (ClientSize.Height - 340 * ScaleFactor) / 2); }
    }

    private PointF ToArtwork(Point point)
    {
        PointF offset = Offset;
        return new PointF((point.X - offset.X) / ScaleFactor, (point.Y - offset.Y) / ScaleFactor);
    }

    protected override CreateParams CreateParams
    {
        get
        {
            CreateParams parameters = base.CreateParams;
            parameters.Style |= 0x00040000; // WS_THICKFRAME enables Windows' resize loop.
            return parameters;
        }
    }

    protected override void WndProc(ref Message message)
    {
        if (message.Msg == 0x83) // WM_NCCALCSIZE: let the artwork fill the whole window.
        {
            message.Result = IntPtr.Zero;
            return;
        }
        base.WndProc(ref message);
        // Use Windows' native hit testing so edges and corners resize even during a fast drag.
        if (message.Msg != 0x84 || message.Result.ToInt64() != 1) return;
        long location = message.LParam.ToInt64();
        Point point = PointToClient(new Point((short)(location & 0xffff), (short)((location >> 16) & 0xffff)));
        if (Locked) return;
        int edge = Math.Max(7, (int)Math.Ceiling(7 * ScaleFactor));
        bool left = point.X < edge, right = point.X >= ClientSize.Width - edge;
        bool top = point.Y < edge, bottom = point.Y >= ClientSize.Height - edge;
        if ((right && bottom) || (point.X >= ClientSize.Width - 17 && point.Y >= ClientSize.Height - 17))
            message.Result = (IntPtr)17;
        else if (left && bottom) message.Result = (IntPtr)16;
        else if (right && top) message.Result = (IntPtr)14;
        else if (left && top) message.Result = (IntPtr)13;
        else if (bottom) message.Result = (IntPtr)15;
        else if (top) message.Result = (IntPtr)12;
        else if (right) message.Result = (IntPtr)11;
        else if (left) message.Result = (IntPtr)10;
        else
        {
            PointF artwork = ToArtwork(point);
            if (artwork.Y < 47 && TopControlAt(artwork) < 0) message.Result = (IntPtr)2;
        }
    }

    private static int TopControlAt(PointF point)
    {
        if (CloseButton.Contains(point)) return CloseIndex;
        for (int i = 0; i < TopControls.Length; i++)
            if (TopControls[i].Contains(point)) return i;
        return -1;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        UpdateHover(TopControlAt(ToArtwork(e.Location)));
    }

    protected override void OnMouseLeave(EventArgs e)
    {
        base.OnMouseLeave(e);
        UpdateHover(-1);
    }

    private void UpdateHover(int index)
    {
        if (index == hoverIndex) return;
        hoverIndex = index;
        Cursor = index == CloseIndex ? Cursors.Hand : Cursors.Default;
        string tip;
        switch (index)
        {
            case 0: tip = "CPU load: lights up at 90%."; break;
            case 1: tip = "GPU load: lights up at 90%."; break;
            case 2: tip = "Memory: lights up at 85% used."; break;
            case 3: tip = "Temperature: lights up at 90°C CPU or 85°C GPU when a sensor is available."; break;
            case 4: tip = "Battery power: lights up whenever AC power is unplugged."; break;
            case ClockIndex:
                tip = "Local time in 24-hour format.";
                break;
            default: tip = null; break;
        }
        indicatorTip.Hide(this);
        indicatorTip.SetToolTip(this, tip);
        Invalidate();
    }

    protected override void OnMouseClick(MouseEventArgs e)
    {
        base.OnMouseClick(e);
        if (e.Button == MouseButtons.Left && TopControlAt(ToArtwork(e.Location)) == CloseIndex) Hide();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
        PointF offset = Offset;
        GraphicsState state = g.Save();
        g.TranslateTransform(offset.X, offset.Y);
        g.ScaleTransform(ScaleFactor, ScaleFactor);

        Bezel(g, new RectangleF(2, 2, 636, 336), 19,
            Color.FromArgb(57, 49, 39), Color.FromArgb(24, 21, 17), Color.FromArgb(117, 98, 70));
        Bezel(g, new RectangleF(7, 42, 626, 231), 26,
            Color.FromArgb(22, 18, 14), Color.FromArgb(61, 52, 40), Color.FromArgb(88, 74, 55));
        Bezel(g, new RectangleF(15, 47, 610, 222), 25,
            Color.FromArgb(10, 9, 8), Color.FromArgb(28, 24, 19), Color.FromArgb(55, 46, 35));
        DrawFastener(g, 30, 65);
        DrawFastener(g, 610, 65);
        DrawFastener(g, 30, 250);
        DrawFastener(g, 610, 250);
        DrawStatusLamp(g, TopControls[0], "CPU", cpuAlert, Amber);
        DrawStatusLamp(g, TopControls[1], "GPU", gpuAlert, Amber);
        DrawStatusLamp(g, TopControls[2], "MEM", memoryAlert, Amber);
        DrawStatusLamp(g, TopControls[3], "TEMP", temperatureAlert, Needle);
        DrawStatusLamp(g, TopControls[4], "BATT", batteryAlert, Amber);
        DrawClock(g);
        if (hoverIndex == CloseIndex)
            Bezel(g, CloseButton, 5, Color.FromArgb(77, 49, 43), Color.FromArgb(57, 37, 35), Color.FromArgb(112, 68, 57));
        DrawText(g, "×", "Segoe UI", 21, FontStyle.Regular, Soft, 609, 24);

        double now = animationClock.Elapsed.TotalMilliseconds;
        DrawDial(g, 142, 158, 102, "CPU", cpu.Target, cpu.At(now));
        DrawDial(g, 498, 158, 102, "GPU", gpu.Target, gpu.At(now), vramDetail);
        DrawDial(g, 320, 121, 66, "MEMORY", memory.Target, memory.At(now), memoryDetail);
        DrawTemperatureGauge(g, now);

        Bezel(g, new RectangleF(25, 276, 590, 55), 8,
            Color.FromArgb(9, 16, 10), Color.FromArgb(22, 31, 16), Color.FromArgb(102, 91, 59));
        using (Pen divider = new Pen(Color.FromArgb(62, 70, 42)))
            g.DrawLine(divider, 320, 284, 320, 313);
        DrawText(g, "↓ DOWNLOAD", "Bahnschrift", 11, FontStyle.Bold, Tick, 84, 289);
        DrawText(g, FormatRate(download), "Consolas", 15, FontStyle.Bold, Phosphor, 244, 289, 113);
        DrawText(g, "↑ UPLOAD", "Bahnschrift", 11, FontStyle.Bold, Tick, 378, 289);
        DrawText(g, FormatRate(upload), "Consolas", 15, FontStyle.Bold, Amber, 539, 289, 113);
        DrawNetworkBar(g, 41, 300, downloadBar.At(now), Phosphor);
        DrawNetworkBar(g, 337, 300, uploadBar.At(now), Amber);
        DrawText(g, "FULL SCALE " + FormatRate(networkScale), "Consolas", 9, FontStyle.Regular, Soft, 320, 322);
        g.Restore(state);

        if (!Locked)
            using (Pen grip = new Pen(Soft))
                for (int length = 4; length <= 12; length += 4)
                    g.DrawLine(grip, ClientSize.Width - 3 - length, ClientSize.Height - 3,
                        ClientSize.Width - 3, ClientSize.Height - 3 - length);
    }

    private static void DrawStatusLamp(Graphics g, RectangleF bounds, string label, bool lit, Color signal)
    {
        Bezel(g, bounds, 4, Color.FromArgb(15, 12, 9), Color.FromArgb(47, 39, 28), Color.FromArgb(82, 67, 49));
        RectangleF lens = RectangleF.Inflate(bounds, -3, -3);
        Bezel(g, lens, 2, lit ? Color.FromArgb(signal.R / 3, signal.G / 3, signal.B / 3) : Color.FromArgb(26, 22, 17),
            Color.FromArgb(19, 15, 11), lit ? signal : Color.FromArgb(56, 46, 34));
        using (Brush bulb = new SolidBrush(lit ? signal : Color.FromArgb(85, 68, 45)))
            g.FillEllipse(bulb, bounds.Left + 11, bounds.Top + 11, 6, 6);
        DrawText(g, label, "Bahnschrift", 11, FontStyle.Bold, lit ? signal : Soft, bounds.Left + 43, bounds.Top + 14);
    }

    private void DrawClock(Graphics g)
    {
        RectangleF bounds = TopControls[ClockIndex];
        Bezel(g, bounds, 4, Color.FromArgb(18, 12, 8),
            Color.FromArgb(36, 24, 13), Color.FromArgb(116, 87, 49));
        DrawText(g, "TIME", "Bahnschrift", 8, FontStyle.Bold, Soft, bounds.Left + bounds.Width / 2, bounds.Top + 7);
        float x = bounds.Left + 17, y = bounds.Top + 13;
        using (Brush on = new SolidBrush(Amber))
        using (Brush off = new SolidBrush(Color.FromArgb(56, 36, 18)))
        {
            foreach (char character in clockText)
            {
                if (character == ':')
                {
                    g.FillRectangle(on, x, y + 2.5f, 1.5f, 1.5f);
                    g.FillRectangle(on, x, y + 7.2f, 1.5f, 1.5f);
                    x += 5;
                    continue;
                }
                byte mask = DigitMasks[character - '0'];
                for (int i = 0; i < DigitSegments.Length; i++)
                {
                    RectangleF segment = DigitSegments[i];
                    g.FillRectangle((mask & (1 << i)) != 0 ? on : off,
                        x + segment.X, y + segment.Y, segment.Width, segment.Height);
                }
                x += 11.5f;
            }
        }
    }

    private static void DrawFastener(Graphics g, float x, float y)
    {
        using (Brush rim = new SolidBrush(Color.FromArgb(95, 83, 65)))
            g.FillEllipse(rim, x - 4, y - 4, 8, 8);
        using (Brush head = new SolidBrush(Color.FromArgb(48, 41, 32)))
            g.FillEllipse(head, x - 3, y - 3, 6, 6);
        using (Pen slot = new Pen(Face)) g.DrawLine(slot, x - 2, y - 1.5f, x + 2, y + 1.5f);
    }

    private static void DrawNetworkBar(Graphics g, float x, float y, double fraction, Color color)
    {
        const int count = 20;
        const float width = 260, height = 10, gap = 2.4f;
        float step = (width + gap) / count;
        float segmentWidth = step - gap;
        double filled = double.IsNaN(fraction) ? 0 : Math.Max(0, Math.Min(1, fraction)) * count;
        RectangleF bounds = new RectangleF(x, y, width, height);
        using (Brush dark = new SolidBrush(Color.FromArgb(44, 53, 32)))
        using (LinearGradientBrush glow = new LinearGradientBrush(bounds, color,
            Color.FromArgb(color.R / 2, color.G / 2, color.B / 2), 90f))
        {
            for (int i = 0; i < count; i++)
            {
                float position = x + i * step;
                g.FillRectangle(dark, position, y, segmentWidth, height);
                double segmentFill = Math.Min(1, filled - i);
                if (segmentFill > 0)
                    g.FillRectangle(glow, position, y, Math.Max(1, (float)segmentFill * segmentWidth), height);
            }
        }
    }

    private static void Bezel(Graphics g, RectangleF bounds, float radius, Color top, Color bottom, Color edge)
    {
        using (GraphicsPath path = new GraphicsPath())
        {
            float d = radius * 2;
            path.AddArc(bounds.Left, bounds.Top, d, d, 180, 90);
            path.AddArc(bounds.Right - d, bounds.Top, d, d, 270, 90);
            path.AddArc(bounds.Right - d, bounds.Bottom - d, d, d, 0, 90);
            path.AddArc(bounds.Left, bounds.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            using (LinearGradientBrush fill = new LinearGradientBrush(bounds, top, bottom, 90f))
                g.FillPath(fill, path);
            using (Pen outline = new Pen(edge)) g.DrawPath(outline, path);
        }
    }

    private static void DrawText(Graphics g, string text, string family, float size, FontStyle style,
        Color color, float x, float y, float maxWidth = float.PositiveInfinity)
    {
        using (Font font = new Font(family, size, style, GraphicsUnit.Pixel))
        using (Brush brush = new SolidBrush(color))
        {
            PointF center = new PointF(x, y);
            float width = float.IsPositiveInfinity(maxWidth) ? 0 : g.MeasureString(text, font).Width;
            if (width <= maxWidth)
                g.DrawString(text, font, brush, center, Center);
            else
                using (Font fitted = new Font(family, size * maxWidth / width, style, GraphicsUnit.Pixel))
                    g.DrawString(text, fitted, brush, center, Center);
        }
    }

    private static PointF Polar(float x, float y, float radius, float degrees)
    {
        double radians = degrees * Math.PI / 180;
        return new PointF(x + (float)Math.Cos(radians) * radius, y + (float)Math.Sin(radians) * radius);
    }

    private void DrawTemperatureGauge(Graphics g, double now)
    {
        const float x = 320, y = 242, radius = 31, start = 207, sweep = 126;
        bool hasCpu = !double.IsNaN(cpuTemperature.Target);
        bool hasGpu = !double.IsNaN(gpuTemperature.Target);
        Bezel(g, new RectangleF(253, 191, 134, 70), 8,
            Color.FromArgb(17, 14, 10), Color.FromArgb(32, 26, 17), Color.FromArgb(96, 78, 52));
        DrawText(g, "TEMP", "Bahnschrift", 10, FontStyle.Bold, Soft, x, 201);
        DrawText(g, "C", "Bahnschrift", 13, FontStyle.Bold, Phosphor, 276, 228);
        DrawText(g, "H", "Bahnschrift", 13, FontStyle.Bold, Needle, 364, 228);

        using (Pen track = new Pen(Color.FromArgb(106, 88, 59), 1))
        using (Pen tick = new Pen(Tick, 1.2f))
        using (Pen hot = new Pen(Needle, 1.5f))
        {
            g.DrawArc(track, x - radius, y - radius, 2 * radius, 2 * radius, start, sweep);
            for (int i = 0; i <= 8; i++)
            {
                float angle = start + sweep * i / 8;
                int length = i % 2 == 0 ? 5 : 3;
                g.DrawLine(i >= 7 ? hot : tick, Polar(x, y, radius, angle), Polar(x, y, radius - length, angle));
            }
        }

        // The two needles have different lengths so both colors remain visible at the same reading.
        double[] readings = { gpuTemperature.At(now), cpuTemperature.At(now) };
        Color[] colors = { Needle, Phosphor };
        for (int i = 0; i < readings.Length; i++)
        {
            if (double.IsNaN(readings[i])) continue;
            double fraction = Math.Max(0, Math.Min(110, readings[i])) / 110;
            float angle = start + (float)(sweep * fraction);
            float length = i == 1 && hasGpu ? 20 : 26;
            using (Pen needle = new Pen(colors[i], 2))
            {
                needle.EndCap = LineCap.Round;
                g.DrawLine(needle, new PointF(x, y), Polar(x, y, length, angle));
            }
        }
        using (Brush hub = new SolidBrush(Color.FromArgb(126, 104, 73)))
            g.FillEllipse(hub, x - 3, y - 3, 6, 6);

        if (hasCpu)
            DrawText(g, "CPU " + cpuTemperature.Target.ToString("0") + "°C", "Consolas", 11, FontStyle.Bold, Phosphor, hasGpu ? 288 : x, 252);
        if (hasGpu)
            DrawText(g, "GPU " + gpuTemperature.Target.ToString("0") + "°C", "Consolas", 11, FontStyle.Bold, Needle, hasCpu ? 352 : x, 252);
        if (!hasCpu && !hasGpu)
            DrawText(g, "—", "Consolas", 11, FontStyle.Bold, Soft, x, 252);
    }

    private static void DrawDial(Graphics g, float x, float y, float radius, string title, double reading, double needleValue, string detail = null)
    {
        bool small = radius < 70;
        RectangleF rim = new RectangleF(x - radius, y - radius, radius * 2, radius * 2);
        RectangleF face = RectangleF.Inflate(rim, -5, -5);
        RectangleF lip = RectangleF.Inflate(rim, -1, -1);
        using (LinearGradientBrush metal = new LinearGradientBrush(rim,
            Color.FromArgb(168, 140, 101), Color.FromArgb(42, 33, 24), 105f))
            g.FillEllipse(metal, rim);
        using (Pen shadow = new Pen(Color.FromArgb(38, 30, 21))) g.DrawEllipse(shadow, lip);
        using (LinearGradientBrush dialFace = new LinearGradientBrush(face,
            Color.FromArgb(37, 32, 25), Color.FromArgb(11, 10, 8), 90f))
            g.FillEllipse(dialFace, face);
        using (Pen outline = new Pen(Color.FromArgb(105, 86, 58))) g.DrawEllipse(outline, face);

        const float start = 140, sweep = 260;
        float tickRadius = radius - 11;
        using (Pen major = new Pen(Tick, small ? 1.2f : 1.65f))
        using (Pen minor = new Pen(Color.FromArgb(150, 120, 82)))
        using (Pen red = new Pen(Needle, 2))
        {
            float arcRadius = radius - 8;
            g.DrawArc(red, x - arcRadius, y - arcRadius, arcRadius * 2, arcRadius * 2, start + sweep * 0.85f, sweep * 0.15f);
            int segments = small ? 10 : 50;
            for (int i = 0; i <= segments; i++)
            {
                float angle = start + sweep * i / segments;
                bool majorTick = i % (small ? 2 : 5) == 0;
                float length = majorTick ? (small ? 7 : 10) : (small ? 3 : 5);
                g.DrawLine(majorTick ? major : minor, Polar(x, y, tickRadius, angle), Polar(x, y, tickRadius - length, angle));
                if (i % (small ? 5 : 10) == 0)
                {
                    PointF number = Polar(x, y, tickRadius - (small ? 15 : 22), angle);
                    string label = (100 * i / segments).ToString();
                    DrawText(g, label, "Bahnschrift", small ? 9 : 15, FontStyle.Bold, Tick, number.X, number.Y);
                }
            }
        }

        bool valid = !Double.IsNaN(reading);
        if (valid)
        {
            float angle = start + sweep * (float)Math.Max(0, Math.Min(100, needleValue)) / 100;
            PointF[] points = new PointF[] {
                Polar(x, y, radius - (small ? 15 : 17), angle),
                Polar(x, y, small ? 2 : 4, angle + 90),
                Polar(x, y, small ? 8 : 12, angle + 180),
                Polar(x, y, small ? 2 : 4, angle - 90)
            };
            using (Brush brush = new SolidBrush(Needle)) g.FillPolygon(brush, points);
        }
        int hub = small ? 5 : 8;
        using (Brush brush = new SolidBrush(Color.FromArgb(135, 110, 75)))
            g.FillEllipse(brush, x - hub, y - hub, hub * 2, hub * 2);
        using (Brush brush = new SolidBrush(Color.FromArgb(41, 33, 23)))
            g.FillEllipse(brush, x - hub + 1.5f, y - hub + 1.5f, hub * 2 - 3, hub * 2 - 3);
        DrawText(g, title, "Bahnschrift", small ? 10 : 15,
            FontStyle.Bold, Amber, x, y + (small ? 13 : 16));
        if (!small)
            Bezel(g, new RectangleF(x - 28, y + 29, 56, 26), 4,
                Color.FromArgb(9, 14, 7), Color.FromArgb(21, 29, 14), Color.FromArgb(68, 63, 41));
        DrawText(g, valid ? reading.ToString("0") + "%" : "—", "Consolas", small ? 15 : 21,
            FontStyle.Bold, Phosphor, x, y + (small ? 27 : 42), small ? 50 : 52);
        if (detail != null)
            DrawText(g, detail, "Consolas", 11, FontStyle.Bold, Tick, x,
                y + (small ? 42 : 66), small ? 75 : 118);
    }
}
'@

[System.Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object InstrumentCluster
$form.StartPosition = 'Manual'
$area = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$form.Location = [Drawing.Point]::new(($area.Right - $form.Width - 18), ($area.Bottom - $form.Height - 18))
$form.TopMost = $true
$form.Opacity = 0.96

$tray = New-Object Windows.Forms.NotifyIcon
$tray.Icon = [Drawing.SystemIcons]::Application
$tray.Text = 'PC Performance Monitor'
$tray.Visible = $true

$menu = New-Object Windows.Forms.ContextMenuStrip
$showItem = $menu.Items.Add('Show / Hide')
$topItem = $menu.Items.Add('Always on Top')
$topItem.Checked = $true
$lockItem = $menu.Items.Add('Lock Position and Size')
$opacityMenu = New-Object Windows.Forms.ToolStripMenuItem('Opacity')
foreach ($pct in @(100,90,80,70)) {
    $op = $opacityMenu.DropDownItems.Add("$pct%")
    $op.Tag = $pct
    $op.Add_Click({ param($sender, $eventArgs) $form.Opacity = ([double]$sender.Tag / 100) })
}
[void]$menu.Items.Add($opacityMenu)
[void]$menu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
$exitItem = $menu.Items.Add('Exit')
$tray.ContextMenuStrip = $menu

$showItem.Add_Click({ if ($form.Visible) { $form.Hide() } else { $form.Show(); $form.Activate() } })
$tray.Add_DoubleClick({ if ($form.Visible) { $form.Hide() } else { $form.Show(); $form.Activate() } })
$topItem.Add_Click({ $topItem.Checked = -not $topItem.Checked; $form.TopMost = $topItem.Checked })
$lockItem.Add_Click({
    $lockItem.Checked = -not $lockItem.Checked
    $form.Locked = $lockItem.Checked
    $form.Invalidate()
})
$exitItem.Add_Click({
    $tray.Visible = $false
    $uiTimer.Stop()
    $form.Dispose()
    [Windows.Forms.Application]::Exit()
})
$form.Add_FormClosing({ if ($_.CloseReason -eq 'UserClosing') { $_.Cancel=$true; $form.Hide() } })

$sampleScript = @'
param($systemUsage)
$ErrorActionPreference = 'SilentlyContinue'
$cpu = if ($systemUsage.HasMultipleProcessorGroups) {
    $cpuPerf = Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'"
    if ($cpuPerf) { [double]$cpuPerf.PercentProcessorTime } else { [double]::NaN }
} else {
    $systemUsage.ReadCpuPercent()
}
$rates = $systemUsage.ReadNetworkRates()
$os = Get-CimInstance Win32_OperatingSystem

$memTotal = [double]$os.TotalVisibleMemorySize * 1KB
$memUsed = $memTotal - ([double]$os.FreePhysicalMemory * 1KB)
$memPct = if ($memTotal) { 100 * $memUsed / $memTotal } else { 0 }

$cpuTemp = $null
$thermal = Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature
$validTemps = @($thermal | ForEach-Object { ([double]$_.CurrentTemperature / 10) - 273.15 } | Where-Object { $_ -gt 0 -and $_ -lt 115 })
if ($validTemps.Count) { $cpuTemp = ($validTemps | Measure-Object -Maximum).Maximum }

$gpu = [double]::NaN; $gpuTemp = $null; $vramUsed = $null; $vramTotal = $null
$line = $null
$nvidia = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
if ($nvidia) {
    $line = & $nvidia.Source --query-gpu=utilization.gpu,temperature.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>$null | Select-Object -First 1
}
if ($line) {
    $parts = $line -split ','
    $gpu = [double]$parts[0]; $gpuTemp = [double]$parts[1]
    $vramUsed = [double]$parts[2] * 1MB; $vramTotal = [double]$parts[3] * 1MB
} else {
    $gpuSamples = (Get-Counter '\GPU Engine(*)\Utilization Percentage' -MaxSamples 1).CounterSamples
    $gpu = if ($gpuSamples) { [double](($gpuSamples | Where-Object { $_.InstanceName -match 'engtype_3D' } | Measure-Object CookedValue -Sum).Sum) } else { [double]::NaN }
    $adapter = Get-CimInstance Win32_VideoController -Property AdapterRAM | Sort-Object AdapterRAM -Descending | Select-Object -First 1
    $vramTotal = [double]$adapter.AdapterRAM
    $memSamples = (Get-Counter '\GPU Adapter Memory(*)\Dedicated Usage' -MaxSamples 1).CounterSamples
    $vramUsed = [double](($memSamples | Measure-Object CookedValue -Sum).Sum)
}

[pscustomobject]@{
    CPU=$cpu; GPU=[Math]::Min(100,[Math]::Max(0,$gpu))
    Memory=[Math]::Min(100,[Math]::Max(0,$memPct))
    MemoryUsed=$memUsed; MemoryTotal=$memTotal
    Download=$rates[0]; Upload=$rates[1]; CpuTemp=$cpuTemp; GpuTemp=$gpuTemp
    VramUsed=$vramUsed; VramTotal=$vramTotal
}
'@

$runspacePool = [RunspaceFactory]::CreateRunspacePool(1,1)
$runspacePool.Open()
$systemUsage = [SystemUsageSampler]::new()
$script:sampler = $null
$script:sampleHandle = $null

function Start-Sample {
    $script:sampler = [PowerShell]::Create()
    $script:sampler.RunspacePool = $runspacePool
    [void]$script:sampler.AddScript($sampleScript).AddArgument($systemUsage)
    $script:sampleHandle = $script:sampler.BeginInvoke()
}

$uiTimer = New-Object Windows.Forms.Timer
$uiTimer.Interval = 50
$sampleClock = [Diagnostics.Stopwatch]::StartNew()
$script:nextSample = 0L
$uiTimer.Add_Tick({
    if (-not $script:sampler) {
        if ($sampleClock.ElapsedMilliseconds -ge $script:nextSample) {
            $script:nextSample = $sampleClock.ElapsedMilliseconds + 500
            Start-Sample
        }
        return
    }
    if (-not $script:sampleHandle.IsCompleted) { return }
    $result = @($script:sampler.EndInvoke($script:sampleHandle)) | Select-Object -Last 1
    $script:sampler.Dispose(); $script:sampler=$null; $script:sampleHandle=$null
    if ($result) {
        $cpuTemperature = if ($null -ne $result.CpuTemp) { [double]$result.CpuTemp } else { [double]::NaN }
        $gpuTemperature = if ($null -ne $result.GpuTemp) { [double]$result.GpuTemp } else { [double]::NaN }
        $vramText = if ([double]$result.VramTotal -gt 0) { '{0:0.#}/{1:0.#} GB VRAM' -f ([double]$result.VramUsed/1GB),([double]$result.VramTotal/1GB) } else { 'VRAM unavailable' }
        $memoryText = '{0:0.#}/{1:0.#} GB' -f ([double]$result.MemoryUsed/1GB),([double]$result.MemoryTotal/1GB)
        $form.UpdateReadings($result.CPU, $result.GPU, $result.Memory, $cpuTemperature, $gpuTemperature,
            $vramText, $memoryText, $result.Download, $result.Upload)
        $down = [InstrumentCluster]::FormatRate($result.Download)
        $cpuTray = if ([double]::IsNaN($result.CPU)) { '—' } else { '{0:N0}%' -f $result.CPU }
        $tray.Text = ('CPU {0}  RAM {1:N0}%  ↓{2}' -f $cpuTray,$result.Memory,$down)
    }
})

$form.Add_Shown({ $uiTimer.Start() })
if ($StartHidden) { $form.Add_Shown({ $form.Hide() }) }
try {
    [Windows.Forms.Application]::Run($form)
} finally {
    $tray.Dispose()
    $uiTimer.Dispose()
    if ($script:sampler) { $script:sampler.Dispose() }
    $runspacePool.Dispose()
}

