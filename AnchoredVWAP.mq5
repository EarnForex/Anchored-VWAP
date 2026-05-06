//+------------------------------------------------------------------+
//|                                                 AnchoredVWAP.mq5 |
//|                                  Copyright © 2026, EarnForex.com |
//|                                       https://www.earnforex.com/ |
//+------------------------------------------------------------------+
#property copyright "Copyright © 2026, EarnForex.com"
#property link      "https://www.earnforex.com/indicators/Anchored-VWAP/"
#property version   "1.00"
#property description "Anchored VWAP with a movable anchor line and standard deviation bands."
#property description "Anchor can be set N bars back or to the start of a selected period (day, week, month, year)."

#property indicator_chart_window
#property indicator_buffers 6
#property indicator_plots   3

#property indicator_label1  "VWAP"
#property indicator_type1   DRAW_LINE
#property indicator_color1  clrRed
#property indicator_style1  STYLE_SOLID
#property indicator_width1  2

#property indicator_label2  "Upper SD Band"
#property indicator_type2   DRAW_LINE
#property indicator_color2  clrDarkOrange
#property indicator_style2  STYLE_SOLID
#property indicator_width2  1

#property indicator_label3  "Lower SD Band"
#property indicator_type3   DRAW_LINE
#property indicator_color3  clrDarkOrange
#property indicator_style3  STYLE_SOLID
#property indicator_width3  1

// Enumeration for the anchor mode.
enum ENUM_ANCHOR_MODE
{
    ANCHOR_BARS_BACK,    // N Bars Back
    ANCHOR_PERIOD_START  // Start of Period
};

// Enumeration for the anchor period type (used only in Start of Period mode).
enum ENUM_ANCHOR_PERIOD_TYPE
{
    APT_DAY,    // Day
    APT_WEEK,   // Week
    APT_MONTH,  // Month
    APT_YEAR    // Year
};

// Enumeration for the price representative used by the VWAP calculation.
enum ENUM_PRICE_TYPE_VWAP
{
    PT_TYPICAL,   // Typical (HLC/3)
    PT_WEIGHTED,  // Weighted (HLCC/4)
    PT_MEDIAN,    // Median (HL/2)
    PT_CLOSE,     // Close
    PT_OPEN       // Open
};

input group "Anchor"
input ENUM_ANCHOR_MODE        AnchorMode       = ANCHOR_BARS_BACK; // Anchor mode
input int                     BarsBack         = 100;              // Bars back (for N Bars Back mode)
input ENUM_ANCHOR_PERIOD_TYPE AnchorPeriodType = APT_DAY;          // Period type (for Start of Period mode)
input bool                    AutoUpdate       = true;             // Auto-update anchor on new bar/period

input group "VWAP"
input ENUM_PRICE_TYPE_VWAP    PriceType        = PT_TYPICAL;       // Price type
input ENUM_APPLIED_VOLUME     VolumeType       = VOLUME_TICK;      // Volume type
input bool                    ShowBand         = true;             // Show SD band
input double                  SDMultiplier     = 2.0;              // SD multiplier

input group "Anchor line"
input color                   AnchorLineColor  = clrDodgerBlue;    // Anchor line color
input ENUM_LINE_STYLE         AnchorLineStyle  = STYLE_DASH;       // Anchor line style
input int                     AnchorLineWidth  = 1;                // Anchor line width

input group "Alerts"
input bool                    AlertOnVWAPCross  = false;           // Alert: price crosses VWAP
input bool                    AlertOnBandExit   = false;           // Alert: price leaves SD band
input bool                    AlertOnBandReturn = false;           // Alert: price returns within SD band
input bool                    AlertPopup        = true;            // Alert via popup
input bool                    AlertSound        = false;           // Alert via sound
input string                  AlertSoundFile    = "alert.wav";     // Sound file for alerts
input bool                    AlertEmail        = false;           // Alert via email
input bool                    AlertPush         = false;           // Alert via push notification

input group "Miscellaneous"
input string                  ObjectPrefix      = "AVWAP_";        // Chart object prefix

