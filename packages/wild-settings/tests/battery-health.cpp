// Battery health reads the fuel gauge's full charge against its design.
// Build and run: g++ -std=c++20 -I../src battery-health.cpp && ./a.out
#include "batteryhealth.h"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <unistd.h>

namespace fs = std::filesystem;
static int failures = 0;

static void put(const fs::path &dir, const char *name, const char *value)
{
    std::ofstream(dir / name) << value << "\n";
}

static void expect(const char *what, double got, double want)
{
    const bool ok = std::fabs(got - want) < 0.05;
    std::printf("%s: %s (got %.2f, want %.2f)\n", ok ? "ok" : "not ok", what, got, want);
    failures += ok ? 0 : 1;
}

int main()
{
    const fs::path base = fs::temp_directory_path() / ("battery-health-" + std::to_string(::getpid()));

    // What the audited 6T's bq27411 reported: 3144 of 3640 mAh.
    const fs::path bq = base / "bq27411-0";
    fs::create_directories(bq);
    put(bq, "charge_full", "3144000");
    put(bq, "charge_full_design", "3640000");
    expect("6T gauge, charge pair", batteryhealth::percentOfDesign(bq.string()), 86.37);

    const fs::path energy = base / "energy";
    fs::create_directories(energy);
    put(energy, "energy_full", "14000000");
    put(energy, "energy_full_design", "16000000");
    expect("energy pair only", batteryhealth::percentOfDesign(energy.string()), 87.5);

    const fs::path none = base / "none";
    fs::create_directories(none);
    put(none, "charge_full", "3000000");
    expect("no design value", batteryhealth::percentOfDesign(none.string()), 0);

    const fs::path zero = base / "zero";
    fs::create_directories(zero);
    put(zero, "charge_full", "3000000");
    put(zero, "charge_full_design", "0");
    expect("zero design value", batteryhealth::percentOfDesign(zero.string()), 0);

    const bool dirs = batteryhealth::supplyDir("bq27411-0") == "/sys/class/power_supply/bq27411-0"
        && batteryhealth::supplyDir("/sys/devices/x/power_supply/BAT0") == "/sys/devices/x/power_supply/BAT0";
    std::printf("%s: UPower native paths map to sysfs\n", dirs ? "ok" : "not ok");
    failures += dirs ? 0 : 1;

    fs::remove_all(base);
    std::puts(failures ? "FAIL battery health" : "PASS battery health");
    return failures ? 1 : 0;
}
