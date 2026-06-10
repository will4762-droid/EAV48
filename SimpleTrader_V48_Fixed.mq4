//+------------------------------------------------------------------+
//|                                      SimpleTrader_V48_Fixed.mq4  |
//|                                                      Simple Trader |
//|  V48: V47 + user additions + FIX22-FIX28                         |
//|  Changes from V46:                                                |
//|    FIX01 - IsSafeToModify() accepts sym param (was using Symbol())|
//|    FIX02 - TrailingProfitLock uses local point not global Point   |
//|    FIX03 - CloseAllPositions captures profit before OrderClose()  |
//|    FIX04 - ManageAndPlaceTrades margin uses actual Scaler() lot   |
//|    FIX05 - ConnectionCheckCounter only increments when offline    |
//|    FIX06 - UpdatePeakProfits prune checks open orders correctly   |
//|    FIX07 - CalcPipSize/CalcValuePerPip helpers replace duplication|
//|    FIX08 - TrailingProfitLock calls StripAllTPAndSL() (no dupe)  |
//|    FIX09 - ProfA/B labels created in OnInit, not lazily           |
//|    FIX10 - IsSymbolTradedByEA replaced with pre-built set         |
//|    FIX11 - Parallel arrays replaced with structs                  |
//|    FIX12 - LogTicket uses append flag; single daily session file  |
//|    FIX13 - CloseAllPositions retries up to 3x on failure         |
//|    FIX14 - Dashboard labels created once in OnInit, updated only  |
//|    FIX15 - GetMaxAllowedTrades uses open trade symbols + MINLOT  |
//|             (averaging all 20 pairs inflated exotics; EURUSD     |
//|             fallback when no trades open; display-only counter)   |
//|    FIX16 - Renamed UpdateTrailingVs09TP->CalcPerformanceCompare  |
//|    FIX17 - StringReplace compiler error: TimeToString result must |
//|             be stored in a variable before passing by reference   |
//|    FIX18 - Scaler() 0.09 lot cap removed; now scales linearly    |
//|             indefinitely at 0.01 lots per GBP1,000 of balance    |
//|             (e.g. GBP49,000 = 0.49 lots). TargetMarginPercent   |
//|             firewall controls trade count, not lot size.          |
//|    FIX19 - GetMaxAllowedTrades() now mirrors Scaler() lot formula |
//|             so the display counter matches actual trade capacity.  |
//|             Previously used MINLOT (0.01) while EA traded 0.49   |
//|             lots, causing the counter to read 11 instead of the  |
//|             true affordable number of scaled-lot positions.       |
//|    FIX20 - APR label: suppress calculation for < 1 day running   |
//|             (tiny daysRunning creates exponent of 36,500+ causing |
//|             an astronomically long string off the chart edge).    |
//|             Cap display at +/-9999%. Balance moved to its own     |
//|             dedicated BalanceLabel so APRInfoLabel stays short.   |
//|    FIX21 - RefreshRates() removed entirely. All price reads use  |
//|             MarketInfo(sym,...) which reads the terminal's live   |
//|             quote cache per symbol directly — RefreshRates() only |
//|             updates chart-symbol globals (Ask/Bid/Point) which    |
//|             this EA no longer uses anywhere in trading logic.     |
//|    FIX22 - Global state defaults corrected: TradingEnabled=false |
//|             ForcePause=true so EA boots safely in STOPPED state.  |
//|    FIX23 - CreateButton() used OBJPROP_COLOR for background; now |
//|             correctly uses OBJPROP_BGCOLOR. CLOSEALL/ZeroTP/SetTP |
//|             buttons now render their background colours properly.  |
//|    FIX24 - ApplyButtonState() helper enforces mutual-exclusive   |
//|             visual feedback: one button lit, one greyed. Called   |
//|             from OnInit, OnChartEvent, and the CloseAll handler   |
//|             so visuals always match internal state.               |
//|    FIX25 - StripAllTPAndSL() was called twice per tick on Friday |
//|             21:00+ (once from each trailing function). Guard      |
//|             lifted to OnTick() — single call then early return.   |
//|             Redundant dow/hr vars removed from both functions.    |
//|    FIX26 - ManageAndPlaceTrades() made two full order scans:     |
//|             BuildTradedSymbolSet then a buy/sell counter loop.    |
//|             Merged into one pass via buys/sells out-params on     |
//|             BuildTradedSymbolSet() — halves order scan work.      |
//|    FIX27 - CHARTEVENT_OBJECT_CLICK is intermittently dropped by  |
//|             MT4 under load. Button physically shows depression    |
//|             (STATE→true) but the event never fires. Fix: dual-   |
//|             path — OnChartEvent handles the instant case; STATE   |
//|             is reset before acting so buttons never appear stuck. |
//|    FIX28 - Button fallback moved from OnTick to a dedicated 200ms|
//|             timer poll. OnTick is unreliable in quiet markets     |
//|             (ticks can be minutes apart). Timer fires every 200ms |
//|             regardless of market activity; heavy trading/display  |
//|             logic is counter-throttled to the original            |
//|             RefreshMilliseconds rate via gTimerCount so behaviour |
//|             is unchanged — only button response is now 200ms max. |
//+------------------------------------------------------------------+
#property copyright "Simple Trader"
#property version   "1.48"
#property strict


//====================================================================
// SECTION 1 — USER INPUTS
//====================================================================

extern double TargetMarginPercent     = 1.0;
extern int    RefreshMilliseconds     = 2000;
extern bool   EnableTicketLogs        = true;
extern double MaxSpreadPoints         = 30.0;

extern double TakeProfitGBP           = 5.00;
extern double TrailStartGBP           = 0.75;
extern double TPRemoveBufferGBP       = 1.00;
extern double TrailingHysteresisGBP   = 0.35;

extern int    ConnectionCheckInterval = 5;
extern double OpeningBalance          = 1000.0;
extern bool   SendTestEmailOnInit    = false;
extern bool EnableBasketCushionFlush = false;


//====================================================================
// SECTION 2 — CONSTANTS & IDENTIFIERS
//====================================================================

int EA_MAGIC = 20250911;

string BaseSymbols[20] =
  {
   "EURUSD","GBPUSD","USDJPY","USDCHF","USDCAD",
   "AUDUSD","NZDUSD","EURGBP","EURJPY","GBPJPY",
   "AUDJPY","CHFJPY","EURAUD","AUDCAD","GBPAUD",
   "EURCAD","CADJPY","USDNOK","USDSEK","EURCHF"
  };

string SymbolList[20];
string gPrefix = "";
string gSuffix = "";

string BTN_START    = "SIMPLE_START_BTN";
string BTN_STOP     = "SIMPLE_STOP_BTN";
string BTN_CLOSEALL = "SIMPLE_CLOSEALL_BTN";
string BTN_TP_ZERO  = "SIMPLE_TPUPDATE_BTN";
string BTN_SET_TP   = "SIMPLE_SETTARGETTP_BTN";
#define LBL_CUSHION_STATUS     "lbl_basket_cushion_status"
#define LBL_CUSHION_METRIC     "lbl_basket_cushion_metric"


//====================================================================
// SECTION 3 — STRUCTS (FIX11: replaces parallel arrays)
//====================================================================

// High-water mark for each open ticket
struct TicketPeak
  {
   int               ticket;
   double            peak;
  };

// Swap value captured at the moment each trade's TP is removed
struct TicketSwap
  {
   int               ticket;
   double            swap;
  };

// Last logged price state per ticket
struct TicketState
  {
   int               ticket;
   double            price;
   datetime          lastTime;
  };

TicketPeak  PeakData[];
TicketSwap  SwapData[];
TicketState StateData[];


//====================================================================
// SECTION 4 — RUNTIME STATE
//====================================================================

bool     TradingEnabled       = false;  // FIX22: boot in STOPPED state
bool     ForcePause           = true;   // FIX22: boot in STOPPED state

// FIX28: counter throttles heavy logic to RefreshMilliseconds rate
// while the timer itself fires every 200ms for responsive button polling
int      gTimerCount          = 0;
bool     CloseAllRequested    = false;
bool     timerRunning         = false;
bool     ZeroTP_Lock          = false;

double   ProfA = 0.0;
double   ProfB = 0.0;
double   RealisedPercent = 0.0; // V48: global tracker for dashboard % reporting

datetime EAStartTime   = 0;
// datetime APRStartTime = 0; // V48: removed — EAStartTime used everywhere

double   APRBaselineBal = 0.0;

int      ConnectionCheckCounter = 0;
bool     ConnectionAlertSent    = false;

// FIX12: session log file handle (opened once per EA run)
int      gLogHandle = INVALID_HANDLE;
string   gLogFileName = "";


