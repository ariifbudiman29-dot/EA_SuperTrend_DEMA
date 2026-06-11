//+------------------------------------------------------------------+
//|     SuperTrend + Double EMA EA v7.0 - Aggressive Entry v2         |
//|    Works with ALL Forex Pairs & US Stocks (Auto-Detect & Adapt)   |
//|              Timeframe: M5 | Aggressive Entry Mode                |
//|  v7.0: Fix execution + More Aggressive Entry Signal + Better Logic |
//+------------------------------------------------------------------+
#property copyright   "Custom EA - SuperTrend + Double EMA v7.0 Aggressive"
#property version     "7.00"
#property strict

#include <Trade\Trade.mqh>

//--- Input Parameters
input group "=== TRADING SETTINGS ===";
input double   BaseLotSize      = 0.01;    // Base Lot Size
input int      BaseTakeProfit   = 10;      // Base TP untuk forex
input int      BaseStopLoss     = 25;      // Base SL untuk forex
input int      MagicNumber      = 202409;  // Magic Number
input bool     EnableBuy        = true;    // Enable BUY
input bool     EnableSell       = true;    // Enable SELL

input group "=== SUPERTREND SETTINGS ===";
input int      ST_Period        = 10;      // SuperTrend Period
input double   ST_Multiplier    = 1.0;     // SuperTrend Multiplier

input group "=== DOUBLE EMA SETTINGS ===";
input int      EMA_Period       = 9;       // EMA Period
input int      EMA_Fast         = 5;       // Fast EMA
input int      EMA_Slow         = 20;      // Slow EMA untuk confirmation

input group "=== SIGNAL MODE ===";
input bool     StrictMode       = false;   // FALSE = Lebih agresif, TRUE = Hanya crossover
input int      MaxSpreadMultiplier = 10;   // Max Spread multiplier
input bool     OnlyNewBar       = false;   // FALSE = bisa signal di tick yang sama
input bool     DebugMode        = true;    // Debug mode

input group "=== RE-ENTRY SETTINGS ===";
input bool     EnableReEntry    = true;    // Auto Re-Entry
input int      ReEntryDelaySec  = 2;       // Delay before re-entry (lebih cepat)
input int      MaxReEntryCount  = 5;       // Max consecutive re-entries (lebih banyak)
input bool     RequireTrendConfirm = false; // FALSE = lebih agresif, tidak perlu confirm

input group "=== AUTO DETECTION ===";
input bool     AutoDetectMarket = true;    // Auto detect market type
input bool     ShowPairInfo     = true;    // Show pair info
input bool     DynamicSpread    = true;    // Dynamic spread adjustment

//--- Market Type Enum
enum MARKET_TYPE
  {
   FOREX_MAJOR = 0,      // EURUSD, GBPUSD, USDJPY, etc
   FOREX_MINOR = 1,      // EURJPY, GBPJPY, etc
   FOREX_EXOTIC = 2,     // USDMXN, USDZAR, etc
   PRECIOUS_METAL = 3,   // XAUUSD, XAGUSD
   STOCK_US = 4,         // US Stocks
   STOCK_TECH = 5,       // Tech heavy volatility
   CRYPTO = 6             // BTC, ETH
  };

//--- Pair Configuration Structure
struct PairConfig
  {
   string   symbol;
   MARKET_TYPE market_type;
   double   lotMultiplier;
   int      tp_pips;
   int      sl_pips;
   int      base_spread;
   int      st_period;
   double   st_multiplier;
   int      ema_period;
   double   volatility_factor;
  };

//--- Global Variables
CTrade         trade;
datetime       last_bar_time    = 0;
double         TP_Points, SL_Points;
double         point_size;
double         LotSize;
int            TakeProfit_Pips, StopLoss_Pips;
long           SPREAD_MAX;

double         st_up[];
double         st_down[];
double         st_direction[];
double         dema_buf[];
double         ema_fast[];
double         ema_slow[];

