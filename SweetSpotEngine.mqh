//+------------------------------------------------------------------+
//|                                              SweetSpotEngine.mqh |
//|   Flags live zones that match the age/thickness/strength         |
//|   combinations mined from ~18k logged zone outcomes               |
//|   (ZoneOutcomeLogger.mq5 -> ZoneOutcomes.csv). Answers: "of the    |
//|   zones on the board right now, which ones actually match the     |
//|   patterns that historically held?"                               |
//|                                                                    |
//|   Four tiers, checked tightest-first. DEMAND and SUPPLY use       |
//|   SEPARATE age/thickness/strength cutoffs -- DEMAND is age-heavy, |
//|   SUPPLY is thick-led (str floor 30). GATE on both sides also     |
//|   requires str>=30 and thk>=0.5 to cut noisy low-quality zones.   |
//|                                                                    |
//|   STACK (optional): side-aware co-live price stacks mined from    |
//|   CSV with linePrice+atrAtMit. Higher tier + weaker partner on   |
//|   the same side within SweetSpotStackMaxATR. Orientation:         |
//|   DEMAND partner below, SUPPLY partner above. Zones in between   |
//|   are allowed -- distance is ATR, not adjacency.                  |
//|                                                                    |
//|   Reads directly from pendingZones[]/activeIdx[] (ZoneTypes.mqh)  |
//|   with the same eligibility filter Dashboard/Confluence use, plus |
//|   one extra requirement: the zone must be MITIGATED.              |
//|                                                                    |
//|   Ranks qualifying zones by distance to price and renders the 3  |
//|   nearest. Must be included AFTER Dashboard.mqh + Confluence.     |
//+------------------------------------------------------------------+
#ifndef SMC_SNIPER_SWEETSPOTENGINE_MQH
#define SMC_SNIPER_SWEETSPOTENGINE_MQH

enum SsTier
{
   SS_TIER_NONE      = 0,
   SS_TIER_GATE      = 1,
   SS_TIER_VOLUME    = 2,
   SS_TIER_BALANCE   = 3,
   SS_TIER_PRECISION = 4
};

//+------------------------------------------------------------------+
// One qualifying zone, ready to rank/render.
//+------------------------------------------------------------------+
struct SsZone
{
   bool     found;
   bool     isSupply;
   double   price;
   double   dist;
   int      ageBars;
   double   thicknessATR;
   double   strength;
   double   mitATR;          // ATR yardstick for stack distance
   SsTier   tier;
   string   lineObjName;
   bool     stacked;         // CSV-backed co-live stack partner found
   SsTier   stackPartnerTier;
   double   stackPartnerPrice;
   double   stackDistATR;
};

// Zones already alerted on, so a still-qualifying zone doesn't refire every
// tick. Stack upgrades use name+"|STACK" so a later stack still notifies once.
string g_ssAlerted[];
int    g_ssAlertedCount = 0;

//+------------------------------------------------------------------+
bool SsAlreadyAlerted(string name)
{
   for(int i = 0; i < g_ssAlertedCount; i++)
      if(g_ssAlerted[i] == name) return true;
   return false;
}

void SsMarkAlerted(string name)
{
   ArrayResize(g_ssAlerted, g_ssAlertedCount + 1);
   g_ssAlerted[g_ssAlertedCount] = name;
   g_ssAlertedCount++;
}

