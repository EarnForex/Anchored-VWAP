// -------------------------------------------------------------------------------
//   Anchored VWAP with a movable anchor line and standard deviation bands.
//   Anchor can be set N bars back or to the start of a selected period
//   (day, week, month, year).
//
//   Version 1.00
//   Copyright 2026, EarnForex.com
//   https://www.earnforex.com/indicators/Anchored-VWAP/
// -------------------------------------------------------------------------------

using System;
using cAlgo.API;

namespace cAlgo
{
    public enum AnchorMode
    {
        BarsBack,    // N bars back
        PeriodStart  // Start of period
    }

    public enum AnchorPeriodType
    {
        Day,
        Week,
        Month,
        Year
    }

    public enum VwapPriceType
    {
        Typical,    // (H + L + C) / 3
        Weighted,   // (H + L + 2*C) / 4
        Median,     // (H + L) / 2
        Close,
        Open
    }

    [Indicator(IsOverlay = true, AccessRights = AccessRights.None)]
    public class AnchoredVWAP : Indicator
    {
        // ----- Parameters: Anchor
        [Parameter("Anchor mode", Group = "Anchor", DefaultValue = AnchorMode.BarsBack)]
        public AnchorMode AnchorModeInput { get; set; }

        [Parameter("Bars back (N Bars Back mode)", Group = "Anchor", DefaultValue = 100, MinValue = 1)]
        public int BarsBack { get; set; }

        [Parameter("Period type (Start of Period mode)", Group = "Anchor", DefaultValue = AnchorPeriodType.Day)]
        public AnchorPeriodType AnchorPeriodTypeInput { get; set; }

        [Parameter("Auto-update anchor on new bar/period", Group = "Anchor", DefaultValue = true)]
        public bool AutoUpdate { get; set; }

        // ----- Parameters: VWAP
        [Parameter("Price type", Group = "VWAP", DefaultValue = VwapPriceType.Typical)]
        public VwapPriceType PriceTypeInput { get; set; }

        [Parameter("Show SD band", Group = "VWAP", DefaultValue = true)]
        public bool ShowBand { get; set; }

        [Parameter("SD multiplier", Group = "VWAP", DefaultValue = 2.0, MinValue = 0)]
        public double SDMultiplier { get; set; }

        // ----- Parameters: Anchor line
        [Parameter("Anchor line color", Group = "Anchor line", DefaultValue = "DodgerBlue")]
        public Color AnchorLineColor { get; set; }

        [Parameter("Anchor line style", Group = "Anchor line", DefaultValue = LineStyle.Lines)]
        public LineStyle AnchorLineStyleInput { get; set; }

        [Parameter("Anchor line width", Group = "Anchor line", DefaultValue = 1, MinValue = 1)]
        public int AnchorLineWidth { get; set; }

        // ----- Parameters: Notifications
        [Parameter("Alert: price crosses VWAP", Group = "Notifications", DefaultValue = false)]
        public bool AlertOnVWAPCross { get; set; }

        [Parameter("Alert: price leaves SD band", Group = "Notifications", DefaultValue = false)]
        public bool AlertOnBandExit { get; set; }

        [Parameter("Alert: price returns within SD band", Group = "Notifications", DefaultValue = false)]
        public bool AlertOnBandReturn { get; set; }

        [Parameter("Enable Native Alerts", Group = "Notifications", DefaultValue = true)]
        public bool EnableNativeAlerts { get; set; }

        [Parameter("Enable Sound Alerts", Group = "Notifications", DefaultValue = false)]
        public bool EnableSoundAlerts { get; set; }

        [Parameter("Sound Type", Group = "Notifications", DefaultValue = SoundType.Announcement)]
        public SoundType AlertSoundType { get; set; }

        [Parameter("Enable Email Alerts", Group = "Notifications", DefaultValue = false)]
        public bool EnableEmailAlerts { get; set; }

        [Parameter("Email Address", Group = "Notifications", DefaultValue = "")]
        public string EmailAddress { get; set; }

        // ----- Parameters: Misc
        [Parameter("Chart object prefix", Group = "Misc", DefaultValue = "AVWAP_")]
        public string ObjectPrefix { get; set; }

        // ----- Outputs (visible plots)
        [Output("VWAP", LineColor = "Red", Thickness = 2, PlotType = PlotType.Line)]
        public IndicatorDataSeries VWAPSeries { get; set; }

        [Output("Upper SD Band", LineColor = "DarkOrange", Thickness = 1, PlotType = PlotType.Line)]
        public IndicatorDataSeries UpperBandSeries { get; set; }