//--- Re-Entry tracking
bool           last_had_position   = false;
datetime       position_closed_at  = 0;
int            reentry_count       = 0;
bool           reentry_pending     = false;
int            bars_since_close    = 0;
datetime       last_trade_time     = 0;

//--- Pair Config
PairConfig     current_pair;

//+------------------------------------------------------------------+
int OnInit()
  {
   if(_Period != PERIOD_M5)
      Print("⚠️  WARNING: Pasang EA di chart M5! Sekarang: ", EnumToString(_Period));

   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(20);
   trade.SetTypeFilling(ORDER_FILLING_FOK);  // Changed to FOK untuk eksekusi lebih cepat

   point_size = (_Digits == 3 || _Digits == 5) ? _Point * 10 : _Point;

   //--- Detect pair dan auto-configure
   if(!DetectAndConfigurePair())
     {
      Print("❌ ERROR: Gagal detect pair ", _Symbol);
      return INIT_FAILED;
     }

   TP_Points  = TakeProfit_Pips * point_size / _Point;
   SL_Points  = StopLoss_Pips  * point_size / _Point;

   last_had_position  = HasOpenPosition();
   reentry_pending    = false;
   reentry_count      = 0;

   if(ShowPairInfo)
     {
      Print("════════════════════════════════════════════════");
      Print("🚀 EA SuperTrend+DEMA v7.0 AGGRESSIVE MODE");
      Print("════════════════════════════════════════════════");
      Print("Symbol: ", _Symbol);
      Print("Market Type: ", EnumToString(current_pair.market_type));
      Print("───────────────────────────────────────────────");
      Print("TP: ", TakeProfit_Pips, " pips | SL: ", StopLoss_Pips, " pips");
      Print("Lot Size: ", LotSize);
      Print("Max Spread: ", SPREAD_MAX, " points");
      Print("ST(", current_pair.st_period, ",", current_pair.st_multiplier, 
            ") | DEMA(", current_pair.ema_period, ") | FastEMA(", EMA_Fast, ") | SlowEMA(", EMA_Slow, ")");
      Print("───────────────────────────────────────────────");
      Print("Strict Mode: ", StrictMode ? "ON" : "OFF (AGRESIF)");
      Print("Re-Entry: ", EnableReEntry ? "✓ (delay:", ReEntryDelaySec, "s)" : "✗");
      Print("Trend Confirm: ", RequireTrendConfirm ? "ON" : "OFF (AGRESIF)");
      Print("════════════════════════════════════════════════");
     }
   return INIT_SUCCEEDED;
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   Comment("");
   Print("❌ EA dihentikan.");
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   //--- Cek spread
   long current_spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   
   long spread_limit = SPREAD_MAX;
   if(DynamicSpread)
     {
      double atr = CalculateATR(14);
      if(atr > 0)
        {
         spread_limit = (long)(current_pair.base_spread * (1 + current_pair.volatility_factor * 0.5));
        }
     }

   if(current_spread > spread_limit)
     {
      if(DebugMode && (TimeCurrent() % 120 == 0))
         Print("⏸️  SKIP: Spread ", current_spread, " > limit ", spread_limit);
      return;
     }

   //--- Detect position closure
   bool currently_has_position = HasOpenPosition();

   if(last_had_position && !currently_has_position)
     {
      position_closed_at = TimeCurrent();
      reentry_pending    = true;
      bars_since_close   = 0;
      if(DebugMode)
         Print("📍 POSISI DITUTUP pada ", TimeToString(position_closed_at));
     }
   last_had_position = currently_has_position;

   //--- Check new bar
   datetime cur_bar = iTime(_Symbol, PERIOD_M5, 0);
   bool is_new_bar  = (cur_bar != last_bar_time);
   if(is_new_bar)
     {
      last_bar_time = cur_bar;
      if(reentry_pending) bars_since_close++;
     }

   //--- Calculate indicators
   if(!CalculateSuperTrend(200)) return;
   if(!CalculateDEMA(60)) return;
   if(!CalculateFastEMA(60)) return;
   if(!CalculateSlowEMA(60)) return;

   //--- Get price data
   double close0   = iClose(_Symbol, PERIOD_M5, 0);  // Current bar
   double close1   = iClose(_Symbol, PERIOD_M5, 1);  // Previous bar
   double close2   = iClose(_Symbol, PERIOD_M5, 2);
   double close3   = iClose(_Symbol, PERIOD_M5, 3);
   double high1    = iHigh(_Symbol, PERIOD_M5, 1);
   double low1     = iLow(_Symbol, PERIOD_M5, 1);
   
   double dema0    = dema_buf[0];
   double dema1    = dema_buf[1];
   double dema2    = dema_buf[2];
   double dema3    = dema_buf[3];
   
   double ema_f0   = ema_fast[0];
   double ema_f1   = ema_fast[1];
   double ema_f2   = ema_fast[2];
   
   double ema_s0   = ema_slow[0];
   double ema_s1   = ema_slow[1];
   
   double st_dir0  = st_direction[0];
   double st_dir1  = st_direction[1];
   double st_dir2  = st_direction[2];

   //--- Format display strings
   string st_str   = (st_dir0 == 1) ? "📈 BULL" : "📉 BEAR";
   string dema_str = (dema0 > dema1) ? "↗️  UP" : "↘️  DN";
   string pos_str  = (close1 > dema1) ? "🔺 ABOVE" : "🔻 BELOW";

   //--- Update chart comment
   string reentry_status = reentry_pending
                           ? StringFormat("⏳ PENDING (%d bar)", bars_since_close)
                           : "🟢 READY";
   
   string info = StringFormat(
                    "╔════════════════════════════════════════╗\n"
                    "║  %s [%s] v7.0 AGGRESSIVE\n"
                    "║  C0: %.5f | C1: %.5f | Spread: %d/%d\n"
                    "╠════════════════════════════════════════╣\n"
                    "║ ST: %s (dir0:%d) | DEMA: %.5f [%s]\n"
                    "║ FastEMA: %.5f | SlowEMA: %.5f\n"
                    "║ Price %s DEMA | Status: %s\n"
                    "║ Positions: %d | Re-Entry: %d [%s]\n"
                    "╚════════════════════════════════════════╝",
                    _Symbol, EnumToString(current_pair.market_type),
                    close0, close1, (int)current_spread, (int)spread_limit,
                    st_str, (int)st_dir0, dema0, dema_str,
                    ema_f0, ema_s0,
                    pos_str,
                    OnlyNewBar && !is_new_bar ? "WAIT_BAR" : "READY",
                    PositionsTotal(), reentry_count, reentry_status
                 );
   Comment(info);

   //--- Get signal (AGGRESSIVE MODE)
   int signal = GetSignalAggressive(close0, close1, close2, close3,
                                     dema0, dema1, dema2, dema3,
                                     ema_f0, ema_f1, ema_f2,
                                     ema_s0, ema_s1,
                                     st_dir0, st_dir1, st_dir2);

   //--- Manage positions
   ManagePositions();

   //============================================================
   //  ENTRY & RE-ENTRY LOGIC (FIXED & AGGRESSIVE)
   //============================================================
   if(!HasOpenPosition())
     {
      //--- RE-ENTRY (setelah TP/SL)
      if(EnableReEntry && reentry_pending)
        {
         int bars_delay = (ReEntryDelaySec == 0) ? 0 : (ReEntryDelaySec / 5);
         bool delay_ok = (bars_since_close >= bars_delay);
         bool count_ok = (MaxReEntryCount == 0) || (reentry_count < MaxReEntryCount);
         bool trend_ok = (!RequireTrendConfirm) || (signal != 0);  // AGRESIF

         if(delay_ok && count_ok && trend_ok && signal != 0)
           {
            bool executed = false;
            if(signal == 1  && EnableBuy)  { OpenBuy();  executed = true; }
            if(signal == -1 && EnableSell) { OpenSell(); executed = true; }

            if(executed)
              {
               reentry_count++;
               reentry_pending = false;
               bars_since_close = 0;
               last_trade_time = TimeCurrent();
              }
           }
        }
      //--- NORMAL ENTRY (bar baru atau anytime jika OnlyNewBar=false)
      else if(!reentry_pending)
        {
         bool can_trade = OnlyNewBar ? is_new_bar : true;
         
         if(can_trade && signal != 0)
           {
            // Cek cooldown (minimal 1 tick antara trades)
            if((TimeCurrent() - last_trade_time) >= 1)
              {
               reentry_count = 0;
               
               bool executed = false;
               if(signal == 1  && EnableBuy)  { OpenBuy();  executed = true; }
               if(signal == -1 && EnableSell) { OpenSell(); executed = true; }
               
               if(executed)
                 {
                  last_trade_time = TimeCurrent();
                 }
              }
           }
        }
     }
   else
     {
      if(reentry_pending)
        {
         reentry_pending = false;
        }
     }
  }

