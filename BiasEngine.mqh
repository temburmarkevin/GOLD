//+------------------------------------------------------------------+
//|                                                   BiasEngine.mqh |
//|   Weighted supply/demand bias scorer, sourced DIRECTLY from the  |
//|   same live zone data Dashboard.mqh reads (pendingZones[] /      |
//|   activeIdx[]). Classic path (BiasReferenceEnabled=false) uses   |
//|   CSV-mined quality weights: thickness-led STR/THICK/AGE blend   |
//|   in the WEIGHT numerator, then distance decay. Recomputes fresh |
//|   every OnCalculate, right before DashboardUpdate().             |
//|                                                                    |
//|   Depends only on ZoneTypes.mqh (PendingZone, pendingZones[],    |
//|   activeIdx[], activeCount) and Utils.mqh (GapToStrength) — both |
//|   are included before this in GOLD.mq5, so include order is:     |
//|   Inputs -> ZoneTypes -> Utils -> Drawing -> ZoneProcessing ->    |
//|   BiasEngine -> Dashboard.                                        |
//|                                                                    |
//|   Scope: g_bzDemand[]/g_bzSupply[] still collect EVERY eligible   |
//|   zone (so the ladder can show as many rows as it wants), but all |
//|   the scoring math -- composite, nearest contest, floor, ceiling  |
//|   -- only looks at the nearest BiasTopN zones per side. Zones     |
//|   beyond that stay in the array with weight 0.0 (harmless if the  |
//|   ladder still displays them; they just don't vote).              |
//|                                                                    |
//|   Exposes (read by Dashboard.mqh):                                |
//|     g_bzDemand[] / g_bzSupply[]  - nearest-first rows, each with |
//|                                    a computed WEIGHT field        |
//|     g_bzDemandCount / g_bzSupplyCount                             |
//|     g_bzComposite  - -100..+100, negative = supply-heavy          |
//|     g_bzLabel       - -2..+2 (see BzLabelToString)                |
//|     g_bzNearestContest - nearest-bid vs nearest-ask pull only     |
//|     g_bzFloor / g_bzHaveFloor     - nearest demand zone clearing  |
//|                                     BiasFloorStrengthTh           |
//|     g_bzCeiling / g_bzHaveCeiling - mirror, supply side           |
//|     g_bzDecoyDemand/Supply        - nearest sub-threshold zone    |
//|                                     (weak liquidity before floor) |
//|     Dashboard ENGINE block:                                       |
//|       line 1 - label / composite / contest                        |
//|       line 2 - D/ and S/ decoy + d/t (own row, won't clip)       |
//|       line 3 - floor / ceil only                                  |
//+------------------------------------------------------------------+
#ifndef SMC_SNIPER_BIASENGINE_MQH
#define SMC_SNIPER_BIASENGINE_MQH

struct BzZone
{
   double price;
   double dist;
   int    age;
   double str;
   double weight;
   double thickness;      // zoneHigh-zoneLow in price -- for d/t readout
   double thicknessATR;   // thickness / ATR-at-mitigation (CSV yardstick)
};

BzZone g_bzDemand[];
BzZone g_bzSupply[];
int    g_bzDemandCount = 0;
int    g_bzSupplyCount = 0;

double g_bzComposite      = 0.0;
int    g_bzLabel          = 0;
double g_bzNearestContest = 0.0;

BzZone g_bzFloor;
BzZone g_bzCeiling;
BzZone g_bzDecoyDemand;
BzZone g_bzDecoySupply;
bool   g_bzHaveFloor        = false;
bool   g_bzHaveCeiling      = false;
bool   g_bzHaveDecoyDemand  = false;
bool   g_bzHaveDecoySupply  = false;

bool   g_bzReferenceOffline = false;
bool   g_bzReferenceAnchorSet = false;
BiasReferenceSide g_bzReferenceSideLast = REF_DEMAND;
int    g_bzReferenceZoneIndexLast = 0;
double g_bzReferenceAnchorPrice = 0.0;
double g_bzReferenceAnchorStrength = 0.0;
int    g_bzReferenceAnchorIndex = 0;
double g_bzRefDemandSum = 0.0;
double g_bzRefSupplySum = 0.0;
double g_bzReferenceOppositePrice = 0.0;
double g_bzReferenceOppositeStrength = 0.0;
int    g_bzReferenceOppositeIndex = 0;

