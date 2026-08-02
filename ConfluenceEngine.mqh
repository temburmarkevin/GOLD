//+------------------------------------------------------------------+
//|                                             ConfluenceEngine.mqh |
//|   Answers one question: "who is actually in control right now?" |
//|   by making STR, DIST, THICKNESS and AGE vote together on the    |
//|   nearest live demand zone vs the nearest live supply zone, then |
//|   checks whether recent candle momentum agrees or fights it.     |
//|                                                                    |
//|   Weights come from ZoneOutcomes.csv mining: thickness dominates  |
//|   hold prediction, strength is secondary, age adds a small lift.  |
//|   DIST is kept as a live-only proximity vote (CSV has no dist).   |
//|   Independent of BiasEngine -- disagreement is itself useful.     |
//|                                                                    |
//|   Reads directly from pendingZones[]/activeIdx[] (ZoneTypes.mqh)  |
//|   with the identical eligibility filter Dashboard.mqh and         |
//|   BiasEngine.mqh use (live Order Line, confirmed, not deleted),   |
//|   so it can never show a zone the ladder itself doesn't show.     |
//|                                                                    |
//|   Rendering: draws exactly ONE row, using Dashboard.mqh's own      |
//|   helper functions (DbCreateLabel/DbCreateRect) and the geometry   |
//|   Dashboard.mqh exposes (g_dbConf*), into the single row of space  |
//|   Dashboard.mqh reserves below the ladder. This file must be       |
//|   included AFTER Dashboard.mqh in GOLD.mq5, and                   |
//|   ConfluenceEngineUpdate() must be called AFTER DashboardUpdate()  |
//|   every OnCalculate (see GOLD.mq5).                                |
//|                                                                    |
//|   Exposes:                                                         |
//|     g_ccDemandScore / g_ccSupplyScore - 0..100 control score       |
//|     g_ccVerdictText / g_ccVerdictColor - the rendered summary line |
//+------------------------------------------------------------------+
#ifndef SMC_SNIPER_CONFLUENCEENGINE_MQH
#define SMC_SNIPER_CONFLUENCEENGINE_MQH

double g_ccDemandScore  = 0.0;
double g_ccSupplyScore  = 0.0;
string g_ccVerdictText  = "";
color  g_ccVerdictColor = clrSilver;

//+------------------------------------------------------------------+
// The nearest live, confirmed zone on one side, plus its physical
// thickness -- the one field none of the existing engines score.
//+------------------------------------------------------------------+
struct CcNearest
{
   bool   found;
   double price;
   double dist;
   int    age;
   double str;
   double thickness;
};

//+------------------------------------------------------------------+
CcNearest CcFindNearest(bool wantSupply, double currentPrice, double atrValue)
{
   CcNearest best;
   best.found = false;
   best.price = 0; best.dist = 0; best.age = 0; best.str = 0; best.thickness = 0;
   double bestDist = -1.0;

   for(int k = 0; k < activeCount; k++)
   {
      int idx = activeIdx[k];
      PendingZone z = pendingZones[idx];

      if(!z.lineDrawn || z.lineDead || z.deleted) continue;
      if(!z.confirmed) continue;
      if(z.isSupply != wantSupply) continue;

      double dist = MathAbs(z.linePrice - currentPrice);
      if(!best.found || dist < bestDist)
      {
         bestDist        = dist;
         best.found      = true;
         best.price      = z.linePrice;
         best.dist       = dist;
         best.age        = z.barsSincePivot;
         best.str        = z.mitigated ? GapToStrength(z.gapScore, MathAbs(z.zoneHigh - z.zoneLow)) : 100.0;
         best.thickness  = MathAbs(z.zoneHigh - z.zoneLow);
      }
   }
   return best;
}

//+------------------------------------------------------------------+
// Closer = higher score. At dist == CcDistRefPips, score == 50.
//+------------------------------------------------------------------+
double CcDistScore(double dist)
{
   if(CcDistRefPips <= 0) return 0.0;
   return 100.0 / (1.0 + dist / CcDistRefPips);
}

//+------------------------------------------------------------------+
// Physical size stacked at this zone, normalized against ATR so a
// "thick" zone means the same thing in quiet and fast markets alike.
// CSV mining: strongest single predictor of hold (AUC ~0.79).
//+------------------------------------------------------------------+
double CcThickScore(double thickness, double atrValue)
{
   if(atrValue <= 0 || CcThicknessATRMult <= 0) return 0.0;
   double score = 100.0 * thickness / (atrValue * CcThicknessATRMult);
   return MathMin(100.0, MathMax(0.0, score));
}

//+------------------------------------------------------------------+
// Maturity vote -- bars since pivot, capped at CcAgeRefBars = 100.
// CSV mining: weak alone, but lifts the blend when paired with thick.
//+------------------------------------------------------------------+
double CcAgeScore(int ageBars)
{
   if(CcAgeRefBars <= 0) return 0.0;
   return MathMin(100.0, MathMax(0.0, 100.0 * (double)ageBars / CcAgeRefBars));
}

