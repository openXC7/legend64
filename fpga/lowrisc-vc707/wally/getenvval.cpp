// the DPI function Wally's memories import under Verilator (sim/verilator/wrapper.c of cvw, for another top)
#include <stdlib.h>
extern "C" const char *getenvval(const char *name) { const char *v = getenv(name); return v ? v : ""; }