// Visible indicator buffers:
double VWAPBuffer[];        // Buffer for the VWAP line.
double UpperBandBuffer[];   // Buffer for the upper SD band.
double LowerBandBuffer[];   // Buffer for the lower SD band.

// Hidden calculation buffers - cumulative state per bar, enabling incremental recalc:
double SumPVBuffer[];       // Cumulative sum of price * volume from anchor to bar i.
double SumVBuffer[];        // Cumulative sum of volume from anchor to bar i.
double SumPPVBuffer[];      // Cumulative sum of price^2 * volume from anchor to bar i.

// Global variables:
datetime AnchorTime       = 0;     // Current anchor time (mirrors the vertical line position).
string   AnchorLineName;           // Unique name of the anchor vertical line object.
datetime LastBarOpenTime  = 0;     // Open time of the most recently seen bar (for new-bar detection).
datetime LastAlertBarTime = 0;     // Open time of the bar for which alerts have already been checked.
bool     IsInitialized    = false; // First-tick setup flag.

int OnInit()
{
    // Validate inputs.
    if (BarsBack < 1)
    {
        Alert("BarsBack must be at least 1.");
    }
    if (SDMultiplier < 0)
    {
        Alert("SDMultiplier must be non-negative.");
    }
    if (AnchorLineWidth < 1)
    {
        Alert("AnchorLineWidth must be at least 1.");
    }
    if ((AlertOnBandExit || AlertOnBandReturn) && SDMultiplier <= 0)
    {
        Print("Warning: SDMultiplier is 0; band exit/return alerts will not fire.");
    }

    // Map indicator buffers. Plot buffers go first; hidden calculation buffers afterwards.
    SetIndexBuffer(0, VWAPBuffer,      INDICATOR_DATA);
    SetIndexBuffer(1, UpperBandBuffer, INDICATOR_DATA);
    SetIndexBuffer(2, LowerBandBuffer, INDICATOR_DATA);
    SetIndexBuffer(3, SumPVBuffer,     INDICATOR_CALCULATIONS);
    SetIndexBuffer(4, SumVBuffer,      INDICATOR_CALCULATIONS);
    SetIndexBuffer(5, SumPPVBuffer,    INDICATOR_CALCULATIONS);

    // Hide the bands if the user has not requested them (calculation still runs).
    if (!ShowBand)
    {
        PlotIndexSetInteger(1, PLOT_DRAW_TYPE, DRAW_NONE);
        PlotIndexSetInteger(2, PLOT_DRAW_TYPE, DRAW_NONE);
    }

    // Treat buffers as series (index 0 = most recent bar).
    ArraySetAsSeries(VWAPBuffer,      true);
    ArraySetAsSeries(UpperBandBuffer, true);
    ArraySetAsSeries(LowerBandBuffer, true);
    ArraySetAsSeries(SumPVBuffer,     true);
    ArraySetAsSeries(SumVBuffer,      true);
    ArraySetAsSeries(SumPPVBuffer,    true);

    // Set the indicator short name shown on the chart.
    string anchorDesc = (AnchorMode == ANCHOR_BARS_BACK) ?
                        (IntegerToString(BarsBack) + " bars back") :
                        ("Start of " + GetPeriodTypeString(AnchorPeriodType));
    IndicatorSetString(INDICATOR_SHORTNAME, "Anchored VWAP (" + anchorDesc + ")");
    IndicatorSetInteger(INDICATOR_DIGITS, _Digits);

    AnchorLineName = ObjectPrefix + "Anchor";

    // Defer the rest of the setup to the first OnCalculate call (when bars are available).
    IsInitialized    = false;
    LastBarOpenTime  = 0;
    LastAlertBarTime = 0;

    return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
    // Remove the anchor line only when the indicator is fully removed or its parameters change.
    // On timeframe switch / recompile / chart close we keep the line so the anchor time is preserved.
    if (reason == REASON_REMOVE || reason == REASON_PARAMETERS)
    {
        ObjectDelete(0, AnchorLineName);
        ChartRedraw();
    }
}