//+------------------------------------------------------------------+
SsTier SsClassify(bool isSupply, int ageBars, double thicknessATR, double strength)
{
   double precAge, precThk, precStr;
   double balAge,  balThk,  balStr;
   double volAge,  volThk,  volStr;
   double gateAge, gateStr, gateThk;

   if(isSupply)
   {
      precAge = SweetSpotSupplyPrecisionAge;  precThk = SweetSpotSupplyPrecisionThickATR;  precStr = SweetSpotSupplyPrecisionStr;
      balAge  = SweetSpotSupplyBalanceAge;    balThk  = SweetSpotSupplyBalanceThickATR;    balStr  = SweetSpotSupplyBalanceStr;
      volAge  = SweetSpotSupplyVolumeAge;     volThk  = SweetSpotSupplyVolumeThickATR;     volStr  = SweetSpotSupplyVolumeStr;
      gateAge = SweetSpotSupplyGateAge;       gateStr = SweetSpotSupplyGateStr;             gateThk = SweetSpotSupplyGateThickATR;
   }
   else
   {
      precAge = SweetSpotDemandPrecisionAge;  precThk = SweetSpotDemandPrecisionThickATR;  precStr = SweetSpotDemandPrecisionStr;
      balAge  = SweetSpotDemandBalanceAge;    balThk  = SweetSpotDemandBalanceThickATR;    balStr  = SweetSpotDemandBalanceStr;
      volAge  = SweetSpotDemandVolumeAge;     volThk  = SweetSpotDemandVolumeThickATR;     volStr  = SweetSpotDemandVolumeStr;
      gateAge = SweetSpotDemandGateAge;       gateStr = SweetSpotDemandGateStr;             gateThk = SweetSpotDemandGateThickATR;
   }

   if(ageBars >= precAge && thicknessATR >= precThk && strength >= precStr)
      return SS_TIER_PRECISION;

   if(ageBars >= balAge && thicknessATR >= balThk && strength >= balStr)
      return SS_TIER_BALANCE;

   if(ageBars >= volAge && thicknessATR >= volThk && strength >= volStr)
      return SS_TIER_VOLUME;

   if(ageBars >= gateAge && strength >= gateStr && thicknessATR >= gateThk)
      return SS_TIER_GATE;

   return SS_TIER_NONE;
}

string SsTierLabel(SsTier t)
{
   switch(t)
   {
      case SS_TIER_PRECISION: return "PRECISION";
      case SS_TIER_BALANCE:   return "BALANCE";
      case SS_TIER_VOLUME:    return "VOLUME";
      case SS_TIER_GATE:      return "GATE";
      default:                return "NONE";
   }
}

double SsTierFailPct(SsTier t, bool isSupply)
{
   if(isSupply)
   {
      switch(t)
      {
         case SS_TIER_PRECISION: return 0.58;
         case SS_TIER_BALANCE:   return 1.25;
         case SS_TIER_VOLUME:    return 2.40;
         case SS_TIER_GATE:      return 3.62;
         default:                return 0.0;
      }
   }
   switch(t)
   {
      case SS_TIER_PRECISION: return 0.00;
      case SS_TIER_BALANCE:   return 0.39;
      case SS_TIER_VOLUME:    return 1.33;
      case SS_TIER_GATE:      return 2.98;
      default:                return 0.0;
   }
}

double SsTierPushATR(SsTier t, bool isSupply)
{
   if(isSupply)
   {
      switch(t)
      {
         case SS_TIER_PRECISION: return 7.01;
         case SS_TIER_BALANCE:   return 6.94;
         case SS_TIER_VOLUME:    return 6.58;
         case SS_TIER_GATE:      return 5.79;
         default:                return 0.0;
      }
   }
   switch(t)
   {
      case SS_TIER_PRECISION: return 6.37;
      case SS_TIER_BALANCE:   return 6.16;
      case SS_TIER_VOLUME:    return 6.03;
      case SS_TIER_GATE:      return 5.37;
      default:                return 0.0;
   }
}

color SsTierColor(SsTier t)
{
   switch(t)
   {
      case SS_TIER_PRECISION: return C'0,220,255';
      case SS_TIER_BALANCE:   return clrLime;
      case SS_TIER_VOLUME:    return clrSilver;
      case SS_TIER_GATE:      return C'150,150,150';
      default:                return DB_TXT_DIM;
   }
}

color SsZoneColor(const SsZone &z)
{
   // Stack gets the accent so it reads as a promotion on the row.
   if(z.stacked) return DashboardAccentColor;
   return SsTierColor(z.tier);
}