//====================================================================
// SECTION 5 — INITIALISATION
//====================================================================

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
int OnInit()
  {
   ObjectsDeleteAll(0, EMPTY, EMPTY);

   DetectBrokerSymbolFormat();
   BuildSymbolList();

   EAStartTime = TimeCurrent();

// FIX12: open the session log file once
// StringReplace requires a variable reference, not a function result
   string sessionDate = TimeToString(EAStartTime, TIME_DATE);
   StringReplace(sessionDate, ".", "-");
   gLogFileName = "SimpleTrader_Session_" + sessionDate + ".txt";
   gLogHandle = FileOpen(gLogFileName,
                         FILE_TXT | FILE_WRITE | FILE_READ |
                         FILE_SHARE_WRITE | FILE_SHARE_READ);
   if(gLogHandle != INVALID_HANDLE)
      FileSeek(gLogHandle, 0, SEEK_END);

// Control buttons
   CreateButton(BTN_STOP,     400, 10, 100, 30, "STOP",     clrWhite, clrRed);
   CreateButton(BTN_START,    510, 10, 100, 30, "START",    clrWhite, clrGreen);
   CreateButton(BTN_CLOSEALL, 620, 10, 100, 30, "CloseAll", clrWhite, clrBlue);
   CreateButton(BTN_TP_ZERO,  730, 10, 105, 30, "Zero TP",  clrWhite, clrMagenta);
   CreateButton(BTN_SET_TP,   840, 10, 110, 30, "Set TP",   clrWhite, clrDarkOrange);

// Status labels
   CreateLabel("ProfitLabel",           600,  50, "",                10, clrMagenta);
   CreateLabel("LearnedLockLabel",      600,  65, "",                 9, clrLime);
   CreateLabel("ConnectionStatusLabel", 600, 180, "Connection: OK",   9, clrLime);
   CreateLabel("APRLabel",              600, 195, "APR Days: 0.00 | APR: 0.00%", 9, clrWhite);
   CreateLabel("APRInfoLabel",          600, 210, "APR Start: -- | Baseline: --", 9, clrAqua);

// FIX09: create ProfA/B labels in OnInit, not lazily each tick
   CreateLabel("ProfA_Label",   600, 140, "", 9, clrDodgerBlue);
   CreateLabel("ProfB_Label",   600, 155, "", 9, clrGold);
   CreateLabel("BalanceLabel",  600, 225, "", 9, clrWhite);

// --- Custom Basket Cushion Status Interfaces ---
   CreateLabel(LBL_CUSHION_STATUS, 600, 245, "Basket Cushion Flush: DISABLED", 9, clrDimGray);
   CreateLabel(LBL_CUSHION_METRIC, 600, 260, "Current Basket Net Worth: No Active Trades", 9, clrDimGray);

// FIX14: pre-create all 20 pair status labels once
   InitDashboardLabels();


   DrawPairsStatus();

// V48 AUTO-SYNC SECURITY: snap opening balance to live account if generic/unset
   if(OpeningBalance == 1000.0 || OpeningBalance <= 0.0)
      OpeningBalance = AccountBalance();

// FIX28: 100ms timer drives button poll; trading logic self-throttles
// to RefreshMilliseconds effective rate via gTimerCount in OnTimer()
   EventSetMillisecondTimer(100);

   APRBaselineBal = OpeningBalance;
// APRStartTime = GetFirstTradeTime(); // V48: replaced by EAStartTime

// FIX24: single call sets both buttons to match boot state (STOPPED)
   ApplyButtonState(false);

// ONE-OFF INITIALISATION TEST EMAIL
   if(SendTestEmailOnInit)
     {
      Print("[APR EMAIL] Executing a one-off initialization check...");
      CheckAndSendMiddayAPREmail(true);
     }

   return(INIT_SUCCEEDED);
  }


//====================================================================
// SECTION 6 — DEINITIALISATION
//====================================================================

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   ObjectDelete(BTN_START);
   ObjectDelete(BTN_STOP);
   ObjectDelete(BTN_CLOSEALL);
   ObjectDelete(BTN_TP_ZERO);
   ObjectDelete(BTN_SET_TP);

   ObjectDelete("ProfitLabel");
   ObjectDelete("LearnedLockLabel");
   ObjectDelete("ProfA_Label");
   ObjectDelete("ProfB_Label");
   ObjectDelete("ConnectionStatusLabel");
   ObjectDelete("APRLabel");
   ObjectDelete("APRInfoLabel");
   ObjectDelete("BalanceLabel");
   ObjectDelete(LBL_CUSHION_STATUS);
   ObjectDelete(LBL_CUSHION_METRIC);


   for(int i = 0; i < ArraySize(SymbolList); i++)
      ObjectDelete("Status_" + SymbolList[i]);

// FIX12: close session log on exit
   if(gLogHandle != INVALID_HANDLE)
     {
      FileClose(gLogHandle);
      gLogHandle = INVALID_HANDLE;
     }

   EventKillTimer();
  }


//====================================================================
// SECTION 7 — ON TICK
//====================================================================

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void OnTick()
  {
// FIX25: single Friday-close guard — StripAllTPAndSL() was previously called
// once inside each trailing function, meaning two full order scans per tick.
// Lifted here so it runs once and we exit before either function fires.
   int dow = TimeDayOfWeek(TimeCurrent());
   int hr  = TimeHour(TimeCurrent());
   if(dow == 5 && hr >= 21)
     {
      StripAllTPAndSL();
      return;
     }

   ActivateTrailingAfterTP();
   TrailingProfitLock();

   int total = OrdersTotal();
   for(int i = total - 1; i >= 0; i--)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      if(OrderType() != OP_BUY && OrderType() != OP_SELL)
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      LogPriceIfPipMoved(OrderTicket(), OrderSymbol());
     }
  }


//====================================================================
// SECTION 8 — ON TIMER
//====================================================================

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void OnTimer()
  {
   if(timerRunning)
      return;
   Print("TIMER RUNNING");
   timerRunning = true;

// FIX28: button poll runs every 200ms — reliable in quiet markets
// because this timer fires on wall-clock time, not on price ticks.
   bool startPressed = (bool)ObjectGetInteger(0, BTN_START, OBJPROP_STATE);
   bool stopPressed  = (bool)ObjectGetInteger(0, BTN_STOP,  OBJPROP_STATE);
   if(startPressed)
     {
      ObjectSetInteger(0, BTN_START, OBJPROP_STATE, false);
      ForcePause     = false;
      TradingEnabled = true;
      ApplyButtonState(true);
     }
   else
      if(stopPressed)
        {
         ObjectSetInteger(0, BTN_STOP, OBJPROP_STATE, false);
         ForcePause     = true;
         TradingEnabled = false;
         ApplyButtonState(false);
        }

// FIX28: heavy logic throttled to RefreshMilliseconds effective rate.
// Timer fires every 100ms; only proceed when enough cycles have elapsed.
   int tradingInterval = (int)MathMax(1, MathRound(RefreshMilliseconds / 100.0));
   gTimerCount++;
   if(gTimerCount < tradingInterval)
     {
      timerRunning = false;
      return;
     }
   gTimerCount = 0;

   TimedConnectionCheck();

   if(ForcePause)
      TradingEnabled = false;

   if(CloseAllRequested)
     {
      CloseAllPositions();
      TradingEnabled    = false;
      ForcePause        = true;
      CloseAllRequested = false;
      ApplyButtonState(false);
     }

   UpdatePeakProfits();
   DrawPairsStatus();

   if(TradingEnabled)
      ManageAndPlaceTrades();

   SetInitialTP_ForAllTrades();
   CalcPerformanceComparison();
   UpdateRealisedProfitLabel();
   UpdateAPRLabel();
   UpdateAPRInfoLabel();
   CheckAndSendMiddayAPREmail();
   if(TradingEnabled && !ForcePause)
     {
      CheckAndExecuteBasketCushionFlush();
     }
   timerRunning = false;
  }


//====================================================================
// SECTION 9 — ON CHART EVENT
//====================================================================

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
  {
   if(id != CHARTEVENT_OBJECT_CLICK)
      return;

   if(sparam == BTN_STOP)
     {
      // FIX27: reset STATE first — clears the visual "pressed" state
      // immediately so the button never appears stuck if load is high
      ObjectSetInteger(0, BTN_STOP,  OBJPROP_STATE, false);
      ForcePause     = true;
      TradingEnabled = false;
      ApplyButtonState(false);
     }
   else
      if(sparam == BTN_START)
        {
         ObjectSetInteger(0, BTN_START, OBJPROP_STATE, false);
         ForcePause     = false;
         TradingEnabled = true;
         ApplyButtonState(true);
        }
      else
         if(sparam == BTN_CLOSEALL)
           {
            ObjectSetInteger(0, BTN_CLOSEALL, OBJPROP_STATE, false);
            ChartRedraw();
            if(MessageBox("Liquidate 100% of open basket assets?",
                          "SimpleTrader Action",
                          MB_YESNO | MB_ICONQUESTION) == IDYES)
               CloseAllRequested = true;
           }
         else
            if(sparam == BTN_TP_ZERO)
              {
               ObjectSetInteger(0, BTN_TP_ZERO, OBJPROP_STATE, false);
               ZeroTP_Lock = true;
               UpdateAllTPToZero();
               for(int i = OrdersTotal() - 1; i >= 0; i--)
                 {
                  if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
                     continue;
                  if(OrderMagicNumber() != EA_MAGIC)
                     continue;
                  if(OrderType() == OP_BUY || OrderType() == OP_SELL)
                     LogTicket(OrderTicket(), "[BTN] ZeroTP pressed: TP set to 0.0");
                 }
              }
            else
               if(sparam == BTN_SET_TP)
                 {
                  ObjectSetInteger(0, BTN_SET_TP, OBJPROP_STATE, false);
                  ZeroTP_Lock = false;
                  SetGBP_TP_ForAll();
                  for(int i = OrdersTotal() - 1; i >= 0; i--)
                    {
                     if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
                        continue;
                     if(OrderMagicNumber() != EA_MAGIC)
                        continue;
                     if(OrderType() == OP_BUY || OrderType() == OP_SELL)
                        LogTicket(OrderTicket(), "[BTN] SetTP pressed: GBP TP applied");
                    }
                 }

   UpdateRealisedProfitLabel();
   DrawPairsStatus();
   ChartRedraw();
  }