        [Output("Lower SD Band", LineColor = "DarkOrange", Thickness = 1, PlotType = PlotType.Line)]
        public IndicatorDataSeries LowerBandSeries { get; set; }

        // ----- Hidden cumulative-state series (same role as MQL5 INDICATOR_CALCULATIONS buffers).
        private IndicatorDataSeries _sumPV;
        private IndicatorDataSeries _sumV;
        private IndicatorDataSeries _sumPPV;

        // ----- Internal state.
        private DateTime _anchorTime          = DateTime.MinValue;
        private string   _anchorLineName      = "";
        private DateTime _lastSeenBarOpenTime = DateTime.MinValue;
        private DateTime _lastAlertBarOpenTime = DateTime.MinValue;
        private bool     _isLiveMode          = false;
        private bool     _isInitialized       = false;

        protected override void Initialize()
        {
            _sumPV  = CreateDataSeries();
            _sumV   = CreateDataSeries();
            _sumPPV = CreateDataSeries();

            _anchorLineName  = ObjectPrefix + "Anchor";

            if ((AlertOnBandExit || AlertOnBandReturn) && SDMultiplier <= 0)
            {
                Print("Warning: SDMultiplier is 0; band exit/return alerts will not fire.");
            }

            // Subscribe to chart events for instant drag-driven recalculation
            // and for self-healing if the user deletes the anchor line.
            Chart.ObjectsUpdated += OnChartObjectsUpdated;
            Chart.ObjectsRemoved += OnChartObjectsRemoved;
        }

        public override void Calculate(int index)
        {
            if (index < 1) return;

            // First-call setup: try to reuse an existing line, otherwise create one.
            if (!_isInitialized)
            {
                var existing = Chart.FindObject(_anchorLineName) as ChartVerticalLine;
                if (existing != null)
                {
                    _anchorTime = existing.Time;
                    ApplyAnchorLineStyle(existing);
                    UpdateAnchorTooltip(existing);
                }
                else
                {
                    _anchorTime = CalculateDefaultAnchorTime(index);
                    CreateAnchorLine();
                }
                _isInitialized = true;
                RecalculateRange(index);
                _lastSeenBarOpenTime = Bars.OpenTimes[index];
                if (IsLastBar) _isLiveMode = true;
                return;
            }

            DateTime currentBarOpenTime = Bars.OpenTimes[index];
            bool newBar = (_lastSeenBarOpenTime != DateTime.MinValue
                           && currentBarOpenTime != _lastSeenBarOpenTime);

            // Auto-update path: anchor snaps back to the configured default.
            bool anchorMoved = false;
            if (AutoUpdate && newBar && ShouldAutoUpdate(currentBarOpenTime))
            {
                DateTime newAnchorTime = CalculateDefaultAnchorTime(index);
                if (newAnchorTime != _anchorTime)
                {
                    _anchorTime = newAnchorTime;
                    var line = Chart.FindObject(_anchorLineName) as ChartVerticalLine;
                    if (line != null)
                    {
                        line.Time = _anchorTime;
                        UpdateAnchorTooltip(line);
                    }
                    else
                    {
                        CreateAnchorLine();
                    }
                    anchorMoved = true;
                }
            }
            else
            {
                // Belt-and-braces: pick up any drag the user performed without firing the
                // ObjectsUpdated event (e.g., during script reload). The event handler is
                // the primary path; this is just a sync.
                var line = Chart.FindObject(_anchorLineName) as ChartVerticalLine;
                if (line == null)
                {
                    _anchorTime = CalculateDefaultAnchorTime(index);
                    CreateAnchorLine();
                    anchorMoved = true;
                }
                else if (line.Time != _anchorTime)
                {
                    _anchorTime = line.Time;
                    anchorMoved = true;
                }
            }

            if (anchorMoved)
            {
                RecalculateRange(index);
            }
            else
            {
                UpdateBar(index);
            }

            // Alert dispatch on bar close (live mode only).
            if (_isLiveMode && newBar && _lastAlertBarOpenTime != currentBarOpenTime)
            {
                CheckAlerts(index);
                _lastAlertBarOpenTime = currentBarOpenTime;
            }

            _lastSeenBarOpenTime = currentBarOpenTime;
            if (IsLastBar) _isLiveMode = true;
        }

        // ----- Chart event handlers.

