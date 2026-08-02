//+------------------------------------------------------------------+
//|                                     SMC_SNIPER_OB_V6_GOLD_FIXED.mq5 |
//|                       Disk-Direct History + O(bars) Forward Sweep |
//|                       + Synthetic Orderbook sub-window dashboard  |
//|                                                                    |
//|  Split across modules:                                            |
//|    Inputs.mqh          - user-configurable parameters             |
//|    ZoneTypes.mqh        - PendingZone struct + zone storage        |
//|    Utils.mqh            - small standalone helpers (binary search, |
//|                            gap->strength scoring)                  |
//|    Drawing.mqh          - chart object rendering (box + line)     |
//|    ZoneProcessing.mqh   - per-bar pivot detection + lifecycle      |
//|                           (box AND order-line lifecycle)           |
//|    Dashboard.mqh        - synthetic orderbook sub-window panel    |
//|    (this file)          - OnInit / OnDeinit / OnCalculate          |
//+------------------------------------------------------------------+
// NOTE: this indicator now runs in its own SEPARATE sub-window (for the
// dashboard), but all zone boxes/lines are still drawn on the MAIN chart
// by explicitly targeting window 0 in every ObjectCreate call — the
// sub-window is only used for the dashboard's text labels.
#property indicator_separate_window
#property indicator_buffers 1
#property indicator_plots   1
#property indicator_label1  "SMC_Dummy"
#property indicator_type1   DRAW_NONE

#include "Inputs.mqh"
#include "ZoneTypes.mqh"
#include "Utils.mqh"
#include "Drawing.mqh"
#include "ZoneProcessing.mqh"
#include "BiasEngine.mqh"
#include "Dashboard.mqh"
#include "ConfluenceEngine.mqh"
#include "SweetSpotEngine.mqh"

int hATR;
double dummyBuffer[]; // required so the sub-window has a valid data series

//--- Cached history: full CopyRates/ATR pull only happens once per new bar,
// not every tick. Same-bar ticks just refresh index 0 (the forming bar).
MqlRates g_ratesCache[];
double   g_atrCache[];
datetime g_cachedBarTime = 0;
int      g_cachedCopied  = 0;

//--- Spread filter: small rolling average kept in a circular buffer.
// Protects the live-bar mitigation check from spread-spike noise (news,
// low liquidity, session open/close) without touching confirmation, the
// displacement timeout, or historical/full-rescan processing.
double g_spreadHistory[];
int    g_spreadHistCount = 0;
int    g_spreadHistPos   = 0;

bool IsSpreadOff()
{
   long currentSpread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);

   if(ArraySize(g_spreadHistory) != SpreadAvgPeriod)
      ArrayResize(g_spreadHistory, MathMax(SpreadAvgPeriod, 1));

   bool haveBaseline = (g_spreadHistCount >= ArraySize(g_spreadHistory));
   double avgSpread = 0;
   if(haveBaseline)
   {
      double sum = 0;
      for(int s = 0; s < g_spreadHistCount; s++) sum += g_spreadHistory[s];
      avgSpread = sum / g_spreadHistCount; // average of PRIOR ticks only,
                                            // current sample not yet pushed
   }

   // Push current sample for next tick's average.
   g_spreadHistory[g_spreadHistPos] = (double)currentSpread;
   g_spreadHistPos = (g_spreadHistPos + 1) % ArraySize(g_spreadHistory);
   if(g_spreadHistCount < ArraySize(g_spreadHistory)) g_spreadHistCount++;

   if(!haveBaseline || avgSpread <= 0)
      return false; // not enough samples yet, or nothing to compare against

   return ((double)currentSpread > avgSpread * MaxSpreadMultiplier);
}

//+------------------------------------------------------------------+
int OnInit()
{
   hATR = iATR(_Symbol, PERIOD_CURRENT, 14);
   ResetZoneState();
   initialized = false;
   lastProcessedTime = 0;

   if(hATR == INVALID_HANDLE) {
      Print("ATR Handle Failed!");
      return(INIT_FAILED);
   }

   SetIndexBuffer(0, dummyBuffer, INDICATOR_DATA);
   PlotIndexSetInteger(0, PLOT_DRAW_TYPE, DRAW_NONE);
   IndicatorSetString(INDICATOR_SHORTNAME, "SMC Synthetic Orderbook");

   DashboardInit();

   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   ObjectsDeleteAll(0, "SMC_");
   DashboardClear();
   Comment("");
}