int OnCalculate(const int rates_total,
                const int prev_calculated,
                const datetime &time[],
                const double &open[],
                const double &high[],
                const double &low[],
                const double &close[],
                const long &tick_volume[],
                const long &volume[],
                const int &spread[])
{
    if (rates_total < 2) return 0;

    datetime currentBarOpenTime = iTime(_Symbol, _Period, 0);
    bool newBar = (LastBarOpenTime != 0 && currentBarOpenTime != LastBarOpenTime);
    bool anchorMoved = false;

    // Determine the active anchor time.
    if (!IsInitialized)
    {
        // First call after OnInit. If a line already exists (e.g., timeframe switch), reuse its time.
        datetime existingTime = (datetime)ObjectGetInteger(0, AnchorLineName, OBJPROP_TIME);
        if (existingTime > 0)
        {
            AnchorTime = existingTime;
        }
        else
        {
            AnchorTime = CalculateDefaultAnchorTime(rates_total);
        }
        CreateAnchorLine();
        IsInitialized = true;
        anchorMoved   = true;
    }
    else if (AutoUpdate && newBar && ShouldAutoUpdate(currentBarOpenTime))
    {
        // Auto-update: snap the anchor back to the configured default position.
        AnchorTime = CalculateDefaultAnchorTime(rates_total);
        ObjectSetInteger(0, AnchorLineName, OBJPROP_TIME, AnchorTime);
        UpdateAnchorTooltip();
        anchorMoved = true;
    }
    else
    {
        // Normal tick. Re-read the line's time to catch any manual drag that happened between ticks.
        // (Drag-driven recalc is also done immediately in OnChartEvent for instant feedback.)
        datetime lineTime = (datetime)ObjectGetInteger(0, AnchorLineName, OBJPROP_TIME);
        if (lineTime <= 0)
        {
            // Line was deleted somehow; recreate it at the default position.
            AnchorTime  = CalculateDefaultAnchorTime(rates_total);
            CreateAnchorLine();
            anchorMoved = true;
        }
        else if (lineTime != AnchorTime)
        {
            AnchorTime  = lineTime;
            anchorMoved = true;
        }
    }

    // Decide how many bars to recalculate. Full recalc when the anchor moved or on first run,
    // otherwise only the recent window per the standard incremental pattern.
    int limit;
    if (anchorMoved || prev_calculated == 0)
    {
        limit = rates_total - 1;
    }
    else
    {
        limit = rates_total - prev_calculated + 1;
    }

    CalculateVWAP(rates_total, limit, anchorMoved);

    // Run alert checks once per closed bar.
    if (newBar && LastAlertBarTime != currentBarOpenTime)
    {
        CheckAlerts();
        LastAlertBarTime = currentBarOpenTime;
    }

    LastBarOpenTime = currentBarOpenTime;

    return rates_total;
}

void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
{
    if (id == CHARTEVENT_OBJECT_DRAG && sparam == AnchorLineName)
    {
        // The user has dragged the anchor line. Re-read its time and recalculate immediately so
        // the curve responds without waiting for the next tick.
        datetime newTime = (datetime)ObjectGetInteger(0, AnchorLineName, OBJPROP_TIME);
        if (newTime > 0 && newTime != AnchorTime)
        {
            AnchorTime = newTime;
            UpdateAnchorTooltip();
            int rates_total = Bars(_Symbol, _Period);
            CalculateVWAP(rates_total, rates_total - 1, true);
            ChartRedraw();
        }
    }
    else if (id == CHARTEVENT_OBJECT_DELETE && sparam == AnchorLineName)
    {
        // The user has deleted the anchor line manually. Recreate it at the default position.
        int rates_total = Bars(_Symbol, _Period);
        AnchorTime = CalculateDefaultAnchorTime(rates_total);
        CreateAnchorLine();
        CalculateVWAP(rates_total, rates_total - 1, true);
        ChartRedraw();
    }
}

