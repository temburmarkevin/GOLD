//+------------------------------------------------------------------+
//|                                                       Utils.mqh |
//|                          Small standalone helper functions       |
//+------------------------------------------------------------------+
#ifndef SMC_SNIPER_UTILS_MQH
#define SMC_SNIPER_UTILS_MQH

// rates[] is series-ordered (index 0 = newest). Binary search for the first
// index whose time is <= targetTime. Used once per call to find how many
// bars are new since the last sweep — O(log n) instead of a linear scan.
int FindBoundaryIndex(const MqlRates &rates[], int count, datetime targetTime)
{
   int lo = 0, hi = count - 1;
   while(lo < hi)
   {
      int mid = (lo + hi) / 2;
      if(rates[mid].time <= targetTime) hi = mid;
      else lo = mid + 1;
   }
   return lo;
}

// rates[] is series-ordered (index 0 = newest, increasing index = older).
// Requires BOTH InpFocusHH and InpFocusLL to be set (nonzero) — if either
// one is 0, focus is disabled and defaultStartBar is returned unchanged.
// When both are set, scans forward from "now" toward the past
// (i = 0 .. count-1) to find the most recent bar whose high
// reaches/exceeds InpFocusHH, and the most recent bar whose low
// reaches/exceeds InpFocusLL (low <= InpFocusLL). Returns the index of
// whichever of those two is further back (the larger index / earlier in
// time), clamped to at most defaultStartBar so it can only tighten the
// scan, never extend it beyond LookbackMonths. If either level is never
// touched within the loaded window, returns defaultStartBar unchanged.
int FindFocusStartBar(const MqlRates &rates[], int count, int defaultStartBar,
                       double focusHH, double focusLL)
{
   if(focusHH <= 0 || focusLL <= 0)
      return defaultStartBar;

   int idxHH = -1, idxLL = -1;
   for(int i = 0; i < count; i++)
   {
      if(idxHH < 0 && rates[i].high >= focusHH) idxHH = i;
      if(idxLL < 0 && rates[i].low  <= focusLL) idxLL = i;

      if(idxHH >= 0 && idxLL >= 0)
         break;
   }

   if(idxHH < 0 || idxLL < 0)
      return defaultStartBar;

   int focusIdx = MathMax(idxHH, idxLL);
   return MathMin(defaultStartBar, focusIdx);
}

//+------------------------------------------------------------------+
// Converts a mitigated zone's gapScore (price units) into a 0-100 strength
// rating. Normalized against the zone's OWN thickness (zoneHigh - zoneLow)
// -- "what fraction of this zone's own size is still untested," decoupled
// from absolute zone size.
//
// Direction: LARGER untested gap = higher strength. Originally built the
// other way around (small gap = strong, on the theory that a close body
// approach meant the level had been "proven"). Validated against ~14.5k
// logged zone outcomes (ZoneOutcomeLogger.mq5) after the ATR->thickness
// normalization fix: across every thickness band with no exception, low
// normGap (small untested space) zones broke faster and reacted less than
// high normGap (large untested space) zones -- the opposite of the
// original theory. Reading: a wick-only touch with real candle bodies
// staying well clear of the edge signals fresh, undisturbed liquidity; a
// body creeping right up to the edge before the final wick mitigates
// suggests the level's already being chewed through. Flipped to match.
//
// PLACEHOLDER THRESHOLDS — bucket cutoffs retuned to real quintile edges
// from ~14.5k logged zone outcomes (ZoneOutcomeLogger.mq5's normGap
// column), replacing the earlier 0.10/0.25/0.50/1.00 guess that left the
// top bucket almost empty. These split the observed population into ~20%
// per band. Re-derive periodically as more outcome data comes in.
//+------------------------------------------------------------------+
double GapToStrength(double gapScore, double zoneThickness)
{
   if(zoneThickness <= 0) return 50.0; // can't normalize, neutral fallback

   double normGap = gapScore / zoneThickness;

   if(normGap <= 0.05) return 15.0;
   if(normGap <= 0.19) return 30.0;
   if(normGap <= 0.40) return 50.0;
   if(normGap <= 0.67) return 70.0;
   return 90.0;
}

#endif