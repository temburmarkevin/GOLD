//+------------------------------------------------------------------+
//|                                                   Dashboard.mqh |
//|   Synthetic orderbook panel, rendered into this indicator's own  |
//|   sub-window (below the chart) via DashboardInit/DashboardUpdate.|
//|                                                                    |
//|   HUD / futuristic theme: near-black panel with a glowing accent  |
//|   border, corner brackets, a blinking LIVE indicator + clock, a   |
//|   sentiment gauge with reference ticks, and per-row depth bars   |
//|   that end in a brightened "glow cap" -- same STR/DEPTH ladder    |
//|   data as before, just dressed up.                                |
//|                                                                    |
//|   Pulls directly from activeIdx[] / pendingZones[] — only zones   |
//|   with a live (non-dead) Order Line are eligible, since a dead    |
//|   line means the level is fully invalidated and drops out of      |
//|   both the ladder and the Bias calc entirely.                     |
//|                                                                    |
//|   Strength per zone:                                              |
//|     - confirmed, not yet mitigated (blue)  -> max strength (100)  |
//|     - mitigated (line red/lime)             -> GapToStrength()    |
//|       graded score (see Utils.mqh) — placeholder thresholds,      |
//|       tune once you've watched it run for a while.                |
//+------------------------------------------------------------------+
#ifndef SMC_SNIPER_DASHBOARD_MQH
#define SMC_SNIPER_DASHBOARD_MQH

#define DB_PREFIX     "OB_"   // separate from "SMC_" so a full rescan's
                               // ObjectsDeleteAll(0,"SMC_") never wipes it
#define DB_MAX_ROWS_CAP 30    // hard cap regardless of input, sane ceiling
#define DB_FONT       "Consolas"

//--- Panel theme -- near-black HUD, accent color is user-configurable via
//    DashboardAccentColor (Inputs.mqh). Everything else here is the fixed
//    "chrome" -- backgrounds, gridlines, dimmed/header text.
#define DB_BG_PANEL    C'6,8,14'
#define DB_BG_HEADER   C'10,13,22'
#define DB_BG_DEPTH    C'18,22,32'    // depth-bar / gauge track
#define DB_BG_ROWALT   C'11,14,23'    // zebra stripe behind alternate rows
#define DB_GRIDLINE    C'32,40,56'
#define DB_TXT_DIM     C'96,112,136'
#define DB_TXT_HDR     C'150,205,235'
#define DB_BORDER_GLOW C'20,60,80'    // dim halo just outside the panel edge

//--- Layout constants --------------------------------------------------
#define DB_PANEL_X         4
#define DB_PANEL_Y         4
#define DB_ROW_H           13
#define DB_BAR_MAXW        66
#define DB_BAR_HEIGHT      8
#define DB_FONT_SIZE       8
#define DB_FONT_SIZE_SMALL 7
#define DB_BRACKET_LEN     9
#define DB_BRACKET_THICK   2

string g_dbDemandRows[DB_MAX_ROWS_CAP];
string g_dbSupplyRows[DB_MAX_ROWS_CAP];
string g_dbDemandBars[DB_MAX_ROWS_CAP];
string g_dbSupplyBars[DB_MAX_ROWS_CAP];
int    g_dbSubWindow = -1;

//--- Geometry handed off to ConfluenceEngine.mqh so its one summary row
//    lands in the space reserved for it below the ladder, using the same
//    panel/x-offsets as everything else -- set at the end of every
//    DashboardUpdate() call, consumed by ConfluenceEngineUpdate() right
//    after it (see GOLD.mq5 call order).
int    g_dbConfSubWin = -1;
int    g_dbConfPx     = 0;
int    g_dbConfDemX   = 0;
int    g_dbConfSupX   = 0;
int    g_dbConfPanelW = 0;
int    g_dbConfY      = 0;
bool   g_dbConfReady  = false;

