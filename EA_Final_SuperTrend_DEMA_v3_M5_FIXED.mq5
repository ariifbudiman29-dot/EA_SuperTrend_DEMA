//+------------------------------------------------------------------+
//|                    SuperTrend + Double EMA EA  v3.2 (FIXED)       |
//|                  Timeframe: M5 | TP: 15 pips | SL: 45 pips       |
//|        SuperTrend (10,1) + Double EMA (9) - XAUUSD Optimized      |
//|        v3.2: Auto Re-Entry setelah TP/SL sesuai trend aktif       |
//+------------------------------------------------------------------+
#property copyright   "Custom EA - SuperTrend + Double EMA v3.2"
#property version     "3.20"
#property strict

#include <Trade\Trade.mqh>

//--- Input Parameters
input group "=== TRADING SETTINGS ==="
input double   LotSize          = 0.02;    // Lot Size
input int      TakeProfit_Pips  = 15;      // Take Profit (pips) - XAUUSD
input int      StopLoss_Pips    = 45;      // Stop Loss (pips) - XAUUSD
input int      MagicNumber      = 202401;  // Magic Number
input bool     EnableBuy        = true;    // Enable BUY
input bool     EnableSell       = true;    // Enable SELL

input group "=== SUPERTREND SETTINGS ==="
input int      ST_Period        = 10;      // SuperTrend Period
input double   ST_Multiplier    = 1.0;     // SuperTrend Multiplier

input group "=== DOUBLE EMA SETTINGS ==="
input int      EMA_Period       = 9;       // EMA Period (Double EMA)

input group "=== SIGNAL MODE ==="
input bool     StrictMode       = false;   // Strict: butuh crossover bar sebelumnya
input int      MaxSpread        = 30;      // Max Spread (points)
input bool     OnlyNewBar       = true;    // Only trade on new bar
input bool     DebugMode        = true;    // Tampilkan debug di Experts tab

input group "=== RE-ENTRY SETTINGS ==="
input bool     EnableReEntry    = true;    // Auto Re-Entry setelah TP/SL
input int      ReEntryDelaySec  = 5;       // Jeda (detik) sebelum re-entry (0=langsung)
input int      MaxReEntryCount  = 0;       // Max re-entry berturut (0=tidak terbatas)

//--- Global Variables
CTrade         trade;
datetime       last_bar_time    = 0;
double         TP_Points, SL_Points;
double         point_size;

double         st_up[];
double         st_down[];
double         st_direction[];
double         dema_buf[];

//--- Re-Entry tracking
bool           last_had_position   = false;   // posisi ada di tick sebelumnya
datetime       position_closed_at  = 0;       // waktu posisi terdeteksi tutup
int            reentry_count       = 0;       // jumlah re-entry berturut-turut
bool           reentry_pending     = false;   // flag: tunggu re-entry
datetime       last_bar_reentry    = 0;       // bar terakhir saat re-entry dilakukan