//+------------------------------------------------------------------+
// CSV-backed zone quality (0..100), then distance-decayed into WEIGHT.
// Thickness dominates hold prediction in ZoneOutcomes.csv; STR alone
// was the old numerator and under-ranked thick zones.
//+------------------------------------------------------------------+
double BzThickScore(double thicknessATR)
{
   if(BiasThickATRMult <= 0) return 0.0;
   return MathMin(100.0, MathMax(0.0, 100.0 * thicknessATR / BiasThickATRMult));
}

double BzAgeScore(int ageBars)
{
   if(BiasAgeRefBars <= 0) return 0.0;
   return MathMin(100.0, MathMax(0.0, 100.0 * (double)ageBars / BiasAgeRefBars));
}

double BzZoneQuality(double str, double thicknessATR, int ageBars)
{
   double wSum = BiasWeightSTR + BiasWeightTHICK + BiasWeightAGE;
   if(wSum <= 0) wSum = 1.0;
   return (BiasWeightSTR   * str
         + BiasWeightTHICK * BzThickScore(thicknessATR)
         + BiasWeightAGE   * BzAgeScore(ageBars)) / wSum;
}

double BzZoneWeight(double str, double thicknessATR, int ageBars, double dist)
{
   double quality = BzZoneQuality(str, thicknessATR, ageBars);
   if(quality <= 0) return 0.0;
   return quality / MathPow(1.0 + dist, BiasDistDecay);
}

//+------------------------------------------------------------------+
void BzInsertionSort(BzZone &arr[], int count)
{
   for(int a = 1; a < count; a++)
   {
      BzZone key = arr[a];
      int b = a - 1;
      while(b >= 0 && arr[b].dist > key.dist)
      {
         arr[b+1] = arr[b];
         b--;
      }
      arr[b+1] = key;
   }
}

//+------------------------------------------------------------------+
string BzLabelToString(int lbl)
{
   switch(lbl)
   {
      case -2: return "STRONG BEARISH";
      case -1: return "BEARISH";
      case  1: return "BULLISH";
      case  2: return "STRONG BULLISH";
      default: return "NEUTRAL";
   }
}

//+------------------------------------------------------------------+
// Nearest zone (arr assumed nearest-first) that clears strength AND
// thicknessATR bars (CSV structural floor/ceiling). Returns a zone
// with str==0 if nothing qualifies.
//+------------------------------------------------------------------+
BzZone BzNearestQualifying(const BzZone &arr[], int count, double strengthTh, double thickATRTh)
{
   BzZone none; none.price = 0; none.dist = 0; none.age = 0; none.str = 0; none.weight = 0; none.thickness = 0; none.thicknessATR = 0;
   for(int i = 0; i < count; i++)
      if(arr[i].str >= strengthTh && arr[i].thicknessATR >= thickATRTh)
         return arr[i];
   return none;
}

//+------------------------------------------------------------------+
// Nearest zone that fails the structural bar -- decoy liquidity before
// the real floor/ceiling. Matches the same STR+thick rule inverted.
//+------------------------------------------------------------------+
BzZone BzNearestBelowTh(const BzZone &arr[], int count, double strengthTh, double thickATRTh)
{
   BzZone none; none.price = 0; none.dist = 0; none.age = 0; none.str = 0; none.weight = 0; none.thickness = 0; none.thicknessATR = 0;
   for(int i = 0; i < count; i++)
      if(arr[i].str < strengthTh || arr[i].thicknessATR < thickATRTh)
         return arr[i];
   return none;
}

//+------------------------------------------------------------------+
// dist / zone thickness in price units -- shown as "d/t" on the row.
//+------------------------------------------------------------------+
double BzDistOverThick(double dist, double thickness)
{
   if(thickness <= 0) return 0.0;
   return dist / thickness;
}