//+------------------------------------------------------------------+
// CSV-backed side-specific stack combos (M1 co-live, oriented).
// DEMAND: weaker partner BELOW. SUPPLY: weaker partner ABOVE.
//+------------------------------------------------------------------+
bool SsIsStackCombo(bool isSupply, SsTier hi, SsTier lo)
{
   if((int)lo >= (int)hi) return false;   // partner must be weaker tier

   if(!isSupply)
   {
      // DEMAND edges from CSV: VOLUME+GATE, BALANCE+GATE, BALANCE+VOLUME
      // (+ PRECISION with weaker partners kept -- already 0% alone, still a stack read)
      if(hi == SS_TIER_VOLUME    && lo == SS_TIER_GATE)     return true;
      if(hi == SS_TIER_BALANCE   && lo == SS_TIER_GATE)     return true;
      if(hi == SS_TIER_BALANCE   && lo == SS_TIER_VOLUME)   return true;
      if(hi == SS_TIER_PRECISION && lo == SS_TIER_GATE)     return true;
      if(hi == SS_TIER_PRECISION && lo == SS_TIER_VOLUME)   return true;
      if(hi == SS_TIER_PRECISION && lo == SS_TIER_BALANCE)  return true;
      return false;
   }

   // SUPPLY: GATE stacks almost never co-live on M1. Real edges were
   // PRECISION+VOLUME and PRECISION+BALANCE.
   if(hi == SS_TIER_PRECISION && lo == SS_TIER_VOLUME)  return true;
   if(hi == SS_TIER_PRECISION && lo == SS_TIER_BALANCE) return true;
   return false;
}

//+------------------------------------------------------------------+
// Collect every mitigated classified zone (includes GATE) for stack
// partner search -- not filtered by SweetSpotAlertMinTier.
//+------------------------------------------------------------------+
int SsCollectAllClassified(double atrValue, SsZone &outZones[])
{
   int n = 0;
   ArrayResize(outZones, activeCount);

   for(int k = 0; k < activeCount; k++)
   {
      int idx = activeIdx[k];
      PendingZone z = pendingZones[idx];

      if(!z.lineDrawn || z.lineDead || z.deleted) continue;
      if(!z.confirmed || !z.mitigated) continue;
      if(atrValue <= 0) continue;

      double thickness    = MathAbs(z.zoneHigh - z.zoneLow);
      double atrForThick  = (z.mitATR > 0.0) ? z.mitATR : atrValue;
      double thicknessATR = thickness / atrForThick;
      double strength     = GapToStrength(z.gapScore, thickness);
      int    ageBars      = z.barsSincePivot;

      SsTier tier = SsClassify(z.isSupply, ageBars, thicknessATR, strength);
      if(tier == SS_TIER_NONE) continue;

      outZones[n].found            = true;
      outZones[n].isSupply         = z.isSupply;
      outZones[n].price            = z.linePrice;
      outZones[n].dist             = 0.0;
      outZones[n].ageBars          = ageBars;
      outZones[n].thicknessATR     = thicknessATR;
      outZones[n].strength         = strength;
      outZones[n].mitATR           = atrForThick;
      outZones[n].tier             = tier;
      outZones[n].lineObjName      = z.lineObjName;
      outZones[n].stacked          = false;
      outZones[n].stackPartnerTier = SS_TIER_NONE;
      outZones[n].stackPartnerPrice= 0.0;
      outZones[n].stackDistATR     = 0.0;
      n++;
   }

   ArrayResize(outZones, n);
   return n;
}