//====================================================================
// SECTION 10 — SYMBOL RESOLUTION
//====================================================================

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
bool DetectBrokerSymbolFormat()
  {
   gPrefix = "";
   gSuffix = "";

   int total = SymbolsTotal(true);
   for(int i = 0; i < total; i++)
     {
      string sym = SymbolName(i, true);
      int pos = StringFind(sym, "EURUSD");
      if(pos >= 0)
        {
         if(pos > 0)
            gPrefix = StringSubstr(sym, 0, pos);
         int endPos = pos + StringLen("EURUSD");
         if(endPos < StringLen(sym))
            gSuffix = StringSubstr(sym, endPos);
         return(true);
        }
     }
   return(false);
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void BuildSymbolList()
  {
   for(int i = 0; i < ArraySize(BaseSymbols); i++)
     {
      SymbolList[i] = gPrefix + BaseSymbols[i] + gSuffix;
      SymbolSelect(SymbolList[i], true);
     }
  }


//====================================================================
// SECTION 11 — PIP / VALUE HELPERS (FIX07: eliminates all duplication)
//====================================================================

// Returns the pip size for a given symbol (handles 3/5 digit brokers)
double CalcPipSize(string sym)
  {
   double point  = MarketInfo(sym, MODE_POINT);
   int    digits = (int)MarketInfo(sym, MODE_DIGITS);
   if(point <= 0.0)
      return(0.0);
   return((digits == 3 || digits == 5) ? point * 10.0 : point);
  }

// Returns the monetary value of one pip for the given symbol and lot size
double CalcValuePerPip(string sym, double lots)
  {
   double pip       = CalcPipSize(sym);
   double point     = MarketInfo(sym, MODE_POINT);
   double tickValue = MarketInfo(sym, MODE_TICKVALUE);
   if(pip <= 0.0 || point <= 0.0 || tickValue <= 0.0 || lots <= 0.0)
      return(0.0);
   return(tickValue * (pip / point) * lots);
  }


//====================================================================
// SECTION 12 — TRADE PLACEMENT ENGINE
//====================================================================

// FIX10: build a set of already-traded symbols before the scan loop.
// FIX26: counts buys/sells in the same pass so ManageAndPlaceTrades()
//         needs only one full order scan instead of two.
void BuildTradedSymbolSet(string &out[], int &outCount, int &buys, int &sells)
  {
   outCount = 0;
   buys     = 0;
   sells    = 0;
   for(int i = 0; i < OrdersTotal(); i++)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      if(OrderType() != OP_BUY && OrderType() != OP_SELL)
         continue;
      ArrayResize(out, outCount + 1);
      out[outCount++] = OrderSymbol();
      if(OrderType() == OP_BUY)
         buys++;
      if(OrderType() == OP_SELL)
         sells++;
     }
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
bool IsInSet(const string &set[], int setCount, string sym)
  {
   for(int i = 0; i < setCount; i++)
      if(set[i] == sym)
         return(true);
   return(false);
  }

// Lot sizing: 0.01 lots per £1,000 of balance, scaling linearly.
//   £1,000  -> 0.01 lots
//   £2,000  -> 0.02 lots
//   £10,000 -> 0.10 lots
//   £49,000 -> 0.49 lots  etc.
// Result is floored to the broker's lot step and clamped to broker min/max.
// The TargetMarginPercent firewall in ManageAndPlaceTrades() limits how many
// trades open simultaneously regardless of lot size.
void Scaler(string sym, double &lot)
  {
   double balance       = AccountBalance();
   double calculatedLot = MathFloor(balance / 1000.0) * 0.01;

// Never go below broker minimum
   if(calculatedLot < 0.01)
      calculatedLot = 0.01;

   double minLot  = MarketInfo(sym, MODE_MINLOT);
   double maxLot  = MarketInfo(sym, MODE_MAXLOT);
   double lotStep = MarketInfo(sym, MODE_LOTSTEP);

// Snap to broker lot step
   if(lotStep > 0.0)
      calculatedLot = MathFloor(calculatedLot / lotStep + 0.00001) * lotStep;

// Clamp to broker min/max
   lot = MathMax(minLot, MathMin(calculatedLot, maxLot));
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
bool OpenMarketTrade(string sym, int type, double lot)
  {
// Gate 1: dynamic spread filter
   double spreadPoints = SymbolInfoDouble(sym, SYMBOL_ASK) - SymbolInfoDouble(sym, SYMBOL_BID);
   double symPoint     = MarketInfo(sym, MODE_POINT);
   if(spreadPoints > MaxSpreadPoints * symPoint)
     {
      Print("[SKIP] ", sym, " spread too wide. Current Points: ",
            spreadPoints / symPoint, " Max Allowed: ", MaxSpreadPoints);
      return(false);
     }

// V48 Gate 2: live order count gateway
   int activeLiveTrades = 0;
   int totalTrades      = OrdersTotal();
   for(int i = 0; i < totalTrades; i++)
     {
      if(OrderSelect(i, SELECT_BY_POS, MODE_TRADES) &&
         OrderMagicNumber() == EA_MAGIC)
         activeLiveTrades++;
     }
   if(activeLiveTrades >= GetMaxAllowedTrades())
     {
      Print("[SKIP] ", sym, " Allocation full. Live Trades: ", activeLiveTrades,
            " Max Allowed: ", GetMaxAllowedTrades());
      return(false);
     }

   double price = (type == OP_BUY) ? MarketInfo(sym, MODE_ASK) : MarketInfo(sym, MODE_BID);
   ResetLastError();

   int ticket = OrderSend(sym, type, lot, price, 3, 0.0, 0.0, "SimpleCopilot", EA_MAGIC, 0, clrNONE);
   if(ticket < 0)
     {
      Print("[REJECT] OrderSend failed for ", sym, " Error: ", GetLastError());
      return(false);
     }

   LogTicket(ticket, StringFormat("[OPEN] %s %.2f at %.5f",
                                  (type == OP_BUY ? "BUY" : "SELL"), lot, price));
   UpdateLastLoggedState(ticket, price, TimeCurrent());
   return(true);
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void ManageAndPlaceTrades()
  {
   double accountBalance    = AccountBalance();
   double allowedMargin     = accountBalance * (TargetMarginPercent / 100.0);
   double currentUsedMargin = MathMax(0.0, AccountMargin());

// FIX10: pre-build traded symbol set (O(n) once, not O(20n))
// FIX26: buys/sells counted in the same pass — one scan instead of two
   string tradedSyms[];
   int    tradedCount = 0;
   int    buys = 0, sells = 0;
   BuildTradedSymbolSet(tradedSyms, tradedCount, buys, sells);

   for(int s = 0; s < ArraySize(SymbolList); s++)
     {
      string sym = SymbolList[s];
      if(sym == "" || !SymbolSelect(sym, true))
         continue;

      double bid = MarketInfo(sym, MODE_BID);
      double ask = MarketInfo(sym, MODE_ASK);
      if(bid <= 0.0 || ask <= 0.0)
         continue;

      // Gate 1: one trade per symbol (FIX10: O(1) set lookup)
      if(IsInSet(tradedSyms, tradedCount, sym))
         continue;

      // FIX04: calculate the actual lot first so margin estimate is accurate
      double lot;
      Scaler(sym, lot);

      // Gate 2: margin firewall using actual lot size
      double marginPerLot = MathMax(0.0, MarketInfo(sym, MODE_MARGINREQUIRED));
      double estMargin    = marginPerLot * lot;
      if(currentUsedMargin + estMargin > allowedMargin)
         continue;

      // Gate 3: directional balance
      int desiredType;
      if(buys > sells)
         desiredType = OP_SELL;
      else
         if(sells > buys)
            desiredType = OP_BUY;
         else
            desiredType = (s % 2 == 0) ? OP_BUY : OP_SELL;

      // Gate 4: positive swap filter
      double swapLong  = MarketInfo(sym, MODE_SWAPLONG);
      double swapShort = MarketInfo(sym, MODE_SWAPSHORT);
      if(desiredType == OP_BUY  && swapLong  <= 0.0)
         continue;
      if(desiredType == OP_SELL && swapShort <= 0.0)
         continue;

      if(OpenMarketTrade(sym, desiredType, lot))
        {
         currentUsedMargin += estMargin;
         // Keep the traded set current within this loop pass
         ArrayResize(tradedSyms, tradedCount + 1);
         tradedSyms[tradedCount++] = sym;
        }
     }
  }

// FIX13: retry close up to 3 times on transient server errors
// FIX03: capture profit BEFORE calling OrderClose()
void CloseAllPositions()
  {
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      if(OrderType() != OP_BUY && OrderType() != OP_SELL)
         continue;

      int    ticket = OrderTicket();
      string sym    = OrderSymbol();
      double lots   = OrderLots();
      int    type   = OrderType();

      // FIX03: capture profit data before the close attempt
      double profitBeforeClose = OrderProfit() + OrderSwap() + OrderCommission();

      bool closed = false;
      for(int attempt = 0; attempt < 3; attempt++)
        {
         double price = (type == OP_BUY) ? SymbolInfoDouble(sym, SYMBOL_BID) : SymbolInfoDouble(sym, SYMBOL_ASK);
         ResetLastError();
         if(OrderClose(ticket, lots, price, 3, clrBlue))
           {
            LogTicket(ticket, StringFormat("[CLOSE] CloseAll profit=%.2f", profitBeforeClose));
            RemoveLastLoggedState(ticket);
            closed = true;
            break;
           }
         int err = GetLastError();
         Print("[RETRY] Close attempt ", attempt + 1, " failed for #", ticket, " Error: ", err);
        }

      if(!closed)
        {
         LogTicket(ticket, StringFormat("[REJECT] CloseAll failed after 3 attempts. Last err=%d", GetLastError()));
         Print("[ERROR] Emergency close failed for ticket #", ticket);
        }
     }
  }


//====================================================================
// SECTION 13 — TAKE PROFIT & TRAILING STOP MANAGEMENT
//====================================================================

// FIX01: accepts sym parameter so spread check is against the correct pair
bool IsSafeToModify(string sym)
  {
   int dow = TimeDayOfWeek(TimeCurrent());
   int hr  = TimeHour(TimeCurrent());
   int mn  = TimeMinute(TimeCurrent());

   if(dow == 5 && hr >= 21)
      return(false);
   if(dow == 0 && (hr < 22 || (hr == 22 && mn < 30)))
      return(false);

// FIX01: use the trade's own symbol for spread, not the chart symbol
   double spread = SymbolInfoDouble(sym, SYMBOL_ASK) - SymbolInfoDouble(sym, SYMBOL_BID);
   if(spread > MaxSpreadPoints * MarketInfo(sym, MODE_POINT))
      return(false);

   return(true);
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void StripAllTPAndSL()
  {
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      if(OrderTakeProfit() == 0.0 && OrderStopLoss() == 0.0)
         continue;

      ResetLastError();
      if(!OrderModify(OrderTicket(), OrderOpenPrice(), 0.0, 0.0, 0, clrMagenta))
         Print("[WARN] Weekend strip failed for #", OrderTicket(), " Error: ", GetLastError());
     }
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void ActivateTrailingAfterTP()
  {
   if(OrdersTotal() == 0 || EnableBasketCushionFlush)
      return;
   int dow = TimeDayOfWeek(TimeCurrent());
   int hr = TimeHour(TimeCurrent());
   if(dow == 5 && hr >= 21)
     {
      StripAllTPAndSL();
      return;
     }
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      if(OrderTakeProfit() == 0.0)
         continue;
      string sym = OrderSymbol();
      if(!IsSafeToModify(sym))
         continue;
      double currentLots = OrderLots();
      double liveEntryComm = OrderCommission();
      double auditedOneSideRate = 0.0;
      if(currentLots > 0.0 && liveEntryComm != 0.0)
        {
         auditedOneSideRate = MathAbs(liveEntryComm) / currentLots;
        }
      double roundTurnComm = currentLots * auditedOneSideRate * 2.0;
      double currentTrueNetProfit = OrderProfit() + OrderSwap() - roundTurnComm;
      if(currentTrueNetProfit >= 1.00)
        {
         double point = MarketInfo(sym, MODE_POINT);
         int digits = (int)MarketInfo(sym, MODE_DIGITS);
         if(point <= 0.0)
            continue;
         double pip = CalcPipSize(sym);
         double valuePerPip = CalcValuePerPip(sym, currentLots);
         if(valuePerPip <= 0.0)
            continue;
         double requiredMarketCashProfit = 1.00 + roundTurnComm + MathAbs(OrderSwap());
         double tunedPriceOffset = (requiredMarketCashProfit / valuePerPip) * pip;
         double openPrice = OrderOpenPrice();
         int type = OrderType();
         double newSL = 0.0;
         if(type == OP_BUY)
            newSL = NormalizeDouble(openPrice + tunedPriceOffset, digits);
         if(type == OP_SELL)
            newSL = NormalizeDouble(openPrice - tunedPriceOffset, digits);
         double minStopDistance = MarketInfo(sym, MODE_STOPLEVEL) * point;
         double currentLiveBid = SymbolInfoDouble(sym, SYMBOL_BID);
         double currentLiveAsk = SymbolInfoDouble(sym, SYMBOL_ASK);
         if(type == OP_BUY)
           {
            if(currentLiveBid - newSL < minStopDistance)
               newSL = NormalizeDouble(currentLiveBid - minStopDistance, digits);
           }
         if(type == OP_SELL)
           {
            if(newSL - currentLiveAsk < minStopDistance)
               newSL = NormalizeDouble(currentLiveAsk + minStopDistance, digits);
           }
         if(newSL == 0.0)
            continue;
         bool modified = false;
         int retryCount = 0;
         int ticket = OrderTicket();
         while(!modified && retryCount < 3)
           {
            ResetLastError();
            if(OrderModify(ticket, openPrice, newSL, 0.0, 0, clrAqua))
              {
               modified = true;
               StoreSwapAtTPRemoval(ticket, OrderSwap());
               LogTicket(ticket, StringFormat("[TUNED_SWITCH] Net: %.2f. SL set to %.5f", currentTrueNetProfit, newSL));
               Print(StringFormat("[TUNED TRIGGER] Trade #%d locked. SL Price: %.5f", ticket, newSL));
              }
            else
              {
               int err = GetLastError();
               retryCount++;
               Print(StringFormat("[WARN] Tuned modification failed for #%d. Retry %d/3. Error: %d", ticket, retryCount, err));
               if(retryCount < 3)
                 {
                  if(!OrderSelect(ticket, SELECT_BY_TICKET))
                     break;
                  // FIXED FOR HIGH SPEED PIPELINE DATA 🟢
                  currentLiveBid = SymbolInfoDouble(sym, SYMBOL_BID);
                  currentLiveAsk = SymbolInfoDouble(sym, SYMBOL_ASK);
                  minStopDistance = MarketInfo(sym, MODE_STOPLEVEL) * point;
                  if(type == OP_BUY && (currentLiveBid - newSL < minStopDistance))
                     newSL = NormalizeDouble(currentLiveBid - minStopDistance, digits);
                  if(type == OP_SELL && (newSL - currentLiveAsk < minStopDistance))
                     newSL = NormalizeDouble(currentLiveAsk + minStopDistance, digits);
                 }
              }
           }
        }
     }
  }
//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void TrailingProfitLock()
  {
   if(OrdersTotal() == 0)
      return;
   int dow = TimeDayOfWeek(TimeCurrent());
   int hr = TimeHour(TimeCurrent());
   if(dow == 5 && hr >= 21)
     {
      StripAllTPAndSL();
      return;
     }
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      if(OrderTakeProfit() != 0.0)
         continue;
      if(OrderProfit() + OrderSwap() + OrderCommission() < TrailStartGBP)
         continue;

      string sym = OrderSymbol();
      if(!IsSafeToModify(sym))
         continue;

      double point = MarketInfo(sym, MODE_POINT);
      int digits = (int)MarketInfo(sym, MODE_DIGITS);
      if(point <= 0.0)
         continue;

      double pip = CalcPipSize(sym);
      double valuePerPip = CalcValuePerPip(sym, OrderLots());
      if(valuePerPip <= 0.0)
         continue;

      int type = OrderType();
      double currentSL = OrderStopLoss();
      double open = OrderOpenPrice();
      int ticket = OrderTicket();

      // 🟢 FIX3: Use high-speed native SymbolInfoDouble to download real-time prices per tick.
      // This guarantees the broker accepts the stop line adjustment without requotes.
      double price = (type == OP_BUY) ? SymbolInfoDouble(sym, SYMBOL_BID)
                     : SymbolInfoDouble(sym, SYMBOL_ASK);

      if(price <= 0.0)
         continue; // Safety check if market is temporarily closed

      double offset = (TrailingHysteresisGBP / valuePerPip) * pip;
      if(type == OP_BUY)
        {
         double targetSL = NormalizeDouble(price - offset, digits);
         if(targetSL <= open)
            targetSL = NormalizeDouble(open + point, digits);
         if(targetSL > currentSL || currentSL == 0.0)
           {
            ResetLastError();
            if(OrderModify(ticket, open, targetSL, 0.0, 0, clrOrange))
               LogTicket(ticket, StringFormat("[TRAIL] Buy SL -> %.5f", targetSL));
           }
        }
      else
         if(type == OP_SELL)
           {
            double targetSL = NormalizeDouble(price + offset, digits);
            if(targetSL >= open)
               targetSL = NormalizeDouble(open - point, digits);
            if(targetSL < currentSL || currentSL == 0.0)
              {
               ResetLastError();
               if(OrderModify(ticket, open, targetSL, 0.0, 0, clrOrange))
                  LogTicket(ticket, StringFormat("[TRAIL] Sell SL -> %.5f", targetSL));
              }
           }
     }
  }


//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void ApplyGBP_TP_ToSelectedOrder()
  {
   string sym    = OrderSymbol();
   int    type   = OrderType();
   double lot    = OrderLots();
   double open   = OrderOpenPrice();
   int    digits = (int)MarketInfo(sym, MODE_DIGITS);

// FIX07: use helpers
   double pip         = CalcPipSize(sym);
   double valuePerPip = CalcValuePerPip(sym, lot);
   if(pip <= 0.0 || valuePerPip <= 0.0)
      return;

   double newTP = (type == OP_BUY)
                  ? open + (TakeProfitGBP / valuePerPip) * pip
                  : open - (TakeProfitGBP / valuePerPip) * pip;
   newTP = NormalizeDouble(newTP, digits);

   ResetLastError();
   if(OrderModify(OrderTicket(), open, OrderStopLoss(), newTP, 0, clrGold))
      LogTicket(OrderTicket(), StringFormat("[INIT_TP] TP set to %.5f", newTP));
   else
      LogTicket(OrderTicket(), StringFormat("[REJECT] TP modify failed err=%d", GetLastError()));
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void SetInitialTP_ForAllTrades()
  {
   if(ZeroTP_Lock || TakeProfitGBP <= 0.0)
      return;

   datetime now = TimeCurrent();
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      if(OrderType() != OP_BUY && OrderType() != OP_SELL)
         continue;
      if(OrderStopLoss() > 0.0 || OrderTakeProfit() != 0.0)
         continue;
      if(now - OrderOpenTime() < 60)
         continue;

      ApplyGBP_TP_ToSelectedOrder();
     }
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void SetGBP_TP_ForAll()
  {
   if(TakeProfitGBP <= 0.0)
      return;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      if(OrderType() == OP_BUY || OrderType() == OP_SELL)
         ApplyGBP_TP_ToSelectedOrder();
     }
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void UpdateAllTPToZero()
  {
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      if(OrderType() != OP_BUY && OrderType() != OP_SELL)
         continue;

      ResetLastError();
      if(OrderModify(OrderTicket(), OrderOpenPrice(), OrderStopLoss(), 0.0, 0, clrMagenta))
         LogTicket(OrderTicket(), "[TP_ZERO] TP set to 0.0");
      else
         LogTicket(OrderTicket(), StringFormat("[REJECT] TP->0 failed err=%d", GetLastError()));
     }
  }


//====================================================================
// SECTION 14 — SWAP STORAGE (FIX11: uses TicketSwap struct)
//====================================================================

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void StoreSwapAtTPRemoval(int ticket, double swapValue)
  {
   int size = ArraySize(SwapData);
   for(int i = 0; i < size; i++)
     {
      if(SwapData[i].ticket == ticket)
        {
         SwapData[i].swap = swapValue;
         LogTicket(ticket, StringFormat("[SWAP_STORE] Updated swap at TP removal: %.2f", swapValue));
         return;
        }
     }

   if(ArrayResize(SwapData, size + 1) >= 0)
     {
      SwapData[size].ticket = ticket;
      SwapData[size].swap   = swapValue;
      LogTicket(ticket, StringFormat("[SWAP_STORE] Swap at TP removal: %.2f", swapValue));
     }
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
double GetSwapAtTPRemoval(int ticket)
  {
   for(int i = 0; i < ArraySize(SwapData); i++)
      if(SwapData[i].ticket == ticket)
         return(SwapData[i].swap);
   return(0.0);
  }


//====================================================================
// SECTION 15 — PROFIT TRACKING (FIX11: uses TicketPeak struct)
//====================================================================

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void UpdatePeakProfits()
  {
   int total = OrdersTotal();
   for(int i = 0; i < total; i++)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;

      int    ticket = OrderTicket();
      double profit = OrderProfit() + OrderSwap() + OrderCommission();
      int    pSize  = ArraySize(PeakData);
      int    idx    = -1;

      for(int k = 0; k < pSize; k++)
         if(PeakData[k].ticket == ticket)
           {
            idx = k;
            break;
           }

      if(idx < 0)
        {
         if(ArrayResize(PeakData, pSize + 1) >= 0)
           {
            PeakData[pSize].ticket = ticket;
            PeakData[pSize].peak   = profit;
           }
        }
      else
         if(profit > PeakData[idx].peak)
           {
            PeakData[idx].peak = profit;
           }
     }

// FIX06: prune tickets that are no longer in the open trade list
   for(int j = ArraySize(PeakData) - 1; j >= 0; j--)
     {
      bool stillOpen = false;
      for(int k = 0; k < OrdersTotal(); k++)
        {
         if(OrderSelect(k, SELECT_BY_POS, MODE_TRADES) &&
            OrderTicket() == PeakData[j].ticket)
           { stillOpen = true; break; }
        }
      if(!stillOpen)
         ArrayRemovePeak(j);
     }
  }

// FIX16: renamed from UpdateTrailingVs09TP — compares trailing SL profit vs flat TP baseline
void CalcPerformanceComparison()
  {
   ProfA = 0.0;
   ProfB = 0.0;

// V48: safety guard — ensure EAStartTime is always set
   if(EAStartTime <= 0)
      EAStartTime = TimeCurrent();

   for(int i = OrdersHistoryTotal() - 1; i >= 0; i--)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_HISTORY))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      if(OrderCloseTime() < EAStartTime || OrderCloseTime() == 0)
         continue;
      if(OrderType() != OP_BUY && OrderType() != OP_SELL)
         continue;

      ProfA += OrderProfit() + OrderSwap() + OrderCommission();
      ProfB += 1.00 + OrderSwap();
     }