        // Fires whenever a chart object is modified, including user drags of our anchor line.
        private void OnChartObjectsUpdated(ChartObjectsUpdatedEventArgs args)
        {
            foreach (var obj in args.ChartObjects)
            {
                if (obj.Name != _anchorLineName) continue;
                var vline = obj as ChartVerticalLine;
                if (vline == null) return;
                if (vline.Time == _anchorTime) return; // It was our own programmatic move.
                _anchorTime = vline.Time;
                UpdateAnchorTooltip(vline);
                if (Bars.Count > 0) RecalculateRange(Bars.Count - 1);
                return;
            }
        }

        // Fires when the user deletes our anchor line. Recreate it at the default position.
        private void OnChartObjectsRemoved(ChartObjectsRemovedEventArgs args)
        {
            foreach (var obj in args.ChartObjects)
            {
                if (obj.Name != _anchorLineName) continue;
                if (Bars.Count == 0) return;
                int currentIndex = Bars.Count - 1;
                _anchorTime = CalculateDefaultAnchorTime(currentIndex);
                CreateAnchorLine();
                RecalculateRange(currentIndex);
                return;
            }
        }

        // ----- VWAP calculation.

        // Walk from the anchor bar to currentIndex from a zeroed cumulative state.
        // Bars older than the anchor are blanked so nothing is drawn there.
        private void RecalculateRange(int currentIndex)
        {
            int anchorIdx = FindBarIndexByTime(_anchorTime);
            if (anchorIdx < 0) anchorIdx = 0;
            if (anchorIdx > currentIndex) anchorIdx = currentIndex;

            for (int i = 0; i < anchorIdx; i++)
            {
                VWAPSeries[i]      = double.NaN;
                UpperBandSeries[i] = double.NaN;
                LowerBandSeries[i] = double.NaN;
                _sumPV[i]  = 0;
                _sumV[i]   = 0;
                _sumPPV[i] = 0;
            }

            double sumPV = 0, sumV = 0, sumPPV = 0;
            for (int i = anchorIdx; i <= currentIndex; i++)
            {
                double price = GetPrice(i);
                double vol   = Bars.TickVolumes[i];

                sumPV  += price * vol;
                sumV   += vol;
                sumPPV += price * price * vol;

                _sumPV[i]  = sumPV;
                _sumV[i]   = sumV;
                _sumPPV[i] = sumPPV;

                WriteVwapAt(i, sumPV, sumV, sumPPV);
            }
        }

        // Update only the bar at `index`, picking up the cumulative state from index - 1.
        // This is the per-tick incremental path (analogous to MQL5's prev_calculated branch).
        private void UpdateBar(int index)
        {
            int anchorIdx = FindBarIndexByTime(_anchorTime);
            if (anchorIdx < 0) anchorIdx = 0;

            if (index < anchorIdx)
            {
                VWAPSeries[index]      = double.NaN;
                UpperBandSeries[index] = double.NaN;
                LowerBandSeries[index] = double.NaN;
                _sumPV[index]  = 0;
                _sumV[index]   = 0;
                _sumPPV[index] = 0;
                return;
            }

            double sumPV, sumV, sumPPV;
            if (index == anchorIdx)
            {
                sumPV = sumV = sumPPV = 0;
            }
            else
            {
                sumPV  = _sumPV[index - 1];
                sumV   = _sumV[index - 1];
                sumPPV = _sumPPV[index - 1];
            }

            double price = GetPrice(index);
            double vol   = Bars.TickVolumes[index];

            sumPV  += price * vol;
            sumV   += vol;
            sumPPV += price * price * vol;

            _sumPV[index]  = sumPV;
            _sumV[index]   = sumV;
            _sumPPV[index] = sumPPV;

            WriteVwapAt(index, sumPV, sumV, sumPPV);
        }

        // Compute and write VWAP and SD bands at a given index from the cumulative sums.
        private void WriteVwapAt(int index, double sumPV, double sumV, double sumPPV)
        {
            if (sumV > 0)
            {
                double vwap = sumPV / sumV;
                VWAPSeries[index] = vwap;

                // Volume-weighted variance: E[X^2] - (E[X])^2.
                double variance = sumPPV / sumV - vwap * vwap;
                if (variance < 0) variance = 0; // Numerical safety against tiny negative residuals.
                double sd = Math.Sqrt(variance);

                if (ShowBand)
                {
                    UpperBandSeries[index] = vwap + sd * SDMultiplier;
                    LowerBandSeries[index] = vwap - sd * SDMultiplier;
                }
                else
                {
                    UpperBandSeries[index] = double.NaN;
                    LowerBandSeries[index] = double.NaN;
                }
            }
            else
            {
                VWAPSeries[index]      = double.NaN;
                UpperBandSeries[index] = double.NaN;
                LowerBandSeries[index] = double.NaN;
            }
        }

