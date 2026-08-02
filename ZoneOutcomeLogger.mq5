//+------------------------------------------------------------------+
//|                                            ZoneOutcomeLogger.mq5 |
//|   Batch/offline "sweet spot" miner for GOLD.mq5.                 |
//|                                                                    |
//|   Reuses the EXACT same pivot-detection and lifecycle code as     |
//|   GOLD.mq5 (Inputs/ZoneTypes/Utils/Drawing/ZoneProcessing.mqh) so |
//|   the zones this script sees are identical to what the live       |
//|   dashboard sees -- no re-implementation, no drift. Drawing is    |
//|   disabled via g_drawingDisabled so this never touches the chart. |
//|                                                                    |
//|   For every zone that reached mitigation (i.e. the point where    |
//|   the dashboard would show it as a live order line), this walks   |
//|   forward bar-by-bar using the SAME rule ZoneProcessing.mqh uses  |
//|   for line-death (first CLOSE past linePrice) to find:            |
//|     - reactionATR : max favorable excursion before the line died  |
//|                      (or "still alive" if it never did), in ATR   |
//|                      units measured against ATR at mitigation     |
//|     - barsHeld    : how many bars the line survived               |
//|     - survived    : true if the line is still alive today         |
//|                                                                    |
//|   Output: one CSV row per resolved zone --                        |
//|     time,side,linePrice,atrAtMit,strength,normGap,thicknessATR,   |
//|     ageBars,reactionATR,barsHeld,survived,reactionATR_H*,brokeFastH|
//|   linePrice + atrAtMit enable stacked sweet-spot mining (price    |
//|   distance in ATR between co-live VOLUME/GATE/etc. pairs).        |
//|                                                                    |
//|   Run from the Scripts folder, dropped on any XAUUSD chart. Uses  |
//|   the same input set as GOLD.mq5 (LookbackMonths, PivotStrength,  |
//|   etc.) so results line up with whatever config you're running    |
//|   live -- change them in the script's Inputs tab same as always.  |
//+------------------------------------------------------------------+
#property script_show_inputs

// Fixed forward window (in bars) for the horizon-capped reaction metric.
// The until-death reactionATR below can span hundreds of bars for
// long-lived zones, by which point ATR-at-mitigation is a stale yardstick
// (the volatility regime has moved on). This metric measures the best
// favorable excursion in a short, fixed window instead, so it stays
// comparable across every zone regardless of how long its line survives --
// and it better matches "does this react soon", which is what you'd
// actually trade off of.
input int OutcomeHorizonBars = 20;

#include "Inputs.mqh"
#include "ZoneTypes.mqh"
#include "Utils.mqh"
#include "Drawing.mqh"
#include "ZoneProcessing.mqh"