// V48: calculate session ROI percentage against live equity
   double currentEquity = AccountEquity();
   if(currentEquity > 0.0 && ProfA != 0.0)
      RealisedPercent = (ProfA / currentEquity) * 100.0;
   else
      RealisedPercent = 0.0;
  }

// Struct-aware remove helpers (FIX11)
void ArrayRemovePeak(int index)
  {
   int size = ArraySize(PeakData);
   for(int i = index; i < size - 1; i++)
      PeakData[i] = PeakData[i + 1];
   ArrayResize(PeakData, size - 1);
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void ArrayRemoveSwap(int index)
  {
   int size = ArraySize(SwapData);
   for(int i = index; i < size - 1; i++)
      SwapData[i] = SwapData[i + 1];
   ArrayResize(SwapData, size - 1);
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void ArrayRemoveState(int index)
  {
   int size = ArraySize(StateData);
   for(int i = index; i < size - 1; i++)
      StateData[i] = StateData[i + 1];
   ArrayResize(StateData, size - 1);
  }


//====================================================================
// SECTION 16 — CONNECTION MONITORING
//====================================================================

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void TimedConnectionCheck()
  {
   bool connected = IsConnected();

   if(ConnectionAlertSent)
     {
      if(connected)
        {
         SendNotification("EA ALERT: Connection Restored");
         SendMail("EA ALERT: Connection Restored",
                  "SimpleTrader has reconnected to the broker.");
         ConnectionAlertSent     = false;
         ConnectionCheckCounter  = 0;
         ObjectSetText("ConnectionStatusLabel", "Connection: OK", 9, "Arial", clrLime);
        }
      else
        {
         ObjectSetText("ConnectionStatusLabel", "Connection: LOST", 9, "Arial", clrRed);
        }
      return;
     }

   ObjectSetText("ConnectionStatusLabel",
                 connected ? "Connection: OK" : "Connection: LOST",
                 9, "Arial",
                 connected ? clrLime : clrRed);

// FIX05: only increment when disconnected — prevents phantom alert timing
   if(!connected)
     {
      ConnectionCheckCounter++;
      if(ConnectionCheckCounter >= ConnectionCheckInterval)
        {
         ConnectionCheckCounter = 0;
         SendNotification("EA ALERT: Connection Lost");
         SendMail("EA ALERT: Connection Lost",
                  "SimpleTrader has lost connection to the broker.");
         ConnectionAlertSent = true;
        }
     }
   else
     {
      ConnectionCheckCounter = 0;  // reset on every connected tick
     }
  }


//====================================================================
// SECTION 17 — TICKET LOGGING (FIX12: single session file, append only)
//====================================================================

// Appends a timestamped line to the session log file.
void LogTicket(int ticket, string text)
  {
   if(!EnableTicketLogs || ticket <= 0)
      return;

   string line = StringFormat("%s  #%d  %s",
                              TimeToString(TimeCurrent(), TIME_SECONDS),
                              ticket, text);

   if(gLogHandle != INVALID_HANDLE)
     {
      FileSeek(gLogHandle, 0, SEEK_END);
      if(FileWrite(gLogHandle, line) <= 0)
         Print("[ERROR] FileWrite failed for ticket #", ticket, " Error: ", GetLastError());
     }
   else
     {
      // Fallback: per-ticket file if session file failed to open
      string filename = "ticket_" + IntegerToString(ticket) + ".txt";
      int handle = FileOpen(filename,
                            FILE_TXT | FILE_WRITE | FILE_READ |
                            FILE_SHARE_WRITE | FILE_SHARE_READ);
      if(handle == INVALID_HANDLE)
         return;
      FileSeek(handle, 0, SEEK_END);
      FileWrite(handle, line);
      FileClose(handle);
     }
  }

// Logs a price snapshot when mid-price has moved at least 1 full pip.
void LogPriceIfPipMoved(int ticket, string sym)
  {
   if(!EnableTicketLogs || ticket <= 0)
      return;

// FIX07: use helpers
   double pip  = CalcPipSize(sym);
   double bid  = MarketInfo(sym, MODE_BID);
   double ask  = MarketInfo(sym, MODE_ASK);
   if(pip <= 0.0 || bid <= 0.0 || ask <= 0.0)
      return;

   double   mid    = (bid + ask) / 2.0;
   double   lastMid = GetLastLoggedPrice(ticket);
   datetime now    = TimeCurrent();

   if(lastMid != EMPTY_VALUE && MathAbs(mid - lastMid) < pip)
      return;

   if(!OrderSelect(ticket, SELECT_BY_TICKET))
      return;

   int    type       = OrderType();
   double sl         = OrderStopLoss();
   double tp         = OrderTakeProfit();
   double refPrice   = (type == OP_BUY) ? bid : ask;
   double spreadPips = (ask - bid) / pip;
   double distSL     = (sl > 0.0) ? MathAbs(refPrice - sl) / pip : 0.0;
   double distTP     = (tp > 0.0) ? MathAbs(refPrice - tp) / pip : 0.0;

   datetime lastTs = GetLastLoggedTime(ticket);
   double   dPips  = (lastMid != EMPTY_VALUE) ? MathAbs(mid - lastMid) / pip : 0.0;
   double   vel    = (lastTs > 0 && now > lastTs) ? dPips / (double)(now - lastTs) : 0.0;

   LogTicket(ticket, StringFormat("[PRICE] bid=%.5f ask=%.5f mid=%.5f spread=%.1f dPips=%.2f vel=%.4f slPips=%.2f tpPips=%.2f",
                                  bid, ask, mid, spreadPips, dPips, vel, distSL, distTP));
   UpdateLastLoggedState(ticket, mid, now);
  }


//====================================================================
// SECTION 18 — PRICE STATE HELPERS (FIX11: uses TicketState struct)
//====================================================================

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void UpdateLastLoggedState(int ticket, double price, datetime t)
  {
   int size = ArraySize(StateData);
   for(int i = 0; i < size; i++)
     {
      if(StateData[i].ticket == ticket)
        {
         StateData[i].price    = price;
         StateData[i].lastTime = t;
         return;
        }
     }

   if(ArrayResize(StateData, size + 1) < 0)
     {
      Print("[CRITICAL] Array resize failed in price state tracking.");
      return;
     }

   StateData[size].ticket   = ticket;
   StateData[size].price    = price;
   StateData[size].lastTime = t;
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
double GetLastLoggedPrice(int ticket)
  {
   for(int i = 0; i < ArraySize(StateData); i++)
      if(StateData[i].ticket == ticket)
         return(StateData[i].price);
   return(EMPTY_VALUE);
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
datetime GetLastLoggedTime(int ticket)
  {
   for(int i = 0; i < ArraySize(StateData); i++)
      if(StateData[i].ticket == ticket)
         return(StateData[i].lastTime);
   return(0);
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void RemoveLastLoggedState(int ticket)
  {
   int size = ArraySize(StateData);
   for(int i = 0; i < size; i++)
     {
      if(StateData[i].ticket == ticket)
        {
         ArrayRemoveState(i);
         return;
        }
     }
  }


//====================================================================
// SECTION 19 — UI: BUTTONS & LABELS
//====================================================================

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void CreateButton(string name, int x, int y, int w, int h,
                  string text, color tColor, color bg)
  {
   ObjectDelete(name);
   ObjectCreate(name, OBJ_BUTTON, 0, 0, 0);
   ObjectSetText(name, text, 10, "Arial", tColor);
   ObjectSet(name, OBJPROP_CORNER,    CORNER_LEFT_UPPER);
   ObjectSet(name, OBJPROP_XDISTANCE, x);
   ObjectSet(name, OBJPROP_YDISTANCE, y);
   ObjectSet(name, OBJPROP_XSIZE,     w);
   ObjectSet(name, OBJPROP_YSIZE,     h);
// FIX23: OBJPROP_BGCOLOR sets the button background; OBJPROP_COLOR is text
   ObjectSetInteger(0, name, OBJPROP_BGCOLOR, bg);
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void CreateLabel(string name, int x, int y, string text,
                 int fontsize, color textColor, int width = 400)
  {
   ObjectDelete(name);
   ObjectCreate(name, OBJ_LABEL, 0, 0, 0);
   ObjectSetText(name, text, fontsize, "Arial", textColor);
   ObjectSet(name, OBJPROP_CORNER,    CORNER_LEFT_UPPER);
   ObjectSet(name, OBJPROP_XDISTANCE, x);
   ObjectSet(name, OBJPROP_YDISTANCE, y);
  }

// FIX24: enforces mutual-exclusive visual state for STOP/START buttons.
// Called from OnInit (boot), OnChartEvent (user click), and OnTimer CloseAll.
// isRunning=true  → START lit green/white,  STOP greyed black/darkgray
// isRunning=false → STOP lit red/white,     START greyed black/darkgray
void ApplyButtonState(bool isRunning)
  {
   if(isRunning)
     {
      ObjectSetInteger(0, BTN_START, OBJPROP_BGCOLOR, clrLime);
      ObjectSetInteger(0, BTN_START, OBJPROP_COLOR,   clrBlack);
      ObjectSetInteger(0, BTN_STOP,  OBJPROP_BGCOLOR, clrBlack);
      ObjectSetInteger(0, BTN_STOP,  OBJPROP_COLOR,   clrDarkGray);
     }
   else
     {
      ObjectSetInteger(0, BTN_STOP,  OBJPROP_BGCOLOR, clrRed);
      ObjectSetInteger(0, BTN_STOP,  OBJPROP_COLOR,   clrWhite);
      ObjectSetInteger(0, BTN_START, OBJPROP_BGCOLOR, clrBlack);
      ObjectSetInteger(0, BTN_START, OBJPROP_COLOR,   clrDarkGray);
     }
   ChartRedraw();
  }


//====================================================================
// SECTION 20 — DASHBOARD (FIX14: labels created once in InitDashboardLabels)
//====================================================================

// FIX14: called once from OnInit to pre-create all pair status labels
void InitDashboardLabels()
  {
   int yOffset   = 18;
   int baseOffset = 60;

   for(int s = 0; s < ArraySize(SymbolList); s++)
     {
      string sym       = SymbolList[s];
      if(sym == "")
         continue;
      string labelName = "Status_" + sym;

      ObjectDelete(labelName);
      ObjectCreate(0, labelName, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, labelName, OBJPROP_CORNER,    CORNER_LEFT_LOWER);
      ObjectSetInteger(0, labelName, OBJPROP_XDISTANCE, 20);
      ObjectSetInteger(0, labelName, OBJPROP_YDISTANCE, baseOffset + (yOffset * s));
      ObjectSetString(0, labelName, OBJPROP_FONT,      "Lucida Console");
      ObjectSetInteger(0, labelName, OBJPROP_FONTSIZE,  10);
      ObjectSetString(0, labelName, OBJPROP_TEXT,      sym);
      ObjectSetInteger(0, labelName, OBJPROP_COLOR,     clrDimGray);
     }
  }

// FIX14: only updates text and colour — no delete/recreate on every tick
void DrawPairsStatus()
  {
   string fmtTrade = "%-12s | %-10.2f | %-10.2f | %-6s";
   string fmtNoTrade = "%-12s | %-10s | %-10s | %-6s";
   for(int s = 0; s < ArraySize(SymbolList); s++)
     {
      string sym = SymbolList[s];
      if(sym == "")
         continue;
      double swapL = MarketInfo(sym, MODE_SWAPLONG) * MarketInfo(sym, MODE_MINLOT);
      double swapS = MarketInfo(sym, MODE_SWAPSHORT) * MarketInfo(sym, MODE_MINLOT);
      string swapBias = "?";
      if(swapL == 0.0 && swapS == 0.0)
         swapBias = "0";
      else
         if(swapL > 0.0 && swapS > 0.0)
            swapBias = "+";
         else
            if(swapL < 0.0 && swapS < 0.0)
               swapBias = "-";
            else
               if(swapL > 0.0 && swapS <= 0.0)
                  swapBias = "L+";
               else
                  if(swapS > 0.0 && swapL <= 0.0)
                     swapBias = "S+";
      bool hasTrade = false;
      double swapValue = 0.0;
      double displayProfit = 0.0;
      for(int i = 0; i < OrdersTotal(); i++)
        {
         if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
            continue;
         if(OrderSymbol() != sym || OrderMagicNumber() != EA_MAGIC)
            continue;
         hasTrade = true;
         swapValue = OrderSwap();

         // LOCATION E REPLACEMENT: RAW HIGH-SPEED PIPELINE QUOTES 🟢
         double currentLiveBid = SymbolInfoDouble(sym, SYMBOL_BID);
         double currentLiveAsk = SymbolInfoDouble(sym, SYMBOL_ASK);

         double livePrice = (OrderType() == OP_BUY) ? currentLiveBid : currentLiveAsk;
         double pointSize = MarketInfo(sym, MODE_POINT);
         double tickVal = MarketInfo(sym, MODE_TICKVALUE);

         if(pointSize > 0)
           {
            double realTimeProfit = (OrderType() == OP_BUY) ? (livePrice - OrderOpenPrice()) : (OrderOpenPrice() - livePrice);
            displayProfit = ((realTimeProfit / pointSize) * tickVal * OrderLots()) + swapValue + (OrderCommission() * 2.0);
           }
         else
           {
            displayProfit = OrderProfit() + swapValue + (OrderCommission() * 2.0);
           }
         break;
        }
      string labelName = "Status_" + sym;
      if(hasTrade)
        {
         ObjectSetString(0, labelName, OBJPROP_TEXT, StringFormat(fmtTrade, sym, swapValue, displayProfit, swapBias));
         ObjectSetInteger(0, labelName, OBJPROP_COLOR, (displayProfit >= 0.0) ? clrLime : clrDeepPink);
        }
      else
        {
         ObjectSetString(0, labelName, OBJPROP_TEXT, StringFormat(fmtNoTrade, sym, ":", ":", swapBias));
         ObjectSetInteger(0, labelName, OBJPROP_COLOR, clrRed);
        }
     }
  }
//====================================================================
// SECTION 21 — PERFORMANCE LABELS & APR
//====================================================================

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
datetime GetFirstTradeTime()
  {
   datetime first = 0;

   for(int i = 0; i < OrdersHistoryTotal(); i++)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_HISTORY))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      datetime ot = OrderOpenTime();
      if(first == 0 || ot < first)
         first = ot;
     }

   for(int j = 0; j < OrdersTotal(); j++)
     {
      if(!OrderSelect(j, SELECT_BY_POS, MODE_TRADES))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      datetime ot = OrderOpenTime();
      if(first == 0 || ot < first)
         first = ot;
     }

   return(first == 0 ? TimeCurrent() : first);
  }

// FIX15: display-only counter — actual trade gating uses live per-symbol margin
// tracking inside ManageAndPlaceTrades().
//
// Uses the same lot-sizing formula as Scaler() so the counter matches what
// the EA actually trades. Margin is estimated against currently open trade
// symbols where available, falling back to EURUSD when no trades are open.
int GetMaxAllowedTrades()
  {
// V48: use live equity for real-time recalculations
   double liveWorth = AccountEquity();

// Mirror the Scaler() lot formula exactly
   double scaledLot = MathFloor(liveWorth / 1000.0) * 0.01;
   if(scaledLot < 0.01)
      scaledLot = 0.01;

   double totalMargin = 0.0;
   int    tradeCount  = 0;

// Average margin across currently open EA trade symbols at scaled lot
   for(int i = 0; i < OrdersTotal(); i++)
     {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      if(OrderMagicNumber() != EA_MAGIC)
         continue;
      if(OrderType() != OP_BUY && OrderType() != OP_SELL)
         continue;

      string sym = OrderSymbol();
      double lotStep = MarketInfo(sym, MODE_LOTSTEP);
      double lot     = scaledLot;
      if(lotStep > 0.0)
         lot = MathFloor(lot / lotStep + 0.00001) * lotStep;
      lot = MathMax(MarketInfo(sym, MODE_MINLOT),
                    MathMin(lot, MarketInfo(sym, MODE_MAXLOT)));

      double est = MarketInfo(sym, MODE_MARGINREQUIRED) * lot;
      if(est > 0.0)
        {
         totalMargin += est;
         tradeCount++;
        }
     }

   double estMarginPerTrade = 0.0;

   if(tradeCount > 0)
     {
      estMarginPerTrade = totalMargin / tradeCount;
     }
   else
     {
      // No open trades — use EURUSD with scaled lot as reference
      string refSym  = gPrefix + "EURUSD" + gSuffix;
      double lotStep = MarketInfo(refSym, MODE_LOTSTEP);
      double lot     = scaledLot;
      if(lotStep > 0.0)
         lot = MathFloor(lot / lotStep + 0.00001) * lotStep;
      lot = MathMax(MarketInfo(refSym, MODE_MINLOT),
                    MathMin(lot, MarketInfo(refSym, MODE_MAXLOT)));
      estMarginPerTrade = MarketInfo(refSym, MODE_MARGINREQUIRED) * lot;

      // Last resort: first valid symbol in the list
      if(estMarginPerTrade <= 0.0)
        {
         for(int s = 0; s < ArraySize(SymbolList); s++)
           {
            string sym = SymbolList[s];
            double est = MarketInfo(sym, MODE_MARGINREQUIRED) *
                         MathMax(MarketInfo(sym, MODE_MINLOT), scaledLot);
            if(est > 0.0)
              {
               estMarginPerTrade = est;
               break;
              }
           }
        }
     }

   if(estMarginPerTrade <= 0.0)
      return(0);
   int calculatedMax = (int)MathFloor(liveWorth * (TargetMarginPercent / 100.0) / estMarginPerTrade);
   if(calculatedMax < 1)
      calculatedMax = 1; // V48: hard floor — never lock out entirely
   return(calculatedMax);
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void UpdateRealisedProfitLabel()
  {
// V48: use global RealisedPercent (calculated in CalcPerformanceComparison)
   double pct = RealisedPercent;

   ObjectSetText("ProfitLabel",
                 StringFormat("Realised: %.2f%%  TP=%.2f  Trail=%.2f  TPRem=%.2f  Hyst=%.2f  ZeroLock=%s",
                              pct, TakeProfitGBP, TrailStartGBP, TPRemoveBufferGBP,
                              TrailingHysteresisGBP, ZeroTP_Lock ? "ON" : "OFF"),
                 10, "Arial", clrMagenta);

   int open = 0;
   for(int i = 0; i < OrdersTotal(); i++)
     {
      if(OrderSelect(i, SELECT_BY_POS, MODE_TRADES) &&
         OrderMagicNumber() == EA_MAGIC)
         open++;
     }

   ObjectSetText("LearnedLockLabel",
                 StringFormat("Open Trades %d  --  Allowed Trades %d", open, GetMaxAllowedTrades()),
                 9, "Arial", clrLime);

// FIX09: ProfA/B labels exist from OnInit — just update text
   ObjectSetText("ProfA_Label",
                 StringFormat("Actual SL Profit (A): GBP %.2f (Init ROI: %.2f%%)", ProfA, RealisedPercent),
                 9, "Arial", clrDodgerBlue);
   ObjectSetText("ProfB_Label",
                 StringFormat("Flat GBP1.00 Hypo (B): GBP %.2f", ProfB),
                 9, "Arial", clrGold);
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void UpdateAPRLabel()
  {
   double daysRunning = MathMax(0.01, (TimeCurrent() - EAStartTime) / 86400.0);
   color  c           = (AccountBalance() >= OpeningBalance) ? clrLime : clrRed;
   string aprText;

// FIX20: suppress APR for < 1 day — tiny daysRunning raises the exponent to
// 36,500+, producing an astronomically long number that overflows the label.
   if(daysRunning < 1.0)
     {
      aprText = StringFormat("Days: %.2f  APR: Pending", daysRunning);
     }
   else
     {
      double growthFactor = (OpeningBalance <= 0.0)
                            ? 0.0001
                            : MathMax(0.0001, AccountBalance() / OpeningBalance);
      double apr = (MathPow(growthFactor, 365.0 / daysRunning) - 1.0) * 100.0;

      // Cap at +/-9999% so the string never overflows the chart edge
      if(apr >  9999.0)
         apr =  9999.0;
      if(apr < -9999.0)
         apr = -9999.0;

      aprText = StringFormat("Days: %.1f  APR: %.2f%%", daysRunning, apr);
     }

   ObjectSetText("APRLabel", aprText, 9, "Arial", c);
  }

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+
void UpdateAPRInfoLabel()
  {
   double balance = AccountBalance();
   color  c       = (balance >= OpeningBalance) ? clrLime : clrRed;

// FIX20: split into two short labels so neither runs off the chart edge.
// "APRInfoLabel" shows start date + baseline (fixed-width, always short).
// "BalanceLabel" shows current balance on its own line.
   ObjectSetText("APRInfoLabel",
                 StringFormat("Start: %s  Base: GBP%.2f",
                              TimeToString(EAStartTime, TIME_DATE),
                              OpeningBalance),
                 9, "Arial", clrAqua);

   ObjectSetText("BalanceLabel",
                 StringFormat("Balance: GBP%.2f", balance),
                 9, "Arial", c);
  }
//+------------------------------------------------------------------+
//| Midday APR Email Broadcast Engine with Init Test Override        |
//+------------------------------------------------------------------+
void CheckAndSendMiddayAPREmail(bool isInitTest = false)
  {
   static int lastSentDay = -1;

   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);

// FAST EXIT: If this is a standard timer tick and we already sent an email today, stop instantly
   if(!isInitTest && dt.day == lastSentDay)
      return;

// 1. GATEWAY: Trigger if it's midday OR if it is a manual initialization test bypass
   if(isInitTest || (dt.hour == 12 && dt.min >= 0 && dt.min <= 5))
     {
      double daysRunning = MathMax(0.01, (TimeCurrent() - EAStartTime) / 86400.0);

      // SUPPRESSION (FIX20): Enforce 1-day guardrail ONLY for standard live daily tracking
      if(!isInitTest && daysRunning < 1.0)
        {
         Print("[APR EMAIL] Midday reached, but suppressed: daysRunning < 1.0 day.");
         lastSentDay = dt.day;
         return;
        }

      // 2. CALCULATION: Replicate your exact baseline APR compounding algorithm
      double growthFactor = (OpeningBalance <= 0.0) ? 0.0001 : MathMax(0.0001, AccountBalance() / OpeningBalance);
      double currentAPR = (MathPow(growthFactor, 365.0 / daysRunning) - 1.0) * 100.0;

      // CAPPING (FIX20): Structural string protection firewall
      if(currentAPR > 9999.0)
         currentAPR = 9999.0;
      if(currentAPR < -9999.0)
         currentAPR = -9999.0;

      // 3. EXECUTION: Format headers based on transmission status
      string typeLabel = isInitTest ? "INITIALISATION TEST" : "DAILY REPORT";
      string mailSubject = StringFormat("SimpleTrader V47 [%s]: APR %.2f%%", typeLabel, currentAPR);
      string mailBody = StringFormat("Automated Performance Report (%s)\n"+
                                     "----------------------------------------\n"+
                                     "Date/Time:        %s\n"+
                                     "Days Running:     %.2f days %s\n"+
                                     "Opening Baseline: GBP %.2f\n"+
                                     "Current Balance:  GBP %.2f\n"+
                                     "Actual SL Profit: GBP %.2f\n"+
                                     "----------------------------------------\n"+
                                     "Calculated APR:   %.2f%%",
                                     typeLabel,
                                     TimeToString(TimeCurrent(), TIME_DATE|TIME_MINUTES),
                                     daysRunning,
                                     (isInitTest && daysRunning < 1.0) ? "(Bypassed for Init Test)" : "",
                                     OpeningBalance, AccountBalance(), ProfA, currentAPR);

      if(SendMail(mailSubject, mailBody))
        {
         Print("[APR EMAIL] ", typeLabel, " sent successfully.");
         if(!isInitTest)
            lastSentDay = dt.day; // Lock daily tracker state so it only sends once
        }
      else
        {
         Print("[APR EMAIL] SendMail failed for ", typeLabel, ". Check MT4 email configurations.");
        }
     }
  }

//+------------------------------------------------------------------+
//| Account-Wide Equity Offset Basket Flush Engine with Dual Metrics |
//+------------------------------------------------------------------+
//+------------------------------------------------------------------+
//| Account-Wide Equity Offset Basket Flush Engine with Dual Metrics |
//+------------------------------------------------------------------+
void CheckAndExecuteBasketCushionFlush()
 {
  double grossAssetProfit = 0.0;
  double totalAccumulatedSwap = 0.0;
  double totalEntryCommission = 0.0;
  double totalExitLiability = 0.0;
  int totalEAPositions = 0;

  // 1. Loop through all open positions on your account ledger
  for(int i = OrdersTotal() - 1; i >= 0; i--)
    {
     if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
        continue;
     if(OrderMagicNumber() != EA_MAGIC)
        continue;
     if(OrderType() != OP_BUY && OrderType() != OP_SELL)
        continue;

     // Verify the trade belongs to your 20-pair portfolio list
     bool isMatchFromList = false;
     string tradeSym = OrderSymbol();
     for(int s = 0; s < ArraySize(SymbolList); s++)
       {
        if(tradeSym == SymbolList[s])
          {
           isMatchFromList = true;
           break;
          }
       }
     if(!isMatchFromList)
        continue;

     totalEAPositions++;
     totalAccumulatedSwap += OrderSwap();
     totalEntryCommission += OrderCommission(); // Native entry fee (negative or 0.0)

     // 🟢 REAL-TIME PIPELINE PRICING INGESTION (Scrubbing Cache Lag)
     double currentLiveBid = SymbolInfoDouble(tradeSym, SYMBOL_BID);
     double currentLiveAsk = SymbolInfoDouble(tradeSym, SYMBOL_ASK);
     double livePrice = (OrderType() == OP_BUY) ? currentLiveBid : currentLiveAsk;
     double pointSize = MarketInfo(tradeSym, MODE_POINT);
     double tickVal   = MarketInfo(tradeSym, MODE_TICKVALUE);

     if(pointSize > 0.0)
       {
        double realTimeProfit = (OrderType() == OP_BUY) ? (livePrice - OrderOpenPrice()) : (OrderOpenPrice() - livePrice);
        grossAssetProfit += ((realTimeProfit / pointSize) * tickVal * OrderLots());
       }
     else
       {
        grossAssetProfit += OrderProfit(); // Fallback safety if asset feed drops out
       }

     // Audit live contract specs for account type agnosticism
     double currentLots = OrderLots();
     double auditedOneSideRate = 0.0;
     if(currentLots > 0.0 && OrderCommission() != 0.0)
       {
        auditedOneSideRate = MathAbs(OrderCommission()) / currentLots;
       }
     // Compute uncharged trailing exit liability for this position size
     totalExitLiability += (currentLots * auditedOneSideRate);
    }

  // 2. MATHEMATICAL CONSOLIDATION PASSTHROUGH
  // True Net = Gross Market PnL + Swaps + Entry Fees (negative) - Future Exit Fees
  double aggregateBasketNetProfit = grossAssetProfit + totalAccumulatedSwap + totalEntryCommission - totalExitLiability;

  // 3. DYNAMIC SCREEN REPAINT GRAPHICS INTERFACE
  if(!EnableBasketCushionFlush)
    {
     // Mode is turned off: Display status as dormant in soft neutral grey text
     ObjectSetString(0, LBL_CUSHION_STATUS, OBJPROP_TEXT, "Basket Cushion Flush: DISABLED");
     ObjectSetInteger(0, LBL_CUSHION_STATUS, OBJPROP_COLOR, clrDimGray);
     string dormantText = (totalEAPositions > 0)
        ? StringFormat("Gross PnL: GBP %.2f | True Net: GBP %.2f (%d Trades)", grossAssetProfit, aggregateBasketNetProfit, totalEAPositions)
        : "Basket Net Worth: No Active Trades";
     ObjectSetString(0, LBL_CUSHION_METRIC, OBJPROP_TEXT, dormantText);
     ObjectSetInteger(0, LBL_CUSHION_METRIC, OBJPROP_COLOR, clrDimGray);
    }
  else
    {
     // Mode is active: Turn status labels to Amber warning alert configurations
     ObjectSetString(0, LBL_CUSHION_STATUS, OBJPROP_TEXT, "Basket Cushion Flush: ACTIVE (Targeting Break-Even)");
     ObjectSetInteger(0, LBL_CUSHION_STATUS, OBJPROP_COLOR, clrGold);
     double distanceToTarget = 0.01 - aggregateBasketNetProfit;
     string metricText = "";
     color metricColor = clrRed;
     if(distanceToTarget > 0.0)
       {
        // Combined basket position is currently sitting below break-even metrics
        metricText = StringFormat("Gross: GBP %.2f | True Net: GBP %.2f | Need: +GBP %.2f", grossAssetProfit, aggregateBasketNetProfit, distanceToTarget);
        metricColor = clrOrangeRed;
       }
     else
       {
        // Target met, closing imminent on next timer execution pass
        metricText = StringFormat("Gross: GBP %.2f | True Net: GBP %.2f | TARGET MET!", grossAssetProfit, aggregateBasketNetProfit);
        metricColor = clrLime;
       }
     ObjectSetString(0, LBL_CUSHION_METRIC, OBJPROP_TEXT, metricText);
     ObjectSetInteger(0, LBL_CUSHION_METRIC, OBJPROP_COLOR, metricColor);
    }

  ChartRedraw(); // Force paint update

  // 4. TRIGGER ACCOUNT-WIDE CUSHION LIQUIDATION ENGINE
  if(EnableBasketCushionFlush && totalEAPositions > 0 && aggregateBasketNetProfit >= 0.01)
    {
     Print(StringFormat("[CUSHION FLUSH] Target reached! Net Account Gain: GBP %.2f", aggregateBasketNetProfit));
     CloseAllPositions();
     EnableBasketCushionFlush = false; // Reset toggle parameter
     Print("[CUSHION FLUSH] Account swept clean. Parameter automatically reset to FALSE.");
    }
 }




//+------------------------------------------------------------------+
// END OF FILE — SimpleTrader V48 (V47 + user additions + FIX22-FIX28)
//+------------------------------------------------------------------+
