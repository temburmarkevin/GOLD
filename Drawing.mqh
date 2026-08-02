//+------------------------------------------------------------------+
//|                                                     Drawing.mqh |
//|                       Chart object rendering for a single zone   |
//+------------------------------------------------------------------+
#ifndef SMC_SNIPER_DRAWING_MQH
#define SMC_SNIPER_DRAWING_MQH

// When true, DrawZone/DrawLine become no-ops. Set by headless batch tools
// (e.g. ZoneOutcomeLogger.mq5) that reuse ZoneProcessing.mqh's lifecycle
// logic to rebuild pendingZones[] without touching the chart at all --
// GOLD.mq5 never sets this, so live behavior is unchanged.
bool g_drawingDisabled = false;

void DrawZone(PendingZone &zone, bool isPending, datetime lastBarTime)
{
   if(g_drawingDisabled) return;
   color clr = zone.mitigated ? MitigatedColor : (isPending ? PendingColor : StrongColor);
   ENUM_LINE_STYLE style = zone.mitigated ? STYLE_DOT : (isPending ? STYLE_DOT : STYLE_SOLID);
   int width = (isPending || zone.mitigated) ? 1 : 2;
   
   datetime zEnd = zone.mitigated ? zone.mitTime : (lastBarTime + (PeriodSeconds() * ZoneForwardBars));

   if(ObjectFind(0, zone.objName) < 0)
      ObjectCreate(0, zone.objName, OBJ_RECTANGLE, 0, zone.startTime, zone.zoneHigh, zEnd, zone.zoneLow);
   else
   {
      ObjectSetInteger(0, zone.objName, OBJPROP_TIME, 1, zEnd);
      ObjectSetDouble(0, zone.objName, OBJPROP_PRICE, 0, zone.zoneHigh);
      ObjectSetDouble(0, zone.objName, OBJPROP_PRICE, 1, zone.zoneLow);
   }

   ObjectSetInteger(0, zone.objName, OBJPROP_FILL, true);
   ObjectSetInteger(0, zone.objName, OBJPROP_BACK, true);
   ObjectSetInteger(0, zone.objName, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, zone.objName, OBJPROP_STYLE, style);
   ObjectSetInteger(0, zone.objName, OBJPROP_WIDTH, width);
}

//+------------------------------------------------------------------+
// Order Line: a single horizontal level (pivot tip), independent of the
// box. Drawn with RAY_RIGHT so it auto-extends into the future without
// needing its end-time updated every bar/tick.
//   - Born blue the instant the zone confirms.
//   - Recolored red (supply) / lime (demand) the instant the box mitigates.
//   - Caller is responsible for ObjectDelete on death (close-through).
//+------------------------------------------------------------------+
void DrawLine(PendingZone &zone, color clr)
{
   if(g_drawingDisabled) return;
   if(ObjectFind(0, zone.lineObjName) < 0)
   {
      datetime t2 = zone.pivotTime + PeriodSeconds();
      ObjectCreate(0, zone.lineObjName, OBJ_TREND, 0, zone.pivotTime, zone.linePrice, t2, zone.linePrice);
      ObjectSetInteger(0, zone.lineObjName, OBJPROP_RAY_RIGHT, true);
      ObjectSetInteger(0, zone.lineObjName, OBJPROP_RAY_LEFT, false);
      ObjectSetInteger(0, zone.lineObjName, OBJPROP_WIDTH, 1);
      ObjectSetInteger(0, zone.lineObjName, OBJPROP_BACK, true);
      ObjectSetInteger(0, zone.lineObjName, OBJPROP_SELECTABLE, false);
   }
   ObjectSetInteger(0, zone.lineObjName, OBJPROP_COLOR, clr);
}

#endif