//+------------------------------------------------------------------+
int GetSignalAggressive(double c0, double c1, double c2, double c3,
                         double d0, double d1, double d2, double d3,
                         double ef0, double ef1, double ef2,
                         double es0, double es1,
                         double sd0, double sd1, double sd2)
  {
   // AGGRESSIVE ENTRY CONDITIONS
   // BUY Conditions (lebih agresif):
   // 1. SuperTrend bullish ATAU baru crossover ke bullish
   // 2. Harga di atas FastEMA
   // 3. FastEMA di atas SlowEMA
   // 4. DEMA naik OR harga di atas DEMA

   bool st_bullish = (sd0 == 1);
   bool st_crossover_bull = (sd1 < 0 && sd0 == 1);  // Recent crossover
   bool price_above_fast_ema = (c1 > ef1);
   bool fast_above_slow_ema = (ef0 > es0);
   bool dema_up = (d0 > d1);
   bool price_above_dema = (c1 > d1);

   // BUY Signal: ST bullish + price above FastEMA + FastEMA > SlowEMA
   bool buy_signal = (st_bullish || st_crossover_bull) && 
                     price_above_fast_ema && 
                     fast_above_slow_ema &&
                     (dema_up || price_above_dema);

   // SELL Conditions (mirror dari BUY)
   bool st_bearish = (sd0 == -1);
   bool st_crossover_bear = (sd1 > 0 && sd0 == -1);
   bool price_below_fast_ema = (c1 < ef1);
   bool fast_below_slow_ema = (ef0 < es0);
   bool dema_down = (d0 < d1);
   bool price_below_dema = (c1 < d1);

   // SELL Signal
   bool sell_signal = (st_bearish || st_crossover_bear) && 
                      price_below_fast_ema && 
                      fast_below_slow_ema &&
                      (dema_down || price_below_dema);

   if(DebugMode && (TimeCurrent() % 60 == 0))  // Log setiap menit
     {
      Print("=== SIGNAL CHECK ===");
      Print("BUY Factors: ST_bull=", st_bullish, " OR ST_cross=", st_crossover_bull,
            " | Price>FastEMA=", price_above_fast_ema,
            " | FastEMA>SlowEMA=", fast_above_slow_ema,
            " | DEMA_up=", dema_up, " | Result=", buy_signal);
      Print("SELL Factors: ST_bear=", st_bearish, " OR ST_cross=", st_crossover_bear,
            " | Price<FastEMA=", price_below_fast_ema,
            " | FastEMA<SlowEMA=", fast_below_slow_ema,
            " | DEMA_down=", dema_down, " | Result=", sell_signal);
     }

   if(buy_signal) return 1;
   if(sell_signal) return -1;
   return 0;
  }