// Calculate VWAP and SD bands. When fullRecalc is true, walks from anchor down to bar 0 from a
// zeroed cumulative state. Otherwise picks up the cumulative state stored at bar (startBar+1) and
// only updates the recent bars between [startBar..0].
void CalculateVWAP(int rates_total, int limit, bool fullRecalc)
{
    int anchorShift = iBarShiftCustom(_Symbol, _Period, AnchorTime);
    if (anchorShift < 0) anchorShift = 0;
    if (anchorShift >= rates_total) anchorShift = rates_total - 1;

    // On a full recalc, blank out everything older than the anchor so nothing is drawn there.
    if (fullRecalc)
    {
        for (int i = anchorShift + 1; i < rates_total; i++)
        {
            VWAPBuffer[i]      = EMPTY_VALUE;
            UpperBandBuffer[i] = EMPTY_VALUE;
            LowerBandBuffer[i] = EMPTY_VALUE;
            SumPVBuffer[i]     = 0;
            SumVBuffer[i]      = 0;
            SumPPVBuffer[i]    = 0;
        }
    }

    // The recomputation starts at the higher of (limit, anchorShift)... clamped to anchorShift,
    // i.e., never older than the anchor itself.
    int startBar = MathMin(limit, anchorShift);

    // Seed the running totals. If we are starting at the anchor bar, begin from zero;
    // otherwise pick up where the previous OnCalculate left off (one bar older than startBar).
    double sumPV, sumV, sumPPV;
    if (startBar >= anchorShift)
    {
        sumPV  = 0;
        sumV   = 0;
        sumPPV = 0;
    }
    else
    {
        sumPV  = SumPVBuffer[startBar + 1];
        sumV   = SumVBuffer[startBar + 1];
        sumPPV = SumPPVBuffer[startBar + 1];
    }

    for (int i = startBar; i >= 0; i--)
    {
        double price = GetPrice(i);
        double vol   = GetVolume(i);

        sumPV  += price * vol;
        sumV   += vol;
        sumPPV += price * price * vol;

        SumPVBuffer[i]  = sumPV;
        SumVBuffer[i]   = sumV;
        SumPPVBuffer[i] = sumPPV;

        if (sumV > 0)
        {
            double vwap = sumPV / sumV;
            VWAPBuffer[i] = vwap;

            // Volume-weighted variance: E[X^2] - (E[X])^2.
            double variance = sumPPV / sumV - vwap * vwap;
            if (variance < 0) variance = 0; // Numerical safety against tiny negative residuals.
            double sd = MathSqrt(variance);

            UpperBandBuffer[i] = vwap + sd * SDMultiplier;
            LowerBandBuffer[i] = vwap - sd * SDMultiplier;
        }
        else
        {
            VWAPBuffer[i]      = EMPTY_VALUE;
            UpperBandBuffer[i] = EMPTY_VALUE;
            LowerBandBuffer[i] = EMPTY_VALUE;
        }
    }
}

// Pick the price representative for a given bar based on the input price type.
double GetPrice(int shift)
{
    double h = iHigh(_Symbol, _Period, shift);
    double l = iLow(_Symbol, _Period, shift);
    double c = iClose(_Symbol, _Period, shift);
    double o = iOpen(_Symbol, _Period, shift);

    switch (PriceType)
    {
        case PT_TYPICAL:  return (h + l + c) / 3.0;
        case PT_WEIGHTED: return (h + l + c + c) / 4.0;
        case PT_MEDIAN:   return (h + l) / 2.0;
        case PT_CLOSE:    return c;
        case PT_OPEN:     return o;
    }
    return c;
}

// Pick the volume value for a given bar based on the input volume type.
// Real volume is reported only for symbols that publish exchange data; on symbols
// without it, iRealVolume returns 0 and the VWAP simply will not draw.
double GetVolume(int shift)
{
    if (VolumeType == VOLUME_REAL)
        return (double)iRealVolume(_Symbol, _Period, shift);
    return (double)iTickVolume(_Symbol, _Period, shift);
}

// Compute the default anchor time based on the configured anchor mode.
datetime CalculateDefaultAnchorTime(int rates_total)
{
    if (AnchorMode == ANCHOR_BARS_BACK)
    {
        int shift = MathMin(BarsBack, rates_total - 1);
        if (shift < 0) shift = 0;
        return iTime(_Symbol, _Period, shift);
    }
    else // ANCHOR_PERIOD_START
    {
        int shift = FindPeriodStartBar(AnchorPeriodType, rates_total);
        return iTime(_Symbol, _Period, shift);
    }
}