//+------------------------------------------------------------------+
int OnInit()
  {
   if(_Period != PERIOD_M5)
      Print("WARNING: Pasang EA di chart M5! Sekarang: ", EnumToString(_Period));

   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(20);
   trade.SetTypeFilling(ORDER_FILLING_IOC);

   point_size = (_Digits == 3 || _Digits == 5) ? _Point * 10 : _Point;
   TP_Points  = TakeProfit_Pips * point_size / _Point;
   SL_Points  = StopLoss_Pips  * point_size / _Point;

   last_had_position  = HasOpenPosition();
   reentry_pending    = false;
   reentry_count      = 0;
   position_closed_at = 0;

   Print("========================================");
   Print("  EA SuperTrend+DEMA v3.2 AKTIF");
   Print("  Symbol: ", _Symbol, " | TF: ", EnumToString(_Period));
   Print("  ST(", ST_Period, ",", ST_Multiplier, ") | DEMA(", EMA_Period, ")");
   Print("  TP:", TakeProfit_Pips, " pips | SL:", StopLoss_Pips, " pips");
   Print("  Re-Entry: ", EnableReEntry ? "AKTIF" : "NONAKTIF",
         " | Delay:", ReEntryDelaySec, "s",
         " | MaxReEntry:", (MaxReEntryCount == 0 ? "Unlimited" : IntegerToString(MaxReEntryCount)));
   Print("========================================");
   return INIT_SUCCEEDED;
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   Comment("");
   Print("EA dihentikan.");
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   //--- Cek spread
   long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(spread > MaxSpread)
     {
      if(DebugMode) Print("SKIP: Spread terlalu besar = ", spread, " (max:", MaxSpread, ")");
      return;
     }

   //--- Deteksi penutupan posisi (TP/SL terpenuhi) — cek di setiap tick
   bool currently_has_position = HasOpenPosition();

   if(last_had_position && !currently_has_position)
     {
      // Posisi baru saja ditutup (TP atau SL)
      position_closed_at = TimeCurrent();
      reentry_pending    = true;
      if(DebugMode)
         Print("*** POSISI DITUTUP (TP/SL) pada ", TimeToString(position_closed_at),
               " | Re-entry pending...");
     }
   last_had_position = currently_has_position;

   //--- Cek bar baru (untuk normal entry)
   datetime cur_bar = iTime(_Symbol, PERIOD_M5, 0);
   bool is_new_bar  = (cur_bar != last_bar_time);
   if(is_new_bar) last_bar_time = cur_bar;

   //--- Jika OnlyNewBar aktif dan bukan bar baru dan tidak ada re-entry pending, skip
   if(OnlyNewBar && !is_new_bar && !reentry_pending) return;

   //--- Hitung indikator
   if(!CalculateSuperTrend(200)) { Print("ERROR: Gagal hitung SuperTrend"); return; }
   if(!CalculateDEMA(60))        { Print("ERROR: Gagal hitung DEMA");       return; }

   //--- Ambil nilai penting
   double close1   = iClose(_Symbol, PERIOD_M5, 1);
   double close2   = iClose(_Symbol, PERIOD_M5, 2);
   double dema1    = dema_buf[1];
   double dema2    = dema_buf[2];
   double st_dir1  = st_direction[1];
   double st_dir2  = st_direction[2];

   string st_str   = (st_dir1 == 1) ? "BULLISH" : "BEARISH";
   string dema_str = (dema1 > dema2) ? "NAIK"    : "TURUN";
   string pos_str  = (close1 > dema1) ? "ATAS DEMA" : "BAWAH DEMA";

   //--- Update comment di chart
   string reentry_status = reentry_pending
                           ? StringFormat("PENDING (delay %ds)", ReEntryDelaySec)
                           : "SIAP";
   string info = StringFormat(
                    "=== SuperTrend + DEMA EA v3.2 ===\n"
                    "Symbol : %s | TF: %s\n"
                    "Bar ke-1 Close : %.5f\n"
                    "SuperTrend     : %s (prev: %s)\n"
                    "DEMA(9)        : %.5f  [%s]\n"
                    "Harga vs DEMA  : %s\n"
                    "Spread         : %d\n"
                    "Open Positions : %d\n"
                    "Re-Entry Count : %d  [%s]\n"
                    "---\n"
                    "BUY  : ST BULLISH + Harga > DEMA + DEMA naik\n"
                    "SELL : ST BEARISH + Harga < DEMA + DEMA turun",
                    _Symbol, EnumToString(_Period),
                    close1,
                    st_str, (st_dir2 == 1 ? "BULLISH" : "BEARISH"),
                    dema1, dema_str,
                    pos_str,
                    (int)spread,
                    PositionsTotal(),
                    reentry_count, reentry_status
                 );
   Comment(info);

   //--- Debug log per bar baru
   if(DebugMode && is_new_bar)
     {
      Print("--- BAR BARU ---");
      Print("Close[1]=", close1, " | ST=", st_str, " (prev=", (st_dir2==1?"BULL":"BEAR"), ")");
      Print("DEMA[1]=", dema1, " DEMA[2]=", dema2, " -> ", dema_str);
      Print("Harga vs DEMA: ", pos_str);
     }

   //--- Sinyal berdasarkan kondisi trend saat ini
   int signal = GetSignal(close1, close2, dema1, dema2, st_dir1, st_dir2);

   //--- ManagePositions (extensible untuk trailing stop dsb)
   ManagePositions();

   //============================================================
   //  LOGIKA ENTRY & RE-ENTRY
   //============================================================
   if(!HasOpenPosition())
     {
      //--- RE-ENTRY: posisi baru saja ditutup
      if(EnableReEntry && reentry_pending)
        {
         //--- Cek apakah jeda waktu sudah terpenuhi
         bool delay_ok = (ReEntryDelaySec == 0) ||
                         (TimeCurrent() >= position_closed_at + ReEntryDelaySec);

         //--- Cek batas maksimum re-entry
         bool count_ok = (MaxReEntryCount == 0) || (reentry_count < MaxReEntryCount);

         if(delay_ok && count_ok && signal != 0)
           {
            if(DebugMode)
               Print("=== RE-ENTRY #", reentry_count+1, " | Signal: ",
                     (signal==1?"BUY":"SELL"), " sesuai trend aktif ===");

            bool executed = false;
            if(signal == 1  && EnableBuy)  { OpenBuy();  executed = true; }
            if(signal == -1 && EnableSell) { OpenSell(); executed = true; }

            if(executed)
              {
               reentry_count++;
               reentry_pending = false;
               last_bar_reentry = cur_bar;
              }
            else
              {
               if(DebugMode)
                  Print("RE-ENTRY: Trend tidak mendukung arah yang diizinkan, menunggu...");
              }
           }
         else if(!delay_ok)
           {
            if(DebugMode)
               Print("RE-ENTRY: Menunggu delay ", ReEntryDelaySec, "s | Sisa: ",
                     (int)((position_closed_at + ReEntryDelaySec) - TimeCurrent()), "s");
           }
         else if(!count_ok)
           {
            if(DebugMode)
               Print("RE-ENTRY: Batas maksimum re-entry (", MaxReEntryCount, ") tercapai, skip.");
            reentry_pending = false;
           }
         else if(signal == 0)
           {
            if(DebugMode)
               Print("RE-ENTRY: Tidak ada sinyal trend yang jelas, menunggu bar berikutnya...");
           }
        }

      //--- ENTRY NORMAL: saat bar baru, tidak sedang re-entry pending
      else if(!reentry_pending)
        {
         if(is_new_bar)
           {
            reentry_count = 0;
            if(signal == 1  && EnableBuy)  OpenBuy();
            if(signal == -1 && EnableSell) OpenSell();
           }
        }
     }
   else
     {
      //--- Ada posisi terbuka: reset pending re-entry jika ada
      if(reentry_pending)
        {
         reentry_pending = false;
         if(DebugMode) Print("RE-ENTRY dibatalkan: posisi sudah terbuka dari sumber lain.");
        }
      if(DebugMode && is_new_bar)
         Print("SKIP ENTRY: Sudah ada posisi terbuka");
     }
  }

