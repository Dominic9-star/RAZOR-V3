0
#property copyright "RAZOR"
#property version   "3.10"
#property strict
#property description "RAZOR Ultra-Fast XAUUSD Momentum Scalper"

#include <Trade/Trade.mqh>

CTrade trade;

//==================================================
// 1. MAIN CONFIGURATION
//==================================================

input bool   EnableTrading          = false;
input double LotSize                = 0.01;
input int    MaxPositions            = 3;
input double MinimumProfitUSD        = 0.20;
input ulong  MagicNumber             = 27112026;

//==================================================
// 2. MOMENTUM CONFIGURATION
//==================================================
input int MaximumHoldingSeconds       = 60;
input int    LookbackTicks            = 20;
input double MomentumMoveUSD          = 0.30;
input double MaxSpreadPoints          = 50;
input int    CooldownMilliseconds     = 5000;
input int    DeviationPoints          = 20;

//==================================================
// 3. RISK PROTECTION
//==================================================

input int    EmergencyStopPoints      = 5000;
input double MaxLossPerPositionUSD    = 5.00;

// No daily loss limit is configured.

//==================================================
// 4. ANALYTICS
//==================================================

int TotalPositionsOpened = 0;
int TotalClosedPositions = 0;
int WinningTrades = 0;
int LosingTrades = 0;
int BreakevenTrades = 0;

double TotalNetProfit = 0.0;
double LargestWin = 0.0;
double LargestLoss = 0.0;

double AverageWin = 0.0;
double AverageLoss = 0.0;

//==================================================
// 5. PRICE DATA
//==================================================

double PriceBuffer[20];
int Samples = 0;
int WriteIndex = 0;

ulong LastEntryTime = 0;

//==================================================
// 6. INITIALIZATION
//==================================================

int OnInit()
{
   if(LookbackTicks < 2 || LookbackTicks > 20 ||
      MaximumHoldingSeconds < 1 ||
      LotSize <= 0 ||
      MaxPositions < 1 ||
      MinimumProfitUSD <= 0 ||
      MomentumMoveUSD <= 0 ||
      EmergencyStopPoints <= 0)
   {
      Print("RAZOR: Invalid configuration.");
      return INIT_PARAMETERS_INCORRECT;
   }

   // Three independent positions require hedging.
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE)
      != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   {
      Print("RAZOR requires an MT5 hedging account.");
      return INIT_FAILED;
   }

   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(DeviationPoints);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetAsyncMode(false);

   if(!EventSetTimer(1))
   {
      Print("RAZOR: Could not start one-second timer.");
      return INIT_FAILED;
   }

   RefreshStatistics();
   DisplayStatistics();

   Print("================================");
   Print("RAZOR V3.10 INITIALIZED");
   Print("Symbol: ", _Symbol);
   Print("Lot: ", LotSize);
   Print("Maximum positions: ", MaxPositions);
   Print("Maximum holding time: ", MaximumHoldingSeconds, " seconds");
   Print("Minimum profit: $", MinimumProfitUSD);
   Print("Momentum movement: $", MomentumMoveUSD);
   Print("Trading enabled: ", EnableTrading);
   Print("================================");

   return INIT_SUCCEEDED;
}

//==================================================
// 7. COUNT OPEN RAZOR POSITIONS
//==================================================

int CountPositions()
{
   int count = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);

      if(ticket == 0)
         continue;

      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;

      if((ulong)PositionGetInteger(POSITION_MAGIC)
         != MagicNumber)
         continue;

      count++;
   }

   return count;
}

//==================================================
// 8. ESTIMATE POSITION NET PROFIT
//==================================================

double GetEstimatedNetProfit(ulong ticket)
{
   if(!PositionSelectByTicket(ticket))
      return 0.0;

   double net =
      PositionGetDouble(POSITION_PROFIT) +
      PositionGetDouble(POSITION_SWAP);

   ulong positionID =
      (ulong)PositionGetInteger(POSITION_IDENTIFIER);

   // Include recorded commissions and fees.
   if(HistorySelectByPosition(positionID))
   {
      int deals = HistoryDealsTotal();

      for(int i = 0; i < deals; i++)
      {
         ulong deal = HistoryDealGetTicket(i);

         if(deal == 0)
            continue;

         net += HistoryDealGetDouble(
            deal, DEAL_COMMISSION);

         net += HistoryDealGetDouble(
            deal, DEAL_FEE);
      }
   }

   return net;
}