//--- Same handoff, further down, for SweetSpotEngine.mqh's three
//    nearest-qualifying-zone rows. Must be included AFTER ConfluenceEngine
//    in GOLD.mq5 (SweetSpotEngineUpdate() called after
//    ConfluenceEngineUpdate() every OnCalculate) so it renders below it.
int    g_dbSweetSubWin = -1;
int    g_dbSweetPx     = 0;
int    g_dbSweetDemX   = 0;
int    g_dbSweetSupX   = 0;
int    g_dbSweetPanelW = 0;
int    g_dbSweetY1     = 0;
int    g_dbSweetY2     = 0;
int    g_dbSweetY3     = 0;
bool   g_dbSweetReady  = false;

//+------------------------------------------------------------------+
void DbCreateLabel(string name, int subWin, int x, int y, string txt,
                    color clr, int fontSize = DB_FONT_SIZE, string font = DB_FONT)
{
   if(ObjectFind(0, name) < 0)
   {
      ObjectCreate(0, name, OBJ_LABEL, subWin, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
      ObjectSetString(0, name, OBJPROP_FONT, font);
   }
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, fontSize);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetString(0, name, OBJPROP_TEXT, txt);
}

//+------------------------------------------------------------------+
// Flat-filled rectangle, used for panel backgrounds, gridlines, the
// sentiment gauge, and per-row depth bars.
//+------------------------------------------------------------------+
void DbCreateRect(string name, int subWin, int x, int y, int w, int h,
                   color bg)
{
   if(w < 0) w = 0;
   if(ObjectFind(0, name) < 0)
   {
      ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, subWin, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
      ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE, BORDER_FLAT);
      ObjectSetInteger(0, name, OBJPROP_STYLE, STYLE_SOLID);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 0);
   }
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, name, OBJPROP_XSIZE, w);
   ObjectSetInteger(0, name, OBJPROP_YSIZE, h);
   ObjectSetInteger(0, name, OBJPROP_BGCOLOR, bg);
   ObjectSetInteger(0, name, OBJPROP_COLOR, bg);
}

//+------------------------------------------------------------------+
// Blend a color toward white by `factor` (0 = unchanged, 1 = white).
// Used to fake a "glow" on the leading edge of gauges/bars, since flat
// rectangle objects have no real alpha/gradient support.
//+------------------------------------------------------------------+
color DbLighten(color clr, double factor)
{
   if(factor < 0) factor = 0;
   if(factor > 1) factor = 1;
   int r = (int)(clr & 0xFF);
   int g = (int)((clr >> 8) & 0xFF);
   int b = (int)((clr >> 16) & 0xFF);
   r += (int)((255 - r) * factor); if(r > 255) r = 255;
   g += (int)((255 - g) * factor); if(g > 255) g = 255;
   b += (int)((255 - b) * factor); if(b > 255) b = 255;
   return (color)(r | (g << 8) | (b << 16));
}

//+------------------------------------------------------------------+
// Four HUD-style corner brackets around the panel edge (decorative).
//+------------------------------------------------------------------+
void DbCreateCornerBrackets(int subWin, int px, int py, int panelW, int panelH, color accent)
{
   int len = DB_BRACKET_LEN, th = DB_BRACKET_THICK;

   DbCreateRect(DB_PREFIX + "BR_TL_H", subWin, px, py, len, th, accent);
   DbCreateRect(DB_PREFIX + "BR_TL_V", subWin, px, py, th, len, accent);

   DbCreateRect(DB_PREFIX + "BR_TR_H", subWin, px + panelW - len, py, len, th, accent);
   DbCreateRect(DB_PREFIX + "BR_TR_V", subWin, px + panelW - th, py, th, len, accent);

   DbCreateRect(DB_PREFIX + "BR_BL_H", subWin, px, py + panelH - th, len, th, accent);
   DbCreateRect(DB_PREFIX + "BR_BL_V", subWin, px, py + panelH - len, th, len, accent);

   DbCreateRect(DB_PREFIX + "BR_BR_H", subWin, px + panelW - len, py + panelH - th, len, th, accent);
   DbCreateRect(DB_PREFIX + "BR_BR_V", subWin, px + panelW - th, py + panelH - len, th, len, accent);
}