// Decide whether the auto-update logic should reset the anchor on the latest new bar.
bool ShouldAutoUpdate(datetime currentBarOpenTime)
{
    if (AnchorMode == ANCHOR_BARS_BACK)
    {
        // In bars-back mode, the anchor must move with each new bar.
        return true;
    }
    else // ANCHOR_PERIOD_START
    {
        // The anchor should snap forward only when a new period starts.
        datetime prevBarTime = iTime(_Symbol, _Period, 1);
        if (prevBarTime == 0) return false;
        return GetPeriodBucket(currentBarOpenTime, AnchorPeriodType) !=
               GetPeriodBucket(prevBarTime, AnchorPeriodType);
    }
}

// Find the shift of the first bar of the current period (day, week, month, or year).
int FindPeriodStartBar(ENUM_ANCHOR_PERIOD_TYPE periodType, int rates_total)
{
    datetime currentBarTime = iTime(_Symbol, _Period, 0);
    long currentBucket = GetPeriodBucket(currentBarTime, periodType);

    for (int i = 1; i < rates_total; i++)
    {
        datetime barTime = iTime(_Symbol, _Period, i);
        if (barTime == 0) break;
        if (GetPeriodBucket(barTime, periodType) != currentBucket)
        {
            // Bar (i - 1) is the first bar still inside the current period.
            return i - 1;
        }
    }

    // The whole loaded history is in the same period; use the oldest bar as the anchor.
    return rates_total - 1;
}

// Compute a "bucket" id for a given time/period type so that two times can be compared cheaply.
long GetPeriodBucket(datetime t, ENUM_ANCHOR_PERIOD_TYPE periodType)
{
    MqlDateTime dt;
    TimeToStruct(t, dt);

    switch (periodType)
    {
        case APT_DAY:
            return (long)dt.year * 1000 + dt.day_of_year;
        case APT_WEEK:
            // Epoch (1970-01-01) was a Thursday; +3 days makes the buckets start on Monday.
            return ((long)t / 86400 + 3) / 7;
        case APT_MONTH:
            return (long)dt.year * 100 + dt.mon;
        case APT_YEAR:
            return (long)dt.year;
    }
    return 0;
}

// Create the anchor vertical line (selected by default) and apply all visual properties.
// Calling ObjectCreate on an existing object is harmless and faster than ObjectFind-then-create.
void CreateAnchorLine()
{
    ObjectCreate(0, AnchorLineName, OBJ_VLINE, 0, AnchorTime, 0);
    ObjectSetInteger(0, AnchorLineName, OBJPROP_TIME,       AnchorTime);
    ObjectSetInteger(0, AnchorLineName, OBJPROP_COLOR,      AnchorLineColor);
    ObjectSetInteger(0, AnchorLineName, OBJPROP_STYLE,      AnchorLineStyle);
    ObjectSetInteger(0, AnchorLineName, OBJPROP_WIDTH,      AnchorLineWidth);
    ObjectSetInteger(0, AnchorLineName, OBJPROP_SELECTABLE, true);
    ObjectSetInteger(0, AnchorLineName, OBJPROP_SELECTED,   true);
    ObjectSetInteger(0, AnchorLineName, OBJPROP_HIDDEN,     false);
    ObjectSetInteger(0, AnchorLineName, OBJPROP_BACK,       false);
    UpdateAnchorTooltip();
}

// Update the tooltip text shown when the user hovers over the anchor line.
void UpdateAnchorTooltip()
{
    ObjectSetString(0, AnchorLineName, OBJPROP_TOOLTIP,
                    "Anchored VWAP\nAnchor: " +
                    TimeToString(AnchorTime, TIME_DATE | TIME_MINUTES) +
                    "\nDrag to change");
}