        // Pick the price representative for a given bar based on the input price type.
        private double GetPrice(int index)
        {
            double h = Bars.HighPrices[index];
            double l = Bars.LowPrices[index];
            double c = Bars.ClosePrices[index];
            double o = Bars.OpenPrices[index];

            switch (PriceTypeInput)
            {
                case VwapPriceType.Typical:  return (h + l + c) / 3.0;
                case VwapPriceType.Weighted: return (h + l + c + c) / 4.0;
                case VwapPriceType.Median:   return (h + l) / 2.0;
                case VwapPriceType.Close:    return c;
                case VwapPriceType.Open:     return o;
            }
            return c;
        }

        // ----- Anchor placement.

        // Compute the default anchor time based on the configured anchor mode.
        private DateTime CalculateDefaultAnchorTime(int currentIndex)
        {
            if (AnchorModeInput == AnchorMode.BarsBack)
            {
                int idx = currentIndex - BarsBack;
                if (idx < 0) idx = 0;
                return Bars.OpenTimes[idx];
            }
            else // PeriodStart
            {
                int idx = FindPeriodStartBar(AnchorPeriodTypeInput, currentIndex);
                return Bars.OpenTimes[idx];
            }
        }

        // Decide whether the auto-update logic should reset the anchor on the latest new bar.
        private bool ShouldAutoUpdate(DateTime currentBarOpenTime)
        {
            if (AnchorModeInput == AnchorMode.BarsBack)
            {
                // In bars-back mode, the anchor must move with each new bar.
                return true;
            }
            else // PeriodStart
            {
                // The anchor should snap forward only when a new period starts.
                if (Bars.Count < 2) return false;
                DateTime prevBarTime = Bars.OpenTimes[Bars.Count - 2];
                return GetPeriodBucket(currentBarOpenTime, AnchorPeriodTypeInput) !=
                       GetPeriodBucket(prevBarTime, AnchorPeriodTypeInput);
            }
        }

        // Find the index of the first bar of the current period (day, week, month, or year).
        private int FindPeriodStartBar(AnchorPeriodType periodType, int currentIndex)
        {
            DateTime currentBarTime = Bars.OpenTimes[currentIndex];
            long currentBucket = GetPeriodBucket(currentBarTime, periodType);

            for (int i = currentIndex - 1; i >= 0; i--)
            {
                if (GetPeriodBucket(Bars.OpenTimes[i], periodType) != currentBucket)
                {
                    // i + 1 is the first bar still inside the current period.
                    return i + 1;
                }
            }

            // The whole loaded history is in the same period; use the oldest bar.
            return 0;
        }

        // Compute a "bucket" id for a given time/period type so two times can be compared cheaply.
        private long GetPeriodBucket(DateTime t, AnchorPeriodType periodType)
        {
            switch (periodType)
            {
                case AnchorPeriodType.Day:
                    return (long)t.Year * 1000 + t.DayOfYear;
                case AnchorPeriodType.Week:
                    // Use the Monday of t's week as the bucket key. C# DayOfWeek has Sunday=0,
                    // so (DayOfWeek + 6) % 7 produces Monday=0..Sunday=6.
                    DateTime monday = t.Date.AddDays(-((int)t.DayOfWeek + 6) % 7);
                    return (long)monday.Year * 1000 + monday.DayOfYear;
                case AnchorPeriodType.Month:
                    return (long)t.Year * 100 + t.Month;
                case AnchorPeriodType.Year:
                    return (long)t.Year;
            }
            return 0;
        }

        // Find the bar index whose open time is the largest <= `time`.
        private int FindBarIndexByTime(DateTime time)
        {
            // Linear scan from the end (the time we look for is usually recent).
            for (int i = Bars.Count - 1; i >= 0; i--)
            {
                if (Bars.OpenTimes[i] <= time) return i;
            }
            return 0;
        }

        // ----- Anchor line management.

        private void CreateAnchorLine()
        {
            var line = Chart.DrawVerticalLine(_anchorLineName, _anchorTime, AnchorLineColor);
            ApplyAnchorLineStyle(line);
            UpdateAnchorTooltip(line);
        }