//+------------------------------------------------------------------+
int GetSignal(double c1, double c2, double d1, double d2,
              double sd1, double sd2)
  {
   bool st_bullish   = (sd1 == 1);
   bool st_bearish   = (sd1 == -1);
   bool st_just_bull = (sd2 == -1 && sd1 == 1);
   bool st_just_bear = (sd2 == 1  && sd1 == -1);
   bool price_above  = (c1 > d1);
   bool price_below  = (c1 < d1);
   bool dema_up      = (d1 > d2);
   bool dema_down    = (d1 < d2);

   if(DebugMode)
     {
      Print("SIGNAL CHECK BUY  => ST_bullish:", st_bullish,
            " | ST_crossover:", st_just_bull,
            " | price>DEMA:", price_above,
            " | DEMA_naik:", dema_up);
      Print("SIGNAL CHECK SELL => ST_bearish:", st_bearish,
            " | ST_crossover:", st_just_bear,
            " | price<DEMA:", price_below,
            " | DEMA_turun:", dema_down);
     }

   if(StrictMode)
     {
      if(st_just_bull && price_above && dema_up)   return  1;
      if(st_just_bear && price_below && dema_down) return -1;
     }
   else
     {
      if(st_bullish && price_above && dema_up)   return  1;
      if(st_bearish && price_below && dema_down) return -1;
     }

   return 0;
  }