// Inspect the just-closed bar and the previous one to fire any enabled alerts.
void CheckAlerts()
{
    if (!AlertOnVWAPCross && !AlertOnBandExit && !AlertOnBandReturn) return;

    int rates_total = Bars(_Symbol, _Period);
    if (rates_total < 3) return;

    int anchorShift = iBarShiftCustom(_Symbol, _Period, AnchorTime);
    if (anchorShift < 2) return; // Need at least bars 1 and 2 inside the anchored range.

    double close1 = iClose(_Symbol, _Period, 1);
    double close2 = iClose(_Symbol, _Period, 2);
    double vwap1  = VWAPBuffer[1];
    double vwap2  = VWAPBuffer[2];

    if (vwap1 == EMPTY_VALUE || vwap2 == EMPTY_VALUE) return;

    string symbol = _Symbol;
    string tf     = GetTimeFrameString(_Period);
    int    digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);

    // Alert: price crossing VWAP (close on one side, then close on the other).
    if (AlertOnVWAPCross)
    {
        if (close2 <= vwap2 && close1 > vwap1)
        {
            FireAlert(symbol + " " + tf + ": ", "Anchored VWAP crossed UPWARD. " +
                      "Close=" + DoubleToString(close1, digits) +
                      " VWAP=" + DoubleToString(vwap1, digits));
        }
        else if (close2 >= vwap2 && close1 < vwap1)
        {
            FireAlert(symbol + " " + tf + ": ", "Anchored VWAP crossed DOWNWARD. " +
                      "Close=" + DoubleToString(close1, digits) +
                      " VWAP=" + DoubleToString(vwap1, digits));
        }
    }

    // Alerts: SD band exit and SD band return.
    if ((AlertOnBandExit || AlertOnBandReturn) && SDMultiplier > 0)
    {
        double upper1 = UpperBandBuffer[1];
        double lower1 = LowerBandBuffer[1];
        double upper2 = UpperBandBuffer[2];
        double lower2 = LowerBandBuffer[2];

        if (upper1 != EMPTY_VALUE && lower1 != EMPTY_VALUE &&
            upper2 != EMPTY_VALUE && lower2 != EMPTY_VALUE)
        {
            bool wasInside = (close2 >= lower2 && close2 <= upper2);
            bool isInside  = (close1 >= lower1 && close1 <= upper1);

            if (AlertOnBandExit && wasInside && !isInside)
            {
                string side = (close1 > upper1) ? "ABOVE upper" : "BELOW lower";
                FireAlert(symbol + " " + tf + ": ", "Price LEFT SD band " + side +
                          " (" + DoubleToString(SDMultiplier, 1) + " SD). " +
                          "Close=" + DoubleToString(close1, digits));
            }
            else if (AlertOnBandReturn && !wasInside && isInside)
            {
                FireAlert(symbol + " " + tf + ": ", "Price RETURNED within SD band (" +
                          DoubleToString(SDMultiplier, 1) + " SD). " +
                          "Close=" + DoubleToString(close1, digits));
            }
        }
    }
}

// Dispatch an alert message via every channel that the user has enabled.
void FireAlert(string symbol_tf_text, string message)
{
    if (AlertPopup) Alert(message);
    if (AlertSound) PlaySound(AlertSoundFile);
    if (AlertEmail) SendMail("Anchored VWAP Alert", symbol_tf_text + message);
    if (AlertPush)  SendNotification(symbol_tf_text + message);
}

string GetPeriodTypeString(ENUM_ANCHOR_PERIOD_TYPE periodType)
{
    switch (periodType)
    {
        case APT_DAY:   return "Day";
        case APT_WEEK:  return "Week";
        case APT_MONTH: return "Month";
        case APT_YEAR:  return "Year";
    }
    return "Unknown";
}

string GetTimeFrameString(ENUM_TIMEFRAMES period)
{
    return StringSubstr(EnumToString(period), 7);
}

int iBarShiftCustom(string symbol, ENUM_TIMEFRAMES tf, datetime time) // Always exact = false.
{
    int i = iBarShift(symbol, tf, time); // Try traditional first.
    if (i >= 0) return i; // Success.
    else i = 0; // Failed, start from zero.
    int bars = iBars(symbol, tf);
    while (iTime(symbol, tf, i) > time)
    {
        i++;
        if (i >= bars) return -1;
    }
    return i;
}
//+------------------------------------------------------------------+