//+------------------------------------------------------------------+
// Call once from OnInit (after the indicator's sub-window exists).
//+------------------------------------------------------------------+
void DashboardInit()
{
   if(!ShowDashboard) return;

   for(int r = 0; r < DB_MAX_ROWS_CAP; r++)
   {
      g_dbDemandRows[r] = DB_PREFIX + "DEM_" + (string)r;
      g_dbSupplyRows[r] = DB_PREFIX + "SUP_" + (string)r;
      g_dbDemandBars[r] = DB_PREFIX + "DEMBAR_" + (string)r;
      g_dbSupplyBars[r] = DB_PREFIX + "SUPBAR_" + (string)r;
   }
}

//+------------------------------------------------------------------+
void DashboardClear()
{
   ObjectsDeleteAll(0, DB_PREFIX);
}

//+------------------------------------------------------------------+
// One ladder entry, used for sorting by distance-to-price.
//+------------------------------------------------------------------+
struct DbEntry
{
   double price;
   double distance;
   int    age;
   double strength;
};

//+------------------------------------------------------------------+
void DbInsertionSort(DbEntry &arr[], int count)
{
   for(int a = 1; a < count; a++)
   {
      DbEntry key = arr[a];
      int b = a - 1;
      while(b >= 0 && arr[b].distance > key.distance)
      {
         arr[b+1] = arr[b];
         b--;
      }
      arr[b+1] = key;
   }
}