//+------------------------------------------------------------------+
bool CalculateSuperTrend(int bars = 200)
  {
   ArrayResize(st_up,        bars);
   ArrayResize(st_down,      bars);
   ArrayResize(st_direction, bars);

   double high[], low[], close[];
   ArraySetAsSeries(high, true);
   ArraySetAsSeries(low, true);
   ArraySetAsSeries(close, true);

   if(CopyHigh(_Symbol,  PERIOD_M5, 0, bars, high)  < bars) return false;
   if(CopyLow(_Symbol,   PERIOD_M5, 0, bars, low)   < bars) return false;
   if(CopyClose(_Symbol, PERIOD_M5, 0, bars, close) < bars) return false;

   double tr[];
   ArrayResize(tr, bars);
   ArraySetAsSeries(tr, true);
   for(int i = 0; i < bars - 1; i++)
      tr[i] = MathMax(high[i]-low[i], MathMax(MathAbs(high[i]-close[i+1]), MathAbs(low[i]-close[i+1])));
   tr[bars-1] = high[bars-1]-low[bars-1];

   double atr[];
   ArrayResize(atr, bars);
   ArraySetAsSeries(atr, true);
   atr[bars-1] = tr[bars-1];
   for(int i = bars-2; i >= 0; i--)
      atr[i] = (atr[i+1]*(ST_Period-1) + tr[i]) / ST_Period;

   double ub[], lb[];
   ArrayResize(ub, bars);
   ArrayResize(lb, bars);
   ArraySetAsSeries(ub, true);
   ArraySetAsSeries(lb, true);
   for(int i = 0; i < bars; i++)
     {
      double mid = (high[i]+low[i])/2.0;
      ub[i] = mid + ST_Multiplier*atr[i];
      lb[i] = mid - ST_Multiplier*atr[i];
     }

   st_direction[bars-1] = 1;
   st_up[bars-1]        = lb[bars-1];
   st_down[bars-1]      = ub[bars-1];

   for(int i = bars-2; i >= 0; i--)
     {
      st_up[i]   = (lb[i] > st_up[i+1]   || close[i+1] < st_up[i+1])   ? lb[i] : st_up[i+1];
      st_down[i] = (ub[i] < st_down[i+1] || close[i+1] > st_down[i+1]) ? ub[i] : st_down[i+1];

      if(st_direction[i+1] == -1 && close[i] > st_down[i])      st_direction[i] =  1;
      else if(st_direction[i+1] == 1 && close[i] < st_up[i])    st_direction[i] = -1;
      else                                                        st_direction[i] = st_direction[i+1];
     }
   return true;
  }

//+------------------------------------------------------------------+
bool CalculateDEMA(int bars = 60)
  {
   ArrayResize(dema_buf, bars);
   ArraySetAsSeries(dema_buf, true);

   int total = bars + EMA_Period * 3;
   double close[];
   ArraySetAsSeries(close, true);
   if(CopyClose(_Symbol, PERIOD_M5, 0, total, close) < total) return false;

   double k = 2.0 / (EMA_Period + 1);
   double ema1[], ema2[];
   ArrayResize(ema1, total);
   ArrayResize(ema2, total);
   ArraySetAsSeries(ema1, true);
   ArraySetAsSeries(ema2, true);

   double sum = 0;
   for(int i = total-1; i >= total-EMA_Period; i--) sum += close[i];
   ema1[total-1] = sum / EMA_Period;
   for(int i = total-2; i >= 0; i--)
      ema1[i] = close[i]*k + ema1[i+1]*(1-k);

   sum = 0;
   int s2 = total - EMA_Period - 1;
   for(int i = s2; i >= s2-EMA_Period+1; i--) sum += ema1[i];
   ema2[s2] = sum / EMA_Period;
   for(int i = s2-1; i >= 0; i--)
      ema2[i] = ema1[i]*k + ema2[i+1]*(1-k);

   for(int i = 0; i < bars; i++)
      dema_buf[i] = 2.0*ema1[i] - ema2[i];

   return true;
  }

//+------------------------------------------------------------------+
bool HasOpenPosition()
  {
   for(int i = PositionsTotal()-1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
            PositionGetInteger(POSITION_MAGIC) == MagicNumber)
           {
            return true;
           }
        }
     }
   return false;
  }

//+------------------------------------------------------------------+
void OpenBuy()
  {
   if(!EnableBuy) return;
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double sl  = ask - SL_Points * _Point;
   double tp  = ask + TP_Points * _Point;
   trade.Buy(LotSize, _Symbol, ask, sl, tp, "BUY Entry");
  }

//+------------------------------------------------------------------+
void OpenSell()
  {
   if(!EnableSell) return;
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double sl  = bid + SL_Points * _Point;
   double tp  = bid - TP_Points * _Point;
   trade.Sell(LotSize, _Symbol, bid, sl, tp, "SELL Entry");
  }

//+------------------------------------------------------------------+
void ManagePositions()
  {
   //--- Placeholder untuk trailing stop atau modifikasi lainnya
   //--- Bisa dikembangkan lebih lanjut sesuai kebutuhan
  }
//+------------------------------------------------------------------+
