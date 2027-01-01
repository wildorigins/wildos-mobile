#pragma once

// Battery wear straight from the fuel gauge. UPower's Capacity is not it on
// gauges that report charge rather than energy (the 6T's bq27411): UPower
// makes up the energy from the percentage times the design energy, so a
// battery holding 3144 of 3640 mAh read as 100% of new.

#include <fstream>
#include <string>
#include <utility>

namespace batteryhealth {

inline double readNumber(const std::string &path)
{
    std::ifstream f(path);
    double v = 0;
    if (!(f >> v)) {
        return 0;
    }
    return v;
}

// Full charge against design for a power_supply directory, in percent;
// 0 when the gauge reports neither pair.
inline double percentOfDesign(const std::string &dir)
{
    const std::pair<const char *, const char *> pairs[] = {
        {"charge_full", "charge_full_design"},
        {"energy_full", "energy_full_design"},
    };
    for (const auto &[full, design] : pairs) {
        const double f = readNumber(dir + "/" + full);
        const double d = readNumber(dir + "/" + design);
        if (f > 0 && d > 0) {
            return 100.0 * f / d;
        }
    }
    return 0;
}

inline std::string supplyDir(const std::string &nativePath)
{
    if (nativePath.empty() || nativePath[0] == '/') {
        return nativePath;
    }
    return "/sys/class/power_supply/" + nativePath;
}

} // namespace batteryhealth