//+------------------------------------------------------------------+
bool DetectAndConfigurePair()
  {
   string symbol = _Symbol;
   current_pair.symbol = symbol;
   current_pair.volatility_factor = 1.0;

   //============================================================
   // FOREX MAJOR PAIRS
   //============================================================
   if(symbol == "EURUSD" || symbol == "GBPUSD" || symbol == "USDJPY" || 
      symbol == "AUDUSD" || symbol == "NZDUSD" || symbol == "USDCAD")
     {
      current_pair.market_type = FOREX_MAJOR;
      current_pair.lotMultiplier = 1.0;
      current_pair.tp_pips = 12;
      current_pair.sl_pips = 30;
      current_pair.base_spread = 15;
      current_pair.st_period = 10;
      current_pair.st_multiplier = 1.0;
      current_pair.ema_period = 9;
      current_pair.volatility_factor = 0.8;
     }
   //============================================================
   // FOREX MINOR PAIRS
   //============================================================
   else if(symbol == "EURJPY" || symbol == "GBPJPY" || symbol == "AUDJPY" ||
           symbol == "EURGBP" || symbol == "EURCHF" || symbol == "EURAUD" ||
           symbol == "GBPCHF" || symbol == "GBPAUD" || symbol == "AUDNZD" ||
           symbol == "CADCHF" || symbol == "AUDCAD" || symbol == "EURCAD")
     {
      current_pair.market_type = FOREX_MINOR;
      current_pair.lotMultiplier = 1.0;
      current_pair.tp_pips = 15;
      current_pair.sl_pips = 35;
      current_pair.base_spread = 20;
      current_pair.st_period = 10;
      current_pair.st_multiplier = 1.0;
      current_pair.ema_period = 9;
      current_pair.volatility_factor = 1.0;
     }
   //============================================================
   // PRECIOUS METALS
   //============================================================
   else if(symbol == "XAUUSD" || symbol == "XAGUSD" || symbol == "XPTUSD" || symbol == "XPDUSD")
     {
      current_pair.market_type = PRECIOUS_METAL;
      current_pair.lotMultiplier = 0.8;
      current_pair.tp_pips = (symbol == "XAGUSD") ? 20 : 15;
      current_pair.sl_pips = (symbol == "XAGUSD") ? 50 : 45;
      current_pair.base_spread = (symbol == "XAGUSD") ? 60 : 50;
      current_pair.st_period = 10;
      current_pair.st_multiplier = 1.0;
      current_pair.ema_period = 9;
      current_pair.volatility_factor = 1.3;
     }
   //============================================================
   // US STOCKS - TECH
   //============================================================
   else if(symbol == "NVDA" || symbol == "NVDAUSD" || symbol == "TSLA" || symbol == "TSLAUSD" ||
           symbol == "AMZN" || symbol == "AMZNUSD" || symbol == "NFLX" || symbol == "NFLXUSD" ||
           symbol == "META" || symbol == "METAUSD" || symbol == "GOOGL" || symbol == "GOOGLDU")
     {
      current_pair.market_type = STOCK_TECH;
      current_pair.lotMultiplier = 1.0;
      current_pair.tp_pips = 30;
      current_pair.sl_pips = 70;
      current_pair.base_spread = 150;
      current_pair.st_period = 12;
      current_pair.st_multiplier = 1.3;
      current_pair.ema_period = 10;
      current_pair.volatility_factor = 1.8;
     }
   //============================================================
   // US STOCKS - BLUE CHIP
   //============================================================
   else if(symbol == "AAPL" || symbol == "AAPLUSD" || symbol == "MSFT" || symbol == "MSFTUSD" ||
           symbol == "JPM" || symbol == "JPMUSD" || symbol == "GS" || symbol == "GSUSD" ||
           symbol == "IBM" || symbol == "IBMUSD" || symbol == "INTC" || symbol == "INTCUSD" ||
           symbol == "AMD" || symbol == "AMDUSD" || symbol == "CRM" || symbol == "CRMUSD" ||
           symbol == "XOM" || symbol == "XOMUSD" || symbol == "BA" || symbol == "BAUSD" ||
           symbol == "JNJ" || symbol == "JNJUSD" || symbol == "V" || symbol == "VUSD" ||
           symbol == "PG" || symbol == "PGUSD" || symbol == "KO" || symbol == "KOUSD")
     {
      current_pair.market_type = STOCK_US;
      current_pair.lotMultiplier = 1.0;
      current_pair.tp_pips = 20;
      current_pair.sl_pips = 50;
      current_pair.base_spread = 100;
      current_pair.st_period = 11;
      current_pair.st_multiplier = 1.1;
      current_pair.ema_period = 9;
      current_pair.volatility_factor = 1.4;
     }
   //============================================================
   // CRYPTOCURRENCY
   //============================================================
   else if(symbol == "BTCUSD" || symbol == "BTCUSDT" || symbol == "ETHUSD" || symbol == "ETHUSDT" ||
           symbol == "LTCUSD" || symbol == "XRPUSD" || symbol == "DOGEUSD")
     {
      current_pair.market_type = CRYPTO;
      current_pair.lotMultiplier = 1.0;
      current_pair.tp_pips = (symbol == "BTCUSD" || symbol == "BTCUSDT") ? 40 : 30;
      current_pair.sl_pips = (symbol == "BTCUSD" || symbol == "BTCUSDT") ? 100 : 80;
      current_pair.base_spread = (symbol == "BTCUSD" || symbol == "BTCUSDT") ? 200 : 150;
      current_pair.st_period = 14;
      current_pair.st_multiplier = 1.5;
      current_pair.ema_period = 12;
      current_pair.volatility_factor = 2.0;
     }
   //============================================================
   // INTELLIGENT FALLBACK
   //============================================================
   else
     {
      if(DebugMode)
         Print("⚠️  Pair ", symbol, " auto-detect...");

      if(StringFind(symbol, "XAU") >= 0 || StringFind(symbol, "XAG") >= 0)
        {
         current_pair.market_type = PRECIOUS_METAL;
         current_pair.tp_pips = 15;
         current_pair.sl_pips = 45;
         current_pair.base_spread = 50;
         current_pair.volatility_factor = 1.3;
        }
      else if(StringFind(symbol, "BTC") >= 0 || StringFind(symbol, "ETH") >= 0)
        {
         current_pair.market_type = CRYPTO;
         current_pair.tp_pips = 40;
         current_pair.sl_pips = 100;
         current_pair.base_spread = 200;
         current_pair.volatility_factor = 2.0;
        }
      else if(StringFind(symbol, "USD") > 0 && StringLen(symbol) <= 6)
        {
         current_pair.market_type = STOCK_US;
         current_pair.tp_pips = 18;
         current_pair.sl_pips = 45;
         current_pair.base_spread = 80;
         current_pair.volatility_factor = 1.3;
        }
      else
        {
         current_pair.market_type = FOREX_MAJOR;
         current_pair.tp_pips = 12;
         current_pair.sl_pips = 30;
         current_pair.base_spread = 15;
         current_pair.volatility_factor = 0.8;
        }

      current_pair.lotMultiplier = 1.0;
      current_pair.st_period = 10;
      current_pair.st_multiplier = 1.0;
      current_pair.ema_period = 9;
     }

   TakeProfit_Pips = current_pair.tp_pips;
   StopLoss_Pips = current_pair.sl_pips;
   LotSize = BaseLotSize * current_pair.lotMultiplier;
   SPREAD_MAX = (long)(current_pair.base_spread * MaxSpreadMultiplier);

   return true;
  }