//+------------------------------------------------------------------+
// Annotate higher-tier zones with nearest valid stack partner.
// Partner may have other zones between -- only ATR + orientation matter.
//+------------------------------------------------------------------+
void SsAnnotateStacks(SsZone &zones[], int n, const SsZone &pool[], int poolN)
{
   if(!SweetSpotStackEnabled || SweetSpotStackMaxATR <= 0) return;

   for(int i = 0; i < n; i++)
   {
      if(zones[i].tier <= SS_TIER_GATE) continue;   // only VOLUME+ can be stack "hi"
      if(zones[i].mitATR <= 0) continue;

      bool   found = false;
      double bestDist = 0.0;
      SsTier bestTier = SS_TIER_NONE;
      double bestPrice = 0.0;

      for(int j = 0; j < poolN; j++)
      {
         if(pool[j].isSupply != zones[i].isSupply) continue;
         if(pool[j].lineObjName == zones[i].lineObjName) continue;
         if(!SsIsStackCombo(zones[i].isSupply, zones[i].tier, pool[j].tier)) continue;

         // Orientation: DEMAND partner below, SUPPLY partner above.
         if(!zones[i].isSupply)
         {
            if(pool[j].price >= zones[i].price) continue;
         }
         else
         {
            if(pool[j].price <= zones[i].price) continue;
         }

         double distATR = MathAbs(zones[i].price - pool[j].price) / zones[i].mitATR;
         if(distATR > SweetSpotStackMaxATR) continue;

         if(!found || distATR < bestDist)
         {
            found    = true;
            bestDist = distATR;
            bestTier = pool[j].tier;
            bestPrice= pool[j].price;
         }
      }

      if(found)
      {
         zones[i].stacked           = true;
         zones[i].stackPartnerTier  = bestTier;
         zones[i].stackPartnerPrice = bestPrice;
         zones[i].stackDistATR      = bestDist;
      }
   }
}

//+------------------------------------------------------------------+
// Walk every live, eligible, mitigated zone; classify; keep those that
// clear SweetSpotAlertMinTier (default VOLUME).
//+------------------------------------------------------------------+
int SsCollectQualifying(double currentPrice, double atrValue, SsZone &outZones[])
{
   int n = 0;
   ArrayResize(outZones, activeCount);

   for(int k = 0; k < activeCount; k++)
   {
      int idx = activeIdx[k];
      PendingZone z = pendingZones[idx];

      if(!z.lineDrawn || z.lineDead || z.deleted) continue;
      if(!z.confirmed || !z.mitigated) continue;
      if(atrValue <= 0) continue;

      double thickness    = MathAbs(z.zoneHigh - z.zoneLow);
      double atrForThick  = (z.mitATR > 0.0) ? z.mitATR : atrValue;
      double thicknessATR = thickness / atrForThick;
      double strength     = GapToStrength(z.gapScore, thickness);
      int    ageBars      = z.barsSincePivot;

      SsTier tier = SsClassify(z.isSupply, ageBars, thicknessATR, strength);
      if((int)tier < (int)SweetSpotAlertMinTier) continue;

      double dist = MathAbs(z.linePrice - currentPrice);

      outZones[n].found            = true;
      outZones[n].isSupply         = z.isSupply;
      outZones[n].price            = z.linePrice;
      outZones[n].dist             = dist;
      outZones[n].ageBars          = ageBars;
      outZones[n].thicknessATR     = thicknessATR;
      outZones[n].strength         = strength;
      outZones[n].mitATR           = atrForThick;
      outZones[n].tier             = tier;
      outZones[n].lineObjName      = z.lineObjName;
      outZones[n].stacked          = false;
      outZones[n].stackPartnerTier = SS_TIER_NONE;
      outZones[n].stackPartnerPrice= 0.0;
      outZones[n].stackDistATR     = 0.0;
      n++;
   }

   ArrayResize(outZones, n);
   return n;
}

//+------------------------------------------------------------------+
string SsRowText(const SsZone &z, int rank)
{
   string base = StringFormat("SWEET SPOT #%d: %-6s %.2f  %-9s  fail~%.1f%%  push~%.2f ATR",
                              rank, z.isSupply ? "SUPPLY" : "DEMAND", z.price,
                              SsTierLabel(z.tier), SsTierFailPct(z.tier, z.isSupply),
                              SsTierPushATR(z.tier, z.isSupply));
   if(!z.stacked) return base;

   return base + StringFormat("  STACK+%s@%.2f (%.1fATR)",
                              SsTierLabel(z.stackPartnerTier),
                              z.stackPartnerPrice,
                              z.stackDistATR);
}