        private void ApplyAnchorLineStyle(ChartVerticalLine line)
        {
            line.Color         = AnchorLineColor;
            line.Thickness     = AnchorLineWidth;
            line.LineStyle     = AnchorLineStyleInput;
            line.IsInteractive = true; // user can drag/select
            line.IsLocked      = false;
            line.IsHidden      = false;
        }

        private void UpdateAnchorTooltip(ChartVerticalLine line)
        {
            line.Comment = "Anchored VWAP\nAnchor: " +
                           _anchorTime.ToString("yyyy-MM-dd HH:mm") +
                           "\nDrag to change";
        }

        // ----- Alerts.

        // Inspect the just-closed bar and the previous one to fire any enabled alerts.
        private void CheckAlerts(int index)
        {
            if (!AlertOnVWAPCross && !AlertOnBandExit && !AlertOnBandReturn) return;
            if (index < 2) return;

            int idx1 = index - 1;
            int idx2 = index - 2;

            int anchorIdx = FindBarIndexByTime(_anchorTime);
            if (idx2 < anchorIdx) return; // Need both reference bars inside the anchored range.

            double close1 = Bars.ClosePrices[idx1];
            double close2 = Bars.ClosePrices[idx2];
            double vwap1  = VWAPSeries[idx1];
            double vwap2  = VWAPSeries[idx2];

            if (double.IsNaN(vwap1) || double.IsNaN(vwap2)) return;

            string symbol = Symbol.Name;
            string tf     = TimeFrame.ToString();
            int    digits = Symbol.Digits;
            string prefix = symbol + " " + tf + ": ";
            string fmt    = "F" + digits;

            // Alert: price crossing VWAP (close on one side, then close on the other).
            if (AlertOnVWAPCross)
            {
                if (close2 <= vwap2 && close1 > vwap1)
                {
                    FireAlert(prefix + "Anchored VWAP crossed UPWARD. " +
                              "Close=" + close1.ToString(fmt) +
                              " VWAP=" + vwap1.ToString(fmt));
                }
                else if (close2 >= vwap2 && close1 < vwap1)
                {
                    FireAlert(prefix + "Anchored VWAP crossed DOWNWARD. " +
                              "Close=" + close1.ToString(fmt) +
                              " VWAP=" + vwap1.ToString(fmt));
                }
            }

            // Alerts: SD band exit and SD band return.
            if ((AlertOnBandExit || AlertOnBandReturn) && SDMultiplier > 0)
            {
                double upper1 = UpperBandSeries[idx1];
                double lower1 = LowerBandSeries[idx1];
                double upper2 = UpperBandSeries[idx2];
                double lower2 = LowerBandSeries[idx2];

                if (!double.IsNaN(upper1) && !double.IsNaN(lower1) &&
                    !double.IsNaN(upper2) && !double.IsNaN(lower2))
                {
                    bool wasInside = close2 >= lower2 && close2 <= upper2;
                    bool isInside  = close1 >= lower1 && close1 <= upper1;

                    if (AlertOnBandExit && wasInside && !isInside)
                    {
                        string side = close1 > upper1 ? "ABOVE upper" : "BELOW lower";
                        FireAlert(prefix + "Price LEFT SD band " + side +
                                  " (" + SDMultiplier.ToString("F1") + " SD). " +
                                  "Close=" + close1.ToString(fmt));
                    }
                    else if (AlertOnBandReturn && !wasInside && isInside)
                    {
                        FireAlert(prefix + "Price RETURNED within SD band (" +
                                  SDMultiplier.ToString("F1") + " SD). " +
                                  "Close=" + close1.ToString(fmt));
                    }
                }
            }
        }

        // Dispatch an alert message via every channel that the user has enabled.
        // Each closed-bar alert fires this once per condition; channels are independent.
        private void FireAlert(string message)
        {
            if (!EnableNativeAlerts && !EnableSoundAlerts && !EnableEmailAlerts) return;

            if (EnableNativeAlerts)
            {
                Notifications.ShowPopup("Anchored VWAP Alert", message, PopupNotificationState.Information);
                Print(message);
            }

            if (EnableSoundAlerts)
            {
                Notifications.PlaySound(AlertSoundType);
            }

            if (EnableEmailAlerts && !string.IsNullOrEmpty(EmailAddress))
            {
                string subject = string.Format("Anchored VWAP {0} Notification ({1})", Symbol.Name, TimeFrame);
                string body = string.Format("{0} - {1}\r\n{2}",
                    Account.BrokerName, Account.Number, message);
                Notifications.SendEmail(EmailAddress, EmailAddress, subject, body);
            }
        }
    }
}