//+------------------------------------------------------------------+
double CalculateATR(int period, int shift = 0)
  {
   double high[], low[], close[];
   ArraySetAsSeries(high, true);
   ArraySetAsSeries(low, true);
   ArraySetAsSeries(close, true);

   if(CopyHigh(_Symbol, PERIOD_M5, shift, period + 1, high) <= 0) return 0;
   if(CopyLow(_Symbol, PERIOD_M5, shift, period + 1, low) <= 0) return 0;
   if(CopyClose(_Symbol, PERIOD_M5, shift, period + 1, close) <= 0) return 0;

   double tr_sum = 0;
   for(int i = 1; i < period; i++)
     {
      double tr = MathMax(high[i-1] - low[i-1],
               MathMax(MathAbs(high[i-1] - close[i]),
               MathAbs(low[i-1] - close[i])));
      tr_sum += tr;
     }

   return tr_sum / period;
  }

//+------------------------------------------------------------------+
bool CalculateSuperTrend(int bars = 200)
  {
   ArrayResize(st_up, bars);
   ArrayResize(st_down, bars);
   ArrayResize(st_direction, bars);

   double high[], low[], close[];
   ArraySetAsSeries(high, true);
   ArraySetAsSeries(low, true);
   ArraySetAsSeries(close, true);

   if(CopyHigh(_Symbol, PERIOD_M5, 0, bars, high) < bars) return false;
   if(CopyLow(_Symbol, PERIOD_M5, 0, bars, low) < bars) return false;
   if(CopyClose(_Symbol, PERIOD_M5, 0, bars, close) < bars) return false;

   double tr[];
   ArrayResize(tr, bars);
   ArraySetAsSeries(tr, true);
   for(int i = 0; i < bars - 1; i++)
      tr[i] = MathMax(high[i]-low[i],
              MathMax(MathAbs(high[i]-close[i+1]),
              MathAbs(low[i]-close[i+1])));
   tr[bars-1] = high[bars-1]-low[bars-1];

   double atr[];
   ArrayResize(atr, bars);
   ArraySetAsSeries(atr, true);
   atr[bars-1] = tr[bars-1];
   for(int i = bars-2; i >= 0; i--)
      atr[i] = (atr[i+1]*(current_pair.st_period-1) + tr[i]) / current_pair.st_period;

   double ub[], lb[];
   ArrayResize(ub, bars);
   ArrayResize(lb, bars);
   ArraySetAsSeries(ub, true);
   ArraySetAsSeries(lb, true);
   for(int i = 0; i < bars; i++)
     {
      double mid = (high[i]+low[i])/2.0;
      ub[i] = mid + current_pair.st_multiplier*atr[i];
      lb[i] = mid - current_pair.st_multiplier*atr[i];
     }

   st_direction[bars-1] = 1;
   st_up[bars-1] = lb[bars-1];
   st_down[bars-1] = ub[bars-1];

   for(int i = bars-2; i >= 0; i--)
     {
      st_up[i] = (lb[i] > st_up[i+1] || close[i+1] < st_up[i+1]) ? lb[i] : st_up[i+1];
      st_down[i] = (ub[i] < st_down[i+1] || close[i+1] > st_down[i+1]) ? ub[i] : st_down[i+1];

      if(st_direction[i+1] == -1 && close[i] > st_down[i]) st_direction[i] = 1;
      else if(st_direction[i+1] == 1 && close[i] < st_up[i]) st_direction[i] = -1;
      else st_direction[i] = st_direction[i+1];
     }
   return true;
  }