//+------------------------------------------------------------------+
// Blend the four votes into one 0..100 control score for a side. A
// side with no qualifying zone in range scores 0 -- it isn't in the
// fight at all.
//+------------------------------------------------------------------+
double CcControlScore(const CcNearest &z, double atrValue)
{
   if(!z.found) return 0.0;
   double wSum = CcWeightSTR + CcWeightDIST + CcWeightTHICK + CcWeightAGE;
   if(wSum <= 0) wSum = 1.0;

   double s = CcWeightSTR   * z.str
            + CcWeightDIST  * CcDistScore(z.dist)
            + CcWeightTHICK * CcThickScore(z.thickness, atrValue)
            + CcWeightAGE   * CcAgeScore(z.age);
   return s / wSum;
}

//+------------------------------------------------------------------+
// Net candle-body direction over the last CcMomentumBars CLOSED bars.
// -100..+100, positive = bullish momentum. This is a tilt/confirmation
// check only -- it never changes the control score itself, it just
// flags whether the tape agrees with whichever side is winning.
//+------------------------------------------------------------------+
double CcMomentumBias()
{
   int n = MathMax(1, CcMomentumBars);
   double opens[], closes[];
   ArraySetAsSeries(opens, true);
   ArraySetAsSeries(closes, true);

   if(CopyOpen(_Symbol, PERIOD_CURRENT, 1, n, opens) <= 0)   return 0.0;
   if(CopyClose(_Symbol, PERIOD_CURRENT, 1, n, closes) <= 0) return 0.0;

   double bull = 0.0, bear = 0.0;
   for(int i = 0; i < n; i++)
   {
      double body = closes[i] - opens[i];
      if(body > 0) bull += body;
      else         bear += -body;
   }

   double total = bull + bear;
   if(total <= 0) return 0.0;
   return 100.0 * (bull - bear) / total;
}

//+------------------------------------------------------------------+
// Call once per OnCalculate, AFTER DashboardUpdate() (needs the
// geometry it exposes) and after BiasEngineUpdate() (order doesn't
// matter between those two, this engine is fully independent).
//+------------------------------------------------------------------+
void ConfluenceEngineUpdate(double currentPrice, double atrValue)
{
   if(!ShowDashboard) return;

   CcNearest dem = CcFindNearest(false, currentPrice, atrValue);
   CcNearest sup = CcFindNearest(true,  currentPrice, atrValue);

   g_ccDemandScore = CcControlScore(dem, atrValue);
   g_ccSupplyScore = CcControlScore(sup, atrValue);

   double total = g_ccDemandScore + g_ccSupplyScore;
   double pct   = (total > 0.0) ? 100.0 * (g_ccDemandScore - g_ccSupplyScore) / total : 0.0;
   double absPct = MathAbs(pct);

   string verdict;
   color  vColor;

   if(!dem.found && !sup.found)
   {
      verdict = "NO ZONES IN RANGE";
      vColor  = NeutralColor;
   }
   else if(absPct >= CcStrongTh)
   {
      verdict = (pct > 0) ? "DEMAND IN CONTROL" : "SUPPLY IN CONTROL";
      vColor  = (pct > 0) ? BullishColor : BearishColor;
   }
   else if(absPct >= CcLeanTh)
   {
      verdict = (pct > 0) ? "DEMAND LEANING" : "SUPPLY LEANING";
      vColor  = (pct > 0) ? BullishColor : BearishColor;
   }
   else
   {
      verdict = "CONTESTED";
      vColor  = NeutralColor;
   }

   // Momentum only speaks up when there's an actual verdict to agree or
   // disagree with -- irrelevant noise in a genuinely contested market.
   string momTxt = "";
   if(absPct >= CcLeanTh)
   {
      double momentum = CcMomentumBias();
      if(MathAbs(momentum) >= CcMomentumAgreeTh)
      {
         bool sameDirection = (pct > 0 && momentum > 0) || (pct < 0 && momentum < 0);
         momTxt = sameDirection ? "  +MOMENTUM CONFIRMS" : "  MOMENTUM DIVERGES";
      }
   }

   g_ccVerdictColor = vColor;
   g_ccVerdictText  = StringFormat("CONFLUENCE: %-12s DEM %.0f  SUP %.0f  (S+D+T+A)%s",
                                    verdict, g_ccDemandScore, g_ccSupplyScore, momTxt);

   //--- Render: one row, in the space Dashboard.mqh reserved for it -----
   if(!g_dbConfReady) return;

   DbCreateRect(DB_PREFIX + "DIVCONF", g_dbConfSubWin, g_dbConfPx, g_dbConfY, g_dbConfPanelW, 1, DB_GRIDLINE);
   DbCreateLabel(DB_PREFIX + "CONFLUENCE", g_dbConfSubWin, g_dbConfDemX, g_dbConfY + 4,
                 g_ccVerdictText, g_ccVerdictColor, DB_FONT_SIZE);
}

#endif