//+------------------------------------------------------------------+
// Call once per OnCalculate (after zone processing) to refresh the panel.
//+------------------------------------------------------------------+
void DashboardUpdate(double currentPrice, double atrValue)
{
   if(!ShowDashboard) return;

   color accent = DashboardAccentColor;
   int rows = MathMin(DashboardMaxRows, DB_MAX_ROWS_CAP);

   for(int r = rows; r < DB_MAX_ROWS_CAP; r++)
   {
      ObjectDelete(0, g_dbDemandRows[r]);
      ObjectDelete(0, g_dbDemandBars[r]);
      ObjectDelete(0, g_dbDemandBars[r] + "F");
      ObjectDelete(0, g_dbDemandBars[r] + "CAP");
      ObjectDelete(0, g_dbSupplyRows[r]);
      ObjectDelete(0, g_dbSupplyBars[r]);
      ObjectDelete(0, g_dbSupplyBars[r] + "F");
      ObjectDelete(0, g_dbSupplyBars[r] + "CAP");
      ObjectDelete(0, DB_PREFIX + "ROWBG_" + (string)r);
   }

   DbEntry demand[]; ArrayResize(demand, activeCount);
   DbEntry supply[]; ArrayResize(supply, activeCount);
   int demandCount = 0, supplyCount = 0;

   double supplyScore = 0, demandScore = 0;

   for(int k = 0; k < activeCount; k++)
   {
      int idx = activeIdx[k];
      PendingZone z = pendingZones[idx];

      // Only zones with a live Order Line count toward the ladder/bias —
      // a dead line means fully invalidated, regardless of prior strength.
      if(!z.lineDrawn || z.lineDead || z.deleted) continue;
      if(!z.confirmed) continue; // still a raw pivot, not yet a real level

      double strength = z.mitigated ? GapToStrength(z.gapScore, z.zoneHigh - z.zoneLow) : 100.0;

      DbEntry e;
      e.price    = z.linePrice;
      e.distance = MathAbs(z.linePrice - currentPrice);
      e.age      = z.barsSincePivot;
      e.strength = strength;

      if(z.isSupply) { supply[supplyCount++] = e; supplyScore += strength; }
      else           { demand[demandCount++] = e; demandScore += strength; }
   }

   DbInsertionSort(demand, demandCount);
   DbInsertionSort(supply, supplyCount);

   int subWin = g_dbSubWindow;
   if(subWin < 0) return;

   //--- Layout -----------------------------------------------------
   int px = DB_PANEL_X, py = DB_PANEL_Y;

   int demX = px + 12;
   int supX = px + 336;

   // Column x-offset (within each side block) for the depth bar. Pulled
   // from Inputs so it can be nudged without touching code -- it needs to
   // sit right after the WEIGHT column, and Consolas metrics vary a bit
   // by platform/DPI, so treat the input as the thing to tune to taste.
   int cBar = DashboardDepthOffset + 12; // +2 characters (~6px each)

   // Minimum width needed to fit both columns + depth bars + a little
   // right-hand breathing room, so the panel never gets clipped when the
   // chart itself is narrow.
   int contentW = (supX + cBar + DB_BAR_MAXW + 14) - px;

   // Panel stretches edge-to-edge across the subwindow (both directions)
   // so the dark background fully covers it -- no default/mismatched
   // color peeking out on the right or below the ladder content.
   int chartWidth  = (int)ChartGetInteger(0, CHART_WIDTH_IN_PIXELS, subWin);
   int chartHeight = (int)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS, subWin);
   int panelW = MathMax(chartWidth - 2 * px, contentW);

   //--- Vertical rhythm, computed up-front so panelH can be sized once ---
   int headerH    = 24;                     // 2px accent strip + 22 content
   int gaugeY0    = py + headerH + 8;       // BIAS label sits here
   int gaugeBarY  = gaugeY0 + 14;           // gauge track/fill
   int engineDivY = gaugeBarY + 10;         // separator between gauge and ENGINE
   int engineY    = engineDivY + 5;         // ENGINE block (focus/sprd in header)
   // ENGINE block: line 1 = label/composite/contest, line 2 = D/ S/ decoy d/t,
   // line 3 = floor/ceil only (+ extra ref-mode stats row when enabled).
   int engineExtra = BiasReferenceEnabled ? 42 : 28;
   int dividerY   = engineY + 16 + engineExtra;
   int colHdrY    = dividerY + 6;
   int subHdrY    = colHdrY + 12;
   int divHdrY    = subHdrY + 13;
   int rowsY0     = divHdrY + 7;
   // One reserved row below the ladder for ConfluenceEngine.mqh's verdict
   // line (drawn by that file, not here -- this just books the space so
   // the panel background/footer never overlap it).
   int confluenceY = rowsY0 + rows * DB_ROW_H + 4;
   // Three reserved rows below that for SweetSpotEngine.mqh -- the
   // nearest, 2nd, and 3rd currently-qualifying zones, one line each.
   int sweetY1    = confluenceY + 16;
   int sweetY2    = sweetY1 + 13;
   int sweetY3    = sweetY2 + 13;
   int footerY    = sweetY3 + 16;
   int contentPanelH = (footerY + 20) - py;
   // Never shrink below what the content needs, but stretch to fill the
   // rest of the subwindow if it's taller than the content -- this is
   // what gives an even panel color all the way to the bottom instead of
   // the ladder "floating" over a mismatched subwindow background.
   int panelH = MathMax(contentPanelH, chartHeight - 2 * py);

   //--- Outer glow halo + panel background + corner brackets -----------
   DbCreateRect(DB_PREFIX + "GLOW", subWin, px - 1, py - 1, panelW + 2, panelH + 2, DB_BORDER_GLOW);
   DbCreateRect(DB_PREFIX + "PANEL", subWin, px, py, panelW, panelH, DB_BG_PANEL);
   DbCreateCornerBrackets(subWin, px, py, panelW, panelH, accent);

   //--- Header: accent strip + dark header band + title ----------------
   DbCreateRect(DB_PREFIX + "HDRSTRIP", subWin, px, py, panelW, 2, accent);
   DbCreateRect(DB_PREFIX + "HDRBG", subWin, px, py + 2, panelW, headerH - 2, DB_BG_HEADER);

   DbCreateLabel(DB_PREFIX + "HDR", subWin, demX, py + 7,
                 StringFormat(":: SMC SYNTHETIC ORDERBOOK ::   %.2f   |   ATR %.2f",
                              currentPrice, atrValue),
                 accent, DB_FONT_SIZE);

   // Focus range + spread in the header bar (compact: 4379.00/3890.00  sprd 20.95)
   string hdrMeta = (InpFocusHH > 0 && InpFocusLL > 0)
      ? StringFormat("%.2f/%.2f", InpFocusHH, InpFocusLL)
      : "--/--";
   if(demandCount > 0 && supplyCount > 0)
      hdrMeta += StringFormat("  sprd %.2f", MathAbs(supply[0].price - demand[0].price));

   int hdrMetaW = StringLen(hdrMeta) * 6;
   int hdrMetaX = px + panelW - 12 - hdrMetaW;
   if(DashboardShowLiveDot)
   {
      string liveProbe = "LIVE  " + TimeToString(TimeCurrent(), TIME_SECONDS);
      hdrMetaX -= (StringLen(liveProbe) * 6 + 18); // sit left of LIVE block
   }
   DbCreateLabel(DB_PREFIX + "HDRMETA", subWin, hdrMetaX, py + 7, hdrMeta, DB_TXT_DIM, DB_FONT_SIZE);

   //--- Blinking LIVE dot + clock, right-aligned in the header ----------
   if(DashboardShowLiveDot)
   {
      string liveTxt = "LIVE  " + TimeToString(TimeCurrent(), TIME_SECONDS);
      int liveW = StringLen(liveTxt) * 6 + 12;
      int liveX = px + panelW - 12 - liveW;
      bool blinkOn = ((int)TimeCurrent() % 2 == 0);
      color dotClr = blinkOn ? BullishColor : DbLighten(DB_BG_HEADER, 0.15);
      DbCreateRect(DB_PREFIX + "LIVEDOT", subWin, liveX, py + 9, 5, 5, dotClr);
      DbCreateLabel(DB_PREFIX + "LIVETXT", subWin, liveX + 9, py + 7, liveTxt, DB_TXT_DIM, DB_FONT_SIZE_SMALL);
   }

   //--- Sentiment gauge (proportional bar, demand vs supply) ----------
   double total = supplyScore + demandScore;
   string biasLabel = "NEUTRAL";
   color  biasColor  = NeutralColor;
   double biasPct = 50.0;
   if(total > 0)
   {
      biasPct = demandScore / total * 100.0;
      if(demandScore > supplyScore * 1.2) { biasLabel = "BULLISH"; biasColor = BullishColor; }
      else if(supplyScore > demandScore * 1.2) { biasLabel = "BEARISH"; biasColor = BearishColor; }
   }

   int gaugeW = (supX + cBar + DB_BAR_MAXW) - demX;
   for(int t = 1; t <= 3; t++)
      ObjectDelete(0, DB_PREFIX + "GTICK" + (string)t); // cleanup from before this row was removed
   int gaugeFillW = (int)MathRound(gaugeW * biasPct / 100.0);

   DbCreateLabel(DB_PREFIX + "BIAS", subWin, demX, gaugeY0,
                 StringFormat("BIAS: %-8s  demand %.0f%%  /  supply %.0f%%",
                              biasLabel, biasPct, 100.0 - biasPct),
                 biasColor, DB_FONT_SIZE);

   DbCreateRect(DB_PREFIX + "GAUGEBG", subWin, demX, gaugeBarY, gaugeW, 6, DB_BG_DEPTH);
   DbCreateRect(DB_PREFIX + "GAUGE_DEM", subWin, demX, gaugeBarY, gaugeFillW, 6, BullishColor);
   DbCreateRect(DB_PREFIX + "GAUGE_SUP", subWin, demX + gaugeFillW, gaugeBarY,
                gaugeW - gaugeFillW, 6, BearishColor);
   // Glow seam exactly at the demand/supply boundary
   DbCreateRect(DB_PREFIX + "GAUGE_SEAM", subWin, demX + gaugeFillW - 1, gaugeBarY, 2, 6,
                DbLighten(biasColor, 0.55));

   //--- Divider between bias gauge and ENGINE block --------------------
   DbCreateRect(DB_PREFIX + "DIVENGINE", subWin, px, engineDivY, panelW, 1, DB_GRIDLINE);
   DbCreateRect(DB_PREFIX + "DIVENGINE_GLOW", subWin, demX, engineDivY, gaugeW, 1,
                DbLighten(DB_GRIDLINE, 0.35));

   // Best-bid/ask row + bullet dots removed -- ladder already shows nearest levels.
   ObjectDelete(0, DB_PREFIX + "BIDDOT");
   ObjectDelete(0, DB_PREFIX + "ASKDOT");
   ObjectDelete(0, DB_PREFIX + "BESTBID");
   ObjectDelete(0, DB_PREFIX + "BESTASK");
   ObjectDelete(0, DB_PREFIX + "FOCUSROW");
   ObjectDelete(0, DB_PREFIX + "SPREADVAL");

   //--- Bias engine summary line: reference-based score and anchor status.
   //    Sourced from BiasEngineUpdate(), called just before this function.
   bool referenceOffline = g_bzReferenceOffline;
   string engineState = referenceOffline ? "OFFLINE" : BzLabelToString(g_bzLabel);
   color engineColor = referenceOffline ? NeutralColor : (g_bzLabel > 0) ? BullishColor : (g_bzLabel < 0) ? BearishColor : NeutralColor;
   string refSide = (BiasReferenceSideInput == REF_DEMAND) ? "DEMAND" : "SUPPLY";
   string engineTxt;

   if(BiasReferenceEnabled)
   {
      string oppTxt = (g_bzReferenceOppositeIndex > 0)
         ? StringFormat("OPP %d @ %.2f STR%.0f", g_bzReferenceOppositeIndex, g_bzReferenceOppositePrice, g_bzReferenceOppositeStrength)
         : "OPP --";

      double delta = g_bzRefDemandSum - g_bzRefSupplySum;
      // Keep line 1 short -- ref detail continues on the rows below.
      engineTxt = StringFormat("ENGINE: %-10s REF %s %d @ %.2f STR%.0f  %s",
                               engineState, refSide, g_bzReferenceAnchorIndex,
                               g_bzReferenceAnchorPrice, g_bzReferenceAnchorStrength,
                               oppTxt);
   }
   else
   {
      // Line 1 only -- D/ S/ and floor/ceil get their own rows so nothing clips.
      engineTxt = StringFormat("ENGINE: %-14s composite %+.0f%%  contest %+.0f%%",
                               BzLabelToString(g_bzLabel), g_bzComposite, g_bzNearestContest);
   }

   DbCreateLabel(DB_PREFIX + "ENGINE", subWin, demX, engineY, engineTxt, engineColor, DB_FONT_SIZE + 1);

   if(BiasReferenceEnabled)
   {
      double delta = g_bzRefDemandSum - g_bzRefSupplySum;
      string statsTxt = StringFormat("DEM %.0f  SUP %.0f  D %+.0f  C %+.0f%%",
                                    g_bzRefDemandSum, g_bzRefSupplySum, delta, g_bzComposite);
      DbCreateLabel(DB_PREFIX + "ENGSTATS", subWin, demX, engineY + 14, statsTxt, DB_TXT_DIM, DB_FONT_SIZE + 1);
      DbCreateLabel(DB_PREFIX + "ENGDS", subWin, demX, engineY + 28,
                    BzEngineDSRowText(), DB_TXT_DIM, DB_FONT_SIZE);
      DbCreateLabel(DB_PREFIX + "ENGFLOOR", subWin, demX, engineY + 42,
                    BzFloorRowText(), DB_TXT_DIM, DB_FONT_SIZE - 1);
   }
   else
   {
      DbCreateLabel(DB_PREFIX + "ENGDS", subWin, demX, engineY + 14,
                    BzEngineDSRowText(), DB_TXT_DIM, DB_FONT_SIZE);
      DbCreateLabel(DB_PREFIX + "ENGFLOOR", subWin, demX, engineY + 28,
                    BzFloorRowText(), DB_TXT_DIM, DB_FONT_SIZE - 1);
      ObjectDelete(0, DB_PREFIX + "ENGSTATS");
      ObjectDelete(0, DB_PREFIX + "ENGSTRUCT");
   }

   //--- Divider line between header block and the ladder (accent-lit
   //    center segment over a dim full-width base, faking a gradient) ----
   DbCreateRect(DB_PREFIX + "DIVTOP", subWin, px, dividerY, panelW, 1, DB_GRIDLINE);
   DbCreateRect(DB_PREFIX + "DIVTOP_GLOW", subWin, demX, dividerY, gaugeW, 1, DbLighten(DB_GRIDLINE, 0.35));

   //--- Column headers --------------------------------------------------
   DbCreateLabel(DB_PREFIX + "COL_DEM", subWin, demX, colHdrY, "DEMAND (BIDS)", BullishColor, DB_FONT_SIZE);
   DbCreateLabel(DB_PREFIX + "COL_SUP", subWin, supX, colHdrY, "SUPPLY (ASKS)", BearishColor, DB_FONT_SIZE);

   DbCreateLabel(DB_PREFIX + "SUBHDR_DEM", subWin, demX, subHdrY,
                 "PRICE      DIST    AGE    STR   WEIGHT", DB_TXT_HDR, DB_FONT_SIZE_SMALL);
   DbCreateLabel(DB_PREFIX + "SUBHDR_SUP", subWin, supX, subHdrY,
                 "PRICE      DIST    AGE    STR   WEIGHT", DB_TXT_HDR, DB_FONT_SIZE_SMALL);
   DbCreateLabel(DB_PREFIX + "SUBHDR_DEM_DEPTH", subWin, demX + cBar, subHdrY,
                 "DEPTH", DB_TXT_HDR, DB_FONT_SIZE_SMALL);
   DbCreateLabel(DB_PREFIX + "SUBHDR_SUP_DEPTH", subWin, supX + cBar, subHdrY,
                 "DEPTH", DB_TXT_HDR, DB_FONT_SIZE_SMALL);

   DbCreateRect(DB_PREFIX + "DIVHDR", subWin, px, subHdrY + 13, panelW, 1, DB_GRIDLINE);

   //--- Ladder rows, each with a zebra background and a price-proportional
   //    depth bar that ends in a brightened glow cap -------------------
   for(int r = 0; r < rows; r++)
   {
      int rowY = rowsY0 + r * DB_ROW_H;

      if(r % 2 == 1)
         DbCreateRect(DB_PREFIX + "ROWBG_" + (string)r, subWin, px, rowY - 1, panelW, DB_ROW_H, DB_BG_ROWALT);
      else
         ObjectDelete(0, DB_PREFIX + "ROWBG_" + (string)r);

      if(r < demandCount)
      {
         DbEntry e = demand[r];
         // g_bzDemand[] is built from the same activeIdx[] sweep with the
         // identical filter + distance sort as demand[] above, so row r
         // here lines up with row r there -- guard the index anyway.
         double weight = (r < g_bzDemandCount) ? g_bzDemand[r].weight : 0.0;
         string txt = StringFormat("%-9.2f %-6.1f %-5d %-5.0f %-6.1f", e.price, e.distance, e.age, e.strength, weight);
         DbCreateLabel(g_dbDemandRows[r], subWin, demX, rowY, txt, BullishColor, DB_FONT_SIZE);

         int barW = (int)MathRound(DB_BAR_MAXW * e.strength / 100.0);
         DbCreateRect(g_dbDemandBars[r], subWin, demX + cBar, rowY + 2, DB_BAR_MAXW, DB_BAR_HEIGHT, DB_BG_DEPTH);
         DbCreateRect(g_dbDemandBars[r] + "F", subWin, demX + cBar, rowY + 2, barW, DB_BAR_HEIGHT, BullishColor);
         if(barW > 1)
            DbCreateRect(g_dbDemandBars[r] + "CAP", subWin, demX + cBar + barW - 2, rowY + 2, 2, DB_BAR_HEIGHT,
                         DbLighten(BullishColor, 0.6));
         else
            ObjectDelete(0, g_dbDemandBars[r] + "CAP");
      }
      else
      {
         ObjectDelete(0, g_dbDemandRows[r]);
         ObjectDelete(0, g_dbDemandBars[r]);
         ObjectDelete(0, g_dbDemandBars[r] + "F");
         ObjectDelete(0, g_dbDemandBars[r] + "CAP");
      }

      if(r < supplyCount)
      {
         DbEntry e = supply[r];
         double weight = (r < g_bzSupplyCount) ? g_bzSupply[r].weight : 0.0;
         string txt = StringFormat("%-9.2f %-6.1f %-5d %-5.0f %-6.1f", e.price, e.distance, e.age, e.strength, weight);
         DbCreateLabel(g_dbSupplyRows[r], subWin, supX, rowY, txt, BearishColor, DB_FONT_SIZE);

         int barW = (int)MathRound(DB_BAR_MAXW * e.strength / 100.0);
         DbCreateRect(g_dbSupplyBars[r], subWin, supX + cBar, rowY + 2, DB_BAR_MAXW, DB_BAR_HEIGHT, DB_BG_DEPTH);
         DbCreateRect(g_dbSupplyBars[r] + "F", subWin, supX + cBar, rowY + 2, barW, DB_BAR_HEIGHT, BearishColor);
         if(barW > 1)
            DbCreateRect(g_dbSupplyBars[r] + "CAP", subWin, supX + cBar + barW - 2, rowY + 2, 2, DB_BAR_HEIGHT,
                         DbLighten(BearishColor, 0.6));
         else
            ObjectDelete(0, g_dbSupplyBars[r] + "CAP");
      }
      else
      {
         ObjectDelete(0, g_dbSupplyRows[r]);
         ObjectDelete(0, g_dbSupplyBars[r]);
         ObjectDelete(0, g_dbSupplyBars[r] + "F");
         ObjectDelete(0, g_dbSupplyBars[r] + "CAP");
      }
   }

   //--- Hand geometry off to ConfluenceEngine.mqh, which draws its own
   //    verdict row into the space reserved above (confluenceY) --------
   g_dbConfSubWin = subWin;
   g_dbConfPx     = px;
   g_dbConfDemX   = demX;
   g_dbConfSupX   = supX;
   g_dbConfPanelW = panelW;
   g_dbConfY      = confluenceY;
   g_dbConfReady  = true;

   //--- Hand geometry off to SweetSpotEngine.mqh, which draws its own three
   //    rows into the space reserved above (sweetY1 / sweetY2 / sweetY3) -
   g_dbSweetSubWin = subWin;
   g_dbSweetPx     = px;
   g_dbSweetDemX   = demX;
   g_dbSweetSupX   = supX;
   g_dbSweetPanelW = panelW;
   g_dbSweetY1     = sweetY1;
   g_dbSweetY2     = sweetY2;
   g_dbSweetY3     = sweetY3;
   g_dbSweetReady  = true;

   //--- Footer: zone counters -------------------------------------------
   int footerTextY = sweetY3 + 14;
   DbCreateRect(DB_PREFIX + "DIVFOOT", subWin, px, footerTextY, panelW, 1, DB_GRIDLINE);
   DbCreateRect(DB_PREFIX + "FOOTERBG", subWin, px, footerTextY + 1, panelW, 19, DB_BG_PANEL);
   DbCreateLabel(DB_PREFIX + "FOOTER_L", subWin, demX, footerTextY + 5,
                 StringFormat("Zones: %d   Active: %d   Demand levels: %d",
                              pendingCount, activeCount, demandCount),
                 DB_TXT_DIM, DB_FONT_SIZE_SMALL);
   int footerLLen = StringLen(StringFormat("Zones: %d   Active: %d   Demand levels: %d",
                                            pendingCount, activeCount, demandCount));
   int footerRX = MathMax(supX, demX + footerLLen * 6 + 20);
   DbCreateLabel(DB_PREFIX + "FOOTER_R", subWin, footerRX, footerTextY + 5,
                 StringFormat("Supply levels: %d", supplyCount),
                 DB_TXT_DIM, DB_FONT_SIZE_SMALL);
}

#endif