//+------------------------------------------------------------------+
bool CalculateDEMA(int bars = 60)
  {
   ArrayResize(dema_buf, bars);
   ArraySetAsSeries(dema_buf, true);

   int total = bars + current_pair.ema_period * 3;
   double close[];
   ArraySetAsSeries(close, true);
   if(CopyClose(_Symbol, PERIOD_M5, 0, total, close) < total) return false;

   double k = 2.0 / (current_pair.ema_period + 1);
   double ema1[], ema2[];
   ArrayResize(ema1, total);
   ArrayResize(ema2, total);
   ArraySetAsSeries(ema1, true);
   ArraySetAsSeries(ema2, true);

   double sum = 0;
   for(int i = total-1; i >= total-current_pair.ema_period; i--) sum += close[i];
   ema1[total-1] = sum / current_pair.ema_period;
   for(int i = total-2; i >= 0; i--)
      ema1[i] = close[i]*k + ema1[i+1]*(1-k);

   sum = 0;
   int s2 = total - current_pair.ema_period - 1;
   for(int i = s2; i >= s2-current_pair.ema_period+1; i--) sum += ema1[i];
   ema2[s2] = sum / current_pair.ema_period;
   for(int i = s2-1; i >= 0; i--)
      ema2[i] = ema1[i]*k + ema2[i+1]*(1-k);

   for(int i = 0; i < bars; i++)
      dema_buf[i] = 2.0*ema1[i] - ema2[i];

   return true;
  }

