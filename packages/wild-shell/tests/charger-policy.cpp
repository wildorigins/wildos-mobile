// The phone stays awake on a charger only while the charger keeps up: on a
// weak USB port that leaves it discharging it sleeps as on battery.
// Build and run: g++ -std=c++20 -I../src charger-policy.cpp && ./a.out
#include "chargerpolicy.h"

#include <cstdio>

using namespace chargerpolicy;
static int failures = 0;

static void expect(const char *what, bool got, bool want)
{
    std::printf("%s: %s\n", got == want ? "ok" : "not ok", what);
    failures += got == want ? 0 : 1;
}

int main()
{
    expect("on battery sleeps", chargerKeepsUp(true, true, Discharging), false);
    expect("charging stays awake", chargerKeepsUp(false, true, Charging), true);
    expect("full on the charger stays awake", chargerKeepsUp(false, true, FullyCharged), true);
    expect("charge limit holding the level stays awake", chargerKeepsUp(false, true, PendingCharge), true);
    expect("just plugged in, gauge not settled, stays awake", chargerKeepsUp(false, true, Unknown), true);
    expect("plugged into a weak port and discharging sleeps", chargerKeepsUp(false, true, Discharging), false);
    expect("plugged in, pending discharge sleeps", chargerKeepsUp(false, true, PendingDischarge), false);
    expect("plugged in and empty sleeps", chargerKeepsUp(false, true, Empty), false);
    expect("mains with no battery stays awake", chargerKeepsUp(false, false, Unknown), true);
    std::puts(failures ? "FAIL charger policy" : "PASS charger policy");
    return failures ? 1 : 0;
}
