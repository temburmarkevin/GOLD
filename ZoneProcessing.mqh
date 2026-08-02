//+------------------------------------------------------------------+
//|                                                ZoneProcessing.mqh |
//|     The heart of the indicator, split into two responsibilities:  |
//|                                                                    |
//|     DetectPivot()      - finds new pivots / creates zones. Only   |
//|                           ever called on bars past IgnoreLastBars |
//|                           so pivots aren't detected on bars that  |
//|                           haven't fully formed yet.               |
//|                                                                    |
//|     UpdateActiveZones() - confirmation + mitigation lifecycle for |
//|                           zones already tracked, PLUS the Order   |
//|                           Line lifecycle that rides alongside it: |
//|                                                                    |
//|        Box (unchanged):  unconfirmed -> confirmed (blue) ->       |
//|                           mitigated (lime), wick-touch driven.    |
//|                                                                    |
//|        Line (new):       born blue the instant the box confirms  |
//|                           -> recolors red/lime the instant the    |
//|                           box mitigates (also when bestBodyExtreme|
//|                           is locked in and gapScore is computed)  |
//|                           -> dies on the first candle CLOSE past  |
//|                           linePrice, independent of the box.      |
//|                                                                    |
//|     A zone now stays in the active list past box-mitigation,      |
//|     because its Line keeps needing close-through checks until it  |
//|     dies — only then does the zone fully drop out. Still O(bars)  |
//|     total: each bar only ever touches each active zone once.      |
//+------------------------------------------------------------------+
#ifndef SMC_SNIPER_ZONEPROCESSING_MQH
#define SMC_SNIPER_ZONEPROCESSING_MQH

//+------------------------------------------------------------------+
// focusHH/focusLL: optional price-band gate (defaults 0 = disabled, same
// as everywhere else in the focus feature). When both are set, a pivot
// whose zone body falls outside [focusLL, focusHH] is skipped entirely --
// it never becomes a pending zone. This is independent of, and on top of,
// the time-boundary trim FindFocusStartBar already does: that controls
// how far back scanning starts, this controls which prices are allowed
// to turn into zones once scanning is underway.
//+------------------------------------------------------------------+
void DetectPivot(int i, const MqlRates &rates[], const double &atr[],
                  datetime lastBarTime, bool drawOnChange,
                  double focusHH = 0, double focusLL = 0)
{
   bool isSupply = (rates[i].high > rates[i+1].high && rates[i].high > rates[i+2].high &&
                     rates[i].high > rates[i-1].high && rates[i].high > rates[i-2].high);
   bool isDemand = (rates[i].low < rates[i+1].low && rates[i].low < rates[i+2].low &&
                     rates[i].low < rates[i-1].low && rates[i].low < rates[i-2].low);

   if(!isSupply && !isDemand) return;

   bool skip = false;
   if(RequireFVG) {
      if(isDemand && rates[i-2].low <= rates[i].high) skip = true;
      if(isSupply && rates[i-2].high >= rates[i].low) skip = true;
   }
   if(skip) return;

   bool exists = false;
   for(int p = 0; p < pendingCount; p++)
      if(!pendingZones[p].deleted && pendingZones[p].pivotTime == rates[i].time) { exists = true; break; }
   if(exists) return;

   int obIdx = i;
   for(int j = i; j <= i+2; j++) {
      if(isDemand && rates[j].close < rates[j].open) { obIdx = j; break; }
      if(isSupply && rates[j].close > rates[j].open) { obIdx = j; break; }
   }

   double zoneHigh = isSupply ? rates[obIdx].high : rates[obIdx].open;
   double zoneLow  = isSupply ? rates[obIdx].open : rates[obIdx].low;

   // --- Price-band gate: if focus is active, throw out anything whose
   // zone body pokes outside [focusLL, focusHH]. Time-trimming alone
   // (FindFocusStartBar) still lets old, far-away prices in because it
   // only clips *when* scanning starts, not *which prices* qualify once
   // it's running -- this is what actually keeps supply/demand levels
   // confined to the range you asked for. ---
   bool focusActive = (focusHH > 0 && focusLL > 0);
   if(focusActive && (zoneHigh > focusHH || zoneLow < focusLL))
      return;

   ArrayResize(pendingZones, pendingCount + 1);
   pendingZones[pendingCount].pivotTime = rates[i].time;
   pendingZones[pendingCount].obTime = rates[obIdx].time;
   pendingZones[pendingCount].isSupply = isSupply;
   pendingZones[pendingCount].zoneHigh = zoneHigh;
   pendingZones[pendingCount].zoneLow  = zoneLow;
   pendingZones[pendingCount].pivotHigh = rates[i].high;
   pendingZones[pendingCount].pivotLow  = rates[i].low;
   pendingZones[pendingCount].pivotATR  = atr[i];
   pendingZones[pendingCount].barsSincePivot = 0;
   pendingZones[pendingCount].startTime = rates[obIdx].time;
   pendingZones[pendingCount].confirmed = false;
   pendingZones[pendingCount].mitigated = false;
   pendingZones[pendingCount].deleted = false;
   pendingZones[pendingCount].objName = "SMC_" + (string)rates[i].time + (isSupply ? "S" : "D");

   // --- Order Line init (not drawn yet — born at confirmation) ---
   pendingZones[pendingCount].lineDrawn = false;
   pendingZones[pendingCount].lineDead  = false;
   pendingZones[pendingCount].linePrice = isSupply ? rates[i].high : rates[i].low;
   pendingZones[pendingCount].bestBodyExtreme = isSupply
                                 ? MathMax(rates[obIdx].open, rates[obIdx].close)
                                 : MathMin(rates[obIdx].open, rates[obIdx].close);
   pendingZones[pendingCount].gapScore  = -1.0;
   pendingZones[pendingCount].mitATR    = 0.0;
   pendingZones[pendingCount].lineObjName = "SMC_" + (string)rates[i].time + (isSupply ? "S" : "D") + "_LN";

   ActiveAdd(pendingCount);
   pendingCount++;

   if(drawOnChange)
      DrawZone(pendingZones[pendingCount-1], true, lastBarTime);
}