//+------------------------------------------------------------------+
bool CalculateFastEMA(int bars = 60)
  {
   ArrayResize(ema_fast, bars);
   ArraySetAsSeries(ema_fast, true);

   int total = bars + EMA_Fast * 3;
   double close[];
   ArraySetAsSeries(close, true);
   if(CopyClose(_Symbol, PERIOD_M5, 0, total, close) < total) return false;

   double k = 2.0 / (EMA_Fast + 1);
   double ema[];
   ArrayResize(ema, total);
   ArraySetAsSeries(ema, true);

   double sum = 0;
   for(int i = total-1; i >= total-EMA_Fast; i--) sum += close[i];
   ema[total-1] = sum / EMA_Fast;
   for(int i = total-2; i >= 0; i--)
      ema[i] = close[i]*k + ema[i+1]*(1-k);

   for(int i = 0; i < bars; i++)
      ema_fast[i] = ema[i];

   return true;
  }

//+------------------------------------------------------------------+
bool CalculateSlowEMA(int bars = 60)
  {
   ArrayResize(ema_slow, bars);
   ArraySetAsSeries(ema_slow, true);

   int total = bars + EMA_Slow * 3;
   double close[];
   ArraySetAsSeries(close, true);
   if(CopyClose(_Symbol, PERIOD_M5, 0, total, close) < total) return false;

   double k = 2.0 / (EMA_Slow + 1);
   double ema[];
   ArrayResize(ema, total);
   ArraySetAsSeries(ema, true);

   double sum = 0;
   for(int i = total-1; i >= total-EMA_Slow; i--) sum += close[i];
   ema[total-1] = sum / EMA_Slow;
   for(int i = total-2; i >= 0; i--)
      ema[i] = close[i]*k + ema[i+1]*(1-k);

   for(int i = 0; i < bars; i++)
      ema_slow[i] = ema[i];

   return true;
  }