//+------------------------------------------------------------------+
int OnCalculate(const int rates_total, const int prev_calculated,
                const datetime &time[], const double &open[],
                const double &high[], const double &low[],
                const double &close[], const long &tick_volume[],
                const long &volume[], const int &spread[])
{
   // Cheap peek at the forming bar's timestamp — avoids a full history
   // copy on every tick. Only when this changes (new bar closed) or the
   // cache is empty do we pay for the full CopyRates/ATR pull.
   MqlRates peek[];
   ArraySetAsSeries(peek, true);
   if(CopyRates(_Symbol, PERIOD_CURRENT, 0, 1, peek) < 1)
      return 0;

   datetime curBarTime = peek[0].time;
   bool newBar = (curBarTime != g_cachedBarTime);

   if(newBar || g_cachedCopied <= 5)
   {
      // Pull straight from disk so we're not limited by the chart's loaded
      // history window — this is the part worth keeping from the disk-bypass
      // approach. Only paid once per new bar, not every tick.
      datetime fromTime = TimeCurrent() - (LookbackMonths * 30 * 24 * 60 * 60);
      ArraySetAsSeries(g_ratesCache, true);

      g_cachedCopied = CopyRates(_Symbol, PERIOD_CURRENT, fromTime, TimeCurrent(), g_ratesCache);
      if(g_cachedCopied <= 5) {
         Print("SMC DEBUG: copied=", g_cachedCopied, " err=", GetLastError(),
               " from=", TimeToString(fromTime), " to=", TimeToString(TimeCurrent()));
         Comment("SMC Status: loading history from disk...");
         return 0;
      }

      ArraySetAsSeries(g_atrCache, true);
      if(CopyBuffer(hATR, 0, 0, g_cachedCopied, g_atrCache) <= 0) {
         Comment("SMC Status: ATR loading...");
         return 0;
      }

      g_cachedBarTime = curBarTime;
   }
   else
   {
      // Same forming bar, just a new tick — refresh only the live values
      // instead of re-copying the whole lookback window every tick.
      g_ratesCache[0] = peek[0];

      double atrLive[];
      ArraySetAsSeries(atrLive, true);
      if(CopyBuffer(hATR, 0, 0, 1, atrLive) > 0)
         g_atrCache[0] = atrLive[0];
   }

   int copied = g_cachedCopied;

   // Resolve the sub-window this indicator is running in (once it exists).
   if(g_dbSubWindow < 0)
      g_dbSubWindow = ChartWindowFind(0, "SMC Synthetic Orderbook");

   bool fullRescan = (prev_calculated == 0) || !initialized;
   int endBar = IgnoreLastBars + PivotStrength;

   if(fullRescan)
   {
      ObjectsDeleteAll(0, "SMC_");
      ResetZoneState();

      int startBar = copied - 5;
      startBar = FindFocusStartBar(g_ratesCache, copied, startBar, InpFocusHH, InpFocusLL);

      // Single forward pass, oldest to newest. Pivot detection respects the
      // IgnoreLastBars buffer (avoids noisy pivots on barely-formed bars),
      // but lifecycle checking (confirmation/mitigation/line) runs on every
      // closed bar all the way down to bar 1.
      for(int i = startBar; i >= endBar; i--)
         DetectPivot(i, g_ratesCache, g_atrCache, g_ratesCache[0].time, false, InpFocusHH, InpFocusLL);

      for(int i = startBar; i >= 1; i--)
         UpdateActiveZones(i, g_ratesCache, g_ratesCache[0].time, false, true, g_atrCache);

      for(int p = 0; p < pendingCount; p++)
      {
         if(!pendingZones[p].deleted)
            DrawZone(pendingZones[p], !pendingZones[p].confirmed, g_ratesCache[0].time);

         if(pendingZones[p].lineDrawn && !pendingZones[p].lineDead)
            DrawLine(pendingZones[p],
                     pendingZones[p].mitigated
                        ? (pendingZones[p].isSupply ? LineSupplyColor : LineDemandColor)
                        : LineBlueColor);
      }

      initialized = true;
   }
   else
   {
      // Only sweep bars that are new since the last call. Binary search
      // (O(log n)) replaces the old O(n) linear lookup entirely.
      int boundary = FindBoundaryIndex(g_ratesCache, copied, lastProcessedTime);
      int startBar = MathMin(boundary + PivotStrength + 2, copied - 5);

      // Pivot detection gets the WIDER buffer (startBar) -- rescanning a
      // little extra context each call is harmless, a pivot either already
      // exists or it doesn't.
      for(int i = startBar; i >= endBar; i--)
         DetectPivot(i, g_ratesCache, g_atrCache, g_ratesCache[0].time, true, InpFocusHH, InpFocusLL);

      // Lifecycle (age increment, confirmation, mitigation) must ONLY run on
      // bars that are genuinely new since the last call -- it starts at
      // "boundary", not the wider "startBar" buffer above. barsSincePivot++
      // is not idempotent: reusing startBar here was re-incrementing age on
      // already-processed older bars every single call, inflating age far
      // faster than real elapsed time (the root cause of zones qualifying
      // for tiers like BALANCE well before they'd genuinely earned it).
      for(int i = boundary; i >= 1; i--)
         UpdateActiveZones(i, g_ratesCache, g_ratesCache[0].time, true, true, g_atrCache);
   }

   // Live check: mitigation + line-state, on the still-forming bar, every
   // single call (i.e. every tick) — instant mitigation/recolor detection.
   //
   // Skipped entirely when spread is currently blown out -- a wide spread
   // can make the live high/low briefly poke into a zone (or past a line)
   // that price never genuinely traded through. Re-checked next tick once
   // spread normalizes; everything else this call does (confirmation,
   // displacement timeout, historical processing, dashboard) is untouched.
   if(!IsSpreadOff())
      UpdateActiveZones(0, g_ratesCache, g_ratesCache[0].time, true, false, g_atrCache);

   lastProcessedTime = g_ratesCache[0].time;

   // Dashboard/comment redraw throttled to a fixed interval — zone
   // detection and mitigation above stay fully per-tick/real-time, only
   // the display refresh (21 object writes + Comment) is capped, since
   // XAUUSD can tick faster than the eye or the renderer can usefully show.
   static uint lastDashboardMs = 0;
   uint nowMs = GetTickCount();
   if(nowMs - lastDashboardMs >= 100 || newBar)
   {
      BiasEngineUpdate(g_ratesCache[0].close, g_atrCache[0]);
      DashboardUpdate(g_ratesCache[0].close, g_atrCache[0]);
      ConfluenceEngineUpdate(g_ratesCache[0].close, g_atrCache[0]);
      SweetSpotEngineUpdate(g_ratesCache[0].close, g_atrCache[0]);

      Comment("SMC Sniper Active | Zones: ", pendingCount, " | Active: ", activeCount,
              " | Bars loaded: ", copied);
      lastDashboardMs = nowMs;
   }
   return rates_total;
}