//==================================================
// 9. POSITION MANAGEMENT
//==================================================

void MonitorPositions()
{
   datetime now = TimeTradeServer();

   if(now <= 0)
      now = TimeCurrent();

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);

      if(ticket == 0)
         continue;

      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;

      if((ulong)PositionGetInteger(POSITION_MAGIC)
         != MagicNumber)
         continue;

      datetime openedAt =
         (datetime)PositionGetInteger(POSITION_TIME);

      long heldSeconds = (long)(now - openedAt);

      double net = GetEstimatedNetProfit(ticket);

      string exitReason = "";

      // Each position has its own independent 60-second limit.
      if(heldSeconds >= MaximumHoldingSeconds)
         exitReason = "MAXIMUM HOLDING TIME";
      else if(net >= MinimumProfitUSD)
         exitReason = "PROFIT TARGET";
      else if(net <= -MaxLossPerPositionUSD)
         exitReason = "EMERGENCY LOSS LIMIT";

      if(exitReason == "")
         continue;

      Print("RAZOR EXIT SIGNAL: Ticket=", ticket,
            " Reason=", exitReason,
            " Net estimate=$", DoubleToString(net, 2),
            " Holding time=", heldSeconds, " seconds");

      bool result = trade.PositionClose(ticket);

      Print("RAZOR CLOSE REQUEST: Ticket=", ticket,
            " Request result=", result,
            " Retcode=", trade.ResultRetcode(),
            " Description=", trade.ResultRetcodeDescription());
   }
}

//==================================================
// 10. CHECK VOLUME
//==================================================

bool ValidVolume()
{
   double minVolume =
      SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);

   double maxVolume =
      SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);

   double step =
      SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   if(LotSize < minVolume || LotSize > maxVolume ||
      step <= 0)
   {
      Print("RAZOR: Invalid broker volume limits.");
      return false;
   }

   double normalized =
      MathRound(LotSize / step) * step;

   if(MathAbs(normalized - LotSize) > 0.0000001)
   {
      Print("RAZOR: 0.01 lot is not a valid volume step.");
      return false;
   }

   return true;
}

//==================================================
// 11. OPEN BUY
//==================================================

bool OpenBuy()
{
   if(!ValidVolume())
      return false;

   MqlTick tick;

   if(!SymbolInfoTick(_Symbol, tick))
      return false;

   int stopsLevel =
      (int)SymbolInfoInteger(
         _Symbol, SYMBOL_TRADE_STOPS_LEVEL);

   double distance =
      MathMax(EmergencyStopPoints, stopsLevel + 2)
      * _Point;

   double stopLoss =
      NormalizeDouble(tick.ask - distance, _Digits);

   bool result = trade.Buy(
      LotSize,
      _Symbol,
      0.0,
      stopLoss,
      0.0,
      "RAZOR MOMENTUM BUY"
   );

   if(result)
   {
      Print("RAZOR BUY request: ",
            trade.ResultRetcodeDescription());

      return true;
   }

   Print("RAZOR BUY failed: ",
         trade.ResultRetcodeDescription());

   return false;
}

//==================================================
// 12. OPEN SELL
//==================================================

bool OpenSell()
{
   if(!ValidVolume())
      return false;

   MqlTick tick;

   if(!SymbolInfoTick(_Symbol, tick))
      return false;

   int stopsLevel =
      (int)SymbolInfoInteger(
         _Symbol, SYMBOL_TRADE_STOPS_LEVEL);

   double distance =
      MathMax(EmergencyStopPoints, stopsLevel + 2)
      * _Point;

   double stopLoss =
      NormalizeDouble(tick.bid + distance, _Digits);

   bool result = trade.Sell(
      LotSize,
      _Symbol,
      0.0,
      stopLoss,
      0.0,
      "RAZOR MOMENTUM SELL"
   );

   if(result)
   {
      Print("RAZOR SELL request: ",
            trade.ResultRetcodeDescription());

      return true;
   }

   Print("RAZOR SELL failed: ",
         trade.ResultRetcodeDescription());

   return false;
}

//==================================================
// 13. MOMENTUM ENGINE
//==================================================