//+------------------------------------------------------------------+
void OpenBuy()
  {
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double sl = NormalizeDouble(ask - SL_Points*_Point, _Digits);
   double tp = NormalizeDouble(ask + TP_Points*_Point, _Digits);

   if(DebugMode)
      Print("✅ OPEN BUY | Ask: ", ask, " | SL: ", sl, " | TP: ", tp, " | Lot: ", LotSize);

   if(trade.Buy(LotSize, _Symbol, ask, sl, tp, "ST+DEMA BUY"))
      Print("   ✓✓✓ BUY EXECUTED! Order: ", trade.ResultOrder());
   else
      Print("   ✗✗✗ BUY FAILED! Error: ", trade.ResultRetcode(), " - ", trade.ResultRetcodeDescription());
  }

//+------------------------------------------------------------------+
void OpenSell()
  {
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double sl = NormalizeDouble(bid + SL_Points*_Point, _Digits);
   double tp = NormalizeDouble(bid - TP_Points*_Point, _Digits);

   if(DebugMode)
      Print("✅ OPEN SELL | Bid: ", bid, " | SL: ", sl, " | TP: ", tp, " | Lot: ", LotSize);

   if(trade.Sell(LotSize, _Symbol, bid, sl, tp, "ST+DEMA SELL"))
      Print("   ✓✓✓ SELL EXECUTED! Order: ", trade.ResultOrder());
   else
      Print("   ✗✗✗ SELL FAILED! Error: ", trade.ResultRetcode(), " - ", trade.ResultRetcodeDescription());
  }

//+------------------------------------------------------------------+
bool HasOpenPosition()
  {
   for(int i = PositionsTotal()-1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
         if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
            PositionGetInteger(POSITION_MAGIC) == MagicNumber)
            return true;
     }
   return false;
  }

//+------------------------------------------------------------------+
void ManagePositions()
  {
   // Future: Trailing stop, breakeven
  }
//+------------------------------------------------------------------+