//+------------------------------------------------------------------+
// Floor/ceiling/decoy are structural reads -- scan the FULL nearest-
// sorted ladder, not just the top-N weight voters.
//+------------------------------------------------------------------+
void BzUpdateStructuralLevels()
{
   g_bzFloor        = BzNearestQualifying(g_bzDemand, g_bzDemandCount, BiasFloorStrengthTh, BiasFloorThickATR);
   g_bzCeiling      = BzNearestQualifying(g_bzSupply, g_bzSupplyCount, BiasCeilingStrengthTh, BiasCeilingThickATR);
   g_bzDecoyDemand  = BzNearestBelowTh(g_bzDemand, g_bzDemandCount, BiasFloorStrengthTh, BiasFloorThickATR);
   g_bzDecoySupply  = BzNearestBelowTh(g_bzSupply, g_bzSupplyCount, BiasCeilingStrengthTh, BiasCeilingThickATR);
   g_bzHaveFloor       = (g_bzFloor.str       > 0);
   g_bzHaveCeiling     = (g_bzCeiling.str     > 0);
   g_bzHaveDecoyDemand = (g_bzDecoyDemand.str > 0);
   g_bzHaveDecoySupply = (g_bzDecoySupply.str > 0);
}

//+------------------------------------------------------------------+
// Engine continuation row: D/ and S/ decoy + d/t (was clipped when
// crammed onto the main ENGINE line -- lives on its own row now).
//+------------------------------------------------------------------+
string BzEngineDSRowText()
{
   string dTxt = g_bzHaveDecoyDemand
      ? StringFormat("D/ decoy %.2f(STR%.0f) d/t %.1f",
                     g_bzDecoyDemand.price, g_bzDecoyDemand.str,
                     BzDistOverThick(g_bzDecoyDemand.dist, g_bzDecoyDemand.thickness))
      : "D/ --";

   string sTxt = g_bzHaveDecoySupply
      ? StringFormat("S/ decoy %.2f(STR%.0f) d/t %.1f",
                     g_bzDecoySupply.price, g_bzDecoySupply.str,
                     BzDistOverThick(g_bzDecoySupply.dist, g_bzDecoySupply.thickness))
      : "S/ --";

   return StringFormat("%s  %s", dTxt, sTxt);
}

//+------------------------------------------------------------------+
// Floor row only -- structural floor/ceiling, no decoy or d/t here.
//+------------------------------------------------------------------+
string BzFloorRowText()
{
   string floorTxt = g_bzHaveFloor
      ? StringFormat("floor %.2f(STR%.0f)", g_bzFloor.price, g_bzFloor.str)
      : "floor --";

   string ceilingTxt = g_bzHaveCeiling
      ? StringFormat("ceil %.2f(STR%.0f)", g_bzCeiling.price, g_bzCeiling.str)
      : "ceil --";

   return StringFormat("%s  %s", floorTxt, ceilingTxt);
}

