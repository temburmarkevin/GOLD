//+------------------------------------------------------------------+
//|                                                    ZoneTypes.mqh |
//|        PendingZone struct + global zone storage + active-list   |
//|        helpers (ActiveAdd / ActiveRemoveAt). This is the data    |
//|        model the rest of the indicator operates on.             |
//+------------------------------------------------------------------+
#ifndef SMC_SNIPER_ZONETYPES_MQH
#define SMC_SNIPER_ZONETYPES_MQH

struct PendingZone
{
   datetime pivotTime;
   datetime obTime;
   bool     isSupply;
   double   zoneHigh;
   double   zoneLow;
   double   pivotHigh;     // cached at creation so lifecycle checks never
   double   pivotLow;      // need to look the zone's bar back up by index
   double   pivotATR;
   int      barsSincePivot;
   datetime startTime;
   bool     confirmed;
   bool     mitigated;
   bool     deleted;       // soft-delete, keeps pendingZones[] indices stable
   datetime mitTime;
   string   objName;

   // --- Order Line (synthetic order level) ---
   // Born the instant the zone confirms. Lives independently of the box:
   // recolors when the box mitigates, dies on a candle CLOSE past linePrice
   // (not a wick touch). bestBodyExtreme tracks the deepest/highest candle
   // BODY seen across the box's span (origin candle -> mitigating candle),
   // used to score gapScore the moment the box mitigates.
   bool     lineDrawn;
   bool     lineDead;
   double   linePrice;
   double   bestBodyExtreme;
   double   gapScore;      // price units; -1 until the box mitigates
   double   mitATR;        // ATR(14) at the mitigation bar -- same yardstick
                           // ZoneOutcomeLogger uses for thicknessATR in the CSV
   string   lineObjName;
};

PendingZone pendingZones[];
int         pendingCount = 0;

// Indices into pendingZones[] still needing lifecycle checks. Each bar is
// only ever checked once per zone, never re-walked, so cost stays O(bars).
// NOTE: a zone now stays in this list past box-mitigation, because the
// Order Line attached to it keeps needing close-through checks until it
// dies -- only then does the zone fully drop out.
int activeIdx[];
int activeCount = 0;

bool     initialized       = false;
datetime lastProcessedTime = 0; // newest bar time already swept

//+------------------------------------------------------------------+
void ActiveAdd(int idx)
{
   ArrayResize(activeIdx, activeCount + 1);
   activeIdx[activeCount] = idx;
   activeCount++;
}

void ActiveRemoveAt(int pos)
{
   activeIdx[pos] = activeIdx[activeCount - 1];
   activeCount--;
   ArrayResize(activeIdx, activeCount);
}

// Resets all zone/active-list state. Called from OnInit and on a full rescan.
void ResetZoneState()
{
   pendingCount = 0;
   ArrayResize(pendingZones, 0);
   activeCount = 0;
   ArrayResize(activeIdx, 0);
}

#endif