void MomentumEngine()
{
   if(!EnableTrading)
      return;

   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED))
      return;

   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
      return;

   if(CountPositions() >= MaxPositions)
      return;

   ulong now = GetTickCount64();

   if(now - LastEntryTime <
      (ulong)CooldownMilliseconds)
      return;

   MqlTick tick;

   if(!SymbolInfoTick(_Symbol, tick))
      return;

   if(tick.ask <= 0 || tick.bid <= 0)
      return;

   double spread =
      (tick.ask - tick.bid) / _Point;

   if(spread > MaxSpreadPoints)
      return;

   double midPrice =
      (tick.ask + tick.bid) / 2.0;

   // Collect price history.
   if(Samples < LookbackTicks)
   {
      PriceBuffer[WriteIndex] = midPrice;

      WriteIndex =
         (WriteIndex + 1) % LookbackTicks;

      Samples++;
      return;
   }

   double referencePrice =
      PriceBuffer[WriteIndex];

   PriceBuffer[WriteIndex] = midPrice;

   WriteIndex =
      (WriteIndex + 1) % LookbackTicks;

   // Measure actual gold price movement in USD.
   double movement =
      midPrice - referencePrice;

   // BUY signal.
   if(movement >= MomentumMoveUSD)
   {
      if(OpenBuy())
         LastEntryTime = now;
   }

   // SELL signal.
   else if(movement <= -MomentumMoveUSD)
   {
      if(OpenSell())
         LastEntryTime = now;
   }
}

//==================================================
// 14. CHECK WHETHER POSITION IS STILL OPEN
//==================================================

bool IsPositionOpen(ulong positionID)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);

      if(ticket == 0)
         continue;

      if((ulong)PositionGetInteger(POSITION_IDENTIFIER)
         == positionID)
         return true;
   }

   return false;
}

//==================================================
// 15. ANALYTICS ENGINE
//==================================================

void RefreshStatistics()
{
   TotalPositionsOpened = 0;
   TotalClosedPositions = 0;
   WinningTrades = 0;
   LosingTrades = 0;
   BreakevenTrades = 0;

   TotalNetProfit = 0.0;
   LargestWin = 0.0;
   LargestLoss = 0.0;
   AverageWin = 0.0;
   AverageLoss = 0.0;

   if(!HistorySelect(0, TimeCurrent()))
      return;

   ulong positionIDs[];

   int totalDeals = HistoryDealsTotal();

   // Find unique RAZOR positions.
   for(int i = 0; i < totalDeals; i++)
   {
      ulong deal = HistoryDealGetTicket(i);

      if(deal == 0)
         continue;

      if(HistoryDealGetString(deal, DEAL_SYMBOL)
         != _Symbol)
         continue;

      if((ulong)HistoryDealGetInteger(deal, DEAL_MAGIC)
         != MagicNumber)
         continue;

      ENUM_DEAL_ENTRY entry =
         (ENUM_DEAL_ENTRY)HistoryDealGetInteger(
            deal, DEAL_ENTRY);

      if(entry != DEAL_ENTRY_IN &&
         entry != DEAL_ENTRY_INOUT)
         continue;

      ulong id =
         (ulong)HistoryDealGetInteger(
            deal, DEAL_POSITION_ID);

      bool found = false;

      for(int j = 0; j < ArraySize(positionIDs); j++)
      {
         if(positionIDs[j] == id)
         {
            found = true;
            break;
         }
      }

      if(!found)
      {
         int size = ArraySize(positionIDs);
         ArrayResize(positionIDs, size + 1);
         positionIDs[size] = id;
      }
   }

   TotalPositionsOpened = ArraySize(positionIDs);

   double totalWinningProfit = 0.0;
   double totalLosingProfit = 0.0;

   // Calculate each unique position result.
   for(int p = 0; p < ArraySize(positionIDs); p++)
   {
      ulong id = positionIDs[p];

      double net = 0.0;
      bool hasExit = false;

      for(int d = 0; d < totalDeals; d++)
      {
         ulong deal = HistoryDealGetTicket(d);

         if(deal == 0)
            continue;

         if((ulong)HistoryDealGetInteger(
            deal, DEAL_POSITION_ID) != id)
            continue;

         net += HistoryDealGetDouble(
            deal, DEAL_PROFIT);

         net += HistoryDealGetDouble(
            deal, DEAL_SWAP);

         net += HistoryDealGetDouble(
            deal, DEAL_COMMISSION);

         net += HistoryDealGetDouble(
            deal, DEAL_FEE);

         ENUM_DEAL_ENTRY entry =
            (ENUM_DEAL_ENTRY)HistoryDealGetInteger(
               deal, DEAL_ENTRY);

         if(entry == DEAL_ENTRY_OUT ||
            entry == DEAL_ENTRY_OUT_BY ||
            entry == DEAL_ENTRY_INOUT)
            hasExit = true;
      }

      // Don't count an open or partially closed position.
      if(!hasExit || IsPositionOpen(id))
         continue;

      TotalClosedPositions++;
      TotalNetProfit += net;

      if(net > 0.000001)
      {
         WinningTrades++;
         totalWinningProfit += net;

         if(net > LargestWin)
            LargestWin = net;
      }
      else if(net < -0.000001)
      {
         LosingTrades++;
         totalLosingProfit += net;

         if(LargestLoss == 0.0 || net < LargestLoss)
            LargestLoss = net;
      }
      else
      {
         BreakevenTrades++;
      }
   }

   if(WinningTrades > 0)
      AverageWin =
         totalWinningProfit / WinningTrades;

   if(LosingTrades > 0)
      AverageLoss =
         totalLosingProfit / LosingTrades;
}