//+------------------------------------------------------------------+
void OnStart()
{
   g_drawingDisabled = true; // never touch the chart from this script

   ResetZoneState();
   initialized       = false;
   lastProcessedTime = 0;

   int hATR = iATR(_Symbol, PERIOD_CURRENT, 14);
   if(hATR == INVALID_HANDLE)
   {
      Print("ZoneOutcomeLogger: ATR handle failed, err=", GetLastError());
      return;
   }

   // Give the ATR handle a moment to warm up before pulling its buffer.
   for(int w = 0; w < 20; w++)
   {
      double probe[];
      ArraySetAsSeries(probe, true);
      if(CopyBuffer(hATR, 0, 0, 1, probe) > 0) break;
      Sleep(50);
   }

   MqlRates rates[];
   ArraySetAsSeries(rates, true);
   datetime fromTime = TimeCurrent() - (LookbackMonths * 30 * 24 * 60 * 60);
   int copied = CopyRates(_Symbol, PERIOD_CURRENT, fromTime, TimeCurrent(), rates);
   if(copied <= 5)
   {
      Print("ZoneOutcomeLogger: only copied ", copied, " bars, err=", GetLastError());
      return;
   }

   double atr[];
   ArraySetAsSeries(atr, true);
   if(CopyBuffer(hATR, 0, 0, copied, atr) <= 0)
   {
      Print("ZoneOutcomeLogger: ATR buffer copy failed, err=", GetLastError());
      return;
   }

   // --- Identical full-rescan pass to GOLD.mq5's fullRescan branch -----
   int startBar = copied - 5;
   startBar = FindFocusStartBar(rates, copied, startBar, InpFocusHH, InpFocusLL);
   int endBar = IgnoreLastBars + PivotStrength;

   for(int i = startBar; i >= endBar; i--)
      DetectPivot(i, rates, atr, rates[0].time, false, InpFocusHH, InpFocusLL);

   for(int i = startBar; i >= 1; i--)
      UpdateActiveZones(i, rates, rates[0].time, false, true, atr);

   Print("ZoneOutcomeLogger: rescan done. Zones found: ", pendingCount);

   // --- Mine each mitigated zone for its forward reaction --------------
   int    fileHandle = FileOpen("ZoneOutcomes.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ",");
   if(fileHandle == INVALID_HANDLE)
   {
      Print("ZoneOutcomeLogger: could not open output file, err=", GetLastError());
      return;
   }

   FileWrite(fileHandle, "time", "side", "linePrice", "atrAtMit",
             "strength", "normGap", "thicknessATR", "ageBars",
             "reactionATR", "barsHeld", "survived",
             "reactionATR_H" + (string)OutcomeHorizonBars,
             "brokeFastH");

   int mitIdx0Check = ArraySize(atr); // atr[] can legitimately be shorter than
                                       // rates[] -- CopyBuffer only returns bars
                                       // that already have a valid ATR(14) value.
   Print("ZoneOutcomeLogger: rates=", copied, " atr=", mitIdx0Check);

   int logged = 0;
   for(int p = 0; p < pendingCount; p++)
   {
      PendingZone z = pendingZones[p];
      if(z.deleted || !z.confirmed || !z.mitigated) continue; // no reaction to measure yet

      int mitIdx = FindBoundaryIndex(rates, copied, z.mitTime);
      if(mitIdx <= 0) continue; // mitigated on/after the newest bar -- nothing forward to read
      if(mitIdx >= ArraySize(atr)) continue; // out of ATR buffer's range -- skip safely
      double atrAtMit = atr[mitIdx];
      if(atrAtMit <= 0) continue;

      double bestExcursion = 0.0;
      bool   survived       = true;
      int    endIdx          = 0;

      for(int ii = mitIdx - 1; ii >= 0; ii--)
      {
         double excursion = z.isSupply ? (z.linePrice - rates[ii].low)
                                        : (rates[ii].high - z.linePrice);
         if(excursion > bestExcursion) bestExcursion = excursion;

         bool lineBroken = z.isSupply ? (rates[ii].close > z.linePrice)
                                       : (rates[ii].close < z.linePrice);
         if(lineBroken)
         {
            survived = false;
            endIdx   = ii;
            break;
         }
         endIdx = ii;
      }

      double reactionATR   = bestExcursion / atrAtMit;
      double thicknessATR  = MathAbs(z.zoneHigh - z.zoneLow) / atrAtMit;
      double zoneThickness = MathAbs(z.zoneHigh - z.zoneLow);
      double normGap       = zoneThickness > 0 ? z.gapScore / zoneThickness : 0.0;
      double strength      = GapToStrength(z.gapScore, zoneThickness);
      int    barsHeld       = mitIdx - endIdx;

      // --- Horizon-capped read: same excursion logic, but bounded to a
      // short fixed window so ATR-at-mitigation stays a fair yardstick
      // regardless of how long the line eventually survives. ---
      int    horizonEnd        = MathMax(0, mitIdx - OutcomeHorizonBars);
      double bestExcursionH    = 0.0;
      bool   brokeWithinHorizon = false;

      for(int hh = mitIdx - 1; hh >= horizonEnd; hh--)
      {
         double excursionH = z.isSupply ? (z.linePrice - rates[hh].low)
                                         : (rates[hh].high - z.linePrice);
         if(excursionH > bestExcursionH) bestExcursionH = excursionH;

         bool lineBrokenH = z.isSupply ? (rates[hh].close > z.linePrice)
                                        : (rates[hh].close < z.linePrice);
         if(lineBrokenH)
         {
            brokeWithinHorizon = true;
            break;
         }
      }
      double reactionATR_H = bestExcursionH / atrAtMit;

      FileWrite(fileHandle,
                TimeToString(z.mitTime, TIME_DATE | TIME_MINUTES),
                z.isSupply ? "SUPPLY" : "DEMAND",
                DoubleToString(z.linePrice, _Digits),
                DoubleToString(atrAtMit, _Digits),
                DoubleToString(strength, 1),
                DoubleToString(normGap, 4),
                DoubleToString(thicknessATR, 3),
                z.barsSincePivot,
                DoubleToString(reactionATR, 3),
                barsHeld,
                survived ? "1" : "0",
                DoubleToString(reactionATR_H, 3),
                brokeWithinHorizon ? "1" : "0");
      logged++;
   }

   FileClose(fileHandle);
   Print("ZoneOutcomeLogger: logged ", logged, " resolved zones to ",
         TerminalInfoString(TERMINAL_COMMONDATA_PATH), "\\Files\\ZoneOutcomes.csv");
}