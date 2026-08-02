//+------------------------------------------------------------------+
//|                                                       Inputs.mqh |
//|                          All user-configurable parameters live here |
//+------------------------------------------------------------------+
#ifndef SMC_SNIPER_INPUTS_MQH
#define SMC_SNIPER_INPUTS_MQH

input int      LookbackMonths    = 36;     // Read history direct from terminal disk cache

//--- Focus range override (optional). BOTH must be set (nonzero) for this
//    to engage -- if either is left at 0, focus is disabled and behavior
//    is exactly as before (LookbackMonths only, no price restriction).
//    When both are set, focus does two separate things:
//      1) Time trim (full rescan only): the scan-start boundary is
//         tightened to the earlier (further back) of the most recent bar
//         whose high reaches/exceeds InpFocusHH and the most recent bar
//         whose low reaches/exceeds InpFocusLL. Only shrinks the scan,
//         never extends it past LookbackMonths.
//      2) Price band (rescan AND incremental): any pivot whose zone body
//         falls outside [InpFocusLL, InpFocusHH] is skipped entirely, so
//         only levels actually inside your range ever become zones --
//         no supply/demand above HH or below LL, no matter how far back
//         scanning had to go to find the HH/LL touches themselves.
input double   InpFocusHH        = 0;
input double   InpFocusLL        = 0;

input int      IgnoreLastBars    = 2;      
input int      PivotStrength     = 2;
input int      DisplacementBars  = 5;      
input double   ATR_Multiplier    = 0.3;    
input int      ZoneForwardBars   = 50;
input double   OverlapPips       = 5.0;            
input bool     RequireFVG        = true;
input bool     MitigationWickOnly= true;           
input color    StrongColor       = clrDodgerBlue;
input color    PendingColor      = clrOrange;      
input color    MitigatedColor    = clrLime;
input bool     HideMitigated     = false;

//--- Order Line settings (new: synthetic order level, separate from the box)
input color    LineBlueColor     = clrDodgerBlue;  // confirmed, box not yet mitigated
input color    LineSupplyColor   = clrRed;         // box mitigated (supply)
input color    LineDemandColor   = clrLime;         // box mitigated (demand)

//--- Dashboard / synthetic orderbook settings
input bool     ShowDashboard     = true;
input int      DashboardMaxRows  = 10;      // rows shown per side (nearest to price first)
input color    BullishColor      = clrLime;
input color    BearishColor      = clrRed;
input color    NeutralColor      = clrSilver;

//--- Dashboard theme (HUD reskin). Accent drives the border glow, corner
//    brackets, header strip, title text, and gauge/bar tick marks. Pick a
//    bright, saturated color -- it reads best against the near-black panel.
input color    DashboardAccentColor = C'0,220,255';  // cyan, futuristic default
input bool     DashboardShowLiveDot = true;          // blinking LIVE indicator + clock in header
input int      DashboardDepthOffset = 195;           // px from PRICE col to the DEPTH bar (tune to
                                                      // taste if it doesn't sit flush after WEIGHT
                                                      // on your platform/DPI -- smaller = closer)

//--- Spread filter (protects live mitigation checks from spread-spike noise)
// If current spread > SpreadAvgPeriod-tick average x MaxSpreadMultiplier,
// the live-bar mitigation pass is skipped for that tick only -- re-checked
// next tick once spread normalizes. Does not touch confirmation, the
// displacement timeout, or historical/full-rescan processing.
input double   MaxSpreadMultiplier = 3.0;   // spread > avg x this = "off"
input int      SpreadAvgPeriod     = 20;    // ticks averaged for the baseline

//--- Bias engine (classic path when BiasReferenceEnabled=false). WEIGHT
//    used to be STR-only / (1+dist)^decay. CSV mining (ZoneOutcomes.csv,
//    age>=25) shows thickness dominates hold prediction (AUC~0.79) while
//    STR-only is weak (~0.64). Classic weight numerator is now the same
//    mined blend as SweetSpot/Confluence zone quality:
//      quality = STR*0.20 + THICK*0.70 + AGE*0.10
//      weight  = quality / (1+dist)^BiasDistDecay
//    DIST decay stays live-only (CSV has no distance-to-price).
//    Floor/ceiling: STR alone at 90 barely beats STR 70; adding thk>=0.8
//    is what actually makes a structural level (DEMAND ~1.2% fail).
input double   BiasWeightSTR         = 0.20;  // share of quality from zone STR
input double   BiasWeightTHICK       = 0.70;  // share from thicknessATR -- CSV's strongest signal
input double   BiasWeightAGE         = 0.10;  // share from ageBars maturity
input double   BiasThickATRMult      = 1.5;   // ATR multiples for thickScore=100 (CSV-optimal)
input double   BiasAgeRefBars        = 400;   // ageBars at which ageScore = 100
input double   BiasDistDecay         = 1.0;   // higher = distance punishes weight harder (live-only)
input int      BiasTopN              = 5;     // engine only scores the nearest N zones per
                                               // side (composite/contest) -- independent of
                                               // DashboardMaxRows (ladder draw count only)