//+------------------------------------------------------------------+
// Call once per OnCalculate, BEFORE DashboardUpdate(). Rebuilds the
// engine's zone lists straight from pendingZones[]/activeIdx[] using
// the identical eligibility filter Dashboard.mqh uses (live Order Line,
// not dead, confirmed) so row order/count always matches the ladder.
//+------------------------------------------------------------------+
void BiasEngineUpdate(double currentPrice, double atrValue)
{
   ArrayResize(g_bzDemand, activeCount);
   ArrayResize(g_bzSupply, activeCount);
   g_bzDemandCount = 0;
   g_bzSupplyCount = 0;

   for(int k = 0; k < activeCount; k++)
   {
      int idx = activeIdx[k];
      PendingZone z = pendingZones[idx];

      if(!z.lineDrawn || z.lineDead || z.deleted) continue;
      if(!z.confirmed) continue;

      double strength = z.mitigated ? GapToStrength(z.gapScore, z.zoneHigh - z.zoneLow) : 100.0;
      double thickness = MathAbs(z.zoneHigh - z.zoneLow);
      // Match ZoneOutcomeLogger / SweetSpot: thickness / ATR-at-mitigation.
      double atrForThick = (z.mitATR > 0.0) ? z.mitATR : atrValue;
      double thicknessATR = (atrForThick > 0.0) ? thickness / atrForThick : 0.0;

      BzZone e;
      e.price        = z.linePrice;
      e.dist         = MathAbs(z.linePrice - currentPrice);
      e.age          = z.barsSincePivot;
      e.str          = strength;
      e.weight       = 0.0; // filled in below
      e.thickness    = thickness;
      e.thicknessATR = thicknessATR;

      if(z.isSupply) g_bzSupply[g_bzSupplyCount++] = e;
      else           g_bzDemand[g_bzDemandCount++] = e;
   }

   BzInsertionSort(g_bzDemand, g_bzDemandCount);
   BzInsertionSort(g_bzSupply, g_bzSupplyCount);

   g_bzReferenceOffline = false;
   g_bzRefDemandSum = 0.0;
   g_bzRefSupplySum = 0.0;

   int nDem = MathMin(BiasTopN, g_bzDemandCount);
   int nSup = MathMin(BiasTopN, g_bzSupplyCount);
   for(int i = 0; i < nDem; i++)
      g_bzDemand[i].weight = BzZoneWeight(g_bzDemand[i].str, g_bzDemand[i].thicknessATR,
                                          g_bzDemand[i].age, g_bzDemand[i].dist);
   for(int i = 0; i < nSup; i++)
      g_bzSupply[i].weight = BzZoneWeight(g_bzSupply[i].str, g_bzSupply[i].thicknessATR,
                                          g_bzSupply[i].age, g_bzSupply[i].dist);

   if(!BiasReferenceEnabled)
   {
      // Fallback to the classic weight-based bias engine when the reference
      // mode is disabled.
      double demandTotal = 0.0, supplyTotal = 0.0;
      for(int i = 0; i < nDem; i++)
         demandTotal += g_bzDemand[i].weight;
      for(int i = 0; i < nSup; i++)
         supplyTotal += g_bzSupply[i].weight;

      g_bzComposite = 0.0;
      if(demandTotal + supplyTotal > 0.0)
         g_bzComposite = 100.0 * (demandTotal - supplyTotal) / (demandTotal + supplyTotal);

      g_bzNearestContest = 0.0;
      if(nDem > 0 && nSup > 0)
      {
         double dW = g_bzDemand[0].weight, sW = g_bzSupply[0].weight;
         if(dW + sW > 0.0)
            g_bzNearestContest = 100.0 * (dW - sW) / (dW + sW);
      }

      double absC = MathAbs(g_bzComposite);
      if(absC >= BiasStrongTh)
         g_bzLabel = (g_bzComposite < 0) ? -2 : 2;
      else if(absC >= BiasLeanTh)
         g_bzLabel = (g_bzComposite < 0) ? -1 : 1;
      else
         g_bzLabel = 0;

      BzUpdateStructuralLevels();
      return;
   }

   int refIndex = MathMax(1, BiasReferenceZoneIndex);
   bool refDemand = (BiasReferenceSideInput == REF_DEMAND);
   int sideCount = refDemand ? g_bzDemandCount : g_bzSupplyCount;

   bool refSettingsChanged = !g_bzReferenceAnchorSet ||
                             (g_bzReferenceSideLast != BiasReferenceSideInput) ||
                             (g_bzReferenceZoneIndexLast != BiasReferenceZoneIndex);

   if(refSettingsChanged)
   {
      g_bzReferenceAnchorSet = false;
      g_bzReferenceSideLast = BiasReferenceSideInput;
      g_bzReferenceZoneIndexLast = BiasReferenceZoneIndex;
   }

   // If the user changed the reference inputs, clear the stored anchor.
   if(!g_bzReferenceAnchorSet)
   {
      if(refIndex > sideCount)
      {
         g_bzReferenceOffline = true;
         g_bzComposite = 0.0;
         g_bzNearestContest = 0.0;
         g_bzLabel = 0;
         g_bzHaveFloor = false;
         g_bzHaveCeiling = false;
         g_bzHaveDecoyDemand = false;
         g_bzHaveDecoySupply = false;
         BzUpdateStructuralLevels();
         return;
      }

      int anchorPos = refIndex - 1;
      BzZone anchor = refDemand ? g_bzDemand[anchorPos] : g_bzSupply[anchorPos];

      g_bzReferenceAnchorPrice = anchor.price;
      g_bzReferenceAnchorStrength = anchor.str;
      g_bzReferenceAnchorIndex = refIndex;
      g_bzReferenceAnchorSet = true;
   }

   // Anchor is stored by price; locate it in the current nearest-first arrays
   int foundPos = -1;
   if(g_bzReferenceAnchorSet)
   {
      if(refDemand)
      {
         for(int i = 0; i < g_bzDemandCount; i++)
            if(MathAbs(g_bzDemand[i].price - g_bzReferenceAnchorPrice) <= _Point * 16)
            { foundPos = i; break; }
      }
      else
      {
         for(int i = 0; i < g_bzSupplyCount; i++)
            if(MathAbs(g_bzSupply[i].price - g_bzReferenceAnchorPrice) <= _Point * 16)
            { foundPos = i; break; }
      }

      if(foundPos < 0)
      {
         // Anchor disappeared (mitigated/removed) — mark offline and clear stored anchor
         g_bzReferenceOffline = true;
         g_bzReferenceAnchorSet = false;
         g_bzComposite = 0.0;
         g_bzNearestContest = 0.0;
         g_bzLabel = 0;
         BzUpdateStructuralLevels();
         return;
      }

      // Update stored index to current position
      g_bzReferenceAnchorIndex = foundPos + 1;
   }

   int currentAnchorIndex = g_bzReferenceAnchorIndex;
   int sumCount = MathMax(0, currentAnchorIndex - 1);

   // Mirror the same count on both sides: sum the nearest `sumCount` STR values
   g_bzRefDemandSum = 0.0;
   g_bzRefSupplySum = 0.0;
   for(int i = 0; i < sumCount; i++)
   {
      if(i < g_bzDemandCount) g_bzRefDemandSum += g_bzDemand[i].str;
      if(i < g_bzSupplyCount) g_bzRefSupplySum += g_bzSupply[i].str;
   }

   // Also capture the opposite-side same-index zone (if present) for display
   g_bzReferenceOppositeIndex = 0;
   g_bzReferenceOppositePrice = 0.0;
   g_bzReferenceOppositeStrength = 0.0;
   int oppPos = currentAnchorIndex - 1;
   if(oppPos >= 0)
   {
      if(refDemand)
      {
         if(oppPos < g_bzSupplyCount)
         {
            g_bzReferenceOppositeIndex = oppPos + 1;
            g_bzReferenceOppositePrice = g_bzSupply[oppPos].price;
            g_bzReferenceOppositeStrength = g_bzSupply[oppPos].str;
         }
      }
      else
      {
         if(oppPos < g_bzDemandCount)
         {
            g_bzReferenceOppositeIndex = oppPos + 1;
            g_bzReferenceOppositePrice = g_bzDemand[oppPos].price;
            g_bzReferenceOppositeStrength = g_bzDemand[oppPos].str;
         }
      }
   }

   g_bzComposite = 0.0;
   if(g_bzRefDemandSum + g_bzRefSupplySum > 0.0)
      g_bzComposite = 100.0 * (g_bzRefDemandSum - g_bzRefSupplySum) /
                        (g_bzRefDemandSum + g_bzRefSupplySum);

   g_bzNearestContest = 0.0;
   double absC = MathAbs(g_bzComposite);
   if(absC >= BiasStrongTh)
      g_bzLabel = (g_bzComposite < 0) ? -2 : 2;
   else if(absC >= BiasLeanTh)
      g_bzLabel = (g_bzComposite < 0) ? -1 : 1;
   else
      g_bzLabel = 0;

   if((refDemand && currentPrice <= g_bzReferenceAnchorPrice) ||
      (!refDemand && currentPrice >= g_bzReferenceAnchorPrice))
   {
      g_bzReferenceOffline = true;
      g_bzComposite = 0.0;
      g_bzNearestContest = 0.0;
      g_bzLabel = 0;
   }

   BzUpdateStructuralLevels();
}

#endif