string SsAlertText(const SsZone &z)
{
   string base = StringFormat("%s Sweet Spot: %s %.2f [%s] fail~%.1f%% push~%.2f ATR",
                              _Symbol, z.isSupply ? "SUPPLY" : "DEMAND",
                              z.price, SsTierLabel(z.tier),
                              SsTierFailPct(z.tier, z.isSupply),
                              SsTierPushATR(z.tier, z.isSupply));
   if(!z.stacked) return base;

   return base + StringFormat(" STACK+%s@%.2f (%.1fATR)",
                              SsTierLabel(z.stackPartnerTier),
                              z.stackPartnerPrice,
                              z.stackDistATR);
}

//+------------------------------------------------------------------+
void SweetSpotEngineUpdate(double currentPrice, double atrValue)
{
   if(!ShowDashboard || !SweetSpotEnabled) return;

   SsZone pool[];
   int poolN = SsCollectAllClassified(atrValue, pool);

   SsZone zones[];
   int n = SsCollectQualifying(currentPrice, atrValue, zones);
   SsAnnotateStacks(zones, n, pool, poolN);

   for(int i = 0; i < n - 1; i++)
   {
      int best = i;
      for(int j = i + 1; j < n; j++)
         if(zones[j].dist < zones[best].dist) best = j;
      if(best != i)
      {
         SsZone tmp = zones[i];
         zones[i] = zones[best];
         zones[best] = tmp;
      }
   }

   if(EnableSweetSpotAlert || EnableSweetSpotPush)
   {
      for(int i = 0; i < n; i++)
      {
         // Base qualification alert (once per zone).
         if(!SsAlreadyAlerted(zones[i].lineObjName))
         {
            SsMarkAlerted(zones[i].lineObjName);
            string msg = SsAlertText(zones[i]);
            if(EnableSweetSpotAlert) Alert(msg);
            if(EnableSweetSpotPush)  SendNotification(msg);
         }
         // Stack upgrade alert if stack appears after the base fire.
         else if(zones[i].stacked)
         {
            string stackKey = zones[i].lineObjName + "|STACK";
            if(!SsAlreadyAlerted(stackKey))
            {
               SsMarkAlerted(stackKey);
               string msg = SsAlertText(zones[i]);
               if(EnableSweetSpotAlert) Alert(msg);
               if(EnableSweetSpotPush)  SendNotification(msg);
            }
         }
      }
   }

   if(!g_dbSweetReady) return;

   DbCreateRect(DB_PREFIX + "DIVSWEET", g_dbSweetSubWin, g_dbSweetPx, g_dbSweetY1 - 2,
                g_dbSweetPanelW, 1, DB_GRIDLINE);

   if(n >= 1)
      DbCreateLabel(DB_PREFIX + "SWEET1", g_dbSweetSubWin, g_dbSweetDemX, g_dbSweetY1,
                    SsRowText(zones[0], 1), SsZoneColor(zones[0]), DB_FONT_SIZE);
   else
      DbCreateLabel(DB_PREFIX + "SWEET1", g_dbSweetSubWin, g_dbSweetDemX, g_dbSweetY1,
                    "SWEET SPOT #1: -- none in range --", DB_TXT_DIM, DB_FONT_SIZE);

   if(n >= 2)
      DbCreateLabel(DB_PREFIX + "SWEET2", g_dbSweetSubWin, g_dbSweetDemX, g_dbSweetY2,
                    SsRowText(zones[1], 2), SsZoneColor(zones[1]), DB_FONT_SIZE);
   else
      DbCreateLabel(DB_PREFIX + "SWEET2", g_dbSweetSubWin, g_dbSweetDemX, g_dbSweetY2,
                    "SWEET SPOT #2: -- none in range --", DB_TXT_DIM, DB_FONT_SIZE);

   if(n >= 3)
      DbCreateLabel(DB_PREFIX + "SWEET3", g_dbSweetSubWin, g_dbSweetDemX, g_dbSweetY3,
                    SsRowText(zones[2], 3), SsZoneColor(zones[2]), DB_FONT_SIZE);
   else
      DbCreateLabel(DB_PREFIX + "SWEET3", g_dbSweetSubWin, g_dbSweetDemX, g_dbSweetY3,
                    "SWEET SPOT #3: -- none in range --", DB_TXT_DIM, DB_FONT_SIZE);
}

#endif