input bool     BiasReferenceEnabled  = false;  // classic CSV-backed engine when false

enum BiasReferenceSide
{
   REF_DEMAND = 0,
   REF_SUPPLY = 1
};
input BiasReferenceSide BiasReferenceSideInput = REF_DEMAND;
input int      BiasReferenceZoneIndex = 7;    // 1-based index on the chosen side to anchor the reference comparison
input double   BiasStrongTh          = 35.0;  // |composite| >= this => STRONG label
input double   BiasLeanTh            = 12.0;  // |composite| >= this => plain BEARISH/BULLISH
input double   BiasFloorStrengthTh   = 70.0;  // was 90; CSV: str>=70 + thick is the real floor
input double   BiasCeilingStrengthTh = 70.0;
input double   BiasFloorThickATR     = 0.8;   // CSV structural co-filter for floor
input double   BiasCeilingThickATR   = 0.8;   // CSV structural co-filter for ceiling

//--- Confluence engine (ConfluenceEngine.mqh) -- combines STR, DIST, THICK
//    and AGE into one "who is winning" verdict. Weights retuned from
//    ZoneOutcomes.csv (~18k zones, age>=25): thickness is the strongest
//    hold predictor (AUC~0.79), strength moderate (~0.64), age weak but
//    additive (~0.56). Best mined blend among zone features was roughly
//    STR 0.20 / THICK 0.70 / AGE 0.10; DIST is live-only (not in CSV) so
//    it keeps a smaller share for "nearest zone wins the fight now".
//      Before (hand-tuned): STR 0.25 / DIST 0.30 / THICK 0.45 ; Strong 40 / Lean 15
//      After  (CSV-tuned):  STR 0.20 / DIST 0.15 / THICK 0.55 / AGE 0.10
//                           Strong 30 / Lean 12  (absPct ~85th / near-median)
input double   CcWeightSTR           = 0.20;  // zone strength vote
input double   CcWeightDIST          = 0.15;  // closeness vote (live-only; CSV has no dist)
input double   CcWeightTHICK         = 0.55;  // physical thickness -- CSV's strongest signal
input double   CcWeightAGE           = 0.10;  // maturity vote (bars since pivot)
input double   CcDistRefPips         = 10.0;  // distance at which distScore = 50
input double   CcThicknessATRMult    = 1.5;   // ATR multiples for thickScore=100 (CSV-optimal)
input double   CcAgeRefBars          = 400;   // ageBars at which ageScore = 100
// Verdict cutoffs on |DEM-SUP| / (DEM+SUP) * 100, mined from CSV
// same-month DEMAND vs SUPPLY confrontations using the live score formula:
//   absPct median ~14, 85th~30, 95th~41. Old StrongTh=40 sat near the 95th
//   percentile so "IN CONTROL" almost never appeared. Lean starts where the
//   leading side's exclusive-hold rate separates from contested; Strong at
//   the 85th where that separation is clear and still usable (~15% of cases).
input double   CcStrongTh            = 30.0;  // was 40; CSV ~85th pct of |control diff|
input double   CcLeanTh              = 12.0;  // was 15; CSV near-median |control diff|
input int      CcMomentumBars        = 5;     // closed bars looked back for the momentum tilt
input double   CcMomentumAgreeTh     = 30.0;  // |momentum| needed to flag CONFIRMS/DIVERGES

//--- Sweet Spot engine (SweetSpotEngine.mqh) -- flags live zones matching
//    the age/thickness/strength combinations mined from ~18k logged zone
//    outcomes (ZoneOutcomeLogger.mq5 + ZoneOutcomes.csv). Four tiers,
//    tightest checked first -- DEMAND and SUPPLY use SEPARATE cutoffs.
//    Deeper CSV pass: after age>=25, thickness is the strongest co-filter;
//    strength=15 is poison, and str>=30 does most of the strength work.
//      DEMAND: age-heavy PRECISION (400+), str>=50 on the upper tiers
//      SUPPLY: thick-led (thk>=1.0 at PRECISION), str floor relaxed to 30
//
//    DEMAND ladder (fail = brokeFastH, push = reactionATR_H20):
//      PRECISION: age>=400, thick>=0.8, STR>=50 -> 0.00% fail, push 6.37, n=319
//      BALANCE:   age>=150, thick>=0.8, STR>=50 -> 0.39% fail, push 6.16, n=518
//      VOLUME:    age>=100, thick>=0.5, STR>=50 -> 1.33% fail, push 6.03, n=1124
//      GATE:      age>=25, STR>=30, thk>=0.5    -> 2.98% fail, push 5.37, n=3083
//
//    SUPPLY ladder (thick-led retune):
//      PRECISION: age>=175, thick>=1.0, STR>=30 -> 0.58% fail, push 7.01, n=344
//      BALANCE:   age>=150, thick>=0.8, STR>=30 -> 1.25% fail, push 6.94, n=640
//      VOLUME:    age>=100, thick>=0.5, STR>=30 -> 2.40% fail, push 6.58, n=1456
//      GATE:      age>=25, STR>=30, thk>=0.5    -> 3.62% fail, push 5.79, n=2765
//
//    Retune these as more outcome data comes in -- nothing else in this
//    file needs to change to pick up a retune.
input bool     SweetSpotEnabled             = true;

