#pragma once

// Whether the charger really powers the phone. A weak source, such as a
// PC's USB port, leaves the battery discharging while UPower still says
// OnBattery false; for staying awake that has to count as on battery, or
// the phone drains with the screen off and never sleeps.

namespace chargerpolicy {

// UPower Device.State values.
enum State : unsigned {
    Unknown = 0,
    Charging = 1,
    Discharging = 2,
    Empty = 3,
    FullyCharged = 4,
    PendingCharge = 5,
    PendingDischarge = 6,
};

inline bool chargerKeepsUp(bool onBattery, bool hasBattery, unsigned state)
{
    if (onBattery) {
        return false;
    }
    // Mains with no battery: the emulator, a dev board.
    if (!hasBattery) {
        return true;
    }
    // Pending charge is a charge limit holding the level on the charger's
    // power; Unknown is what a gauge says for a moment after plugging in.
    return state == Charging || state == FullyCharged || state == PendingCharge || state == Unknown;
}

} // namespace chargerpolicy