//+------------------------------------------------------------------+
// isClosedBar = true  -> normal cadence: advances displacement age and
//                         evaluates confirmation (called once per newly
//                         closed bar, same as before).
// isClosedBar = false -> live check on the still-forming bar: mitigation
//                         only, no age increment, no confirmation flip.
//                         Safe to call every tick without skewing state.
//+------------------------------------------------------------------+
// atr[] is optional for callers that only need lifecycle without storing
// mitATR (none today). Pass the same ATR(14) series rates[] is indexed
// against so thicknessATR at mitigation matches ZoneOutcomeLogger's CSV.
void UpdateActiveZones(int i, const MqlRates &rates[], datetime lastBarTime,
                        bool drawOnChange, bool isClosedBar,
                        const double &atr[])
{
   for(int k = activeCount - 1; k >= 0; k--)
   {
      int idx = activeIdx[k];
      if(pendingZones[idx].pivotTime >= rates[i].time) continue; // zone not older than this bar yet

      if(isClosedBar) pendingZones[idx].barsSincePivot++;

      bool shouldDeactivate = false;
      bool stateChanged = false;

      // --- Confirmation (closed bars only — a forming candle's high/low
      // can still change, so we never flip confirmation mid-bar) ---
      if(isClosedBar && !pendingZones[idx].confirmed)
      {
         double moveReq = pendingZones[idx].pivotATR * ATR_Multiplier;
         if(pendingZones[idx].isSupply) {
            if(rates[i].low < pendingZones[idx].pivotLow && (pendingZones[idx].pivotHigh - rates[i].low) > moveReq) {
               pendingZones[idx].confirmed = true;
               stateChanged = true;
            }
         } else {
            if(rates[i].high > pendingZones[idx].pivotHigh && (rates[i].high - pendingZones[idx].pivotLow) > moveReq) {
               pendingZones[idx].confirmed = true;
               stateChanged = true;
            }
         }

         if(pendingZones[idx].confirmed)
         {
            // The Order Line is born the instant the box confirms.
            pendingZones[idx].lineDrawn = true;
            if(drawOnChange)
               DrawLine(pendingZones[idx], LineBlueColor);
         }

         if(!pendingZones[idx].confirmed && pendingZones[idx].barsSincePivot >= DisplacementBars)
         {
            pendingZones[idx].deleted = true;
            ObjectDelete(0, pendingZones[idx].objName);
            shouldDeactivate = true;
         }
      }

      // --- Track the deepest/highest candle BODY seen so far across the
      // box's span (origin candle -> ... -> mitigating candle). Only
      // relevant pre-mitigation; this is what gapScore gets built from. ---
      if(!shouldDeactivate && pendingZones[idx].confirmed && !pendingZones[idx].mitigated)
      {
         double bodyExtreme = pendingZones[idx].isSupply
                                 ? MathMax(rates[i].open, rates[i].close)
                                 : MathMin(rates[i].open, rates[i].close);
         if(pendingZones[idx].isSupply)
            pendingZones[idx].bestBodyExtreme = MathMax(pendingZones[idx].bestBodyExtreme, bodyExtreme);
         else
            pendingZones[idx].bestBodyExtreme = MathMin(pendingZones[idx].bestBodyExtreme, bodyExtreme);
      }

      // --- Mitigation: wick-touch, checked on every call (closed or live
      // forming bar), so a touch registers the instant price reaches the
      // zone. This is where gapScore gets locked in and the Line recolors. ---
      if(!shouldDeactivate && pendingZones[idx].confirmed && !pendingZones[idx].mitigated)
      {
         bool hit = pendingZones[idx].isSupply ? (rates[i].high >= pendingZones[idx].zoneLow)
                                                 : (rates[i].low <= pendingZones[idx].zoneHigh);
         if(hit)
         {
            // Fold the mitigating bar's own body into the span before
            // scoring the gap — the span is inclusive of this candle.
            double bodyExtreme = pendingZones[idx].isSupply
                                    ? MathMax(rates[i].open, rates[i].close)
                                    : MathMin(rates[i].open, rates[i].close);
            if(pendingZones[idx].isSupply)
               pendingZones[idx].bestBodyExtreme = MathMax(pendingZones[idx].bestBodyExtreme, bodyExtreme);
            else
               pendingZones[idx].bestBodyExtreme = MathMin(pendingZones[idx].bestBodyExtreme, bodyExtreme);

            pendingZones[idx].gapScore = pendingZones[idx].isSupply
                                 ? (pendingZones[idx].zoneHigh - pendingZones[idx].bestBodyExtreme)
                                 : (pendingZones[idx].bestBodyExtreme - pendingZones[idx].zoneLow);
            if(pendingZones[idx].gapScore < 0) pendingZones[idx].gapScore = 0;

            pendingZones[idx].mitigated = true;
            pendingZones[idx].mitTime = rates[i].time;
            // Lock ATR at the mitigation bar -- SweetSpot thicknessATR must
            // use this (not live ATR) to match ZoneOutcomes.csv mining.
            if(ArraySize(atr) > i && atr[i] > 0)
               pendingZones[idx].mitATR = atr[i];
            stateChanged = true;

            // Box mitigated -> recolor the Line (it stays alive though).
            if(pendingZones[idx].lineDrawn && !pendingZones[idx].lineDead)
               DrawLine(pendingZones[idx],
                        pendingZones[idx].isSupply ? LineSupplyColor : LineDemandColor);

            if(HideMitigated) {
               pendingZones[idx].deleted = true;
               ObjectDelete(0, pendingZones[idx].objName);
            }
            // NOTE: deliberately NOT deactivating here — the Line still
            // needs close-through checking even after the box is resolved.
         }
      }

      // --- Line death: first candle CLOSE past linePrice (not a wick
      // touch). Closed bars only — a forming candle's close isn't final.
      // This is independent of box mitigation state. ---
      if(!shouldDeactivate && pendingZones[idx].lineDrawn && !pendingZones[idx].lineDead && isClosedBar)
      {
         bool lineBroken = pendingZones[idx].isSupply
                              ? (rates[i].close > pendingZones[idx].linePrice)
                              : (rates[i].close < pendingZones[idx].linePrice);
         if(lineBroken)
         {
            pendingZones[idx].lineDead = true;
            ObjectDelete(0, pendingZones[idx].lineObjName);
            stateChanged = true;
            shouldDeactivate = true; // fully resolved: box state final, line dead
         }
      }

      if(shouldDeactivate)
         ActiveRemoveAt(k);

      if(drawOnChange && stateChanged && !pendingZones[idx].deleted)
         DrawZone(pendingZones[idx], !pendingZones[idx].confirmed, lastBarTime);
   }
}

#endif