//--- DEMAND thresholds ----------------------------------------------------
input double   SweetSpotDemandPrecisionAge      = 400;
input double   SweetSpotDemandPrecisionThickATR = 0.8;
input double   SweetSpotDemandPrecisionStr      = 50.0;
input double   SweetSpotDemandBalanceAge        = 150;
input double   SweetSpotDemandBalanceThickATR   = 0.8;
input double   SweetSpotDemandBalanceStr        = 50.0;
input double   SweetSpotDemandVolumeAge         = 100;
input double   SweetSpotDemandVolumeThickATR    = 0.5;
input double   SweetSpotDemandVolumeStr         = 50.0;
input double   SweetSpotDemandGateAge           = 25;
input double   SweetSpotDemandGateStr           = 30.0;  // kills strength=15 cohort
input double   SweetSpotDemandGateThickATR      = 0.5;

//--- SUPPLY thresholds ----------------------------------------------------
input double   SweetSpotSupplyPrecisionAge      = 175;
input double   SweetSpotSupplyPrecisionThickATR = 1.0;
input double   SweetSpotSupplyPrecisionStr      = 30.0;  // thick-led; was 70
input double   SweetSpotSupplyBalanceAge        = 150;
input double   SweetSpotSupplyBalanceThickATR   = 0.8;
input double   SweetSpotSupplyBalanceStr        = 30.0;
input double   SweetSpotSupplyVolumeAge         = 100;
input double   SweetSpotSupplyVolumeThickATR    = 0.5;
input double   SweetSpotSupplyVolumeStr         = 30.0;
input double   SweetSpotSupplyGateAge           = 25;
input double   SweetSpotSupplyGateStr           = 30.0;
input double   SweetSpotSupplyGateThickATR      = 0.5;

// The 3 dashboard rows still rank by nearest-to-price, but there is no
// max-distance cutoff -- any VOLUME+ zone on the board can appear if it
// is one of the three closest.
input bool     EnableSweetSpotAlert       = true;   // in-terminal Alert() popup
input bool     EnableSweetSpotPush        = true;   // SendNotification() to phone (needs MetaQuotes ID linked)

// GATE is too loose for an actionable "act now" signal. Dashboard sweet-spot
// rows and Alert()/SendNotification() both require at least this tier
// (default VOLUME) -- GATE is still computed in SsClassify but never shown
// or pushed unless you lower this back to GATE yourself.
enum ENUM_SS_ALERT_TIER
{
   SS_ALERT_GATE      = 1,   // notify on GATE and above -- every qualifying zone
   SS_ALERT_VOLUME    = 2,   // notify on VOLUME and above
   SS_ALERT_BALANCE   = 3,   // notify on BALANCE and above
   SS_ALERT_PRECISION = 4    // notify only on PRECISION -- tightest, rarest
};
input ENUM_SS_ALERT_TIER SweetSpotAlertMinTier = SS_ALERT_VOLUME;

//--- Sweet Spot STACK (CSV price-stack mining, M1 co-live). A higher-tier
//    zone gets STACK when a weaker same-side partner is also live within
//    SweetSpotStackMaxATR -- oriented DEMAND: partner BELOW; SUPPLY: ABOVE.
//    Other zones may sit between them; closeness is ATR distance, not
//    "immediate neighbor". Side-specific combos from ZoneOutcomes.csv:
//      DEMAND: VOLUME+GATE, BALANCE+GATE, BALANCE+VOLUME  (~0% fail vs alone)
//      SUPPLY: PRECISION+VOLUME, PRECISION+BALANCE       (GATE stacks rare on M1)
input bool     SweetSpotStackEnabled   = true;
input double   SweetSpotStackMaxATR    = 3.0;   // max |price gap| / ATR-at-mit of the higher zone

//--- Rendering performance ------------------------------------------------
// How often (ms) the dashboard/comment actually redraws. Zone detection and
// mitigation logic stay fully per-tick regardless of this value -- only the
// on-screen refresh is throttled, since XAUUSD can tick faster than the eye
// or the terminal's renderer can usefully show anyway. Raise this if charts
// feel laggy (some platforms/setups redraw graphical objects more expensively
// than others); 100 is a reasonable default, 250-300 trades a little visual
// smoothness for noticeably less rendering load.
input int      DashboardRefreshMs        = 100;

#endif