//==================================================
// 16. WIN RATE
//==================================================

double CalculateWinRate()
{
   if(TotalClosedPositions == 0)
      return 0.0;

   return
      100.0 * WinningTrades / TotalClosedPositions;
}

//==================================================
// 17. LIVE DASHBOARD
//==================================================

void DisplayStatistics()
{
   string dashboard =
      "\n========== RAZOR V3.10 ==========\n";

   dashboard +=
      "Symbol: " + _Symbol + "\n";

   dashboard +=
      "Trading: " +
      (EnableTrading ? "ENABLED" : "DISABLED") + "\n";

   dashboard +=
      "Open positions: " +
      IntegerToString(CountPositions()) + "\n";

   dashboard +=
      "Total positions opened: " +
      IntegerToString(TotalPositionsOpened) + "\n";

   dashboard +=
      "Closed positions: " +
      IntegerToString(TotalClosedPositions) + "\n";

   dashboard +=
      "Wins: " + IntegerToString(WinningTrades) + "\n";

   dashboard +=
      "Losses: " + IntegerToString(LosingTrades) + "\n";

   dashboard +=
      "Breakeven: " +
      IntegerToString(BreakevenTrades) + "\n";

   dashboard +=
      "Win rate: " +
      DoubleToString(CalculateWinRate(), 2) + "%\n";

   dashboard +=
      "Net closed P/L: $" +
      DoubleToString(TotalNetProfit, 2) + "\n";

   dashboard +=
      "Average win: $" +
      DoubleToString(AverageWin, 2) + "\n";

   dashboard +=
      "Average loss: $" +
      DoubleToString(AverageLoss, 2) + "\n";

   dashboard +=
      "Largest win: $" +
      DoubleToString(LargestWin, 2) + "\n";

   dashboard +=
      "Largest loss: $" +
      DoubleToString(LargestLoss, 2) + "\n";

   dashboard +=
      "================================";

   Comment(dashboard);
}

//==================================================
// 18. MAIN TICK EVENT
//==================================================

void OnTick()
{
   MonitorPositions();

   MomentumEngine();

   DisplayStatistics();
}

//==================================================
// 19. ONE-SECOND POSITION MONITOR
//==================================================

void OnTimer()
{
   MonitorPositions();
   DisplayStatistics();
}

//==================================================
// 20. TRADE TRANSACTION EVENT
//==================================================

void OnTradeTransaction(
   const MqlTradeTransaction &trans,
   const MqlTradeRequest &request,
   const MqlTradeResult &result)
{
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD)
   {
      RefreshStatistics();
      DisplayStatistics();
   }
}

//==================================================
// 20. SHUTDOWN
//==================================================

void OnDeinit(const int reason)
{
   EventKillTimer();
   RefreshStatistics();

   Print("========== RAZOR STOPPED ==========");
   Print("Positions opened: ", TotalPositionsOpened);
   Print("Closed positions: ", TotalClosedPositions);
   Print("Wins: ", WinningTrades);
   Print("Losses: ", LosingTrades);
   Print("Win rate: ", CalculateWinRate(), "%");
   Print("Net P/L: $", TotalNetProfit);
   Print("==================================");

   Comment("");
}

